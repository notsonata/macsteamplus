import XCTest
@testable import MacsteamApp

final class LibraryStatusTests: XCTestCase {
    private func config() -> MacsteamConfig {
        var cfg = MacsteamConfig()
        cfg.apps = [10, 11, 20]
        cfg.appParents = [11: 10]   // 11 is a DLC of 10
        return cfg
    }

    func testTopLevelAppIsInLibrary() {
        XCTAssertEqual(LibraryStatus.of(appID: 10, config: config(), reviewAppIDs: []),
                       LibraryStatus(inLibrary: true, inReview: false))
        XCTAssertTrue(LibraryStatus.of(appID: 20, config: config(), reviewAppIDs: []).inLibrary)
    }

    func testDLCDoesNotMakeItsOwnIDInLibrary() {
        XCTAssertTrue(LibraryStatus.of(appID: 11, config: config(), reviewAppIDs: []).isNone)
    }

    func testBaseGameOfConfiguredDLCOnlyIsNotInLibrary() {
        var cfg = MacsteamConfig()
        cfg.apps = [31]
        cfg.appParents = [31: 30]
        XCTAssertTrue(LibraryStatus.of(appID: 30, config: cfg, reviewAppIDs: []).isNone)
    }

    func testReviewAndBoth() {
        XCTAssertEqual(LibraryStatus.of(appID: 99, config: config(), reviewAppIDs: [99]),
                       LibraryStatus(inLibrary: false, inReview: true))
        XCTAssertEqual(LibraryStatus.of(appID: 20, config: config(), reviewAppIDs: [20]),
                       LibraryStatus(inLibrary: true, inReview: true))
    }
}
