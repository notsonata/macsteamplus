// Store page details and Trending lists, parsed from Steam's public store endpoints.
import Foundation

struct StoreAppDetails: Sendable, Equatable {
    let appID: Int
    let name: String
    let shortDescription: String
    /// The full About text (about_the_game), as styled runs. Empty when the store has none.
    let about: [AboutRun]
    let headerURL: String?
    let developers: [String]
    let publishers: [String]
    let releaseDate: String?
    let comingSoon: Bool
    let genres: [String]
    let screenshots: [StoreScreenshot]
    let price: StorePrice?
    let metacritic: Int?
    /// Publisher-declared third-party DRM / required account. Nil when none is declared.
    var drm: ExternalDRM? = nil
}

/// Third-party DRM and account requirements declared on the store page
/// (`drm_notice` and `ext_user_account_notice`).
struct ExternalDRM: Sendable, Equatable {
    enum Severity: Int, Sendable, Equatable, Comparable {
        case info, warning, critical
        static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    let hasDenuvo: Bool
    /// Recognised non-Denuvo DRM / client labels, deduplicated, in detection order.
    let otherDRM: [String]
    /// Short account name from `ext_user_account_notice`, without parenthetical notes.
    let externalAccount: String?
    /// Cleaned plain text of `drm_notice` (`<br>` shown as " · ").
    let rawDRMNotice: String?
    /// Cleaned plain text of `ext_user_account_notice`.
    let rawExternalAccountNotice: String?

    var severity: Severity {
        if hasDenuvo { return .critical }
        if rawDRMNotice != nil { return .warning }
        return .info
    }

    /// True for Denuvo or any publisher-declared DRM; false for an account-only notice.
    var isOutsideDRM: Bool { severity >= .warning }

    var badgeLabel: String {
        if hasDenuvo { return "Denuvo" }
        if let first = otherDRM.first { return first }
        if rawDRMNotice != nil { return "3rd-Party DRM" }
        if let account = externalAccount, account.count <= 24 { return account }
        return "3rd-Party Account"
    }

    var summaryText: String {
        if hasDenuvo {
            if !otherDRM.isEmpty {
                return "Uses Denuvo and \(otherDRM.joined(separator: ", ")) — requires online activation and may not run with a Steam unlock alone."
            }
            return "Uses Denuvo DRM — requires online activation and may not run with a Steam unlock alone."
        }
        if rawDRMNotice != nil {
            return "Uses 3rd-party DRM — may require separate activation or launcher software."
        }
        if let account = externalAccount {
            return "Requires a 3rd-party account (\(account))."
        }
        return "Uses 3rd-party DRM or account."
    }

    /// The store's own wording, for secondary text or a tooltip. Nil when it would
    /// only repeat the summary.
    var detailText: String? {
        var parts: [String] = []
        if let drm = rawDRMNotice { parts.append(drm) }
        if let account = rawExternalAccountNotice,
           !(severity == .info && account == externalAccount) {
            parts.append("Account: \(account)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    var accessibilitySummary: String {
        guard let detail = detailText else { return summaryText }
        return "\(summaryText) Details: \(detail.replacingOccurrences(of: "\n", with: ". "))"
    }
}

/// Result of a DRM-only store lookup. `.found(nil)` means the store declares no
/// third-party DRM; `.unavailable` means the lookup failed or the app is unknown.
enum StoreDRMLookupResult: Sendable, Equatable {
    case found(ExternalDRM?)
    case unavailable
}

struct StoreScreenshot: Sendable, Equatable {
    /// 600×338 thumbnail.
    let thumbnail: String
    /// Full resolution (usually 1920×1080).
    let full: String
}

struct StorePrice: Sendable, Equatable {
    /// "Free", or the formatted final price.
    let final: String
    /// The formatted price before the discount, when there is one.
    let initial: String?
    let discountPercent: Int
}

/// One styled stretch of the About text. Paragraph breaks are "\n" in `text`.
struct AboutRun: Sendable, Equatable {
    enum Style: Sendable, Equatable { case body, bold, italic, heading }
    let text: String
    let style: Style
}

struct TrendingGame: Sendable, Equatable {
    let appID: Int
    let name: String
    let artURL: String?
    /// A short line under the name: a price, a discount or a chart rank.
    let detail: String?
}

/// The Trending lists, in picker order.
enum TrendingList: String, CaseIterable, Sendable {
    case topSellers = "Top Sellers"
    case mostPlayed = "Most Played"
    case newReleases = "New Releases"
    case specials = "Specials"
}

struct TrendingSection: Sendable, Equatable {
    let list: TrendingList
    var title: String { list.rawValue }
    /// The games shown so far; Load More appends to them.
    var games: [TrendingGame]
    var hasMore: Bool
}

struct TrendingPage: Sendable, Equatable {
    let games: [TrendingGame]
    let hasMore: Bool
}

enum StoreError: LocalizedError {
    case noStorePage
    case unavailable
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .noStorePage: "The Steam store has no page for this app."
        case .unavailable: "The Steam store didn’t respond."
        case .http(let code): "The Steam store returned HTTP \(code)."
        }
    }
}

enum StoreParsing {
    private static let maxScreenshots = 30

    static func appDetails(_ data: Data, appID: Int) -> StoreAppDetails? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = root[String(appID)] as? [String: Any],
              entry["success"] as? Bool == true,
              let app = entry["data"] as? [String: Any] else { return nil }

        let name = (app["name"] as? String).map(plainText) ?? ""
        let header = (app["header_image"] as? String).flatMap { SteamStoreClient.isAllowed($0) ? $0 : nil }
        let release = app["release_date"] as? [String: Any]
        let releaseDate = (release?["date"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let genres = (app["genres"] as? [[String: Any]] ?? []).compactMap { $0["description"] as? String }
        let screenshots = (app["screenshots"] as? [[String: Any]] ?? [])
            .compactMap { shot -> StoreScreenshot? in
                guard let thumb = shot["path_thumbnail"] as? String,
                      SteamStoreClient.isAllowed(thumb) else { return nil }
                let full = (shot["path_full"] as? String).flatMap { SteamStoreClient.isAllowed($0) ? $0 : nil }
                return StoreScreenshot(thumbnail: thumb, full: full ?? thumb)
            }
            .prefix(maxScreenshots)

        var price: StorePrice?
        if app["is_free"] as? Bool == true {
            price = StorePrice(final: "Free", initial: nil, discountPercent: 0)
        } else if let overview = app["price_overview"] as? [String: Any],
                  let final = overview["final_formatted"] as? String, !final.isEmpty {
            let discount = overview["discount_percent"] as? Int ?? 0
            let initial = (overview["initial_formatted"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            price = StorePrice(final: final, initial: discount > 0 ? initial : nil,
                               discountPercent: max(0, discount))
        }
        let metacritic = (app["metacritic"] as? [String: Any])?["score"] as? Int

        return StoreAppDetails(
            appID: appID,
            name: name,
            shortDescription: plainText(app["short_description"] as? String ?? ""),
            about: aboutRuns(app["about_the_game"] as? String ?? ""),
            headerURL: header,
            developers: app["developers"] as? [String] ?? [],
            publishers: app["publishers"] as? [String] ?? [],
            releaseDate: releaseDate,
            comingSoon: release?["coming_soon"] as? Bool ?? false,
            genres: genres,
            screenshots: Array(screenshots),
            price: price,
            metacritic: metacritic,
            drm: externalDRM(drmNotice: app["drm_notice"] as? String,
                             externalAccountNotice: app["ext_user_account_notice"] as? String))
    }

    // MARK: Third-party DRM

    /// The DRM-only appdetails response (`filters=basic,drm_notice,ext_user_account_notice`).
    static func drmOnly(_ data: Data, appID: Int) -> StoreDRMLookupResult {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = root[String(appID)] as? [String: Any],
              entry["success"] as? Bool == true,
              let app = entry["data"] as? [String: Any] else { return .unavailable }
        return .found(externalDRM(drmNotice: app["drm_notice"] as? String,
                                  externalAccountNotice: app["ext_user_account_notice"] as? String))
    }

    /// Nil when neither notice has any text.
    static func externalDRM(drmNotice: String?, externalAccountNotice: String?) -> ExternalDRM? {
        let drmText = drmNotice.flatMap(cleanNotice)
        let accountText = externalAccountNotice.flatMap(cleanNotice)
        guard drmText != nil || accountText != nil else { return nil }

        let denuvo = [drmText, accountText].contains { $0?.range(of: "denuvo", options: .caseInsensitive) != nil }
        var others: [String] = []
        if let drmText {
            for (label, pattern) in drmLabels
            where drmText.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
                && !others.contains(label) {
                others.append(label)
            }
        }
        return ExternalDRM(hasDenuvo: denuvo, otherDRM: others,
                           externalAccount: accountText.flatMap(accountName),
                           rawDRMNotice: drmText, rawExternalAccountNotice: accountText)
    }

    /// Ordered so the badge prefers the more specific launcher names.
    private static let drmLabels: [(String, String)] = [
        ("EA app", "\\b(ea\\s+app|ea\\s+on-?line|origin)\\b"),
        ("Ubisoft Connect", "\\b(ubisoft|uplay)\\b"),
        ("The Enigma Protector", "\\benigma\\b"),
        ("SecuROM", "\\bsecurom\\b"),
        ("StarForce", "\\bstar\\s?force\\b"),
        ("Tages", "\\btages\\b"),
        ("SolidShield", "\\bsolid\\s?shield\\b"),
        ("Arxan", "\\barxan\\b"),
        ("VMProtect", "\\bvm\\s?protect\\b"),
        ("BattlEye", "\\bbattl?eye\\b"),
        ("Easy Anti-Cheat", "\\beasy\\s?anti-?cheat\\b"),
    ]

    /// Plain text of a store notice: `<br>` becomes " · ", tags and entities are
    /// stripped and whitespace collapsed. Nil when nothing is left.
    static func cleanNotice(_ html: String) -> String? {
        let marker = "\u{1F}"
        let split = html.replacingOccurrences(of: "<br\\s*/?>", with: marker,
                                              options: [.regularExpression, .caseInsensitive])
        let segments = split.components(separatedBy: marker).compactMap { segment -> String? in
            let text = plainText(segment)
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    /// "Ubisoft Connect account (Supports Linking to Steam Account)" → "Ubisoft Connect account".
    private static func accountName(_ notice: String) -> String? {
        let name = notice
            .replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:-–—·")))
        return name.isEmpty ? nil : name
    }

    /// top_sellers, new_releases and specials from featuredcategories, keyed by their JSON names.
    static func featuredSections(_ data: Data) -> [String: [TrendingGame]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: [TrendingGame]] = [:]
        for key in ["top_sellers", "new_releases", "specials"] {
            guard let section = root[key] as? [String: Any],
                  let items = section["items"] as? [[String: Any]] else { continue }
            var seen = Set<Int>()
            var games: [TrendingGame] = []
            for item in items {
                // Type 0 is an app; others are packages and bundles.
                guard let id = item["id"] as? Int, (item["type"] as? Int ?? 0) == 0,
                      seen.insert(id).inserted,
                      let name = item["name"] as? String, !name.isEmpty else { continue }
                let art = (item["header_image"] as? String).flatMap { SteamStoreClient.isAllowed($0) ? $0 : nil }
                games.append(TrendingGame(appID: id, name: plainText(name), artURL: art,
                                          detail: priceLine(item)))
            }
            out[key] = games
        }
        return out
    }

    struct Rank: Sendable { let rank: Int; let appID: Int }

    static func mostPlayedRanks(_ data: Data) -> [Rank] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let ranks = response["ranks"] as? [[String: Any]] else { return [] }
        return ranks.compactMap { entry in
            guard let rank = entry["rank"] as? Int, let id = entry["appid"] as? Int else { return nil }
            return Rank(rank: rank, appID: id)
        }.sorted { $0.rank < $1.rank }
    }

    private static func priceLine(_ item: [String: Any]) -> String? {
        guard let final = item["final_price"] as? Int else { return nil }
        let original = item["original_price"] as? Int
        if final == 0 { return original == nil || original == 0 ? "Free" : "Free (−100%)" }
        let currency = item["currency"] as? String ?? "USD"
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = Locale(identifier: "en_US")
        guard let text = formatter.string(from: NSNumber(value: Double(final) / 100)) else { return nil }
        let discount = item["discount_percent"] as? Int ?? 0
        return discount > 0 ? "−\(discount)%  \(text)" : text
    }

    // MARK: Store search (Top Sellers and Specials pages)

    struct SearchRow: Sendable, Equatable { let appID: Int; let name: String; let detail: String? }

    /// Rows from store.steampowered.com/search/results/?infinite=1. Bundles and
    /// packages (no single app ID) are skipped. `total` is the server's total_count.
    static func searchResults(_ data: Data) -> (rows: [SearchRow], total: Int)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let html = root["results_html"] as? String else { return nil }
        let total = root["total_count"] as? Int ?? 0
        var rows: [SearchRow] = []
        var seen = Set<Int>()
        for chunk in html.components(separatedBy: "<a href=").dropFirst() {
            guard let idMatch = chunk.firstMatch(of: /data-ds-appid="(\d+)"/),
                  let appID = Int(idMatch.1), seen.insert(appID).inserted,
                  let titleMatch = chunk.firstMatch(of: /<span class="title">([^<]*)<\/span>/) else { continue }
            let name = plainText(String(titleMatch.1))
            guard !name.isEmpty else { continue }
            var detail: String?
            if let price = chunk.firstMatch(of: /discount_final_price[^>]*>([^<]*)</) {
                let final = plainText(String(price.1))
                let discount = chunk.firstMatch(of: /data-discount="(\d+)"/).flatMap { Int($0.1) } ?? 0
                if !final.isEmpty { detail = discount > 0 ? "−\(discount)%  \(final)" : final }
            }
            rows.append(SearchRow(appID: appID, name: name, detail: detail))
        }
        return (rows, total)
    }

    // MARK: Tags

    /// Tag IDs per app from IStoreBrowseService/GetItems with include_tag_count,
    /// most-voted first.
    static func tagIDs(_ data: Data) -> [Int: [Int]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let items = response["store_items"] as? [[String: Any]] else { return [:] }
        var out: [Int: [Int]] = [:]
        for item in items {
            guard let appID = item["appid"] as? Int else { continue }
            if let tags = item["tags"] as? [[String: Any]] {
                let ranked = tags.compactMap { tag -> (Int, Int)? in
                    guard let id = tag["tagid"] as? Int else { return nil }
                    return (id, tag["weight"] as? Int ?? 0)
                }
                out[appID] = ranked.sorted { $0.1 > $1.1 }.map(\.0)
            } else {
                out[appID] = item["tagids"] as? [Int] ?? []
            }
        }
        return out
    }

    /// Tag ID → name, from IStoreService/GetTagList.
    static func tagNames(_ data: Data) -> [Int: String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let tags = response["tags"] as? [[String: Any]] else { return [:] }
        var out: [Int: String] = [:]
        for tag in tags {
            if let id = tag["tagid"] as? Int, let name = tag["name"] as? String, !name.isEmpty {
                out[id] = name
            }
        }
        return out
    }

    // MARK: About text

    /// Turns about_the_game HTML into styled runs: headings and bold/italic kept,
    /// paragraphs and list items as line breaks, images, video and scripts dropped.
    static func aboutRuns(_ html: String) -> [AboutRun] {
        guard !html.isEmpty else { return [] }
        var runs: [AboutRun] = []
        var bold = 0, italic = 0, heading = 0, skip = 0
        let skipped: Set<String> = ["script", "style", "video", "audio", "iframe", "noscript", "object", "svg"]

        func append(_ text: String, _ style: AboutRun.Style) {
            guard !text.isEmpty else { return }
            if let last = runs.last, last.style == style {
                runs[runs.count - 1] = AboutRun(text: last.text + text, style: style)
            } else {
                runs.append(AboutRun(text: text, style: style))
            }
        }
        func currentStyle() -> AboutRun.Style {
            heading > 0 ? .heading : bold > 0 ? .bold : italic > 0 ? .italic : .body
        }
        // A break only counts after some text, and never stacks past a blank line.
        func lineBreak(_ count: Int) {
            guard let last = runs.last else { return }
            let trailing = last.text.reversed().prefix { $0 == "\n" || $0 == " " }.filter { $0 == "\n" }.count
            if trailing < count { append(String(repeating: "\n", count: count - trailing), .body) }
        }

        func appendText(_ raw: Substring) {
            var text = decodeEntities(String(raw))
            text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            // No leading space at the start of a line.
            if runs.last.map({ $0.text.hasSuffix("\n") || $0.text.hasSuffix(" ") }) ?? true {
                text = String(text.drop { $0 == " " })
            }
            append(text, currentStyle())
        }

        var rest = Substring(html)
        while !rest.isEmpty {
            guard let open = rest.firstIndex(of: "<") else {
                if skip == 0 { appendText(rest) }
                break
            }
            if skip == 0, open > rest.startIndex { appendText(rest[..<open]) }
            guard let close = rest[open...].firstIndex(of: ">") else { break }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]

            let closing = tag.hasPrefix("/")
            let name = tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }.lowercased()
            if skipped.contains(name) {
                if closing { skip = max(0, skip - 1) } else if !tag.hasSuffix("/") { skip += 1 }
                continue
            }
            guard skip == 0 else { continue }
            switch name {
            case "br": lineBreak(runs.last?.text.hasSuffix("\n") == true ? 2 : 1)
            case "p", "div", "blockquote": lineBreak(2)
            case "h1", "h2", "h3", "h4", "h5", "h6":
                // A blank line before a heading, a single break after it.
                lineBreak(closing ? 1 : 2)
                heading += closing ? -1 : 1
                heading = max(0, heading)
            case "strong", "b": bold = max(0, bold + (closing ? -1 : 1))
            case "em", "i", "u": italic = max(0, italic + (closing ? -1 : 1))
            case "ul", "ol": lineBreak(closing ? 2 : 1)
            case "li": if !closing { lineBreak(1); append("•  ", .body) }
            default: break
            }
        }

        // Trim trailing whitespace and empty runs.
        while let last = runs.last {
            let trimmed = String(last.text.reversed().drop { $0 == "\n" || $0 == " " }.reversed())
            if trimmed.isEmpty { runs.removeLast() } else {
                runs[runs.count - 1] = AboutRun(text: trimmed, style: last.style)
                break
            }
        }
        return runs
    }

    /// Store text can hold HTML entities and the odd tag; show it as plain text.
    static func plainText(_ html: String) -> String {
        var text = html.replacingOccurrences(of: "<br\\s*/?>", with: " ", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        return decodeEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ input: String) -> String {
        var text = input
        let named = ["&quot;": "\"", "&apos;": "'", "&#39;": "'", "&lt;": "<", "&gt;": ">",
                     "&nbsp;": " ", "&reg;": "®", "&trade;": "™", "&copy;": "©"]
        for (entity, value) in named { text = text.replacingOccurrences(of: entity, with: value) }
        // Numeric entities, then &amp; last so "&amp;quot;" stays literal.
        if text.contains("&#") {
            var out = ""
            var rest = Substring(text)
            while let start = rest.range(of: "&#") {
                out += rest[..<start.lowerBound]
                let after = rest[start.upperBound...]
                if let end = after.firstIndex(of: ";"), after.distance(from: after.startIndex, to: end) <= 8 {
                    let body = after[..<end]
                    let scalar = body.hasPrefix("x") || body.hasPrefix("X")
                        ? UInt32(body.dropFirst(), radix: 16) : UInt32(body)
                    if let scalar, let char = Unicode.Scalar(scalar) {
                        out.unicodeScalars.append(char)
                        rest = after[after.index(after: end)...]
                        continue
                    }
                }
                out += "&#"
                rest = after
            }
            text = out + rest
        }
        return text.replacingOccurrences(of: "&amp;", with: "&")
    }
}
