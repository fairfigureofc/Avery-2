import CryptoKit
import Foundation
import Security

/// Read only the original app's entries. The new app's own group stays first.
nonisolated enum AveryVault {
    static func read(_ account: String) -> Data? {
        let process = ProcessInfo.processInfo
        guard process.environment["XCTestConfigurationFilePath"] == nil,
              process.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1",
              !process.arguments.contains("-ui-testing"),
              let group = Bundle.main.object(forInfoDictionaryKey: "AveryAccessGroup") as? String else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "TravelCast",
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: group,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func string(_ account: String) -> String? {
        guard let data = read(account), let value = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

nonisolated struct AveryFeed: Identifiable, Sendable {
    let id: String
    let name: String
    let playlist: String
    let guide: String?
}

nonisolated enum AveryImport {
    enum Failure: Error {
        case unavailable, invalid, download
    }

    private struct Profile: Decodable {
        let id: String
        let name: String
        let m3uURL: String?
        let epgURL: String?
    }

    private struct Envelope: Decodable {
        let version: Int
        let sealed: Data
    }

    private struct Snapshot: Decodable {
        let version: Int
        let createdAt: TimeInterval
        let epgCacheRetentionDays: Int
        let providers: [Profile]
    }

    private static let limit = 256 * 1024

    static func local(_ data: Data?) throws -> [AveryFeed] {
        guard let data else { throw Failure.unavailable }
        return try feeds(JSONDecoder().decode([Profile].self, from: data))
    }

    private static func feeds(_ profiles: [Profile]) throws -> [AveryFeed] {
        guard profiles.count <= 32 else { throw Failure.invalid }
        var ids = Set<String>()
        let result = try profiles.compactMap { profile -> AveryFeed? in
            guard let address = profile.m3uURL else { return nil }
            let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 128, !profile.id.isEmpty,
                  ids.insert(profile.id).inserted, valid(address),
                  profile.epgURL.map(valid) ?? true else { throw Failure.invalid }
            return AveryFeed(id: profile.id, name: name, playlist: address, guide: profile.epgURL)
        }
        guard !result.isEmpty else { throw Failure.unavailable }
        return result
    }

    private static func valid(_ address: String) -> Bool {
        guard let url = URL(string: address), let host = url.host, !host.isEmpty,
              ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return false }
        return url.user == nil && url.password == nil && url.fragment == nil
    }

    static func hosted(
        source: String?,
        token: String?,
        key: Data?,
        fetch: (URLRequest) async throws -> Data
    ) async throws -> [AveryFeed] {
        guard let source, let token, !token.isEmpty, let key, key.count == 32,
              let url = URL(string: source), valid(source), url.scheme == "https",
              url.host == "api.github.com", url.port == nil,
              url.path.hasPrefix("/repos/"), url.path.contains("/contents/"),
              url.pathExtension == "avery" else { throw Failure.unavailable }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        let data = try await fetch(request)
        guard data.count <= limit else { throw Failure.invalid }
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(Envelope.self, from: data)
        guard envelope.version == 1 else { throw Failure.invalid }
        let plain = try AES.GCM.open(
            AES.GCM.SealedBox(combined: envelope.sealed),
            using: SymmetricKey(data: key),
            authenticating: Data("AveryProviderUpdate/v1".utf8)
        )
        let snapshot = try decoder.decode(Snapshot.self, from: plain)
        guard snapshot.version == 1, snapshot.epgCacheRetentionDays == 30,
              snapshot.createdAt > 0, snapshot.createdAt <= Date().timeIntervalSince1970 + 300
        else { throw Failure.invalid }
        return try feeds(snapshot.providers)
    }

    static func download(_ request: URLRequest) async throws -> Data {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= limit else { throw Failure.download }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw Failure.invalid }
            data.append(byte)
        }
        return data
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _: URLSession,
            task _: URLSessionTask,
            willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest _: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}

nonisolated enum AveryTMDB {
    static func authorize(_ request: inout URLRequest, token: String) {
        if token.count == 32, token.allSatisfy(\.isHexDigit) {
            request.url?.append(queryItems: [URLQueryItem(name: "api_key", value: token)])
        } else {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }
}

nonisolated enum AveryLabels {
    private static let pattern = try? NSRegularExpression(
        pattern: #"(?i)\b(?:adult(?!\s*swim\b)|adults|xxx|porn|erotic|erotica)\b|(?<!\d)18\s*\+"#
    )

    static func isAdult(_ label: String?) -> Bool {
        guard let label else { return false }
        return pattern?.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
    }
}
