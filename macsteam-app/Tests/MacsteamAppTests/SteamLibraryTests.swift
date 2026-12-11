import XCTest
@testable import MacsteamApp

final class SteamLibraryTests: XCTestCase {
    // MARK: Fixtures

    private let vdf = """
    "libraryfolders"
    {
    \t"0"
    \t{
    \t\t"path"\t\t"/Users/me/Library/Application Support/Steam"
    \t\t"label"\t\t""
    \t\t"apps"
    \t\t{
    \t\t}
    \t}
    \t"1"
    \t{
    \t\t"path"\t\t"/Volumes/Games/SteamLibrary"
    \t\t"label"\t\t""
    \t\t"apps"
    \t\t{
    \t\t\t"1096900"\t\t"0"
    \t\t\t"2218750"\t\t"1950614555"
    \t\t}
    \t}
    }
    """

    private func manifest(appID: Int, flags: Int) -> String {
        """
        "AppState"
        {
        \t"appid"\t\t"\(appID)"
        \t"Universe"\t\t"1"
        \t"name"\t\t"Some \\"Game\\""
        \t"StateFlags"\t\t"\(flags)"
        \t"installdir"\t\t"Some Game"
        }
        """
    }

    /// A fake disk: directory name -> file names, and file path -> text.
    private func fileSystem(directories: [String: [String]], files: [String: String]) -> SteamLibraryFileSystem {
        SteamLibraryFileSystem(readFile: { files[$0] }, listDirectory: { directories[$0] })
    }

    private let root = "/Users/me/Library/Application Support/Steam"

    // MARK: libraryfolders.vdf

    func testLibraryFoldersListsEveryPathWithItsApps() {
        let folders = SteamLibrary.libraryFolders(vdf: vdf)
        XCTAssertEqual(folders.map(\.path), [
            "/Users/me/Library/Application Support/Steam",
            "/Volumes/Games/SteamLibrary",
        ])
        XCTAssertEqual(folders[0].appIDs, [])
        XCTAssertEqual(folders[1].appIDs, [1096900, 2218750])
    }

    func testLibraryFoldersReadsTheOldFormat() {
        let old = """
        "LibraryFolders"
        {
            "TimeNextStatsReport"   "1234"
            "ContentStatsID"        "-99"
            "1"     "/Volumes/Old"
            "2"     "/Volumes/Older/"
        }
        """
        XCTAssertEqual(SteamLibrary.libraryFolders(vdf: old).map(\.path), ["/Volumes/Old", "/Volumes/Older/"])
    }

    func testLibraryFoldersUnescapesBackslashesAndSkipsComments() {
        let text = """
        // a comment
        "libraryfolders"
        {
            "0" { "path" "D:\\\\Steam Library" } // trailing comment
        }
        """
        XCTAssertEqual(SteamLibrary.libraryFolders(vdf: text).map(\.path), ["D:\\Steam Library"])
    }

    func testLibraryFoldersToleratesGarbageAndTruncation() {
        XCTAssertEqual(SteamLibrary.libraryFolders(vdf: ""), [])
        XCTAssertEqual(SteamLibrary.libraryFolders(vdf: "not vdf at all"), [])
        let truncated = "\"libraryfolders\" { \"0\" { \"path\" \"/Volumes/Cut\" "
        XCTAssertEqual(SteamLibrary.libraryFolders(vdf: truncated).map(\.path), ["/Volumes/Cut"])
    }

    // MARK: appmanifest

    func testManifestStateFlags() {
        XCTAssertEqual(SteamLibrary.stateFlags(manifest: manifest(appID: 10, flags: 4)), 4)
        XCTAssertEqual(SteamLibrary.stateFlags(manifest: manifest(appID: 10, flags: 1048580)), 1048580)
        XCTAssertNil(SteamLibrary.stateFlags(manifest: "\"AppState\" { \"appid\" \"10\" }"))
        XCTAssertNil(SteamLibrary.stateFlags(manifest: "\"AppState\" { \"StateFlags\" \"soon\" }"))
        XCTAssertNil(SteamLibrary.stateFlags(manifest: ""))
    }

    func testManifestFileNames() {
        XCTAssertEqual(SteamLibrary.appID(manifestFileName: "appmanifest_1096900.acf"), 1096900)
        XCTAssertNil(SteamLibrary.appID(manifestFileName: "appmanifest_.acf"))
        XCTAssertNil(SteamLibrary.appID(manifestFileName: "appmanifest_12.acf.bak"))
        XCTAssertNil(SteamLibrary.appID(manifestFileName: "libraryfolders.vdf"))
    }

    // MARK: Install state

    func testInstallStateFromFlags() {
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 4), .installed)
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 6), .updatePending)          // + update required
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 4 | 1024), .updatePending)   // + update started
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 4 | 1048576), .updatePending) // + downloading
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 4 | 64), .installed)          // + running
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 2), .incomplete)              // never finished
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 1026), .incomplete)
        XCTAssertEqual(SteamLibrary.installState(stateFlags: 0), .incomplete)
    }

    func testPlayableStates() {
        XCTAssertTrue(SteamInstallState.installed.isPlayable)
        XCTAssertTrue(SteamInstallState.updatePending.isPlayable)
        XCTAssertTrue(SteamInstallState.libraryOffline.isPlayable)
        XCTAssertFalse(SteamInstallState.notInstalled.isPlayable)
        XCTAssertFalse(SteamInstallState.incomplete.isPlayable)
    }

    func testCardAction() {
        XCTAssertEqual(AppCardAction.action(isDLC: false, state: nil), .play)            // not scanned yet
        XCTAssertEqual(AppCardAction.action(isDLC: false, state: .installed), .play)
        XCTAssertEqual(AppCardAction.action(isDLC: false, state: .updatePending), .play)
        XCTAssertEqual(AppCardAction.action(isDLC: false, state: .notInstalled), .install)
        XCTAssertEqual(AppCardAction.action(isDLC: false, state: .incomplete), .install)
        XCTAssertEqual(AppCardAction.action(isDLC: true, state: .installed), .none)      // DLC can't launch
        XCTAssertEqual(AppCardAction.action(isDLC: true, state: nil), .none)
    }

    // MARK: Scan

    func testScanFindsManifestsInEveryLibrary() {
        let main = root + "/steamapps"
        let external = "/Volumes/Games/SteamLibrary/steamapps"
        let fs = fileSystem(
            directories: [
                main: ["appmanifest_100.acf", "libraryfolders.vdf", "common"],
                external: ["appmanifest_1096900.acf", "appmanifest_300.acf", "notes.txt"],
            ],
            files: [
                main + "/libraryfolders.vdf": vdf,
                main + "/appmanifest_100.acf": manifest(appID: 100, flags: 4),
                external + "/appmanifest_1096900.acf": manifest(appID: 1096900, flags: 4),
                external + "/appmanifest_300.acf": manifest(appID: 300, flags: 6),
            ])
        let index = SteamLibrary.scan(steamRoot: root, fileSystem: fs)

        XCTAssertEqual(index.state(for: 100), .installed)
        XCTAssertEqual(index.state(for: 1096900), .installed)   // on the external drive
        XCTAssertEqual(index.state(for: 300), .updatePending)
        XCTAssertEqual(index.state(for: 999), .notInstalled)
        XCTAssertTrue(index.offlineApps.isEmpty)
    }

    func testAppsOnAnUnmountedLibraryAreOfflineNotMissing() {
        let main = root + "/steamapps"
        let fs = fileSystem(
            directories: [main: ["appmanifest_100.acf"]],   // the external drive can't be listed
            files: [
                main + "/libraryfolders.vdf": vdf,
                main + "/appmanifest_100.acf": manifest(appID: 100, flags: 4),
            ])
        let index = SteamLibrary.scan(steamRoot: root, fileSystem: fs)

        XCTAssertEqual(index.state(for: 100), .installed)
        XCTAssertEqual(index.state(for: 1096900), .libraryOffline)
        XCTAssertEqual(index.state(for: 2218750), .libraryOffline)
        XCTAssertEqual(index.state(for: 5), .notInstalled)
    }

    func testScanWithoutLibraryFoldersStillReadsTheMainFolder() {
        let main = root + "/steamapps"
        let fs = fileSystem(
            directories: [main: ["appmanifest_7.acf"]],
            files: [main + "/appmanifest_7.acf": manifest(appID: 7, flags: 4)])
        let index = SteamLibrary.scan(steamRoot: root, fileSystem: fs)
        XCTAssertEqual(index.state(for: 7), .installed)
    }

    func testScanWithNoSteamAtAllIsEmpty() {
        let index = SteamLibrary.scan(steamRoot: root, fileSystem: fileSystem(directories: [:], files: [:]))
        XCTAssertEqual(index, SteamLibraryIndex())
        XCTAssertEqual(index.state(for: 1), .notInstalled)
    }

    func testAnAppInTwoLibrariesPrefersTheFinishedInstall() {
        let main = root + "/steamapps"
        let external = "/Volumes/Games/SteamLibrary/steamapps"
        let fs = fileSystem(
            directories: [main: ["appmanifest_5.acf"], external: ["appmanifest_5.acf"]],
            files: [
                main + "/libraryfolders.vdf": vdf,
                main + "/appmanifest_5.acf": manifest(appID: 5, flags: 2),
                external + "/appmanifest_5.acf": manifest(appID: 5, flags: 4),
            ])
        XCTAssertEqual(SteamLibrary.scan(steamRoot: root, fileSystem: fs).state(for: 5), .installed)
    }

    func testTrailingSlashesDoNotDuplicateALibrary() {
        let main = root + "/steamapps"
        let vdfWithSlash = "\"libraryfolders\" { \"0\" { \"path\" \"\(root)/\" } }"
        let fs = fileSystem(
            directories: [main: ["appmanifest_7.acf"]],
            files: [
                main + "/libraryfolders.vdf": vdfWithSlash,
                main + "/appmanifest_7.acf": manifest(appID: 7, flags: 4),
            ])
        XCTAssertEqual(SteamLibrary.scan(steamRoot: root, fileSystem: fs).state(for: 7), .installed)
    }

    // MARK: Cache and launch (stubbed; no URL is ever opened)

    @MainActor
    func testCacheIsEmptyUntilScannedThenAnswers() async {
        let cache = SteamLibraryCache(scanner: {
            var index = SteamLibraryIndex()
            index.stateFlags[42] = 4
            return index
        })
        XCTAssertNil(cache.state(for: 42))

        let done = expectation(description: "scan finished")
        cache.refresh { done.fulfill() }
        await fulfillment(of: [done], timeout: 5)

        XCTAssertEqual(cache.state(for: 42), .installed)
        XCTAssertEqual(cache.state(for: 43), .notInstalled)
    }

    @MainActor
    func testLaunchOpensSteamURLsThroughTheStub() {
        let original = SteamLauncher.opener
        defer { SteamLauncher.opener = original }
        var opened: [URL] = []
        SteamLauncher.opener = { opened.append($0); return true }

        XCTAssertTrue(SteamLauncher.run(appID: 1096900))
        XCTAssertTrue(SteamLauncher.install(appID: 220))
        XCTAssertEqual(opened.map(\.absoluteString), ["steam://run/1096900", "steam://install/220"])
    }
}
