//
//  EngineDownloadSourcesTests.swift
//  WhiskyKitTests
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

@testable import WhiskyKit
import XCTest

final class EngineDownloadSourcesTests: XCTestCase {
    private let github = URL(string: "https://github.com/frankea/Whisky/releases/download/v4.8.7/Libraries.tar.gz")
        ?? URL(fileURLWithPath: "/")
    private let digest = String(repeating: "a", count: 64)

    func testExpandProxyTemplate() {
        let url = EngineDownloadSources.expand(template: "https://gh-proxy.com/{url}", githubURL: github, tag: "v4.8.7")
        XCTAssertEqual(url?.absoluteString, "https://gh-proxy.com/\(github.absoluteString)")
    }

    func testExpandHostedTemplate() {
        let url = EngineDownloadSources.expand(
            template: " https://mirror.example.com/whisky/{tag}/{version}/Libraries.tar.gz ",
            githubURL: github,
            tag: "v4.8.7"
        )
        XCTAssertEqual(url?.absoluteString, "https://mirror.example.com/whisky/v4.8.7/4.8.7/Libraries.tar.gz")
    }

    func testExpandRejectsUnsafeOrStaticTemplates() {
        for template in [
            "http://mirror.example.com/{url}",
            "ftp://mirror.example.com/{tag}",
            "https://mirror.example.com/Libraries.tar.gz",
            "",
            "https:///{tag}"
        ] {
            XCTAssertNil(
                EngineDownloadSources.expand(template: template, githubURL: github, tag: "v4.8.7"),
                template
            )
        }
    }

    func testGithubFirstOutsideChina() {
        let sources = EngineDownloadSources.ordered(
            githubURL: github, tag: "v4.8.7",
            mirrorTemplates: ["https://a.example/{url}", "https://b.example/{url}"],
            expectedSHA256: digest, preferMirrors: false
        )
        XCTAssertEqual(sources.map(\.kind), [.github, .mirror, .mirror])
        XCTAssertEqual(sources[1].url.host(), "a.example")
    }

    func testMirrorsFirstWhenPreferred() {
        let sources = EngineDownloadSources.ordered(
            githubURL: github, tag: "v4.8.7",
            mirrorTemplates: ["https://a.example/{url}"],
            expectedSHA256: digest, preferMirrors: true
        )
        XCTAssertEqual(sources.map(\.kind), [.mirror, .github])
    }

    func testNoMirrorsWithoutDigest() {
        let sources = EngineDownloadSources.ordered(
            githubURL: github, tag: "v4.8.7",
            mirrorTemplates: ["https://a.example/{url}"],
            expectedSHA256: nil, preferMirrors: true
        )
        XCTAssertEqual(sources, [EngineDownloadSource(url: github, kind: .github)])
    }

    func testDropsInvalidAndDuplicateMirrors() {
        let sources = EngineDownloadSources.ordered(
            githubURL: github, tag: "v4.8.7",
            mirrorTemplates: ["https://a.example/{url}", "http://b.example/{url}", "https://a.example/{url}", "{url}"],
            expectedSHA256: digest, preferMirrors: false
        )
        XCTAssertEqual(sources.map(\.url.host), ["github.com", "a.example"].map(Optional.some))
    }

    func testPrefersMirrorsByRegionOrTimeZone() throws {
        let utc = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let taipei = try XCTUnwrap(TimeZone(identifier: "Asia/Taipei"))
        XCTAssertTrue(EngineDownloadSources.prefersMirrors(locale: Locale(identifier: "zh_CN"), timeZone: utc))
        XCTAssertTrue(EngineDownloadSources.prefersMirrors(locale: Locale(identifier: "en_US"), timeZone: shanghai))
        XCTAssertFalse(EngineDownloadSources.prefersMirrors(locale: Locale(identifier: "zh_TW"), timeZone: taipei))
        XCTAssertFalse(EngineDownloadSources.prefersMirrors(locale: Locale(identifier: "en_US"), timeZone: utc))
    }

    func testFeedDecodesMirrors() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>mirrors</key><array><string>https://a.example/{url}</string></array>
        <key>version</key><dict><key>major</key><integer>4</integer>
        <key>minor</key><integer>8</integer><key>patch</key><integer>7</integer></dict>
        </dict></plist>
        """
        let feed = try PropertyListDecoder().decode(WhiskyWineVersion.self, from: Data(plist.utf8))
        XCTAssertEqual(feed.mirrors, ["https://a.example/{url}"])
    }

    func testMalformedMirrorsDoNotBreakFeed() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict>
        <key>mirrors</key><string>https://a.example/{url}</string>
        <key>version</key><dict><key>major</key><integer>4</integer>
        <key>minor</key><integer>8</integer><key>patch</key><integer>7</integer></dict>
        </dict></plist>
        """
        let feed = try PropertyListDecoder().decode(WhiskyWineVersion.self, from: Data(plist.utf8))
        XCTAssertNil(feed.mirrors)
        XCTAssertEqual(feed.version.minor, 8)
    }

    /// The published feed must decode and name only mirrors that expand.
    func testPublishedFeedMirrorsAreValid() throws {
        let feedURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "dist/pages/WhiskyWineVersion-v4.plist")
        let feed = try PropertyListDecoder().decode(WhiskyWineVersion.self, from: Data(contentsOf: feedURL))
        XCTAssertNotNil(feed.sha256, "mirrors are only used alongside a digest")
        for template in feed.mirrors ?? [] {
            let url = EngineDownloadSources.expand(template: template, githubURL: github, tag: "v4.8.7")
            XCTAssertNotNil(url, template)
        }
    }
}
