import Foundation

struct LuaToolsGame: Sendable {
    let id: Int
    let name: String
}

enum LuaToolsSource: String, CaseIterable, Sendable {
    case ryuu = "Ryuu"
    case sushi = "Sushi"

    func downloadURL(appID: Int) -> URL {
        switch self {
        case .ryuu:
            URL(string: "http://167.235.229.108/\(appID)")!
        case .sushi:
            URL(string: "https://raw.githubusercontent.com/sushi-dev55-alt/sushitools-games-repo-alt/refs/heads/main/\(appID).zip")!
        }
    }
}

enum LuaToolsClient {
    private static let backend = "http://167.235.229.108"

    static func search(_ query: String) async throws -> [LuaToolsGame] {
        var url = URLComponents(string: "https://store.steampowered.com/api/storesearch/")!
        url.queryItems = [URLQueryItem(name: "term", value: query),
                          URLQueryItem(name: "l", value: "english"),
                          URLQueryItem(name: "cc", value: "US")]
        let data = try await get(URLRequest(url: url.url!))
        let root = try JSONDecoder().decode(SearchResponse.self, from: data)
        return Array(root.items.prefix(8)).map { LuaToolsGame(id: $0.id, name: $0.name) }
    }

    static func sources(for appID: Int) async throws -> [String] {
        var url = URLComponents(string: backend + "/check_apis")!
        url.queryItems = [URLQueryItem(name: "appid", value: String(appID))]
        var request = URLRequest(url: url.url!)
        request.setValue("secretgoonpoon", forHTTPHeaderField: "User-Agent")
        let data = try await get(request)
        let statuses = try JSONDecoder().decode([String: String].self, from: data)
        return statuses.filter { $0.value.caseInsensitiveCompare("available") == .orderedSame }
            .map(\.key).sorted()
    }

    static func directSource(named name: String) -> LuaToolsSource? {
        LuaToolsSource.allCases.first { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }
    }

    static func downloadDirect(appID: Int, source: LuaToolsSource) async throws -> URL {
        var request = URLRequest(url: source.downloadURL(appID: appID))
        if source == .ryuu {
            request.setValue("secretgoonpoon", forHTTPHeaderField: "User-Agent")
        }
        return try await download(request, sourceName: source.rawValue)
    }

    static func downloadViaAPI(appID: Int, name: String, source: String, token: String) async throws -> URL {
        var url = URLComponents(string: "https://lua.tools/api/manifest/download")!
        url.queryItems = [URLQueryItem(name: "appid", value: String(appID)),
                          URLQueryItem(name: "source", value: source),
                          URLQueryItem(name: "game_name", value: name)]
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await download(request, sourceName: "LuaTools API")
    }

    private static func download(_ request: URLRequest, sourceName: String) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(for: request)
        // Deletes rejected downloads. After a successful move this is a no-op.
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let response = response as? HTTPURLResponse else { throw ClientError.badResponse }
        guard response.statusCode == 200 else {
            throw ClientError.http(response.statusCode, sourceName)
        }
        // Some sources send a bare .lua instead of a ZIP, so sniff the bytes rather
        // than assume (LuaTools' own client does the same). The extension picks
        // the importer path: .zip is unpacked, .lua is read directly.
        let fileExtension = try manifestExtension(of: temporary, sourceName: sourceName)
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-luatools-\(UUID().uuidString).\(fileExtension)")
        try FileManager.default.moveItem(at: temporary, to: file)
        return file
    }

    /// "zip" for a ZIP archive, "lua" for a bare manifest script. Anything else
    /// (an HTML page, a JSON error) is rejected with the server's message if it has one.
    static func manifestExtension(of file: URL, sourceName: String) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 64 * 1024) ?? Data()
        if head.starts(with: [0x50, 0x4B]) { return "zip" }

        let text = String(decoding: head, as: UTF8.self)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"addappid\s*\("#, options: [.regularExpression, .caseInsensitive]) != nil {
            return "lua"
        }
        if trimmed.hasPrefix("{"),
           let json = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
           let message = (json["error"] ?? json["message"]) as? String, !message.isEmpty {
            throw ClientError.server(message, sourceName)
        }
        throw ClientError.notManifest(sourceName)
    }

    private static func get(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw ClientError.badResponse }
        guard response.statusCode == 200 else { throw ClientError.http(response.statusCode, "source check") }
        return data
    }

    private struct SearchResponse: Decodable {
        let items: [Item]
        struct Item: Decodable {
            let id: Int
            let name: String
        }
    }

    enum ClientError: LocalizedError {
        case badResponse
        case http(Int, String)
        case notManifest(String)
        case server(String, String)

        var errorDescription: String? {
            switch self {
            case .badResponse: "Invalid server response."
            case .http(let code, let source): "\(source) returned HTTP \(code)."
            case .notManifest(let source): "\(source) did not return a ZIP or .lua manifest."
            case .server(let message, let source): "\(source): \(message)"
            }
        }
    }
}
