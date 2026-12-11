import Foundation
import XCTest
@testable import MacsteamApp

final class LogExporterTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private var macsteam: URL { root.appendingPathComponent("macsteam") }
    private var steamLogs: URL { root.appendingPathComponent("Steam/logs") }
    private var crashes: URL { root.appendingPathComponent("DiagnosticReports") }
    private var notproton: URL { root.appendingPathComponent("notproton") }
    private var notprotonApp: URL { root.appendingPathComponent("NotProton.app") }
    private var steamApp: URL { root.appendingPathComponent("Steam.app") }
    private var stagingBase: URL { root.appendingPathComponent("tmp") }
    private var dest: URL { root.appendingPathComponent("out/Logs Test.zip") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: stagingBase, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private var roots: LogExporter.Roots {
        LogExporter.Roots(macsteamDir: macsteam, steamLogsDir: steamLogs, crashReportsDir: crashes,
                          notprotonSupportDir: notproton, notprotonApp: notprotonApp,
                          steamApp: steamApp, stagingBase: stagingBase, now: now)
    }

    private let facts = LogExporter.Facts(
        appVersion: "1.2.3", appBuild: "42", macOSVersion: "Version 26.0", architecture: "arm64",
        steamClientBuild: "1794536281", installerStatus: "installed",
        bundledDylibVersion: "7", deployedDylibVersion: "6")

    @discardableResult
    private func write(_ url: URL, bytes: Int = 10, age: TimeInterval = 0) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: bytes).write(to: url)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func zipListing() throws -> [String] {
        let out = Subprocess.run("/usr/bin/unzip", ["-Z1", dest.path])
        XCTAssertEqual(out.code, 0, out.stderr)
        return out.stdout.split(separator: "\n").map(String.init)
    }

    private func staged(_ report: LogExporter.Report) -> Set<String> { Set(report.included) }

    func testCollectsExpectedFilesAndNeverConfig() throws {
        try write(macsteam.appendingPathComponent("macsteam.log"))
        try write(macsteam.appendingPathComponent("macsteam.log.1"))
        try write(macsteam.appendingPathComponent("dylib.version"))
        try write(macsteam.appendingPathComponent("config.yaml"))
        try write(macsteam.appendingPathComponent("backups/config.yaml.bak"))
        try write(steamLogs.appendingPathComponent("bootstrap_log.txt"))
        try write(steamLogs.appendingPathComponent("content_log.txt"))
        try write(steamLogs.appendingPathComponent("notes.md"))
        try write(steamLogs.appendingPathComponent("sub/nested.txt"))
        try write(crashes.appendingPathComponent("steam_osx-2026-01-01.ips"), age: 3600)
        try write(crashes.appendingPathComponent("Steam Helper-2026.crash"), age: 3600)
        try write(crashes.appendingPathComponent("Safari-2026.ips"), age: 3600)
        try write(notproton.appendingPathComponent("notproton.log"))

        let report = try LogExporter.export(to: dest, roots: roots, facts: facts)

        XCTAssertEqual(staged(report), [
            "macsteam/macsteam.log", "macsteam/macsteam.log.1", "macsteam/dylib.version",
            "steam/logs/bootstrap_log.txt", "steam/logs/content_log.txt",
            "steam/crash-reports/steam_osx-2026-01-01.ips", "steam/crash-reports/Steam Helper-2026.crash",
            "notproton/notproton.log", "system-info.txt",
        ])
        let listing = try zipListing()
        XCTAssertFalse(listing.contains { $0.contains("config.yaml") })
        XCTAssertFalse(listing.contains { $0.contains("backups") })
        XCTAssertTrue(listing.contains("Logs Test/macsteam/macsteam.log"))
        XCTAssertTrue(listing.contains("Logs Test/system-info.txt"))
    }

    func testNotProtonSubfoldersAreIgnored() throws {
        try write(notproton.appendingPathComponent("notproton.log"))
        try write(notproton.appendingPathComponent("notes.txt"))
        try write(notproton.appendingPathComponent("runners/CrossOver/wine.log"))
        try write(notproton.appendingPathComponent("prefix/drive_c/debug.log"))

        let report = try LogExporter.export(to: dest, roots: roots, facts: facts)

        XCTAssertEqual(staged(report), ["notproton/notproton.log", "system-info.txt"])
        XCTAssertFalse(try zipListing().contains { $0.contains("runners") || $0.contains("prefix") })
    }

    func testMissingFoldersAreFine() throws {
        let report = try LogExporter.export(to: dest, roots: roots, facts: facts)

        XCTAssertEqual(staged(report), ["system-info.txt"])
        XCTAssertTrue(report.skipped.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path))
        let info = LogExporter.systemInfo(roots: roots, facts: facts, report: report)
        XCTAssertTrue(info.contains("NotProton support folder: not installed"))
        XCTAssertTrue(info.contains("NotProton.app: not installed"))
        XCTAssertTrue(info.contains("Steam.app path: \(steamApp.path) (not found)"))
    }

    func testPerFileAndTotalSizeCaps() throws {
        try write(macsteam.appendingPathComponent("macsteam.log"), bytes: 500)       // over per-file
        try write(steamLogs.appendingPathComponent("a.txt"), bytes: 60, age: 10)     // newest
        try write(steamLogs.appendingPathComponent("b.txt"), bytes: 60, age: 20)
        try write(steamLogs.appendingPathComponent("c.txt"), bytes: 60, age: 30)     // pushes past total
        try write(notproton.appendingPathComponent("np.log"), bytes: 5)              // fits in the remainder? no: total reached first? 5 fits
        var limits = LogExporter.Limits()
        limits.perFileBytes = 100
        limits.totalBytes = 130

        let report = try LogExporter.export(to: dest, roots: roots, facts: facts, limits: limits)

        XCTAssertEqual(staged(report), ["steam/logs/a.txt", "steam/logs/b.txt", "notproton/np.log",
                                        "system-info.txt"])
        XCTAssertEqual(report.skipped.map(\.path), ["macsteam/macsteam.log", "steam/logs/c.txt"])
        XCTAssertTrue(report.skipped[0].reason.contains("larger than"))
        XCTAssertTrue(report.skipped[1].reason.contains("total size limit"))
        XCTAssertLessThanOrEqual(report.totalBytes, 130)

        let info = try String(contentsOf: stagedInfo(), encoding: .utf8)
        XCTAssertTrue(info.contains("macsteam/macsteam.log: larger than"))
        XCTAssertTrue(info.contains("steam/logs/c.txt: total size limit"))
    }

    /// Unzips the produced zip and returns its system-info.txt.
    private func stagedInfo() throws -> URL {
        let out = root.appendingPathComponent("unzipped")
        let r = Subprocess.run("/usr/bin/unzip", ["-o", "-q", dest.path, "-d", out.path])
        XCTAssertEqual(r.code, 0, r.stderr)
        return out.appendingPathComponent("Logs Test/system-info.txt")
    }

    func testCrashReportsOlderThanTwoWeeksAreExcluded() throws {
        let day: TimeInterval = 24 * 60 * 60
        try write(crashes.appendingPathComponent("steam_osx-new.ips"), age: 13 * day)
        try write(crashes.appendingPathComponent("steam_osx-old.ips"), age: 15 * day)
        try write(crashes.appendingPathComponent("Steam-old.crash"), age: 30 * day)

        let report = try LogExporter.export(to: dest, roots: roots, facts: facts)

        XCTAssertEqual(staged(report), ["steam/crash-reports/steam_osx-new.ips", "system-info.txt"])
    }

    func testSystemInfoHasKeyLines() throws {
        let macOSDir = steamApp.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "CFBundleShortVersionString": "9.9",
            "CFBundleVersion": "99",
            "LSEnvironment": ["DYLD_INSERT_LIBRARIES": "/Applications/Steam.app/Contents/MacOS/macsteam.dylib"],
        ]
        try (plist as NSDictionary).write(to: macOSDir.appendingPathComponent("Info.plist"))
        let npContents = notprotonApp.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: npContents, withIntermediateDirectories: true)
        try (["CFBundleShortVersionString": "26.3"] as NSDictionary)
            .write(to: npContents.appendingPathComponent("Info.plist"))
        try FileManager.default.createDirectory(at: notproton, withIntermediateDirectories: true)
        try write(macsteam.appendingPathComponent("macsteam.log"))

        let report = try LogExporter.export(to: dest, roots: roots, facts: facts)
        let info = try String(contentsOf: stagedInfo(), encoding: .utf8)

        for line in [
            "Export date: ",
            "macSteam+ version: 1.2.3 (build 42)",
            "macOS: Version 26.0",
            "Architecture: arm64",
            "Steam.app path: \(steamApp.path)",
            "Steam.app version: 9.9",
            "Steam.app build: 99",
            "Steam client build: 1794536281",
            "Installer status: installed",
            "Bundled dylib version: 7",
            "Deployed dylib version: 6",
            "DYLD_INSERT_LIBRARIES: /Applications/Steam.app/Contents/MacOS/macsteam.dylib",
            "NotProton support folder: present",
            "NotProton.app: present, version 26.3",
            "Included files (1,",
            "  macsteam/macsteam.log",
            "Skipped files (0):",
        ] {
            XCTAssertTrue(info.contains(line), "missing: \(line)\n\(info)")
        }
        XCTAssertFalse(info.contains("config.yaml"))
        XCTAssertEqual(report.included.count, 2)
    }

    func testZipCreatedStagingRemovedAndExistingDestinationReplaced() throws {
        try write(macsteam.appendingPathComponent("macsteam.log"))
        try Data("old".utf8).write(to: dest)

        try LogExporter.export(to: dest, roots: roots, facts: facts)

        XCTAssertGreaterThan((try Data(contentsOf: dest)).count, 3)
        XCTAssertTrue(try zipListing().contains("Logs Test/macsteam/macsteam.log"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingBase.path), [],
                       "staging folder must be removed")
    }

    func testStagingRemovedWhenZipFails() throws {
        try write(macsteam.appendingPathComponent("macsteam.log"))
        // A destination whose parent doesn't exist makes the final move fail.
        let bad = root.appendingPathComponent("missing-dir/out.zip")

        XCTAssertThrowsError(try LogExporter.export(to: bad, roots: roots, facts: facts))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stagingBase.path), [])
    }

    func testDefaultFileNameFormat() {
        let name = LogExporter.defaultFileName(now: now)
        XCTAssertTrue(name.hasPrefix("macSteam+ Logs "))
        XCTAssertTrue(name.hasSuffix(".zip"))
        XCTAssertNotNil(name.range(of: #"^macSteam\+ Logs \d{4}-\d{2}-\d{2} \d{4}\.zip$"#,
                                   options: .regularExpression))
    }
}
