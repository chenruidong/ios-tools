import Foundation

struct MacHost: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var host: String
    var port: UInt16
    var username: String
    var lastConnectedAt: Date?
    /// Optional Tailscale MagicDNS FQDN (e.g. `macmini.tailxxxx.ts.net`) for MacViewerCompanion HTTPS.
    /// Leave blank to auto-derive when `host` already ends with `.ts.net`.
    var companionHost: String
    var companionPort: UInt16

    init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: UInt16 = 5900,
        username: String = "",
        lastConnectedAt: Date? = nil,
        companionHost: String = "",
        companionPort: UInt16 = CompanionEndpointResolver.defaultPort
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.lastConnectedAt = lastConnectedAt
        self.companionHost = companionHost
        self.companionPort = companionPort
    }

    // Backwards-compatible decoding for hosts saved before companion fields were added.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(UInt16.self, forKey: .port) ?? 5900
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        lastConnectedAt = try c.decodeIfPresent(Date.self, forKey: .lastConnectedAt)
        companionHost = try c.decodeIfPresent(String.self, forKey: .companionHost) ?? ""
        companionPort = try c.decodeIfPresent(UInt16.self, forKey: .companionPort) ?? CompanionEndpointResolver.defaultPort
    }

    var displayAddress: String {
        port == 5900 ? host : "\(host):\(port)"
    }

    var companionBaseURL: URL? {
        CompanionEndpointResolver.resolveBaseURL(
            rfbHost: host,
            companionHost: companionHost,
            companionPort: companionPort
        )
    }
}
