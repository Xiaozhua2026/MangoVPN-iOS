import Foundation

struct MangoNode: Codable {
    let host: String
    let port: Int
}

struct MangoLease: Codable {
    let id: String
    let token: String
    let ttl: Int
    let nodes: [MangoNode]
    let remaining: Int
    let resetAt: Int64
    let serverTime: Int64
}

struct MangoRegion: Codable, Identifiable, Hashable {
    let id: String
    let label: String?
    let count: Int?

    var title: String { label ?? id }
}

struct MangoStatusPayload: Codable {
    let remaining: Int
    let resetAt: Int64
    let regions: [MangoRegion]?
}
