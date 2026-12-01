//
//  RedactorIdentityTests.swift
//  WhiskyKit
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

final class RedactorIdentityTests: XCTestCase {
    // MARK: - Variants

    func testComputerNameYieldsTheHostNameFormsMacOSDerives() {
        let variants = Redactor.identityVariants(of: ["Adam\u{2019}s MacBook Pro"])
        XCTAssertTrue(variants.contains("Adam\u{2019}s MacBook Pro"))
        XCTAssertTrue(variants.contains("Adam's MacBook Pro"))
        XCTAssertTrue(variants.contains("Adams-MacBook-Pro"))
        XCTAssertTrue(variants.contains("Adams-MacBook-Pro.local"))
    }

    func testHostNameWithLocalAlsoYieldsTheBareName() {
        let variants = Redactor.identityVariants(of: ["Adams-MacBook-Pro.local"])
        XCTAssertTrue(variants.contains("Adams-MacBook-Pro"))
        XCTAssertTrue(variants.contains("Adams-MacBook-Pro.local"))
    }

    func testShortAndGenericNamesAreSkipped() {
        XCTAssertEqual(Redactor.identityVariants(of: ["Al", "", "  ", "localhost", "localhost.local"]), [])
    }

    func testVariantsAreLongestFirst() {
        let variants = Redactor.identityVariants(of: ["Adam Franke", "Studio"])
        XCTAssertEqual(variants, variants.sorted { $0.count > $1.count || ($0.count == $1.count && $0 < $1) })
    }

    // MARK: - Redacting names

    func testNamesAreReplacedWhateverTheirCase() {
        let text = "wine: connecting to ADAMS-MACBOOK-PRO.local as Adam Franke"
        let redacted = Redactor.redact(
            names: Redactor.identityVariants(of: ["Adam\u{2019}s MacBook Pro", "Adam Franke"]),
            in: text
        )
        XCTAssertEqual(redacted, "wine: connecting to <redacted> as <redacted>")
    }

    func testANameInsideALongerWordIsLeftAlone() {
        XCTAssertEqual(
            Redactor.redact(names: ["Steam"], in: "Steamworks found Steam.exe and steam"),
            "Steamworks found <redacted>.exe and <redacted>"
        )
    }

    func testNamesShorterThanThreeCharactersAreNeverRedacted() {
        XCTAssertEqual(Redactor.redact(names: ["Al", "x"], in: "Al ran x.exe"), "Al ran x.exe")
    }

    func testNamesWithRegexCharactersMatchLiterally() {
        XCTAssertEqual(
            Redactor.redact(names: ["Game (2024) [GOG]"], in: "C:\\Games\\Game (2024) [GOG]\\run.exe"),
            "C:\\Games\\<redacted>\\run.exe"
        )
        XCTAssertEqual(Redactor.redact(names: ["a.b"], in: "axb"), "axb")
    }

    func testPlaceholderIsInsertedLiterally() {
        XCTAssertEqual(Redactor.redact(names: ["Bottle"], in: "Bottle", placeholder: "$1\\"), "$1\\")
    }

    // MARK: - This Mac

    func testThisMacsNamesAreFound() {
        let names = Redactor.currentIdentityNames()
        XCTAssertTrue(names.contains(NSFullUserName()))
        XCTAssertGreaterThanOrEqual(names.count, 2)
    }

    func testLogTextLosesThisMacsNamesAndTheFullName() throws {
        let identities = Redactor.machineIdentities
        try XCTSkipIf(identities.isEmpty, "This Mac reports no name long enough to redact")
        for name in identities {
            let redacted = Redactor.redactLogText("host=\(name) end")
            XCTAssertFalse(redacted.localizedCaseInsensitiveContains(name), "\(name) survived: \(redacted)")
        }
        let fullName = NSFullUserName()
        if fullName.count >= Redactor.minimumIdentityLength {
            XCTAssertFalse(Redactor.redactLogText("by \(fullName).").contains(fullName))
        }
    }

    func testEnvironmentValuesLoseThisMacsNames() throws {
        let name = try XCTUnwrap(Redactor.machineIdentities.first, "This Mac reports no name to redact")
        let redacted = Redactor.redactEnvironment(["HOSTNAME": name])
        XCTAssertEqual(redacted["HOSTNAME"], "<redacted>")
    }

    // MARK: - Quoted credential keys

    func testJSONStyleCredentialsAreRedacted() {
        let json = #"{"authToken":"abc123secret", "password" : "two words", 'apiKey': 'k-9'}"#
        let redacted = Redactor.redactLogText(json)
        XCTAssertFalse(redacted.contains("abc123secret"), redacted)
        XCTAssertFalse(redacted.contains("two words"), redacted)
        XCTAssertFalse(redacted.contains("k-9"), redacted)
        XCTAssertTrue(redacted.contains(#""authToken":<redacted>"#), redacted)
        // Unquoted assignments still read as before.
        XCTAssertEqual(Redactor.redactLogText("token=abc123"), "token=<redacted>")
        XCTAssertEqual(Redactor.redactLogText("password: hunter2 rest"), "password: <redacted> rest")
    }

    func testEscapedQuotesInsideACredentialDoNotEndIt() {
        let json = #"{"password":"abc\"private-tail", "next": 1}"#
        let redacted = Redactor.redactLogText(json)
        XCTAssertFalse(redacted.contains("private-tail"), redacted)
        XCTAssertTrue(redacted.contains(#""next": 1"#), redacted)
    }

    func testExplicitNamesCanBeShorterThanTheAutomaticMinimum() {
        XCTAssertEqual(Redactor.redact(names: ["HR"], in: "HR bottle"), "HR bottle")
        XCTAssertEqual(Redactor.redact(names: ["HR"], in: "HR bottle", minimumLength: 1), "<redacted> bottle")
    }

    func testAnUnclosedQuotedCredentialIsRedactedToTheEndOfTheLine() {
        let text = "password: \"abc\\\" tail\nnext line"
        let redacted = Redactor.redactLogText(text)
        XCTAssertFalse(redacted.contains("tail"), redacted)
        XCTAssertTrue(redacted.hasSuffix("\nnext line"), redacted)
    }

    func testAMultiLineQuotedPrivateKeyIsRedactedWhole() {
        let json = "{\"private_key\": \"-----BEGIN KEY-----\nMIIEsecretline\n-----END KEY-----\", \"next\": 1}"
        let redacted = Redactor.redactLogText(json)
        XCTAssertFalse(redacted.contains("MIIEsecretline"), redacted)
        XCTAssertFalse(redacted.contains("END KEY"), redacted)
        XCTAssertTrue(redacted.contains("\"next\": 1"), redacted)
    }

    func testAnUnclosedQuoteDoesNotHideALaterSecretFromRedaction() {
        let text = "password: \"abc\nline two\ntoken: \"later-secret\""
        let redacted = Redactor.redactLogText(text)
        XCTAssertFalse(redacted.contains("abc"), redacted)
        XCTAssertFalse(redacted.contains("later-secret"), redacted)
        XCTAssertTrue(redacted.contains("line two"), redacted)
    }

    func testPrivateKeyBlocksAreRedactedWhereverTheyAppear() {
        let loose = "loaded key:\n-----BEGIN RSA PRIVATE KEY-----\nMIIEloose\n-----END RSA PRIVATE KEY-----\ndone"
        let redacted = Redactor.redactLogText(loose)
        XCTAssertFalse(redacted.contains("MIIEloose"), redacted)
        XCTAssertTrue(redacted.hasSuffix("\ndone"), redacted)

        // A quoted block with line breaks around it, under a sensitive key.
        let spaced = "{\"private_key\": \"\n-----BEGIN EC KEY-----\nMIIBcert\n-----END EC KEY-----\n\", \"n\": 1}"
        let redactedCert = Redactor.redactLogText(spaced)
        XCTAssertFalse(redactedCert.contains("MIIBcert"), redactedCert)
        XCTAssertTrue(redactedCert.contains("\"n\": 1"), redactedCert)
    }
}
