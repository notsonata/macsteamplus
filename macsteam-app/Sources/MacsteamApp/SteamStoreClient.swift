// Steam store name/art resolver
import AppKit
import CryptoKit
import Foundation

struct StoreAppInfo: Sendable, Equatable, Codable {
    let name: String
    let headerURL: String?
    var isDLC: Bool = false
    var parentAppID: Int? = nil
    /// The store item type from GetItems (0 game, 4 DLC, 10 hardware). Nil in older caches.
    var itemType: Int? = nil

    var isHardware: Bool { itemType == Self.hardwareType }
    static let hardwareType = 10
}

actor SteamStoreClient {
    static let shared = SteamStoreClient()

    private static let metadataTTL: TimeInterval = 7 * 24 * 60 * 60
    private static let imageTTL: TimeInterval = 60 * 24 * 60 * 60
    private static let imageCacheCap = 5 << 20

    private struct MetaRecord: Codable {
        let info: StoreAppInfo
        let fetchedAt: Date
    }

    private var metaCache: [Int: MetaRecord] = [:]
    private var metaLoaded = false

    private var inFlightImages: [String: Task<Data?, Never>] = [:]

    // Store page details and the Trending lists are kept in memory only.
    private static let detailsTTL: TimeInterval = 30 * 60
    private static let trendingTTL: TimeInterval = 5 * 60
    private var detailsCache: [Int: (details: StoreAppDetails, fetchedAt: Date)] = [:]
    private var drmCache: [Int: (drm: ExternalDRM?, fetchedAt: Date)] = [:]
    private var inFlightDRM: [Int: Task<ExternalDRM?, Never>] = [:]

    private let session: URLSession
    private let artworkDir: URL
    private let metaFile: URL

    private static let allowedHostSuffixes = [
        ".steamstatic.com",
        ".steampowered.com",
        ".steamcdn-a.akamaihd.net",
    ]

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .useProtocolCachePolicy
        cfg.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 32 << 20, directory: nil)
        cfg.timeoutIntervalForRequest = 15
        session = URLSession(configuration: cfg)

        artworkDir = Paths.configDir.appendingPathComponent("artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        metaFile = artworkDir.appendingPathComponent("metadata.json")

        Self.pruneImageCache(in: artworkDir)
    }

    // MARK: - Metadata persistence

    private func loadMetaCacheIfNeeded() {
        guard !metaLoaded else { return }
        metaLoaded = true
        guard let data = try? Data(contentsOf: metaFile),
              let decoded = try? JSONDecoder().decode([Int: MetaRecord].self, from: data) else { return }
        metaCache = decoded
    }

    private func saveMetaCache() {
        guard let data = try? JSONEncoder().encode(metaCache) else { return }
        Self.writeAtomically(data, to: metaFile)
    }

    // MARK: - Name + header resolution

    func resolve(appIDs: [Int]) async -> [Int: StoreAppInfo] {
        let wanted = Set(appIDs.filter { $0 > 0 })
        guard !wanted.isEmpty else { return [:] }

        loadMetaCacheIfNeeded()
        let now = Date()
        var result: [Int: StoreAppInfo] = [:]
        var missing: [Int] = []
        for id in wanted {
            if let rec = metaCache[id], now.timeIntervalSince(rec.fetchedAt) < Self.metadataTTL {
                result[id] = rec.info
            } else {
                missing.append(id)
            }
        }
        guard !missing.isEmpty else { return result }

        guard let url = Self.getItemsURL(for: missing) else { return result }
        do {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return result }
            for (id, info) in Self.parseGetItems(data) {
                metaCache[id] = MetaRecord(info: info, fetchedAt: now)
                result[id] = info
            }
            saveMetaCache()
        } catch {}
        return result
    }

    private static func getItemsURL(for appIDs: [Int]) -> URL? {
        let ids = appIDs.map { ["appid": $0] }
        let payload: [String: Any] = [
            "ids": ids,
            "context": ["language": "english", "country_code": "US"],
            "data_request": ["include_basic_info": true, "include_assets": true],
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: json, encoding: .utf8) else { return nil }

        var comps = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1")
        comps?.queryItems = [URLQueryItem(name: "input_json", value: jsonString)]
        return comps?.url
    }

    private static func parseGetItems(_ data: Data) -> [Int: StoreAppInfo] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let items = response["store_items"] as? [[String: Any]] else { return [:] }

        var out: [Int: StoreAppInfo] = [:]
        for item in items {
            guard let appid = item["appid"] as? Int else { continue }
            let name = (item["name"] as? String) ?? ""
            var header: String?
            if let assets = item["assets"] as? [String: Any],
               let h = assets["header"] as? String, !h.isEmpty {
                header = "https://shared.steamstatic.com/store_item_assets/steam/apps/\(appid)/\(h)"
            }
            if name.isEmpty && header == nil { continue }
            let isDLC = (item["type"] as? Int) == 4
            var parent: Int?
            if let related = item["related_items"] as? [String: Any] {
                parent = related["parent_appid"] as? Int
            }
            out[appid] = StoreAppInfo(name: name, headerURL: header, isDLC: isDLC, parentAppID: parent,
                                      itemType: item["type"] as? Int)
        }
        return out
    }

    // MARK: - Store page details (game preview)

    /// The store page summary for one app, from store.steampowered.com/api/appdetails.
    /// Cached for half an hour. Throws when the store has no page for the app.
    func details(appID: Int) async throws -> StoreAppDetails {
        if let hit = detailsCache[appID], Date().timeIntervalSince(hit.fetchedAt) < Self.detailsTTL {
            return hit.details
        }
        var comps = URLComponents(string: "https://store.steampowered.com/api/appdetails")!
        comps.queryItems = [URLQueryItem(name: "appids", value: String(appID)),
                            URLQueryItem(name: "cc", value: "US"),
                            URLQueryItem(name: "l", value: "english")]
        let data = try await fetchJSON(comps.url!)
        guard let details = StoreParsing.appDetails(data, appID: appID) else {
            throw StoreError.noStorePage
        }
        let now = Date()
        detailsCache[appID] = (details, now)
        drmCache[appID] = (details.drm, now)
        return details
    }

    /// The third-party DRM already fetched for `appID` and still fresh, else nil.
    /// Nil also means "none declared"; use `drm(appID:)` to look it up.
    func cachedDRM(appID: Int) -> ExternalDRM? {
        let now = Date()
        if let hit = detailsCache[appID], now.timeIntervalSince(hit.fetchedAt) < Self.detailsTTL {
            return hit.details.drm
        }
        if let hit = drmCache[appID], now.timeIntervalSince(hit.fetchedAt) < Self.detailsTTL {
            return hit.drm
        }
        return nil
    }

    /// The app's declared third-party DRM, from an appdetails request filtered to
    /// basic and DRM fields. Only a successful lookup is cached, so a failure is
    /// retried next time. Concurrent lookups for the same app ID share one request.
    func drm(appID: Int) async -> ExternalDRM? {
        let now = Date()
        if let hit = detailsCache[appID], now.timeIntervalSince(hit.fetchedAt) < Self.detailsTTL {
            return hit.details.drm
        }
        if let hit = drmCache[appID], now.timeIntervalSince(hit.fetchedAt) < Self.detailsTTL {
            return hit.drm
        }
        if let existing = inFlightDRM[appID] {
            return await existing.value
        }
        let task = Task<ExternalDRM?, Never> { [self] in
            var comps = URLComponents(string: "https://store.steampowered.com/api/appdetails")!
            comps.queryItems = [URLQueryItem(name: "appids", value: String(appID)),
                                URLQueryItem(name: "cc", value: "US"),
                                URLQueryItem(name: "l", value: "english"),
                                URLQueryItem(name: "filters", value: "basic,drm_notice,ext_user_account_notice")]
            guard let data = try? await self.fetchJSON(comps.url!),
                  case .found(let drm) = StoreParsing.drmOnly(data, appID: appID) else { return nil }
            self.storeDRMCache(appID: appID, drm: drm)
            return drm
        }
        inFlightDRM[appID] = task
        let result = await task.value
        inFlightDRM[appID] = nil
        return result
    }

    private func storeDRMCache(appID: Int, drm: ExternalDRM?) {
        drmCache[appID] = (drm, Date())
    }

    // MARK: - Tags

    private static let tagNamesTTL: TimeInterval = 7 * 24 * 60 * 60
    private struct TagNamesRecord: Codable { let names: [Int: String]; let fetchedAt: Date }
    private var tagNames: [Int: String] = [:]
    private var tagNamesFetchedAt: Date?
    private var tagNamesTask: Task<[Int: String], Never>?
    private var tagsCache: [Int: (tags: [String], fetchedAt: Date)] = [:]

    /// The app's most-voted Steam user tags, top `limit` first. Tag IDs come from
    /// IStoreBrowseService/GetItems (include_tag_count); their names from
    /// IStoreService/GetTagList, cached on disk for a week.
    func tags(appID: Int, limit: Int = 10) async throws -> [String] {
        if let hit = tagsCache[appID], Date().timeIntervalSince(hit.fetchedAt) < Self.detailsTTL {
            return hit.tags
        }
        let payload: [String: Any] = [
            "ids": [["appid": appID]],
            "context": ["language": "english", "country_code": "US"],
            "data_request": ["include_tag_count": limit],
        ]
        let json = try JSONSerialization.data(withJSONObject: payload)
        var comps = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1")!
        comps.queryItems = [URLQueryItem(name: "input_json", value: String(decoding: json, as: UTF8.self))]
        async let idsData = fetchJSON(comps.url!)
        async let names = tagNameList()
        let ids = StoreParsing.tagIDs(try await idsData)[appID] ?? []
        let lookup = await names
        try Task.checkCancellation()
        let tags = Array(ids.compactMap { lookup[$0] }.prefix(limit))
        // An empty name list (GetTagList failed) isn't cached, so the next look retries.
        if !lookup.isEmpty { tagsCache[appID] = (tags, Date()) }
        return tags
    }

    private func tagNameList() async -> [Int: String] {
        let fresh = { (date: Date?) in date.map { Date().timeIntervalSince($0) < Self.tagNamesTTL } ?? false }
        if !tagNames.isEmpty, fresh(tagNamesFetchedAt) { return tagNames }
        let file = artworkDir.appendingPathComponent("tag-names.json")
        if tagNames.isEmpty, let data = try? Data(contentsOf: file),
           let record = try? JSONDecoder().decode(TagNamesRecord.self, from: data) {
            tagNames = record.names
            tagNamesFetchedAt = record.fetchedAt
            if fresh(record.fetchedAt) { return tagNames }
        }
        if let running = tagNamesTask { return await running.value }
        let url = URL(string: "https://api.steampowered.com/IStoreService/GetTagList/v1/?language=english")!
        let task = Task<[Int: String], Never> { [session] in
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return [:] }
            return StoreParsing.tagNames(data)
        }
        tagNamesTask = task
        let fetched = await task.value
        tagNamesTask = nil
        guard !fetched.isEmpty else { return tagNames }  // keep a stale list over none
        tagNames = fetched
        tagNamesFetchedAt = Date()
        if let data = try? JSONEncoder().encode(TagNamesRecord(names: fetched, fetchedAt: Date())) {
            Self.writeAtomically(data, to: file)
        }
        return fetched
    }

    // MARK: - Trending

    static let trendingPageSize = 12
    /// Store search returns 25 rows a page, and `start` must be a multiple of 25.
    private static let searchPageSize = 25
    private static let trendingMaxGames = 200

    // One list's games fetched so far. Load More reads further into it, and
    // tops it up from the server when it runs short.
    private struct Feed {
        var games: [TrendingGame] = []
        var seen = Set<Int>()
        /// Search lists: the next server offset. Most Played: the next rank index.
        /// Nil when the list is exhausted.
        var cursor: Int? = 0
    }
    private var feeds: [TrendingList: Feed] = [:]
    private var feedsFetchedAt: Date?
    // A refresh bumps this; a top-up started before it drops its result.
    private var feedGeneration = 0
    private var featuredTask: Task<[String: [TrendingGame]]?, Never>?
    private var ranksTask: Task<[StoreParsing.Rank], Never>?

    /// The first page of Top Sellers, Most Played, New Releases and Specials.
    /// Lists are kept five minutes; `refresh` drops them. Throws only when every list failed.
    func trending(refresh: Bool = false) async throws -> [TrendingSection] {
        let stale = feedsFetchedAt.map { Date().timeIntervalSince($0) >= Self.trendingTTL } ?? true
        if refresh || stale { resetFeeds() }
        let size = Self.trendingPageSize
        async let topSellers = try? page(.topSellers, from: 0, count: size)
        async let mostPlayed = try? page(.mostPlayed, from: 0, count: size)
        async let newReleases = try? page(.newReleases, from: 0, count: size)
        async let specials = try? page(.specials, from: 0, count: size)
        let pages: [(TrendingList, TrendingPage?)] = [
            (.topSellers, await topSellers), (.mostPlayed, await mostPlayed),
            (.newReleases, await newReleases), (.specials, await specials),
        ]
        try Task.checkCancellation()
        let sections = pages.compactMap { list, page -> TrendingSection? in
            guard let page, !page.games.isEmpty else { return nil }
            return TrendingSection(list: list, games: page.games, hasMore: page.hasMore)
        }
        guard !sections.isEmpty else {
            resetFeeds()
            throw StoreError.unavailable
        }
        return sections
    }

    /// The next page of `list` after the `shown` games already on screen.
    func trendingMore(_ list: TrendingList, after shown: Int) async throws -> TrendingPage {
        try await page(list, from: shown, count: Self.trendingPageSize)
    }

    private func resetFeeds() {
        feeds = [:]
        feedsFetchedAt = Date()
        feedGeneration += 1
        featuredTask = nil
        ranksTask = nil
    }

    private func page(_ list: TrendingList, from start: Int, count: Int) async throws -> TrendingPage {
        let generation = feedGeneration
        // Bounded so a list of hardware or duplicates can't loop forever.
        for _ in 0..<6 {
            let feed = feeds[list] ?? Feed()
            if feed.games.count >= start + count || feed.cursor == nil { break }
            try await topUp(list, generation: generation)
        }
        try Task.checkCancellation()
        guard generation == feedGeneration else { throw CancellationError() }
        let feed = feeds[list] ?? Feed()
        let end = min(feed.games.count, start + count)
        let games = start < end ? Array(feed.games[start..<end]) : []
        return TrendingPage(games: games, hasMore: end < feed.games.count || feed.cursor != nil)
    }

    // Adds the next server page (or rank chunk) to the list's feed.
    private func topUp(_ list: TrendingList, generation: Int) async throws {
        let cursor = feeds[list]?.cursor ?? 0
        var found: [TrendingGame] = []
        var next: Int?
        switch list {
        case .newReleases:
            // featuredcategories lists about 30; page through them on the client.
            guard let featured = await featured() else { throw StoreError.unavailable }
            found = featured["new_releases"] ?? []
        case .topSellers, .specials:
            let filter = list == .topSellers ? ("filter", "topsellers") : ("specials", "1")
            var comps = URLComponents(string: "https://store.steampowered.com/search/results/")!
            comps.queryItems = [
                URLQueryItem(name: "query", value: ""),
                URLQueryItem(name: filter.0, value: filter.1),
                URLQueryItem(name: "start", value: String(cursor)),
                URLQueryItem(name: "count", value: String(Self.searchPageSize)),
                URLQueryItem(name: "infinite", value: "1"),
                URLQueryItem(name: "cc", value: "US"),
                URLQueryItem(name: "l", value: "english"),
            ]
            if let data = try? await fetchJSON(comps.url!),
               let result = StoreParsing.searchResults(data), !result.rows.isEmpty {
                let infos = await resolve(appIDs: result.rows.map(\.appID))
                found = result.rows.compactMap { row in
                    let info = infos[row.appID]
                    guard info?.isHardware != true else { return nil }
                    return TrendingGame(appID: row.appID, name: row.name, artURL: info?.headerURL,
                                        detail: row.detail)
                }
                let advanced = cursor + Self.searchPageSize
                next = advanced < min(result.total, Self.trendingMaxGames) ? advanced : nil
            } else if cursor == 0 {
                // Search unavailable: fall back to the short featured list.
                guard let featured = await featured() else { throw StoreError.unavailable }
                found = featured[list == .topSellers ? "top_sellers" : "specials"] ?? []
            } else {
                throw StoreError.unavailable
            }
        case .mostPlayed:
            let ranks = await mostPlayedRanks()
            guard !ranks.isEmpty else { throw StoreError.unavailable }
            let chunk = Array(ranks.dropFirst(cursor).prefix(Self.searchPageSize))
            // Most Played only lists app IDs; names and art come from GetItems,
            // which also tells hardware (Steam Deck and the like) apart.
            let infos = await resolve(appIDs: chunk.map(\.appID))
            found = chunk.compactMap { rank in
                guard let info = infos[rank.appID], !info.name.isEmpty, !info.isHardware else { return nil }
                return TrendingGame(appID: rank.appID, name: info.name, artURL: info.headerURL,
                                    detail: "#\(rank.rank)")
            }
            let advanced = cursor + chunk.count
            next = advanced < ranks.count && !chunk.isEmpty ? advanced : nil
        }
        try Task.checkCancellation()
        guard generation == feedGeneration else { throw CancellationError() }
        // Re-read: another top-up may have run while this one waited.
        var feed = feeds[list] ?? Feed()
        guard (feed.cursor ?? -1) == cursor else { return }
        for game in found where feed.seen.insert(game.appID).inserted {
            feed.games.append(game)
        }
        feed.cursor = next
        feeds[list] = feed
    }

    private func featured() async -> [String: [TrendingGame]]? {
        if let running = featuredTask { return await running.value }
        var comps = URLComponents(string: "https://store.steampowered.com/api/featuredcategories")!
        comps.queryItems = [URLQueryItem(name: "cc", value: "US"), URLQueryItem(name: "l", value: "english")]
        let url = comps.url!
        let task = Task<[String: [TrendingGame]]?, Never> { [weak self] in
            guard let self, let data = try? await self.fetchJSON(url) else { return nil }
            let sections = StoreParsing.featuredSections(data)
            let ids = sections.values.flatMap { $0.map(\.appID) }
            let infos = await self.resolve(appIDs: ids)
            return sections.mapValues { games in games.filter { infos[$0.appID]?.isHardware != true } }
        }
        featuredTask = task
        let result = await task.value
        if result == nil, featuredTask == task { featuredTask = nil }  // retry next time
        return result
    }

    private func mostPlayedRanks() async -> [StoreParsing.Rank] {
        if let running = ranksTask { return await running.value }
        let url = URL(string: "https://api.steampowered.com/ISteamChartsService/GetMostPlayedGames/v1/")!
        let task = Task<[StoreParsing.Rank], Never> { [weak self] in
            guard let self, let data = try? await self.fetchJSON(url) else { return [] }
            return StoreParsing.mostPlayedRanks(data)
        }
        ranksTask = task
        let ranks = await task.value
        if ranks.isEmpty, ranksTask == task { ranksTask = nil }
        return ranks
    }

    private func fetchJSON(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw StoreError.unavailable }
        guard http.statusCode == 200 else { throw StoreError.http(http.statusCode) }
        return data
    }

    // MARK: - Header images

    /// An image from an allowed Steam host. Art is kept in the artwork cache on
    /// disk; `persist: false` (full-size screenshots) leaves it to the URL cache,
    /// so large files don't crowd the small artwork cache.
    func imageData(for headerURL: String?, persist: Bool = true) async -> Data? {
        guard let headerURL, Self.isAllowed(headerURL), let remote = URL(string: headerURL) else {
            return nil
        }

        let cacheFile = artworkDir.appendingPathComponent(Self.cacheKey(headerURL) + ".jpg")
        if persist, let data = try? Data(contentsOf: cacheFile) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cacheFile.path)
            return data
        }

        if let existing = inFlightImages[headerURL] { return await existing.value }

        let task = Task<Data?, Never> { [session] in
            do {
                let (data, response) = try await session.data(from: remote)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      !data.isEmpty else { return nil }
                if persist { Self.writeAtomically(data, to: cacheFile) }
                return data
            } catch {
                return nil
            }
        }
        inFlightImages[headerURL] = task
        let data = await task.value
        inFlightImages[headerURL] = nil
        return data
    }

    // MARK: - Helpers

    static func isAllowed(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return allowedHostSuffixes.contains { host == String($0.dropFirst()) || host.hasSuffix($0) }
    }

    private static func cacheKey(_ urlString: String) -> String {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func writeAtomically(_ data: Data, to url: URL) {
        try? data.write(to: url, options: .atomic)
    }

    private static func pruneImageCache(in dir: URL) {
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
            guard let entries = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { return }

            struct Item { let url: URL; let mtime: Date; let size: Int }
            let now = Date()
            var items: [Item] = []
            for url in entries where url.pathExtension == "jpg" {
                guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                      vals.isRegularFile == true else { continue }
                let mtime = vals.contentModificationDate ?? .distantPast
                let size = vals.fileSize ?? 0
                if now.timeIntervalSince(mtime) > Self.imageTTL {
                    try? fm.removeItem(at: url)
                } else {
                    items.append(Item(url: url, mtime: mtime, size: size))
                }
            }

            var total = items.reduce(0) { $0 + $1.size }
            guard total > Self.imageCacheCap else { return }
            for item in items.sorted(by: { $0.mtime < $1.mtime }) {
                try? fm.removeItem(at: item.url)
                total -= item.size
                if total <= Self.imageCacheCap { break }
            }
        }
    }
}

@MainActor
final class StoreArtLoader {
    private var resolved: [Int: StoreAppInfo] = [:]
    private var images: [Int: NSImage] = [:]
    private var loadingImages: Set<Int> = []

    func name(for appID: Int) -> String? {
        let n = resolved[appID]?.name
        return (n?.isEmpty == false) ? n : nil
    }

    func image(for appID: Int) -> NSImage? { images[appID] }

    private func loadImage(appID: Int, headerURL: String?, targetWidth: CGFloat,
                           onImage: @escaping (Int, NSImage) -> Void) {
        guard headerURL != nil, images[appID] == nil,
              loadingImages.insert(appID).inserted else { return }
        Task { [weak self] in
            let data = await SteamStoreClient.shared.imageData(for: headerURL)
            guard let self else { return }
            self.loadingImages.remove(appID)
            guard let data else { return }
            let img = targetWidth > 0 ? Self.decode(data, targetWidth: targetWidth)
                                      : NSImage(data: data)
            guard let img else { return }
            self.images[appID] = img
            onImage(appID, img)
        }
    }

    func load(_ appIDs: [Int], artWidth: CGFloat,
              onName: @escaping (Int, String) -> Void,
              onArt: @escaping (Int, NSImage) -> Void) {
        let ids = appIDs.filter { $0 > 0 }
        guard !ids.isEmpty else { return }
        for id in ids {
            if let n = name(for: id) { onName(id, n) }
            if let img = image(for: id) { onArt(id, img) }
            if let info = resolved[id] {
                loadImage(appID: id, headerURL: info.headerURL,
                          targetWidth: artWidth, onImage: onArt)
            }
        }
        let need = ids.filter { resolved[$0] == nil }
        guard !need.isEmpty else { return }
        Task { [weak self] in
            let infos = await SteamStoreClient.shared.resolve(appIDs: need)
            guard let self else { return }
            for (id, info) in infos {
                self.resolved[id] = info
                if !info.name.isEmpty { onName(id, info.name) }
            }
            for (id, info) in infos {
                self.loadImage(appID: id, headerURL: info.headerURL,
                               targetWidth: artWidth, onImage: onArt)
            }
        }
    }

    static func decode(_ data: Data, targetWidth: CGFloat) -> NSImage? {
        guard let src = NSBitmapImageRep(data: data) else { return NSImage(data: data) }
        let scale = targetWidth / CGFloat(src.pixelsWide)
        guard scale < 1 else {
            let img = NSImage(size: NSSize(width: src.pixelsWide, height: src.pixelsHigh))
            img.addRepresentation(src)
            return img
        }
        let size = NSSize(width: targetWidth, height: CGFloat(src.pixelsHigh) * scale)
        let img = NSImage(size: size, flipped: false) { rect in
            NSGraphicsContext.current?.imageInterpolation = .high
            src.draw(in: rect)
            return true
        }
        return img
    }
}
