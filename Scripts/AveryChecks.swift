import CryptoKit
import Foundation

@main
enum AveryChecks {
    static func main() async throws {
        let profiles = [[
            "id": "abc",
            "name": "Fixture",
            "m3uURL": "https://fixture.invalid/list",
            "epgURL": "https://fixture.invalid/guide.xml"
        ]]
        let local = try AveryImport.local(JSONSerialization.data(withJSONObject: profiles))
        precondition(local.count == 1 && local[0].guide == profiles[0]["epgURL"])
        var bad = profiles
        bad[0]["epgURL"] = "file:///tmp/invalid"
        precondition((try? AveryImport.local(JSONSerialization.data(withJSONObject: bad))) == nil)
        let payload: [String: Any] = [
            "version": 1,
            "createdAt": 100,
            "epgCacheRetentionDays": 30,
            "providers": profiles
        ]
        let key = Data(repeating: 42, count: 32)
        let sealed = try AES.GCM.seal(
            JSONSerialization.data(withJSONObject: payload),
            using: SymmetricKey(data: key),
            authenticating: Data("AveryProviderUpdate/v1".utf8)
        )
        guard let combined = sealed.combined else { fatalError() }
        let bytes = try JSONSerialization.data(withJSONObject: ["version": 1, "sealed": combined.base64EncodedString()])
        let source = "https://api.github.com/repos/fixture/test/contents/current.avery?ref=main"
        let remote = try await AveryImport.hosted(source: source, token: "fake", key: key) { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake")
            precondition(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json")
            return bytes
        }
        precondition(remote.first?.playlist == local.first?.playlist && remote.first?.guide == local.first?.guide)
        let rejected = try? await AveryImport.hosted(source: source, token: "fake", key: Data(
            repeating: 1,
            count: 32
        )) { _ in bytes }
        precondition(rejected == nil)
        let foreign = try? await AveryImport.hosted(
            source: "https://fixture.invalid/repos/x/y/contents/file.avery",
            token: "fake",
            key: key
        ) { _ in fatalError("Unexpected request") }
        precondition(foreign == nil)
        guard let url = URL(string: "https://fixture.invalid/movie?page=2") else { fatalError() }
        var request = URLRequest(url: url)
        AveryTMDB.authorize(&request, token: String(repeating: "b", count: 32))
        precondition(request.url?.query?.hasPrefix("page=2&api_key=") == true)
        var bearer = URLRequest(url: url)
        AveryTMDB.authorize(&bearer, token: "fixture")
        precondition(bearer.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try """
        #EXTM3U
        #EXTINF:-1 group-title="18+",Example
        https://fixture.invalid/1
        #EXTINF:-1 is-adult="1",Example
        https://fixture.invalid/2
        #EXTINF:-1,Adult Swim
        https://fixture.invalid/3
        """.write(to: file, atomically: true, encoding: .utf8)
        var names = [String]()
        _ = try await M3UParser.parseStreaming(fileURL: file) { entries, _ in names += entries.map(\.name) }
        precondition(names == ["Adult Swim"])
        print("Avery import, authentication and M3U fixture checks passed")
    }
}
