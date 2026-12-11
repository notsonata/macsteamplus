import AppKit
import XCTest
@testable import MacsteamApp

@MainActor
final class DRMIndicatorUITests: XCTestCase {
    private let denuvo = StoreParsing.externalDRM(drmNotice: "Denuvo Anti-tamper", externalAccountNotice: nil)!
    private let thirdParty = StoreParsing.externalDRM(drmNotice: "Requires EA app", externalAccountNotice: nil)!
    private let accountOnly = StoreParsing.externalDRM(drmNotice: nil, externalAccountNotice: "Ubisoft Connect account")!

    private func details(drm: ExternalDRM?, price: StorePrice? = nil, metacritic: Int? = nil) -> StoreAppDetails {
        StoreAppDetails(appID: 42, name: "Test Game", shortDescription: "A game.", about: [],
                        headerURL: nil, developers: ["Dev"], publishers: ["Pub"], releaseDate: "1 Jan, 2025",
                        comingSoon: false, genres: [], screenshots: [], price: price, metacritic: metacritic, drm: drm)
    }

    private func makeCell() -> GameReviewCell {
        GameReviewCell(identifier: GameReviewCell.reuseID(for: 104), rowHeight: 104)
    }

    private func configure(_ cell: GameReviewCell, drm: ExternalDRM? = nil, importable: Bool = true) {
        cell.configure(appID: 42, title: "Test Game", summary: "1 manifest", importable: importable,
                       cachedName: nil, cachedImage: nil, drm: drm)
    }

    // MARK: Preview

    func testPreviewShowsDenuvoNoticeAndBadge() {
        let preview = GamePreviewView()
        var loaded: StoreAppDetails?
        preview.onDetailsLoaded = { loaded = $0 }
        preview.apply(details(drm: denuvo))

        XCTAssertTrue(preview.isDRMNoticeVisible)
        XCTAssertEqual(preview.drmNoticeAccessibilityLabel, denuvo.accessibilitySummary)
        XCTAssertTrue(preview.badgeAccessibilityLabels.contains("Third-party DRM: Denuvo"))
        XCTAssertEqual(loaded?.drm, denuvo)
    }

    func testPreviewWithoutDRMHidesNoticeAndBadge() {
        let preview = GamePreviewView()
        preview.apply(details(drm: denuvo))
        preview.apply(details(drm: nil))

        XCTAssertFalse(preview.isDRMNoticeVisible)
        XCTAssertFalse(preview.badgeAccessibilityLabels.contains("Third-party DRM: Denuvo"))
        XCTAssertEqual(preview.badgeAccessibilityLabels, ["App ID 42"])
    }

    func testPreviewShowsAccountOnlyNoticeAsInfo() {
        let preview = GamePreviewView()
        preview.apply(details(drm: accountOnly))

        XCTAssertEqual(accountOnly.severity, .info)
        XCTAssertTrue(preview.isDRMNoticeVisible)
        XCTAssertTrue(preview.badgeAccessibilityLabels.contains("Third-party account: \(accountOnly.badgeLabel)"))
    }

    func testPreviewBadgesWrapWithoutOverflowingNarrowWidth() {
        let preview = GamePreviewView()
        let longDRM = StoreParsing.externalDRM(drmNotice: "The Enigma Protector", externalAccountNotice: nil)!
        let price = StorePrice(final: "$29.99", initial: "$59.99", discountPercent: 50)
        preview.apply(details(drm: longDRM, price: price, metacritic: 88))

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
        window.contentView = host
        host.addSubview(preview)
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: host.topAnchor),
            preview.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        host.layoutSubtreeIfNeeded()
        // FlowLayoutView updates its intrinsic height after its first layout pass at the resolved width.
        host.layoutSubtreeIfNeeded()

        XCTAssertEqual(preview.frame.width, 600, accuracy: 0.5)
        XCTAssertGreaterThan(preview.badgeViews.count, 3)
        // At 600pt total width (header 248 + spacing 16 + insets 32 -> ~304pt for info),
        // badges should wrap onto a second line instead of overflowing horizontally.
        let maxY = preview.badgeViews.map(\.frame.maxY).max() ?? 0
        let firstHeight = preview.badgeViews.first?.frame.height ?? 0
        XCTAssertGreaterThan(maxY, firstHeight + 4)
        let badgeContainerWidth = preview.badgeViews.first?.superview?.bounds.width ?? 0
        XCTAssertGreaterThan(badgeContainerWidth, 0)
        for view in preview.badgeViews {
            XCTAssertLessThanOrEqual(view.frame.maxX, badgeContainerWidth + 0.5)
        }
    }

    func testPreviewLoadClearsStaleNotice() {
        let preview = GamePreviewView()
        preview.apply(details(drm: denuvo))
        preview.load(appID: 7, fallbackName: "Other")
        preview.cancel()
        XCTAssertFalse(preview.isDRMNoticeVisible)
    }

    func testDRMPillCarriesTooltipAndLabel() {
        let pill = makeDRMPill(denuvo)
        XCTAssertEqual(pill.toolTip, denuvo.detailText ?? denuvo.summaryText)
        XCTAssertEqual(pill.accessibilityLabel(), "Third-party DRM: Denuvo")
    }

    // MARK: Review cell

    func testReviewCellShowsPillForOutsideDRM() {
        for drm in [denuvo, thirdParty] {
            let cell = makeCell()
            configure(cell, drm: drm)
            XCTAssertEqual(cell.drm, drm)
            XCTAssertTrue(cell.accessibilityLabel()?.contains(drm.accessibilitySummary) == true)
            XCTAssertTrue(cell.subviews.contains { $0 is PillView })
        }
    }

    func testReviewCellHidesPillForAccountOnlyAndNil() {
        for drm in [accountOnly, nil] {
            let cell = makeCell()
            configure(cell, drm: drm)
            XCTAssertNil(cell.drm)
            XCTAssertFalse(cell.subviews.contains { $0 is PillView })
            XCTAssertEqual(cell.accessibilityLabel(), "Test Game. 1 manifest.")
        }
    }

    func testReviewCellAccessibilityStaysCompleteInAnyOrder() {
        let cell = makeCell()
        configure(cell)
        cell.setDRM(denuvo)
        cell.setName("Renamed")
        XCTAssertEqual(cell.accessibilityLabel(), "Renamed. 1 manifest. \(denuvo.accessibilitySummary)")
        cell.setDRM(nil)
        XCTAssertEqual(cell.accessibilityLabel(), "Renamed. 1 manifest.")

        configure(cell, drm: thirdParty, importable: false)
        XCTAssertNil(cell.drm)
        XCTAssertFalse(cell.subviews.contains { $0 is PillView })
        XCTAssertEqual(cell.accessibilityLabel(), "Test Game. 1 manifest. Can’t import.")
    }

    func testReviewCellResetsOnReuse() {
        let cell = makeCell()
        configure(cell, drm: denuvo)
        cell.prepareForReuse()
        XCTAssertNil(cell.drm)
        XCTAssertFalse(cell.subviews.contains { $0 is PillView })
    }
}
