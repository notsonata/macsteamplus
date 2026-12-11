import XCTest
@testable import MacsteamApp

final class InjectionPackageTests: XCTestCase {
    private var dir: URL!
    private var configFile: URL { dir.appendingPathComponent("config.yaml") }

    override func setUp() {
        super.setUp()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func makeStore() -> ConfigStore {
        ConfigStore(configFile: configFile, backupDir: dir.appendingPathComponent("backups"))
    }

    private func writeConfig(_ text: String) throws {
        try text.write(to: configFile, atomically: true, encoding: .utf8)
    }

    func testNewConfigSeedsPackage() {
        let store = makeStore()
        store.load()
        XCTAssertEqual(store.config.packageIds, [Paths.defaultInjectionPackage])
    }

    func testLoadAddsMissingPackageAndKeepsOthers() throws {
        try writeConfig("Apps:\n  - 440\nPackageIds:\n  - 111\n")
        let store = makeStore()
        store.load()
        XCTAssertEqual(store.config.packageIds, [111, Paths.defaultInjectionPackage])
        XCTAssertEqual(store.config.apps, [440])
    }

    func testLoadDoesNotDuplicateExistingPackage() throws {
        try writeConfig("PackageIds:\n  - \(Paths.defaultInjectionPackage)\n  - 111\n")
        let store = makeStore()
        store.load()
        XCTAssertEqual(store.config.packageIds, [Paths.defaultInjectionPackage, 111])
    }

    func testRemovingEveryAppKeepsPackageOnDisk() throws {
        try writeConfig("Apps:\n  - 440\n  - 570\nPackageIds:\n  - \(Paths.defaultInjectionPackage)\n  - 111\n")
        let store = makeStore()
        store.load()
        try store.removeApps([440, 570])
        XCTAssertEqual(store.config.apps, [])

        let reloaded = makeStore()
        reloaded.load()
        XCTAssertEqual(reloaded.config.apps, [])
        XCTAssertTrue(reloaded.config.packageIds.contains(Paths.defaultInjectionPackage))
        XCTAssertTrue(reloaded.config.packageIds.contains(111))
        let text = try String(contentsOf: configFile, encoding: .utf8)
        XCTAssertTrue(text.contains("\(Paths.defaultInjectionPackage)"))
    }

    func testMutateRestoresPackageWhenDiskConfigLacksIt() throws {
        try writeConfig("Apps:\n  - 440\n")
        let store = makeStore()
        store.load()
        // Someone edits the file so the package is gone; the next mutate must put it back.
        try writeConfig("Apps:\n  - 440\n  - 570\nPackageIds:\n  - 111\n")
        try store.removeApps([440])
        XCTAssertEqual(store.config.apps, [570])
        XCTAssertEqual(store.config.packageIds, [111, Paths.defaultInjectionPackage])
        let text = try String(contentsOf: configFile, encoding: .utf8)
        XCTAssertTrue(text.contains("\(Paths.defaultInjectionPackage)"))
        XCTAssertTrue(text.contains("111"))
    }
}
