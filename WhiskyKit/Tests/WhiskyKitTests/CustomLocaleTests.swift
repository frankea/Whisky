//
//  CustomLocaleTests.swift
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

import Foundation
import Testing
@testable import WhiskyKit

@Suite("Custom locale override (#383)")
struct CustomLocaleTests {
    @Test("Well-formed identifiers are accepted", arguments: [
        "en_IN", "en_IN.UTF-8", "en_IE.ISO8859-15", "sr_RS.UTF-8@latin", "ast_ES", "  en_IN.UTF-8\n"
    ])
    func validIdentifiers(_ identifier: String) {
        #expect(CustomLocale.isValid(identifier))
    }

    @Test("Malformed identifiers are rejected", arguments: [
        "", "en", "EN_in", "en-IN", "en_IN UTF-8", "en_IN.UTF-8; rm -rf", "e_IN", "en_IND", "en_IN.", "en_IN@"
    ])
    func invalidIdentifiers(_ identifier: String) {
        #expect(!CustomLocale.isValid(identifier))
    }

    @Test("A custom locale wins over the list choice, trimmed")
    func resolveCustomWins() {
        #expect(CustomLocale.resolve(preset: .german, custom: " en_IN.UTF-8 ") == "en_IN.UTF-8")
        #expect(CustomLocale.resolve(preset: .auto, custom: "en_IN") == "en_IN")
    }

    @Test("An empty or malformed custom locale counts as Auto")
    func resolveMalformedIsAuto() {
        #expect(CustomLocale.resolve(preset: .auto, custom: "") == nil)
        #expect(CustomLocale.resolve(preset: .german, custom: "english") == nil)
    }

    @Test("Without a custom locale the list choice applies")
    func resolvePreset() {
        #expect(CustomLocale.resolve(preset: .auto, custom: nil) == nil)
        #expect(CustomLocale.resolve(preset: .japanese, custom: nil) == "ja_JP.UTF-8")
    }

    @Test("Installed locales are found in the locale directory")
    func installedCheck() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "locales_\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appending(path: "en_IN.UTF-8"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(CustomLocale.isInstalled("en_IN.UTF-8", in: dir))
        #expect(!CustomLocale.isInstalled("en_XX.UTF-8", in: dir))
        #expect(!CustomLocale.isInstalled("../en_IN.UTF-8", in: dir))
    }

    @Test("Program settings round-trip a custom locale and keep the list choice on Auto")
    func programSettingsRoundTrip() throws {
        var settings = ProgramSettings()
        settings.customLocale = "en_IN.UTF-8"
        let data = try PropertyListEncoder().encode(settings)
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)
        #expect(decoded.customLocale == "en_IN.UTF-8")
        #expect(decoded.locale == .auto)
        #expect(decoded.effectiveLocale == "en_IN.UTF-8")

        // What an older version reads: the list field, on Auto.
        let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["locale"] as? String == "")
    }

    @Test("Program settings written before custom locales decode with none")
    func programSettingsWithoutKey() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["locale": "ja_JP.UTF-8"], format: .xml, options: 0
        )
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)
        #expect(decoded.customLocale == nil)
        #expect(decoded.effectiveLocale == "ja_JP.UTF-8")
    }

    @Test("A program with a custom locale gets it as LC_ALL")
    @MainActor
    func programEnvironment() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "custom_locale_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bottle = Bottle(bottleUrl: dir)
        let program = Program(url: dir.appending(path: "drive_c/Game.exe"), bottle: bottle)
        program.settings.customLocale = "en_IN.UTF-8"
        #expect(program.generateEnvironment()["LC_ALL"] == "en_IN.UTF-8")
        program.settings.customLocale = "nonsense"
        #expect(program.generateEnvironment()["LC_ALL"] == nil)
    }

    @Test("A bottle's custom Locale Override replaces the preset's en_US")
    func bottleLauncherLayer() {
        var settings = BottleSettings()
        settings.launcherCompatibilityMode = true
        settings.detectedLauncher = .eaApp
        settings.customLauncherLocale = "en_IN.UTF-8"
        var builder = EnvironmentBuilder()
        _ = settings.populateLauncherManagedLayer(builder: &builder, builtinD3D12IsD3DMetal: false)
        let env = builder.resolve().environment
        #expect(env["LC_ALL"] == "en_IN.UTF-8")
        #expect(env["LANG"] == "en_IN.UTF-8")
        #expect(settings.launcherLocaleDisplayName == "en_IN.UTF-8")
    }

    @Test("A bottle's half-typed custom locale leaves the preset alone")
    func bottleMalformedKeepsPreset() {
        var settings = BottleSettings()
        settings.launcherCompatibilityMode = true
        settings.detectedLauncher = .eaApp
        settings.customLauncherLocale = "en_"
        var builder = EnvironmentBuilder()
        _ = settings.populateLauncherManagedLayer(builder: &builder, builtinD3D12IsD3DMetal: false)
        #expect(builder.resolve().environment["LC_ALL"] == "en_US.UTF-8")
    }

    @Test("Bottle settings round-trip a custom Locale Override")
    func bottleSettingsRoundTrip() throws {
        var config = BottleLauncherConfig()
        config.customLauncherLocale = "en_IN"
        let data = try PropertyListEncoder().encode(config)
        let decoded = try PropertyListDecoder().decode(BottleLauncherConfig.self, from: data)
        #expect(decoded.customLauncherLocale == "en_IN")
        #expect(decoded.launcherLocale == .auto)
    }

    @Test("A wrong-typed custom locale is dropped without losing the rest of the settings")
    func wrongTypedKeyIsLenient() throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["locale": "ja_JP.UTF-8", "customLocale": 42, "arguments": "-windowed"],
            format: .xml, options: 0
        )
        let decoded = try PropertyListDecoder().decode(ProgramSettings.self, from: data)
        #expect(decoded.customLocale == nil)
        #expect(decoded.locale == .japanese)
        #expect(decoded.arguments == "-windowed")
    }

    @Test("Setting the override changes both fields in one assignment")
    func overrideSetsBoth() {
        var settings = ProgramSettings()
        settings.locale = .german
        settings.localeOverride = LocaleOverride(preset: .auto, custom: "en_IN")
        #expect(settings.locale == .auto)
        #expect(settings.customLocale == "en_IN")

        var bottle = BottleSettings()
        bottle.launcherLocaleOverride = LocaleOverride(preset: .korean, custom: nil)
        #expect(bottle.launcherLocale == .korean)
        #expect(bottle.customLauncherLocale == nil)
    }

    @Test("Diagnostics export a valid custom locale, and never the raw text of an invalid one")
    func diagnosticValue() {
        #expect(CustomLocale.diagnosticValue(preset: .auto, custom: "en_IN.UTF-8\n") == "en_IN.UTF-8")
        #expect(CustomLocale.diagnosticValue(preset: .auto, custom: "my password") == "custom (not a valid locale)")
        #expect(CustomLocale.diagnosticValue(preset: .japanese, custom: nil) == "japanese")
    }

    @Test("Assigning a listed locale directly leaves Custom")
    func presetAssignmentClearsCustom() {
        var settings = ProgramSettings()
        settings.localeOverride = LocaleOverride(preset: .auto, custom: "en_IN.UTF-8")
        settings.locale = .german
        #expect(settings.customLocale == nil)
        #expect(settings.effectiveLocale == "de_DE.UTF-8")

        var bottle = BottleSettings()
        bottle.launcherLocaleOverride = LocaleOverride(preset: .auto, custom: "en_IN.UTF-8")
        bottle.launcherLocale = .korean
        #expect(bottle.customLauncherLocale == nil)
        #expect(bottle.effectiveLauncherLocale == "ko_KR.UTF-8")
    }

    @Test("Diagnostic JSON stays parseable with control characters in a value")
    func diagnosticJSONEscapesControlCharacters() throws {
        let json = DiagnosticExporter.dictionaryToJSON([
            "arguments": "-a \"quoted\"\n-b\tc\r\u{01}\\end", "locale": "en_IN.UTF-8"
        ])
        let parsed = try #require(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String]
        )
        #expect(parsed["arguments"] == "-a \"quoted\"\n-b\tc\r\u{01}\\end")
        #expect(parsed["locale"] == "en_IN.UTF-8")
    }
}
