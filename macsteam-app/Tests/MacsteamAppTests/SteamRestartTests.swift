import AppKit
import XCTest
@testable import MacsteamApp

/// Every Steam hook is faked: no test ever quits, kills or launches a real Steam.
@MainActor
final class SteamRestartTests: XCTestCase {
    private var saved: (running: () -> Bool, quit: () -> Void, wait: @MainActor (TimeInterval) async -> Bool,
                        launch: @MainActor () async -> Bool)!
    private var calls: [String] = []
    private var waitTimeouts: [TimeInterval] = []

    override func setUp() async throws {
        saved = (SteamLauncher.isSteamRunning, SteamLauncher.requestQuit,
                 SteamLauncher.waitForSteamToQuit, SteamLauncher.launchSteam)
        calls = []
        waitTimeouts = []
        install(running: true, quits: true, launches: true)
    }

    override func tearDown() async throws {
        SteamLauncher.isSteamRunning = saved.running
        SteamLauncher.requestQuit = saved.quit
        SteamLauncher.waitForSteamToQuit = saved.wait
        SteamLauncher.launchSteam = saved.launch
    }

    private func install(running: Bool, quits: Bool, launches: Bool, waitDelay: TimeInterval = 0) {
        SteamLauncher.isSteamRunning = { running }
        SteamLauncher.requestQuit = { [unowned self] in self.calls.append("quit") }
        SteamLauncher.waitForSteamToQuit = { [unowned self] timeout in
            self.calls.append("wait")
            self.waitTimeouts.append(timeout)
            if waitDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(waitDelay * 1_000_000_000)) }
            return quits
        }
        SteamLauncher.launchSteam = { [unowned self] in
            self.calls.append("launch")
            return launches
        }
    }

    private func sleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func makePage() -> ImportViewController {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-test-\(UUID().uuidString)")
        let store = ConfigStore(configFile: dir.appendingPathComponent("config.json"),
                                backupDir: dir.appendingPathComponent("backups"))
        let page = ImportViewController(store: store, onConfigChanged: {})
        _ = page.view
        page.steamWatchInterval = 0.05
        page.restartResultDelay = 0.1
        return page
    }

    // MARK: SteamLauncher.restart

    func testRestartDoesNothingWhenSteamIsNotRunning() async {
        install(running: false, quits: true, launches: true)
        let result = await SteamLauncher.restart()
        XCTAssertEqual(result, .notRunning)
        XCTAssertEqual(calls, [])
    }

    func testRestartQuitsCleanlyThenRelaunches() async {
        let result = await SteamLauncher.restart()
        XCTAssertEqual(result, .restarted)
        XCTAssertEqual(calls, ["quit", "wait", "launch"])
        XCTAssertEqual(waitTimeouts, [SteamLauncher.quitTimeout])
    }

    func testRestartThatTimesOutFailsWithoutRelaunchingOrKilling() async {
        install(running: true, quits: false, launches: true)
        let result = await SteamLauncher.restart()
        XCTAssertEqual(result, .didNotQuit)
        // Only the polite quit request went out: no second attempt, no launch, no kill.
        XCTAssertEqual(calls, ["quit", "wait"])
        XCTAssertEqual(result.message, "Steam didn't quit. Quit it yourself, then open it again.")
    }

    func testRestartReportsAFailedRelaunch() async {
        install(running: true, quits: true, launches: false)
        let result = await SteamLauncher.restart()
        XCTAssertEqual(result, .launchFailed)
        XCTAssertEqual(calls, ["quit", "wait", "launch"])
    }

    func testDefaultWaitPollsUntilSteamExitsOrTimesOut() async {
        let original = SteamLauncher.isAnySteamProcessRunning
        defer { SteamLauncher.isAnySteamProcessRunning = original }
        let wait = saved.wait

        var polls = 0
        SteamLauncher.isAnySteamProcessRunning = { polls += 1; return polls < 3 }
        let exited = await wait(5)
        XCTAssertTrue(exited)
        XCTAssertEqual(polls, 3)

        SteamLauncher.isAnySteamProcessRunning = { true }
        let timedOut = await wait(0.3)
        XCTAssertFalse(timedOut)
    }

    // MARK: Import page banner

    func testNoBannerOfferedWhenSteamIsNotRunning() {
        install(running: false, quits: true, launches: true)
        let page = makePage()
        XCTAssertFalse(page.shouldOfferRestart(after: 2))
        install(running: true, quits: true, launches: true)
        XCTAssertTrue(page.shouldOfferRestart(after: 2))
        XCTAssertFalse(page.isOfferingRestart)
    }

    func testBannerOutlivesTheConfirmationAndDismisses() async {
        let page = makePage()
        page.successClearDelay = 0.1
        page.showSuccess(games: 1, dlc: 0)
        page.showRestartBanner()
        XCTAssertTrue(page.isOfferingRestart)
        XCTAssertEqual(page.restartBannerState, .offer)

        await sleep(0.3)
        XCTAssertFalse(page.isShowingSuccess)
        XCTAssertTrue(page.isOfferingRestart)

        page.restartBanner.dismissButton.performClick(nil)
        XCTAssertFalse(page.isOfferingRestart)
        XCTAssertEqual(calls, [])
    }

    func testRestartButtonRestartsThenTheBannerGoesAway() async {
        install(running: true, quits: true, launches: true, waitDelay: 0.1)
        let page = makePage()
        page.showRestartBanner()
        page.restartBanner.restartButton.performClick(nil)
        XCTAssertEqual(page.restartBannerState, .restarting)

        await sleep(0.25)
        XCTAssertEqual(page.restartBannerState, .restarted)
        XCTAssertEqual(calls, ["quit", "wait", "launch"])

        await sleep(0.3)
        XCTAssertFalse(page.isOfferingRestart)
    }

    func testFailedRestartKeepsTheBannerWithTheMessage() async {
        install(running: true, quits: false, launches: true)
        let page = makePage()
        page.showRestartBanner()
        page.restartBanner.restartButton.performClick(nil)
        await sleep(0.2)
        XCTAssertEqual(page.restartBannerState,
                       .failed("Steam didn't quit. Quit it yourself, then open it again."))
        XCTAssertTrue(page.isOfferingRestart)
        XCTAssertEqual(calls, ["quit", "wait"])
    }

    func testBannerGoesAwayWhenSteamStopsRunning() async {
        let page = makePage()
        page.showRestartBanner()
        await sleep(0.2)
        XCTAssertTrue(page.isOfferingRestart)

        install(running: false, quits: true, launches: true)
        await sleep(0.3)
        XCTAssertFalse(page.isOfferingRestart)
    }
}
