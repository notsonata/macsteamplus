// Steam library detection and game launch for the Apps page. Reads Steam's own
// files (libraryfolders.vdf and appmanifest_<id>.acf) and never writes to them.
import AppKit

// MARK: - Install state

enum SteamInstallState: Equatable {
    case installed        // fully installed and up to date
    case updatePending    // fully installed, an update is queued or running
    case incomplete       // a manifest exists, but the install never finished
    case libraryOffline   // listed on a library whose drive isn't connected
    case notInstalled     // no manifest in any library

    /// Short status for a card or the detail page.
    var label: String {
        switch self {
        case .installed:      return "Installed"
        case .updatePending:  return "Update pending"
        case .incomplete:     return "Install incomplete"
        case .libraryOffline: return "Drive not connected"
        case .notInstalled:   return "Not installed"
        }
    }

    /// Whether Play (rather than Install) is the right action.
    var isPlayable: Bool {
        switch self {
        case .installed, .updatePending, .libraryOffline: return true
        case .incomplete, .notInstalled:                  return false
        }
    }
}

// MARK: - KeyValues parsing

/// A small parser for Valve's text KeyValues format, used by `libraryfolders.vdf`
/// and `appmanifest_*.acf`. Keys may repeat, so objects keep their pairs in order.
enum KeyValues {
    indirect enum Node: Equatable {
        case string(String)
        case object([Pair])

        struct Pair: Equatable {
            let key: String
            let value: Node
        }

        var stringValue: String? {
            if case .string(let s) = self { return s }
            return nil
        }

        var pairs: [Pair]? {
            if case .object(let p) = self { return p }
            return nil
        }

        /// The first child with this key (case-insensitive, as Steam treats keys).
        func child(_ key: String) -> Node? {
            pairs?.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
        }
    }

    private enum Token: Equatable {
        case text(String)
        case open
        case close
    }

    /// Parses the top level of `text` as an object. Malformed input yields what
    /// parsed cleanly up to the problem rather than failing.
    static func parse(_ text: String) -> Node {
        var tokens = tokenize(text)[...]
        return .object(readPairs(&tokens, nested: false))
    }

    private static func readPairs(_ tokens: inout ArraySlice<Token>, nested: Bool) -> [Node.Pair] {
        var pairs: [Node.Pair] = []
        while let token = tokens.popFirst() {
            switch token {
            case .close:
                if nested { return pairs }
            case .open:
                continue
            case .text(let key):
                guard let next = tokens.popFirst() else { return pairs }
                switch next {
                case .text(let value):
                    pairs.append(.init(key: key, value: .string(value)))
                case .open:
                    pairs.append(.init(key: key, value: .object(readPairs(&tokens, nested: true))))
                case .close:
                    if nested { return pairs }
                }
            }
        }
        return pairs
    }

    private static func tokenize(_ text: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(text.unicodeScalars)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            switch c {
            case "{":
                tokens.append(.open); i += 1
            case "}":
                tokens.append(.close); i += 1
            case "\"":
                i += 1
                var value = String.UnicodeScalarView()
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count {
                        i += 1
                        switch chars[i] {
                        case "n": value.append("\n")
                        case "t": value.append("\t")
                        default:  value.append(chars[i])   // \\ and \" and anything else
                        }
                    } else {
                        value.append(chars[i])
                    }
                    i += 1
                }
                i += 1   // closing quote
                tokens.append(.text(String(value)))
            case "/" where i + 1 < chars.count && chars[i + 1] == "/":
                while i < chars.count, chars[i] != "\n" { i += 1 }
            case " ", "\t", "\n", "\r":
                i += 1
            default:
                // An unquoted token, which Steam's files don't use but the format allows.
                var value = String.UnicodeScalarView()
                while i < chars.count, !" \t\n\r{}\"".unicodeScalars.contains(chars[i]) {
                    value.append(chars[i]); i += 1
                }
                tokens.append(.text(String(value)))
            }
        }
        return tokens
    }
}

// MARK: - Library files

struct SteamLibraryFileSystem: Sendable {
    /// The text of a file, or nil when it can't be read.
    var readFile: @Sendable (String) -> String?
    /// The names in a directory, or nil when it can't be listed (for example an
    /// unmounted drive).
    var listDirectory: @Sendable (String) -> [String]?

    static let live = SteamLibraryFileSystem(
        readFile: { try? String(contentsOfFile: $0, encoding: .utf8) },
        listDirectory: { try? FileManager.default.contentsOfDirectory(atPath: $0) })
}

/// One library folder named in `libraryfolders.vdf`.
struct SteamLibraryFolder: Equatable {
    let path: String
    /// Apps Steam lists as installed here. Used only when the folder can't be read.
    let appIDs: [Int]
}

/// What the libraries say about each app: the `StateFlags` of every manifest found,
/// plus apps that live on a library that isn't reachable right now.
struct SteamLibraryIndex: Equatable {
    var stateFlags: [Int: Int] = [:]
    var offlineApps: Set<Int> = []

    func state(for appID: Int) -> SteamInstallState {
        if let flags = stateFlags[appID] { return SteamLibrary.installState(stateFlags: flags) }
        if offlineApps.contains(appID) { return .libraryOffline }
        return .notInstalled
    }
}

enum SteamLibrary {
    // EAppState bits from Steam's appmanifest StateFlags.
    private static let fullyInstalled = 4
    private static let updateBits = 2          // update required
        | 256                                  // update running
        | 512                                  // update paused
        | 1024                                 // update started
        | 262144                               // adding files
        | 524288                               // preallocating
        | 1048576                              // downloading
        | 2097152                              // staging
        | 4194304                              // committing
        | 8388608                              // update stopping

    /// The state for one manifest's `StateFlags`. FullyInstalled (4) must be set to
    /// count as installed; any update bit alongside it means an update is pending.
    static func installState(stateFlags: Int) -> SteamInstallState {
        guard stateFlags & fullyInstalled != 0 else { return .incomplete }
        return stateFlags & updateBits != 0 ? .updatePending : .installed
    }

    /// Every library folder in `libraryfolders.vdf`, in file order. Handles the
    /// current format (`"0" { "path" "…" "apps" { "<id>" "<size>" } }`) and the old
    /// one (`"1" "/path"`).
    static func libraryFolders(vdf text: String) -> [SteamLibraryFolder] {
        guard let root = KeyValues.parse(text).child("libraryfolders"),
              let entries = root.pairs else { return [] }
        var folders: [SteamLibraryFolder] = []
        for entry in entries where !entry.key.isEmpty && entry.key.allSatisfy(\.isNumber) {
            switch entry.value {
            case .string(let path):
                folders.append(.init(path: path, appIDs: []))
            case .object:
                guard let path = entry.value.child("path")?.stringValue, !path.isEmpty else { continue }
                let ids = entry.value.child("apps")?.pairs?.compactMap { Int($0.key) } ?? []
                folders.append(.init(path: path, appIDs: ids))
            }
        }
        return folders
    }

    /// The `StateFlags` in an `appmanifest_<id>.acf`, or nil when it has none.
    static func stateFlags(manifest text: String) -> Int? {
        guard let state = KeyValues.parse(text).child("AppState"),
              let raw = state.child("StateFlags")?.stringValue else { return nil }
        return Int(raw.trimmingCharacters(in: .whitespaces))
    }

    /// The app ID in a manifest file name such as `appmanifest_1096900.acf`.
    static func appID(manifestFileName name: String) -> Int? {
        let prefix = "appmanifest_", suffix = ".acf"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        return Int(name.dropFirst(prefix.count).dropLast(suffix.count))
    }

    /// Reads every library listed in Steam's own `libraryfolders.vdf`, plus the main
    /// Steam folder itself, and indexes their manifests.
    static func scan(steamRoot: String, fileSystem fs: SteamLibraryFileSystem) -> SteamLibraryIndex {
        let vdfPath = steamRoot + "/steamapps/libraryfolders.vdf"
        var folders = fs.readFile(vdfPath).map(libraryFolders(vdf:)) ?? []
        if !folders.contains(where: { normalized($0.path) == normalized(steamRoot) }) {
            folders.insert(.init(path: steamRoot, appIDs: []), at: 0)
        }

        var index = SteamLibraryIndex()
        var seen = Set<String>()
        for folder in folders where seen.insert(normalized(folder.path)).inserted {
            let steamapps = normalized(folder.path) + "/steamapps"
            guard let names = fs.listDirectory(steamapps) else {
                index.offlineApps.formUnion(folder.appIDs)
                continue
            }
            for name in names {
                guard let id = appID(manifestFileName: name),
                      let text = fs.readFile(steamapps + "/" + name),
                      let flags = stateFlags(manifest: text) else { continue }
                // An app can't really be in two libraries; if it is, the more
                // finished install wins.
                if let existing = index.stateFlags[id],
                   installState(stateFlags: existing) == .installed { continue }
                index.stateFlags[id] = flags
            }
        }
        // An app found in a reachable library isn't offline.
        index.offlineApps.subtract(index.stateFlags.keys)
        return index
    }

    private static func normalized(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

// MARK: - Cache

/// The library scan, kept for the session and refreshed when the Apps page appears.
/// It scans off the main thread, because a library can sit on a slow or sleeping drive.
@MainActor
final class SteamLibraryCache {
    static let shared = SteamLibraryCache()

    private(set) var index: SteamLibraryIndex?
    // One scan at a time. Reading a library on an external drive can raise macOS's
    // removable-volume permission prompt, and overlapping scans (page appear, window
    // focus, config reload) used to touch the drive again before it was answered.
    private var scanning = false
    private var rescanRequested = false
    private var completions: [() -> Void] = []
    private let scanner: @Sendable () -> SteamLibraryIndex

    init(scanner: @escaping @Sendable () -> SteamLibraryIndex = {
        SteamLibrary.scan(steamRoot: Paths.steamRoot.path, fileSystem: .live)
    }) {
        self.scanner = scanner
    }

    /// nil until the first scan finishes, so the UI doesn't claim "Not installed" early.
    func state(for appID: Int) -> SteamInstallState? {
        index?.state(for: appID)
    }

    /// Rescans in the background, then calls `completion` on the main thread.
    /// A refresh asked for while a scan runs doesn't start a second one: it runs a
    /// single follow-up scan after the current one finishes, and every waiting
    /// completion fires once that newest scan lands.
    func refresh(completion: (() -> Void)? = nil) {
        if let completion { completions.append(completion) }
        guard !scanning else {
            rescanRequested = true
            return
        }
        scanning = true
        let scanner = scanner
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) { scanner() }.value
            guard let self else { return }
            self.index = found
            self.scanning = false
            if self.rescanRequested {
                self.rescanRequested = false
                self.refresh()
                return
            }
            let waiting = self.completions
            self.completions = []
            waiting.forEach { $0() }
        }
    }
}

// MARK: - Launching

/// Opens Steam's own URLs. `steam://run/<id>` starts Steam when it isn't running and
/// then launches the game; `steam://install/<id>` opens Steam's install dialog.
/// Nothing here touches Steam's files or processes.
@MainActor
enum SteamLauncher {
    /// Replaced by tests and screenshot hooks so no real URL is ever opened.
    static var opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    static var isSteamRunning: () -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.valvesoftware.steam").isEmpty
    }

    nonisolated static func runURL(appID: Int) -> URL {
        URL(string: "steam://run/\(appID)")!
    }

    nonisolated static func installURL(appID: Int) -> URL {
        URL(string: "steam://install/\(appID)")!
    }

    @discardableResult
    static func run(appID: Int) -> Bool { opener(runURL(appID: appID)) }

    @discardableResult
    static func install(appID: Int) -> Bool { opener(installURL(appID: appID)) }

    // MARK: Restart

    static let steamBundleID = "com.valvesoftware.steam"

    /// How long a restart waits for Steam to quit on its own.
    nonisolated static let quitTimeout: TimeInterval = 30

    /// Asks every running Steam to quit the way Cmd-Q does. Never kills. Replaced by tests.
    static var requestQuit: () -> Void = {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: steamBundleID) {
            app.terminate()
        }
    }

    /// True while Steam or one of its helper apps is still alive. Replaced by tests.
    static var isAnySteamProcessRunning: () -> Bool = {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier?.hasPrefix(steamBundleID) == true
        }
    }

    /// Waits until Steam has fully quit (true) or `timeout` seconds pass (false), polling
    /// off the main thread's critical path. Replaced by tests so they never wait.
    static var waitForSteamToQuit: @MainActor (TimeInterval) async -> Bool = { timeout in
        let deadline = Date().addingTimeInterval(timeout)
        while isAnySteamProcessRunning() {
            if Date() >= deadline { return false }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return true
    }

    /// Opens Steam.app again. Replaced by tests and screenshot hooks.
    static var launchSteam: @MainActor () async -> Bool = {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: Paths.steamApp, configuration: config)
            return true
        } catch {
            return false
        }
    }

    /// Quits Steam cleanly, waits for it to exit, then opens it again, so games imported
    /// since it started show up. Steam is never force-killed: a hard kill can interrupt
    /// downloads and cloud saves, so a Steam that won't quit is reported instead.
    static func restart() async -> SteamRestartResult {
        guard isSteamRunning() else { return .notRunning }
        requestQuit()
        guard await waitForSteamToQuit(quitTimeout) else { return .didNotQuit }
        return await launchSteam() ? .restarted : .launchFailed
    }
}

enum SteamRestartResult: Equatable {
    case notRunning      // nothing to restart
    case restarted
    case didNotQuit      // Steam ignored the quit request in time; it was left running
    case launchFailed    // Steam quit but couldn't be opened again

    /// The short line the UI shows once the restart is over.
    var message: String {
        switch self {
        case .notRunning:   return "Steam isn't running."
        case .restarted:    return "Steam restarted."
        case .didNotQuit:   return "Steam didn't quit. Quit it yourself, then open it again."
        case .launchFailed: return "Steam quit but didn't reopen. Open it yourself."
        }
    }
}
