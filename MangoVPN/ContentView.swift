import SwiftUI
import Combine
import NetworkExtension

struct ContentView: View {
    @StateObject private var tm = TunnelManager()
    private let pollTicker = Timer.publish(every: 3, on: .main, in: .common).autoconnect()
    private let statusTicker = Timer.publish(every: 20, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack {
                        Text("状态")
                        Spacer()
                        Text(statusText).foregroundColor(.secondary)
                    }
                    HStack {
                        Text("今日剩余")
                        Spacer()
                        Text(tm.remaining >= 0 ? "\(tm.remaining)" : "--")
                            .foregroundColor(.secondary)
                    }
                }

                Section("线路") {
                    Picker("地区", selection: $tm.selectedRegion) {
                        ForEach(tm.regions) { r in
                            Text(r.title).tag(r.id)
                        }
                    }
                }

                Section {
                    Button(action: tapped) {
                        Text(buttonTitle)
                            .frame(maxWidth: .infinity)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        Task { await tm.resetDevice() }
                    } label: {
                        Text("重置设备（清本地数据，换新设备身份）")
                            .frame(maxWidth: .infinity)
                    }
                }

                if !tm.message.isEmpty {
                    Section {
                        Text(tm.message)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("芒果 VPN")
            .task {
                await tm.loadPreferences()
                await tm.refreshStatus()
            }
            .onReceive(pollTicker) { _ in
                tm.pollProvider()
            }
            .onReceive(statusTicker) { _ in
                Task { await tm.refreshStatus() }
            }
        }
    }

    private var statusText: String {
        switch tm.status {
        case .connected: return "已连接"
        case .connecting: return "连接中…"
        case .disconnecting: return "断开中…"
        default: return "未连接"
        }
    }

    private var buttonTitle: String {
        (tm.status == .connected || tm.status == .connecting) ? "断开" : "连接"
    }

    private func tapped() {
        Task {
            if tm.status == .connected || tm.status == .connecting {
                tm.disconnect()
            } else {
                await tm.connect()
            }
        }
    }
}
