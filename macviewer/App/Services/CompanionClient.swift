import Foundation
import UIKit

/// Zero-dependency HTTPS client for the optional MacViewerCompanion service over Tailscale Serve.
/// Silently degrades when the companion is absent or unreachable.
final class CompanionClient {
    private let session: URLSession
    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()
    private let iconCache = NSCache<NSString, UIImage>()

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 6.0
        cfg.waitsForConnectivity = false
        self.session = URLSession(configuration: cfg)
        iconCache.countLimit = 128
    }

    func fetchStatus(baseURL: URL) async -> CompanionStatus? {
        await get(url: baseURL.appendingPathComponent("v1/status"), as: CompanionStatus.self)
    }

    func fetchWindows(baseURL: URL) async -> DesktopSnapshot? {
        await get(url: baseURL.appendingPathComponent("v1/windows"), as: DesktopSnapshot.self)
    }

    func focusWindow(baseURL: URL, id: UInt32) async -> FocusWindowResponse? {
        await post(url: baseURL.appendingPathComponent("v1/windows/\(id)/focus"), as: FocusWindowResponse.self)
    }

    func readWindow(baseURL: URL, id: UInt32) async -> ReadWindowResponse? {
        await post(url: baseURL.appendingPathComponent("v1/windows/\(id)/read"), as: ReadWindowResponse.self)
    }

    func fetchIcon(baseURL: URL, bundleID: String) async -> UIImage? {
        let cacheKey = "\(baseURL.absoluteString)|\(bundleID)" as NSString
        if let cached = iconCache.object(forKey: cacheKey) {
            return cached
        }
        guard let encoded = bundleID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        let url = baseURL.appendingPathComponent("v1/icons/\(encoded)")
        var req = URLRequest(url: url)
        req.timeoutInterval = 3.0
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let image = UIImage(data: data) else {
                return nil
            }
            iconCache.setObject(image, forKey: cacheKey)
            return image
        } catch {
            return nil
        }
    }

    private func get<T: Decodable>(url: URL, as type: T.Type) async -> T? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 3.0
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try decoder.decode(T.self, from: data)
        } catch {
            return nil
        }
    }

    private func post<T: Decodable>(url: URL, as type: T.Type) async -> T? {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.0
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return try decoder.decode(T.self, from: data)
        } catch {
            return nil
        }
    }
}
