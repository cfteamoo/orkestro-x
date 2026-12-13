import Foundation
import XCTest

@testable import OrkestroCore

/// Which published version a Mac is offered.
final class UpdateCheckTests: XCTestCase {
    func testOrderOfVersions() {
        // Number by number.
        XCTAssertEqual(UpdateCheck.compare("0.10", "0.9"), 1)
        XCTAssertEqual(UpdateCheck.compare("0.54", "0.54.0"), 0)
        XCTAssertEqual(UpdateCheck.compare("v1.0", "0.99"), 1)
        // The betas of 1.1 come after 1.0 and before 1.1; beta 10 is after beta 2.
        let order = ["0.99", "1.0", "1.1-beta1", "1.1-beta2", "1.1-beta10", "1.1", "1.2-beta1", "1.2"]
        for (i, a) in order.enumerated() {
            for (j, b) in order.enumerated() {
                XCTAssertEqual(UpdateCheck.compare(a, b), i == j ? 0 : (i < j ? -1 : 1), "\(a) vs \(b)")
            }
        }
        XCTAssertTrue(UpdateCheck.isBetaName("1.1-beta2"))
        XCTAssertFalse(UpdateCheck.isBetaName("1.1"))
        XCTAssertFalse(UpdateCheck.isBetaName("0.54"))
    }

    private func github(_ items: [(tag: String, pre: Bool, body: String, draft: Bool)]) throws -> JSONValue {
        let text = items.map { r in
            """
            {"tag_name": "\(r.tag)", "prerelease": \(r.pre), "draft": \(r.draft), "body": "\(r.body)",
             "html_url": "https://example.test/releases/\(r.tag)",
             "assets": [{"browser_download_url": "https://example.test/dl/notes.txt"},
                        {"browser_download_url": "https://example.test/dl/App-\(r.tag).dmg"}]}
            """
        }.joined(separator: ",")
        return try JSONValue.parse(Data("[\(text)]".utf8))
    }

    func testReadsGitHubsAnswer() throws {
        let list = UpdateCheck.releases(try github([
            (tag: "v0.54", pre: true, body: "Text. Requires macOS 27 or later.", draft: false),
            (tag: "v1.0", pre: false, body: "Requires macOS 26 or later.", draft: false),
            (tag: "v1.1-beta1", pre: false, body: "nothing said", draft: false),
            (tag: "v9.9", pre: false, body: "", draft: true)
        ]))
        XCTAssertEqual(list.map(\.version), ["0.54", "1.0", "1.1-beta1"])
        XCTAssertEqual(list.map(\.beta), [true, false, true])
        XCTAssertEqual(list.map(\.minMacOS), [27, 26, nil])
        XCTAssertEqual(list[1].dmg?.absoluteString, "https://example.test/dl/App-v1.0.dmg")
        XCTAssertEqual(list[1].page.absoluteString, "https://example.test/releases/v1.0")
    }

    /// The release jobs write "`<sha-256>`  <file>" into the text; the update checks the .dmg
    /// against it (0.90).
    func testReadsTheDmgsSha256() throws {
        let hex = String(repeating: "ab12", count: 16)
        let list = UpdateCheck.releases(try github([
            (tag: "v1.0", pre: false, body: "Notes.\\nSHA-256 of the .dmg:\\n`\(hex.uppercased())`  App-v1.0.dmg", draft: false),
            (tag: "v1.1", pre: false, body: "No sum here.", draft: false)
        ]))
        XCTAssertEqual(list[0].sha256, hex)
        XCTAssertNil(list[1].sha256)
        XCTAssertNil(UpdateCheck.sha256(in: "`\(hex)`  Other.dmg", file: "App.dmg"))
        XCTAssertEqual(UpdateCheck.sha256Hex(of: Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testBetasOnlyWhenAskedFor() {
        let page = URL(string: "https://example.test/r")!
        let list = [
            UpdateCheck.Release(version: "1.0", page: page, minMacOS: 26),
            UpdateCheck.Release(version: "1.1-beta1", page: page, beta: true, minMacOS: 27),
            UpdateCheck.Release(version: "1.1-beta2", page: page, beta: true, minMacOS: 27)
        ]
        XCTAssertEqual(UpdateCheck.newest(list, betas: false, macOS: 27)?.version, "1.0")
        XCTAssertEqual(UpdateCheck.newest(list, betas: true, macOS: 27)?.version, "1.1-beta2")
        XCTAssertNil(UpdateCheck.newest([list[1]], betas: false, macOS: 27))
    }

    func testNeverABuildForANewerMacOS() {
        let page = URL(string: "https://example.test/r")!
        let list = [
            UpdateCheck.Release(version: "1.0", page: page, minMacOS: 26),
            UpdateCheck.Release(version: "1.1-beta1", page: page, beta: true, minMacOS: 27),
            // Nothing said about macOS (an older release): not held back.
            UpdateCheck.Release(version: "0.50", page: page, beta: true)
        ]
        // Betas asked for, but this Mac has macOS 26: the beta built for 27 is not offered.
        XCTAssertEqual(UpdateCheck.newest(list, betas: true, macOS: 26)?.version, "1.0")
        XCTAssertEqual(UpdateCheck.newest(list, betas: true, macOS: 28)?.version, "1.1-beta1")
        XCTAssertEqual(UpdateCheck.newest([list[1], list[2]], betas: true, macOS: 26)?.version, "0.50")
    }
}
