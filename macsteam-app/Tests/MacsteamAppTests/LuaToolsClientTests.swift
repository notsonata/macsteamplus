import XCTest
@testable import MacsteamApp

final class LuaToolsClientTests: XCTestCase {
    private func write(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lt-client-test-\(UUID().uuidString)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testZipIsDetected() throws {
        let url = try write(Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00]))
        XCTAssertEqual(try LuaToolsClient.manifestExtension(of: url, sourceName: "Test"), "zip")
    }

    func testBareLuaIsDetected() throws {
        let lua = """
        -- 1245620's Lua and Manifest Created by Morrenus
        addappid(1245620)
        addappid(1245621, 1, "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")
        setManifestid(1245621, "1234567890123456789", 0)
        """
        let url = try write(Data(lua.utf8))
        XCTAssertEqual(try LuaToolsClient.manifestExtension(of: url, sourceName: "Test"), "lua")
    }

    func testJSONErrorSurfacesServerMessage() throws {
        let url = try write(Data(#"{"error":"Daily download limit reached"}"#.utf8))
        XCTAssertThrowsError(try LuaToolsClient.manifestExtension(of: url, sourceName: "LuaTools API")) { error in
            XCTAssertEqual(error.localizedDescription, "LuaTools API: Daily download limit reached")
        }
    }

    func testHTMLIsRejected() throws {
        let url = try write(Data("<!doctype html><html><body>Not found</body></html>".utf8))
        XCTAssertThrowsError(try LuaToolsClient.manifestExtension(of: url, sourceName: "Ryuu")) { error in
            XCTAssertEqual(error.localizedDescription, "Ryuu did not return a ZIP or .lua manifest.")
        }
    }
}
