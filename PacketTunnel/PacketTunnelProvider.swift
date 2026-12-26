import Foundation
import NetworkExtension
import CryptoKit
import XrayCore

/// Tunnel extension: leases a session, starts Xray (tun inbound), does the
/// gateway probe to get X-Mango-Confirm, confirms it, and keeps the lease
/// fresh for as long as the tunnel is up.
final class PacketTunnelProvider: NEPacketTunnelProvider {

    private var core: MobileCore?
    private var session: MangoSession?
    private var stateText = "starting"
    private var remaining = -1
    private var refreshTask: Task<Void, Never>?

    // MARK: - Lifecycle

    override func startTunnel(options: [String: NSObject]?,
                              completionHandler: @escaping (Error?) -> Void) {
        let region = (options?["region"] as? String) ?? "auto"
        Task {
            do {
                try await self.boot(region: region)
                completionHandler(nil)
            } catch {
                self.stateText = "failed"
                self.core?.stop()
                self.core = nil
                completionHandler(error)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason,
                             completionHandler: @escaping () -> Void) {
        refreshTask?.cancel()
        refreshTask = nil
        core?.stop()
        core = nil
        session = nil
        stateText = "disconnected"
        completionHandler()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        let payload: [String: Any] = [
            "state": stateText,
            "remaining": remaining,
            "host": session?.host ?? "",
        ]
        completionHandler?(try? JSONSerialization.data(withJSONObject: payload))
    }

    // MARK: - Boot

    private func boot(region: String) async throws {
        stateText = "connecting"
        let s = try await MangoSession.open(region: region)
        session = s

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "10.0.0.1")
        let ipv4 = NEIPv4Settings(addresses: ["10.0.0.2"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        settings.ipv4Settings = ipv4
        settings.mtu = 1500
        settings.dnsSettings = NEDNSSettings(servers: ["1.1.1.1", "8.8.8.8"])
        try await setTunnelNetworkSettings(settings)

        // NetworkExtension hands out its utun descriptor over KVC; xray's
        // darwin tun picks it up from the xray.tun.fd env var.
        guard let num = packetFlow.value(forKey: "socket") as? NSNumber else {
            throw NSError(domain: "mango", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "无法取得隧道描述符"])
        }
        setenv("xray.tun.fd", "\(num.int32Value)", 1)

        try await startCore(with: s)

        let hash = try await waitForConfirmHash()
        remaining = try await s.confirm(challengeHex: hash)
        stateText = "connected"
        startRefreshLoop()
    }

    private func startCore(with s: MangoSession) async throws {
        guard let lease = s.lease else { throw MangoError.badResponse("no lease") }
        MobileSetMangoProof(s.host, s.tokenHashHex, s.sessionKey.rawRepresentation, s.offsetMs, nil)
        core?.stop()
        core = nil
        core = MobileStartCore(XrayConfig.tun(on: lease, host: s.host), nil)
    }

    // MARK: - Probe / confirm

    /// Sends one request through the tunnel (loopback HTTP inbound -> vless)
    /// to cp.cloudflare.com/generate_204. The gateway answers it with the
    /// X-Mango-Confirm header that must be posted back to /mango/v1/account.
    private func waitForConfirmHash() async throws -> String {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 18080,
        ]
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = 12
        let urlSession = URLSession(configuration: cfg)
        defer { urlSession.invalidateAndCancel() }

        let deadline = Date().addingTimeInterval(45)
        var lastError: Error?
        while Date() < deadline {
            do {
                var req = URLRequest(url: URL(string: "http://cp.cloudflare.com/generate_204")!)
                req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
                let (_, resp) = try await urlSession.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    for (k, v) in http.allHeaderFields {
                        let name = String(describing: k).lowercased()
                        if name == "x-mango-confirm" {
                            let hash = String(describing: v).trimmingCharacters(in: .whitespaces)
                            if hash.count == 64 { return hash }
                        }
                    }
                }
            } catch {
                lastError = error
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        throw lastError ?? MangoError.badResponse("探活失败，没拿到确认码")
    }

    // MARK: - Lease refresh

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self else { return }
                let ttlMs = Double(self.session?.lease?.ttl ?? 300_000)
                let wait = max(60.0, ttlMs / 1000.0 - 60.0)
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                if Task.isCancelled { return }
                do {
                    try await self.refresh()
                } catch {
                    self.stateText = "renew failed"
                }
            }
        }
    }

    private func refresh() async throws {
        let old = session
        let region = old?.region ?? "auto"
        // same device key, new session key + new lease
        let s = try await MangoSession.open(region: region, deviceKey: old?.deviceKey)
        session = s
        try await startCore(with: s)
        let hash = try await waitForConfirmHash()
        remaining = try await s.confirm(challengeHex: hash)
        stateText = "connected"
    }
}
