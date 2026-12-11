import Foundation
import XCTest
@testable import MacsteamApp

final class NotProtonStatusTests: XCTestCase {
    private var root: URL!
    private var steamApp: URL { root.appendingPathComponent("Steam.app") }
    private var steamRoot: URL { root.appendingPathComponent("Steam") }
    private var support: URL { root.appendingPathComponent("notproton") }
    private var dylib: URL { steamApp.appendingPathComponent("Contents/MacOS/notproton.dylib") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func detect(_ insert: String? = nil) -> NotProtonStatus {
        NotProtonStatus.detect(steamApp: steamApp, steamRoot: steamRoot,
                               support: support, insertedLibraries: insert)
    }

    private func installFiles() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dylib.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: dylib.path, contents: Data())
        let tool = steamRoot.appendingPathComponent("compatibilitytools.d/notproton-26.3/run")
        try fm.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: tool.path, contents: Data())
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        let runner = support.appendingPathComponent("runners/crossover-26.3/CrossOver")
        try fm.createDirectory(at: runner, withIntermediateDirectories: true)
        try "1.3.0\n".write(to: support.appendingPathComponent("dylib.version"),
                            atomically: true, encoding: .utf8)
    }

    func testMissingInstallation() {
        XCTAssertEqual(detect(), .notInstalled)
    }

    func testCompleteInstallationWithAnotherInjectedLibrary() throws {
        try installFiles()
        XCTAssertEqual(detect("/other/macsteam.dylib:\(dylib.path)"), .installed(version: "1.3.0"))
    }

    func testFilesWithoutSteamInjectionNeedRepair() throws {
        try installFiles()
        XCTAssertEqual(detect(), .incomplete("Not injected into Steam"))
    }

    func testInjectedDylibMissingNeedsRepair() {
        XCTAssertEqual(detect(dylib.path), .incomplete("Steam dylib missing"))
    }

    func testMissingCompatibilityToolNeedsRepair() throws {
        try installFiles()
        try FileManager.default.removeItem(at: steamRoot.appendingPathComponent("compatibilitytools.d/notproton-26.3"))
        XCTAssertEqual(detect(dylib.path), .incomplete("Compatibility tool missing"))
    }

    func testMissingRunnerNeedsRepair() throws {
        try installFiles()
        try FileManager.default.removeItem(at: support.appendingPathComponent("runners"))
        XCTAssertEqual(detect(dylib.path), .incomplete("CrossOver runner missing"))
    }
}
