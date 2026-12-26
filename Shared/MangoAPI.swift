import Foundation
import CryptoKit
import Security

enum MangoError: LocalizedError {
    case http(Int, String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            return "请求失败(\(code)) \(body)"
        case .badResponse(let msg):
            return msg
        }
    }
}

func mangoB64u(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

func mangoRandomB64u(_ count: Int = 16) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    return mangoB64u(Data(bytes))
}

func mangoNowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
}

private let leaseCtx = Data("mango-install-v2\nPOST /mango/v1/lease\n".utf8)
private let accountCtx = Data("mango-device-v2\nPOST /mango/v1/account\n".utf8)

struct MangoHTTP {
    /// Lease API hosts, tried in order.
    static let hosts = [
        "mango-connect.2492866096ak.workers.dev",
        "mango-vpn-23a.pages.dev",
    ]

    static func request(host: String, path: String, method: String,
                        headers: [String: String] = [:], body: Data? = nil)
        async throws -> (Int, [String: String], Data) {
        guard let url = URL(string: "https://\(host)\(path)") else {
            throw MangoError.badResponse("bad url")
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("okhttp/4.12.0", forHTTPHeaderField: "User-Agent")
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body = body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw MangoError.badResponse("no http response")
        }
        var hdrs: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            hdrs[String(describing: k).lowercased()] = String(describing: v)
        }
        return (http.statusCode, hdrs, data)
    }
}

/// One connect attempt: its own device key (=> a fresh "device" for the
/// server-side quota) and its own short-lived session key (used to sign the
/// WebSocket proof headers).
final class MangoSession {
    let host: String
    let deviceKey: P256.Signing.PrivateKey
    let sessionKey: P256.Signing.PrivateKey
    let aid: String
    let region: String

    private(set) var challenge: String = ""
    private(set) var lease: MangoLease?
    private(set) var tokenHashHex: String = ""
    /// serverTime - localTime, milliseconds
    private(set) var offsetMs: Int64 = 0

    init(host: String, deviceKey: P256.Signing.PrivateKey,
         sessionKey: P256.Signing.PrivateKey, aid: String, region: String) {
        self.host = host
        self.deviceKey = deviceKey
        self.sessionKey = sessionKey
        self.aid = aid
        self.region = region
    }

    var sessionPubB64u: String { mangoB64u(sessionKey.publicKey.derRepresentation) }
    var devicePubB64u: String { mangoB64u(deviceKey.publicKey.derRepresentation) }

    /// ready -> lease. Tries every API host until one works.
    static func open(region: String, deviceKey: P256.Signing.PrivateKey? = nil) async throws -> MangoSession {
        let device = deviceKey ?? P256.Signing.PrivateKey()
        let aid = mangoRandomB64u(16)
        var lastError: Error = MangoError.badResponse("no host reachable")
        for host in MangoHTTP.hosts {
            do {
                let s = MangoSession(host: host, deviceKey: device,
                                     sessionKey: P256.Signing.PrivateKey(),
                                     aid: aid, region: region)
                try await s.handshake()
                return s
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func handshake() async throws {
        // 1) HEAD /mango/v1/ready  -> X-Mango-Challenge
        let (code, hdrs, _) = try await MangoHTTP.request(
            host: host, path: "/mango/v1/ready", method: "HEAD",
            headers: ["X-Mango-Session": sessionPubB64u])
        guard code == 204, hdrs["x-mango-ready"] == "v1",
              let ch = hdrs["x-mango-challenge"], !ch.isEmpty else {
            throw MangoError.http(code, "ready failed")
        }
        challenge = ch

        // 2) POST /mango/v1/lease
        let payload: [String: Any] = [
            "key": devicePubB64u,
            "time": mangoNowMs(),
            "nonce": mangoRandomB64u(16),
            "network": "wifi",
            "catalog": 1,
            "v": 2,
            "tier": "basic",
            "ticket": challenge,
            "session": sessionPubB64u,
            "app": 24,
            "aid": aid,
            "region": region,
        ]
        let pb = try JSONSerialization.data(withJSONObject: payload)
        let sig = try deviceKey.signature(for: leaseCtx + pb).derRepresentation
        let body = try JSONSerialization.data(withJSONObject: [
            "payload": mangoB64u(pb),
            "signature": mangoB64u(sig),
        ])
        let (code2, _, data) = try await MangoHTTP.request(
            host: host, path: "/mango/v1/lease", method: "POST", body: body)
        guard code2 == 200 else {
            throw MangoError.http(code2, String(data: data, encoding: .utf8) ?? "")
        }
        let lease = try JSONDecoder().decode(MangoLease.self, from: data)
        self.lease = lease
        self.offsetMs = lease.serverTime - mangoNowMs()
        let digest = SHA256.hash(data: Data(lease.token.utf8))
        self.tokenHashHex = digest.map { String(format: "%02x", $0) }.joined()
    }

    private func accountCall(op: String, challengeValue: String) async throws -> Data {
        let payload: [String: Any] = [
            "key": devicePubB64u,
            "app": 24,
            "op": op,
            "time": mangoNowMs(),
            "aid": aid,
            "challenge": challengeValue,
        ]
        let pb = try JSONSerialization.data(withJSONObject: payload)
        let sig = try deviceKey.signature(for: accountCtx + pb).derRepresentation
        let body = try JSONSerialization.data(withJSONObject: [
            "op": op,
            "payload": mangoB64u(pb),
            "signature": mangoB64u(sig),
        ])
        let (code, _, data) = try await MangoHTTP.request(
            host: host, path: "/mango/v1/account", method: "POST", body: body)
        guard code == 200 else {
            throw MangoError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    /// Confirms the session with the X-Mango-Confirm value the gateway handed
    /// back on the probe request. Returns the remaining quota.
    @discardableResult
    func confirm(challengeHex: String) async throws -> Int {
        struct Reply: Codable { let remaining: Int; let resetAt: Int64? }
        let data = try await accountCall(op: "confirm", challengeValue: challengeHex)
        return try JSONDecoder().decode(Reply.self, from: data).remaining
    }

    /// Reads quota + region list (op=status, no state needed).
    static func status() async throws -> MangoStatusPayload {
        let device = P256.Signing.PrivateKey()
        let pub = mangoB64u(device.publicKey.derRepresentation)
        var lastError: Error = MangoError.badResponse("no host reachable")
        for host in MangoHTTP.hosts {
            do {
                let payload: [String: Any] = [
                    "key": pub,
                    "app": 24,
                    "op": "status",
                    "time": mangoNowMs(),
                    "aid": "",
                    "challenge": "",
                ]
                let pb = try JSONSerialization.data(withJSONObject: payload)
                let sig = try device.signature(for: accountCtx + pb).derRepresentation
                let body = try JSONSerialization.data(withJSONObject: [
                    "op": "status",
                    "payload": mangoB64u(pb),
                    "signature": mangoB64u(sig),
                ])
                let (code, _, data) = try await MangoHTTP.request(
                    host: host, path: "/mango/v1/account", method: "POST", body: body)
                guard code == 200 else {
                    throw MangoError.http(code, String(data: data, encoding: .utf8) ?? "")
                }
                return try JSONDecoder().decode(MangoStatusPayload.self, from: data)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
