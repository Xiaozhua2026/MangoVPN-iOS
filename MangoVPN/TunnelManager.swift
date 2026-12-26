import Foundation
import NetworkExtension

@MainActor
final class TunnelManager: ObservableObject {
    /// Must match the extension target's PRODUCT_BUNDLE_IDENTIFIER.
    static let extensionBundleId = "com.mangovpn.ios.tunnel"

    @Published var status: NEVPNStatus = .disconnected
    @Published var remaining: Int = -1
    @Published var regions: [MangoRegion] = [MangoRegion(id: "auto", label: "智能分配", count: nil)]
    @Published var selectedRegion: String = "auto"
    @Published var message: String = ""
    @Published var providerState: String = ""

    private var manager: NETunnelProviderManager?
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.sync() }
        }
    }

    deinit {
        if let o = observer { NotificationCenter.default.removeObserver(o) }
    }

    private func sync() {
        status = manager?.connection.status ?? .disconnected
    }

    func loadPreferences() async {
        do {
            let all = try await NETunnelProviderManager.loadAllFromPreferences()
            if let m = all.first { manager = m }
            sync()
        } catch {
            message = error.localizedDescription
        }
    }

    private func ensureManager() async throws -> NETunnelProviderManager {
        if let m = manager { return m }
        let all = try await NETunnelProviderManager.loadAllFromPreferences()
        let m = all.first ?? NETunnelProviderManager()
        if m.protocolConfiguration == nil {
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.extensionBundleId
            proto.serverAddress = "MangoVPN"
            proto.disconnectOnSleep = true
            m.protocolConfiguration = proto
        }
        if let p = m.protocolConfiguration as? NETunnelProviderProtocol {
            p.providerConfiguration = ["region": selectedRegion]
        }
        m.localizedDescription = "芒果 VPN"
        m.isEnabled = true
        try await m.saveToPreferences()
        try await m.loadFromPreferences()
        manager = m
        return m
    }

    func connect() async {
        do {
            message = ""
            let m = try await ensureManager()
            guard let session = m.connection as? NETunnelProviderSession else {
                message = "VPN 配置不可用，请在「设置 → VPN」里删掉旧的「芒果 VPN」再试"
                return
            }
            try session.startVPNTunnel(options: ["region": selectedRegion as NSString])
            sync()
        } catch {
            message = error.localizedDescription
        }
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    /// quota + region list from /mango/v1/account (op=status)
    func refreshStatus() async {
        do {
            let st = try await MangoSession.status()
            remaining = st.remaining
            if let r = st.regions, !r.isEmpty { regions = r }
        } catch {
            message = error.localizedDescription
        }
    }

    /// 断开 → 清本地数据 → 丢掉当前设备身份。
    /// 下一次连接时扩展会新生成一把设备密钥，服务端按新设备重新给额度。
    func resetDevice() async {
        let wasConnected = (status == .connected || status == .connecting)
        disconnect()
        if let bundle = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundle)
        }
        remaining = -1
        providerState = ""
        selectedRegion = "auto"
        message = "已重置设备身份，正在换新设备"
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await refreshStatus()
        if wasConnected {
            await connect()
        }
    }

    /// ask the extension for its live state (state / remaining / host)
    func pollProvider() {
        guard let s = manager?.connection as? NETunnelProviderSession else { return }
        try? s.sendProviderMessage(Data()) { [weak self] data in
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            Task { @MainActor in
                if let r = obj["remaining"] as? Int, r >= 0 { self?.remaining = r }
                if let st = obj["state"] as? String { self?.providerState = st }
            }
        }
    }
}
