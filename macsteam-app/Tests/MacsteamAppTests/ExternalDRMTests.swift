import XCTest
@testable import MacsteamApp

final class ExternalDRMTests: XCTestCase {
    private func drm(_ notice: String?, account: String? = nil) -> ExternalDRM? {
        StoreParsing.externalDRM(drmNotice: notice, externalAccountNotice: account)
    }

    // MARK: Denuvo

    func testDenuvoVariantsAreCritical() throws {
        for notice in ["Denuvo", "Denuvo Anti-tamper", "Denuvo Anti-Tampering", "Denuvo Antitamper",
                       "denuvo anti-tamper", "Denuvo Anti-Temper<br>5 a day machine activation limit"] {
            let result = try XCTUnwrap(drm(notice), notice)
            XCTAssertTrue(result.hasDenuvo, notice)
            XCTAssertEqual(result.severity, .critical, notice)
            XCTAssertTrue(result.isOutsideDRM, notice)
            XCTAssertEqual(result.badgeLabel, "Denuvo", notice)
            XCTAssertTrue(result.otherDRM.isEmpty, notice)
        }
    }

    func testDenuvoWithBreakKeepsBothLines() throws {
        let result = try XCTUnwrap(drm("Denuvo Anti-Temper<br>5 a day machine activation limit"))
        XCTAssertEqual(result.rawDRMNotice, "Denuvo Anti-Temper · 5 a day machine activation limit")
        XCTAssertEqual(result.summaryText,
                       "Uses Denuvo DRM — requires online activation and may not run with a Steam unlock alone.")
    }

    func testDenuvoInAccountNoticeIsStillDetected() throws {
        let result = try XCTUnwrap(drm(nil, account: "Denuvo Anti-tamper"))
        XCTAssertTrue(result.hasDenuvo)
        XCTAssertEqual(result.severity, .critical)
    }

    // MARK: Combined

    func testEAPlusDenuvo() throws {
        let result = try XCTUnwrap(drm(
            "EA online activation and EA app software installation and background use required. Denuvo Anti-tamper",
            account: "EA Account "))
        XCTAssertTrue(result.hasDenuvo)
        XCTAssertEqual(result.otherDRM, ["EA app"])
        XCTAssertEqual(result.severity, .critical)
        XCTAssertEqual(result.externalAccount, "EA Account")
        XCTAssertEqual(result.badgeLabel, "Denuvo")
        XCTAssertEqual(result.summaryText,
                       "Uses Denuvo and EA app — requires online activation and may not run with a Steam unlock alone.")
    }

    func testFarCry6UbisoftPlusDenuvo() throws {
        let result = try XCTUnwrap(drm("Ubisoft Connect (formerly Uplay) required<br>Denuvo Anti-Tamper",
                                       account: "Ubisoft Connect account (Supports Linking to Steam Account)"))
        XCTAssertTrue(result.hasDenuvo)
        XCTAssertEqual(result.otherDRM, ["Ubisoft Connect"])
        XCTAssertEqual(result.externalAccount, "Ubisoft Connect account")
        XCTAssertEqual(result.severity, .critical)
    }

    func testCivilizationVIIStyle2KAccountPlusDenuvo() throws {
        let result = try XCTUnwrap(drm(
            "Denuvo Anti-Tamper",
            account: "2K Account for Online Interactions (Not Required for Offline Play) (Supports Linking to Steam Account)"))
        XCTAssertTrue(result.hasDenuvo)
        XCTAssertEqual(result.externalAccount, "2K Account for Online Interactions")
        XCTAssertEqual(result.severity, .critical)
    }

    func testAssassinsCreedValhallaUbisoftDenuvo() throws {
        let result = try XCTUnwrap(drm("3rd-party DRM: Denuvo Anti-Tamper, Ubisoft Connect",
                                       account: "Ubisoft Connect account"))
        XCTAssertEqual(result.otherDRM, ["Ubisoft Connect"])
        XCTAssertTrue(result.hasDenuvo)
    }

    func testOtherDRMIsDeduplicatedInOrder() throws {
        let result = try XCTUnwrap(drm("Uplay and Ubisoft Connect, then Origin, EA app, SecuROM"))
        XCTAssertEqual(result.otherDRM, ["EA app", "Ubisoft Connect", "SecuROM"])
    }

    // MARK: Non-Denuvo DRM

    func testEAOnlyAndOriginOnly() throws {
        for notice in ["EA online activation and EA app software installation and background use required.",
                       "EA on-line activation and Origin software installation required",
                       "Requires Origin"] {
            let result = try XCTUnwrap(drm(notice), notice)
            XCTAssertFalse(result.hasDenuvo, notice)
            XCTAssertEqual(result.otherDRM, ["EA app"], notice)
            XCTAssertEqual(result.severity, .warning, notice)
            XCTAssertTrue(result.isOutsideDRM, notice)
            XCTAssertEqual(result.badgeLabel, "EA app", notice)
        }
    }

    func testEnigmaProtector() throws {
        let result = try XCTUnwrap(drm("The Enigma Protector"))
        XCTAssertEqual(result.otherDRM, ["The Enigma Protector"])
        XCTAssertEqual(result.severity, .warning)
        XCTAssertEqual(result.badgeLabel, "The Enigma Protector")
        XCTAssertEqual(result.summaryText,
                       "Uses 3rd-party DRM — may require separate activation or launcher software.")
    }

    func testOtherKnownLabels() throws {
        let cases: [(String, String)] = [
            ("SecuROM disc check", "SecuROM"), ("StarForce protection", "StarForce"),
            ("Tages activation", "Tages"), ("SolidShield", "SolidShield"), ("Arxan anti-tamper", "Arxan"),
            ("VMProtect", "VMProtect"), ("BattlEye anti-cheat", "BattlEye"),
            ("Easy Anti-Cheat required", "Easy Anti-Cheat"),
        ]
        for (notice, label) in cases {
            XCTAssertEqual(drm(notice)?.otherDRM, [label], notice)
        }
    }

    func testUnknownCustomNoticeIsWarningWithGenericBadge() throws {
        let result = try XCTUnwrap(drm("Requires the publisher's custom launcher"))
        XCTAssertFalse(result.hasDenuvo)
        XCTAssertTrue(result.otherDRM.isEmpty)
        XCTAssertEqual(result.severity, .warning)
        XCTAssertEqual(result.badgeLabel, "3rd-Party DRM")
        XCTAssertTrue(result.isOutsideDRM)
    }

    // MARK: Accounts only

    func testAccountOnlyNoticesAreInfo() throws {
        let cases: [(String, String)] = [
            ("Rockstar Games (Supports Linking to Steam Account)", "Rockstar Games"),
            ("PlayStation Network (Supports Linking to Steam Account)", "PlayStation Network"),
            ("Embark ID (Supports Linking to Steam Account)", "Embark ID"),
            ("Activision Account (Supports Linking to Steam Account)", "Activision Account"),
            ("EA Account ", "EA Account"),
        ]
        for (notice, name) in cases {
            let result = try XCTUnwrap(drm(nil, account: notice), notice)
            XCTAssertEqual(result.severity, .info, notice)
            XCTAssertFalse(result.isOutsideDRM, notice)
            XCTAssertFalse(result.hasDenuvo, notice)
            XCTAssertNil(result.rawDRMNotice, notice)
            XCTAssertEqual(result.externalAccount, name, notice)
            XCTAssertEqual(result.badgeLabel, name, notice)
            XCTAssertEqual(result.summaryText, "Requires a 3rd-party account (\(name)).", notice)
        }
    }

    func testLongAccountNameFallsBackToGenericBadge() throws {
        let result = try XCTUnwrap(drm(nil, account: "2K Account for Online Interactions (Not Required for Offline Play)"))
        XCTAssertEqual(result.badgeLabel, "3rd-Party Account")
    }

    func testDetailTextAvoidsRepeatingTheSummary() throws {
        XCTAssertNil(drm(nil, account: "EA Account ")?.detailText)
        XCTAssertEqual(drm(nil, account: "Embark ID (Supports Linking to Steam Account)")?.detailText,
                       "Account: Embark ID (Supports Linking to Steam Account)")
        XCTAssertEqual(drm("Denuvo Anti-tamper", account: "EA Account")?.detailText,
                       "Denuvo Anti-tamper\nAccount: EA Account")
        XCTAssertEqual(drm("The Enigma Protector")?.detailText, "The Enigma Protector")
    }

    func testAccessibilitySummary() throws {
        let result = try XCTUnwrap(drm("Denuvo Anti-tamper"))
        XCTAssertTrue(result.accessibilitySummary.hasPrefix(result.summaryText))
        XCTAssertTrue(result.accessibilitySummary.contains("Denuvo Anti-tamper"))
        XCTAssertEqual(try XCTUnwrap(drm(nil, account: "EA Account")).accessibilitySummary,
                       "Requires a 3rd-party account (EA Account).")
    }

    func testSeverityOrdering() {
        XCTAssertLessThan(ExternalDRM.Severity.info, .warning)
        XCTAssertLessThan(ExternalDRM.Severity.warning, .critical)
    }

    // MARK: Empty input and cleaning

    func testEmptyNoticesProduceNil() {
        XCTAssertNil(drm(nil))
        XCTAssertNil(drm(""))
        XCTAssertNil(drm("   \n\t "))
        XCTAssertNil(drm("<br>"))
        XCTAssertNil(drm("<b></b><br/> <br />", account: "  <i></i> "))
        XCTAssertNil(drm(nil, account: ""))
    }

    func testCleanNotice() {
        XCTAssertEqual(StoreParsing.cleanNotice("A<br>B<BR/>C<br  />D"), "A · B · C · D")
        XCTAssertEqual(StoreParsing.cleanNotice("  <b>Bold</b>   text &amp; more  "), "Bold text & more")
        XCTAssertEqual(StoreParsing.cleanNotice("<br>One<br><br>Two<br>"), "One · Two")
        XCTAssertNil(StoreParsing.cleanNotice("<p> </p>"))
    }

    func testHTMLAndEntitiesAreCleanedInNotice() throws {
        let result = try XCTUnwrap(drm("<b>Denuvo</b> &amp; EA app<br>Always online"))
        XCTAssertEqual(result.rawDRMNotice, "Denuvo & EA app · Always online")
        XCTAssertTrue(result.hasDenuvo)
        XCTAssertEqual(result.otherDRM, ["EA app"])
    }

    // MARK: Store JSON

    private func appDetailsJSON(_ extra: String) -> Data {
        Data("""
        {"730": {"success": true, "data": {
            "name": "Test Game", "short_description": "Short", "is_free": true\(extra)
        }}}
        """.utf8)
    }

    func testAppDetailsParsesDRMNotice() throws {
        let data = appDetailsJSON(#", "drm_notice": "Denuvo Anti-Tamper<br>5 a day machine activation limit""#)
        let details = try XCTUnwrap(StoreParsing.appDetails(data, appID: 730))
        XCTAssertEqual(details.name, "Test Game")
        let drm = try XCTUnwrap(details.drm)
        XCTAssertTrue(drm.hasDenuvo)
        XCTAssertEqual(drm.severity, .critical)
    }

    func testAppDetailsParsesAccountNotice() throws {
        let data = appDetailsJSON(#", "ext_user_account_notice": "Rockstar Games (Supports Linking to Steam Account)""#)
        let drm = try XCTUnwrap(StoreParsing.appDetails(data, appID: 730)?.drm)
        XCTAssertEqual(drm.severity, .info)
        XCTAssertEqual(drm.externalAccount, "Rockstar Games")
    }

    func testAppDetailsWithBothKeys() throws {
        let data = appDetailsJSON(#", "drm_notice": "EA online activation and EA app required", "ext_user_account_notice": "EA Account ""#)
        let drm = try XCTUnwrap(StoreParsing.appDetails(data, appID: 730)?.drm)
        XCTAssertEqual(drm.otherDRM, ["EA app"])
        XCTAssertEqual(drm.externalAccount, "EA Account")
        XCTAssertEqual(drm.severity, .warning)
    }

    func testAppDetailsWithoutDRMKeys() throws {
        let details = try XCTUnwrap(StoreParsing.appDetails(appDetailsJSON(""), appID: 730))
        XCTAssertNil(details.drm)
    }

    func testDRMOnlyFound() throws {
        let data = Data(#"{"730": {"success": true, "data": {"type": "game", "name": "X", "drm_notice": "Denuvo"}}}"#.utf8)
        guard case .found(let drm?) = StoreParsing.drmOnly(data, appID: 730) else {
            return XCTFail("expected .found(drm)")
        }
        XCTAssertTrue(drm.hasDenuvo)
    }

    func testDRMOnlyFoundWithNoDRM() {
        let data = Data(#"{"730": {"success": true, "data": {"type": "game", "name": "X"}}}"#.utf8)
        XCTAssertEqual(StoreParsing.drmOnly(data, appID: 730), .found(nil))
    }

    func testDRMOnlyUnavailable() {
        XCTAssertEqual(StoreParsing.drmOnly(Data(#"{"730": {"success": false}}"#.utf8), appID: 730), .unavailable)
        XCTAssertEqual(StoreParsing.drmOnly(Data("not json".utf8), appID: 730), .unavailable)
        XCTAssertEqual(StoreParsing.drmOnly(Data(#"{"1": {"success": true, "data": {}}}"#.utf8), appID: 730), .unavailable)
        XCTAssertEqual(StoreParsing.drmOnly(Data(#"{"730": {"success": true, "data": []}}"#.utf8), appID: 730), .unavailable)
    }
}
