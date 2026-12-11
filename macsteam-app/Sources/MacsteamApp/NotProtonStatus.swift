import Foundation

/// Checks the pieces NotProton installs for Steam without launching either app.
enum NotProtonStatus: Equatable {
    case notInstalled
    case incomplete(String)
    case installed(version: String?)

    static func current() -> NotProtonStatus {
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/notproton", isDirectory: true)
        return detect(steamApp: Paths.steamApp, steamRoot: Paths.steamRoot,
                      support: support, insertedLibraries: SteamInstaller.lsEnvironmentInsert())
    }

    static func detect(steamApp: URL, steamRoot: URL, support: URL,
                       insertedLibraries: String?) -> NotProtonStatus {
        let fm = FileManager.default
        let dylib = steamApp.appendingPathComponent("Contents/MacOS/notproton.dylib")
        let injected = insertedLibraries?.split(separator: ":").contains { String($0) == dylib.path } ?? false
        let dylibPresent = fm.fileExists(atPath: dylib.path)
        let supportPresent = fm.fileExists(atPath: support.path)
        let tools = steamRoot.appendingPathComponent("compatibilitytools.d", isDirectory: true)
        let toolNames = (try? fm.contentsOfDirectory(atPath: tools.path)) ?? []
        let toolPresent = toolNames.contains { name in
            name.hasPrefix("notproton-") && fm.isExecutableFile(atPath: tools.appendingPathComponent(name)
                .appendingPathComponent("run").path)
        }

        if !injected && !dylibPresent && !supportPresent && !toolPresent {
            return .notInstalled
        }
        if !injected { return .incomplete("Not injected into Steam") }
        if !dylibPresent { return .incomplete("Steam dylib missing") }
        if !toolPresent { return .incomplete("Compatibility tool missing") }

        let runners = support.appendingPathComponent("runners", isDirectory: true)
        let runnerNames = (try? fm.contentsOfDirectory(atPath: runners.path)) ?? []
        let runnerPresent = runnerNames.contains { name in
            fm.fileExists(atPath: runners.appendingPathComponent(name)
                .appendingPathComponent("CrossOver").path)
        }
        if !runnerPresent { return .incomplete("CrossOver runner missing") }

        let versionFile = support.appendingPathComponent("dylib.version")
        let version = (try? String(contentsOf: versionFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .installed(version: version?.isEmpty == false ? version : nil)
    }
}
