import Foundation

/// Builds the Xray-core JSON config used inside the tunnel extension.
///
/// - `tun` inbound reads/writes the NetworkExtension utun fd (xray picks it up
///   from the `xray.tun.fd` env var on iOS).
/// - `probe` is a loopback HTTP inbound used to send the one request that
///   makes the gateway hand back the X-Mango-Confirm value.
/// - the vless outbound carries X-Mango-Lease; X-Mango-Proof is added by the
///   patched websocket dialer on every single dial (the server rejects a
///   replayed proof).
enum XrayConfig {
    static func tun(on lease: MangoLease, host: String) -> String {
        let node = lease.nodes.first ?? MangoNode(host: host, port: 443)
        let cfg: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": [
                [
                    "tag": "tun",
                    "protocol": "tun",
                    "settings": ["name": "utun", "mtu": 1500],
                ],
                [
                    "tag": "probe",
                    "listen": "127.0.0.1",
                    "port": 18080,
                    "protocol": "http",
                    "settings": [String: Any](),
                ],
            ],
            "outbounds": [
                [
                    "tag": "proxy",
                    "protocol": "vless",
                    "settings": [
                        "id": lease.id,
                        "address": node.host,
                        "port": node.port,
                        "encryption": "none",
                    ],
                    "streamSettings": [
                        "network": "ws",
                        "security": "tls",
                        "tlsSettings": [
                            "serverName": host,
                            "alpn": ["http/1.1"],
                        ],
                        "wsSettings": [
                            "host": host,
                            "path": "/mango/v1/ws",
                            "headers": ["X-Mango-Lease": lease.token],
                        ],
                    ],
                ]
            ],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: cfg, options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}
