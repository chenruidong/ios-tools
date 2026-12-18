import Foundation

struct DashboardEndpoint: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var name: String
    var urlString: String

    init(id: UUID = UUID(), name: String = "", urlString: String) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.urlString = urlString
    }

    var url: URL? {
        URL(string: urlString)
    }

    var healthURL: URL? {
        EndpointURLNormalizer.healthURL(from: urlString)
    }

    var hostSummary: String {
        guard let components = URLComponents(string: urlString), let host = components.host else {
            return urlString
        }
        if let port = components.port, !EndpointURLNormalizer.isDefaultPort(port, scheme: components.scheme) {
            return "\(host):\(port)"
        }
        return host
    }

    /// Friendly display name: user's custom label if provided, otherwise the short host name
    /// (first DNS label for `*.ts.net` addresses, or full host) plus non-default port.
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        guard let components = URLComponents(string: urlString), let host = components.host else {
            return urlString
        }
        let shortHost: String
        if host.lowercased().hasSuffix(".ts.net"), let firstLabel = host.split(separator: ".").first {
            shortHost = String(firstLabel)
        } else {
            shortHost = host
        }
        if let port = components.port, !EndpointURLNormalizer.isDefaultPort(port, scheme: components.scheme) {
            return "\(shortHost):\(port)"
        }
        return shortHost
    }
}

enum URLNormalizationError: LocalizedError, Equatable {
    case empty
    case invalidURL
    case unsupportedScheme(String)
    case missingHost

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Enter a dashboard URL."
        case .invalidURL:
            return "That doesn't look like a valid URL."
        case .unsupportedScheme(let scheme):
            return "Unsupported URL scheme '\(scheme)'. Use https:// or http://."
        case .missingHost:
            return "URL must include a hostname."
        }
    }
}

struct ParsedBulkLine: Equatable {
    let name: String
    let normalizedURL: String
}

struct BulkParseResult: Equatable {
    let valid: [ParsedBulkLine]
    let invalidLines: [String]
}

enum EndpointURLNormalizer {
    static func isDefaultPort(_ port: Int, scheme: String?) -> Bool {
        switch scheme?.lowercased() {
        case "https": return port == 443
        case "http": return port == 80
        default: return false
        }
    }

    /// Normalizes a user-pasted URL:
    /// - Trims whitespace and surrounding angle brackets or quotes
    /// - Prepends `https://` when no scheme is supplied
    /// - Lowercases scheme and host, drops fragments, strips default port and trailing root slash
    static func normalize(_ raw: String) throws -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") && trimmed.hasSuffix(">") && trimmed.count > 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if trimmed.isEmpty {
            throw URLNormalizationError.empty
        }
        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            throw URLNormalizationError.invalidURL
        }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else if let colonRange = trimmed.range(of: ":"),
                  !trimmed[..<colonRange.lowerBound].contains("."),
                  Int(trimmed[colonRange.upperBound...].prefix(while: { $0.isNumber })) == nil,
                  trimmed[..<colonRange.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) {
            // Looks like a non-HTTP scheme such as "javascript:..." or "mailto:..."
            let scheme = String(trimmed[..<colonRange.lowerBound]).lowercased()
            throw URLNormalizationError.unsupportedScheme(scheme)
        } else {
            candidate = "https://\(trimmed)"
        }

        guard var components = URLComponents(string: candidate) else {
            throw URLNormalizationError.invalidURL
        }

        let scheme = (components.scheme ?? "").lowercased()
        guard scheme == "https" || scheme == "http" else {
            throw URLNormalizationError.unsupportedScheme(scheme)
        }
        components.scheme = scheme

        guard let host = components.host?.lowercased(), !host.isEmpty else {
            throw URLNormalizationError.missingHost
        }
        if host.contains("..") || host.hasPrefix(".") || host.hasSuffix(".") {
            throw URLNormalizationError.invalidURL
        }
        components.host = host

        if let port = components.port {
            guard (1...65535).contains(port) else {
                throw URLNormalizationError.invalidURL
            }
            if isDefaultPort(port, scheme: scheme) {
                components.port = nil
            }
        }

        // Remove fragment; normalize root "/" or trailing slashes on paths cleanly.
        components.fragment = nil
        var path = components.percentEncodedPath
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if path == "/" {
            path = ""
        }
        components.percentEncodedPath = path

        guard let url = components.url else {
            throw URLNormalizationError.invalidURL
        }
        return url.absoluteString
    }

    /// Builds `<base>/healthz` by stripping any query/fragment and trailing slash.
    static func healthURL(from normalizedURLString: String) -> URL? {
        guard var components = URLComponents(string: normalizedURLString) else {
            return nil
        }
        components.query = nil
        components.fragment = nil
        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.lowercased().hasSuffix("/healthz") {
            components.percentEncodedPath = path
        } else {
            components.percentEncodedPath = path + "/healthz"
        }
        return components.url
    }

    /// Returns whether two URLs share the same `(scheme, host, effectivePort)` origin.
    static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let a = URLComponents(url: lhs, resolvingAgainstBaseURL: true),
              let b = URLComponents(url: rhs, resolvingAgainstBaseURL: true),
              let aScheme = a.scheme?.lowercased(),
              let bScheme = b.scheme?.lowercased(),
              let aHost = a.host?.lowercased(),
              let bHost = b.host?.lowercased() else {
            return false
        }
        let aPort = a.port ?? (aScheme == "https" ? 443 : 80)
        let bPort = b.port ?? (bScheme == "https" ? 443 : 80)
        return aScheme == bScheme && aHost == bHost && aPort == bPort
    }

    /// Parses pasted multi-line text into labeled dashboard endpoints.
    /// Accepts bare URLs, `Label: https://...`, `Label = https://...`, `Label | https://...`,
    /// or Markdown `[Label](https://...)`. Ignores blank lines and `#` comments, and deduplicates by URL.
    static func parseBulkInput(_ text: String) -> BulkParseResult {
        var valid: [ParsedBulkLine] = []
        var invalid: [String] = []
        var seen = Set<String>()

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            let (label, urlPart) = splitLabelAndURL(line)
            do {
                let normalized = try normalize(urlPart)
                let dedupeKey = normalized.lowercased()
                if seen.insert(dedupeKey).inserted {
                    valid.append(ParsedBulkLine(name: label, normalizedURL: normalized))
                }
            } catch {
                invalid.append(line)
            }
        }
        return BulkParseResult(valid: valid, invalidLines: invalid)
    }

    private static func splitLabelAndURL(_ line: String) -> (String, String) {
        // Markdown link: [Label](url)
        if line.hasPrefix("["),
           let closeBracket = line.range(of: "]("),
           line.hasSuffix(")") {
            let label = String(line[line.index(after: line.startIndex)..<closeBracket.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let urlStart = closeBracket.upperBound
            let urlEnd = line.index(before: line.endIndex)
            let urlPart = String(line[urlStart..<urlEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (label, urlPart)
        }

        // Delimited label before a URL: "Mac Mini | https://...", "Mac Mini = https://...", "Mac Mini: https://..."
        if let schemeRange = line.range(of: "https://", options: .caseInsensitive)
            ?? line.range(of: "http://", options: .caseInsensitive),
           schemeRange.lowerBound > line.startIndex {
            let prefix = String(line[..<schemeRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedLabel = prefix
                .trimmingCharacters(in: CharacterSet(charactersIn: ":=|-•*—–"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let urlPart = String(line[schemeRange.lowerBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (cleanedLabel, urlPart)
        }

        // "Label = host.example.ts.net" or "Label | host.example.ts.net" (without explicit scheme)
        for separator in [" | ", " = ", "\t"] {
            if let range = line.range(of: separator) {
                let label = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let urlPart = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty && !urlPart.isEmpty {
                    return (label, urlPart)
                }
            }
        }

        return ("", line)
    }
}

enum LinkOpenBehavior: String, CaseIterable, Codable, Identifiable {
    case inAppSafari
    case externalSafari

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inAppSafari: return "In-App Safari"
        case .externalSafari: return "External Safari"
        }
    }

    var subtitle: String {
        switch self {
        case .inAppSafari: return "Opens app cards in an in-app sheet with a Done button back to the dashboard."
        case .externalSafari: return "Opens app cards directly in Safari."
        }
    }
}

enum ConnectionMode: Codable, Equatable {
    case auto
    case manual(UUID)

    var isAuto: Bool {
        if case .auto = self { return true }
        return false
    }

    var manualEndpointID: UUID? {
        if case .manual(let id) = self { return id }
        return nil
    }
}

enum ProbeOutcome: Equatable {
    case healthy(latencyMs: Int)
    case unreachable(reason: String)

    var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }

    var shortDescription: String {
        switch self {
        case .healthy(let ms):
            return "\(ms) ms"
        case .unreachable(let reason):
            return reason
        }
    }
}

struct ProbeAttempt: Identifiable, Equatable {
    let id: UUID
    let endpoint: DashboardEndpoint
    let outcome: ProbeOutcome

    init(endpoint: DashboardEndpoint, outcome: ProbeOutcome) {
        self.id = endpoint.id
        self.endpoint = endpoint
        self.outcome = outcome
    }
}
