import AppKit
import XCTest
@testable import MacsteamApp

@MainActor
final class ImportSuccessAutoClearTests: XCTestCase {
    private func sleep(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func makeController() -> ImportViewController {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-test-\(UUID().uuidString)")
        let store = ConfigStore(configFile: dir.appendingPathComponent("config.json"),
                                backupDir: dir.appendingPathComponent("backups"))
        let controller = ImportViewController(store: store, onConfigChanged: {})
        _ = controller.view
        return controller
    }

    // MARK: DelayedAction

    func testDelayedActionFiresOnce() async {
        let timer = DelayedAction()
        var fired = 0
        timer.schedule(after: 0.05) { fired += 1 }
        XCTAssertTrue(timer.isPending)
        await sleep(0.25)
        XCTAssertEqual(fired, 1)
        XCTAssertFalse(timer.isPending)
    }

    func testDelayedActionCancelAndReschedule() async {
        let timer = DelayedAction()
        var fired: [String] = []
        timer.schedule(after: 0.05) { fired.append("first") }
        timer.cancel()
        XCTAssertFalse(timer.isPending)
        timer.schedule(after: 0.3) { fired.append("stale") }
        timer.schedule(after: 0.05) { fired.append("second") }
        await sleep(0.5)
        XCTAssertEqual(fired, ["second"])
    }

    // MARK: Import page

    func testConfirmationClearsItselfAfterTheDelay() async {
        let page = makeController()
        page.successClearDelay = 0.1
        page.showSuccess(games: 2, dlc: 3)
        XCTAssertTrue(page.isShowingSuccess)
        XCTAssertTrue(page.hasPendingSuccessClear)
        await sleep(0.5)
        XCTAssertFalse(page.isShowingSuccess)
        XCTAssertFalse(page.hasPendingSuccessClear)
    }

    func testConfirmationStaysWhileTheDelayRuns() async {
        let page = makeController()
        page.successClearDelay = 5
        page.showSuccess(games: 1, dlc: 0)
        await sleep(0.2)
        XCTAssertTrue(page.isShowingSuccess)
        XCTAssertTrue(page.hasPendingSuccessClear)
    }

    func testLeavingThePageClearsTheConfirmationAndItsTimer() async {
        let page = makeController()
        page.successClearDelay = 0.1
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.showSuccess(games: 1, dlc: 0)
        XCTAssertTrue(page.hasPendingSuccessClear)
        window.contentView = NSView()   // the page leaves the window
        XCTAssertFalse(page.isShowingSuccess)
        XCTAssertFalse(page.hasPendingSuccessClear)
    }

    func testShowingTheConfirmationAgainRestartsTheTimer() async {
        let page = makeController()
        page.successClearDelay = 0.3
        page.showSuccess(games: 1, dlc: 0)
        await sleep(0.2)
        page.showSuccess(games: 4, dlc: 0)   // a second import: the clock starts over
        await sleep(0.2)
        XCTAssertTrue(page.isShowingSuccess)
        await sleep(0.4)
        XCTAssertFalse(page.isShowingSuccess)
    }
}
