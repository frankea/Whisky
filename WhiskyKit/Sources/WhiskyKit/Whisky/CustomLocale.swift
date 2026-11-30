//
//  CustomLocale.swift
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

import Foundation

/// A locale identifier typed by the user, for locales the ``Locales`` list
/// doesn't offer (#383).
///
/// A custom locale is stored next to the ``Locales`` value rather than in it,
/// so the preset field keeps decoding on older versions: a downgrade sees the
/// preset field on Auto and ignores the custom key it doesn't know.
public enum CustomLocale {
    /// The form a custom locale must take: a language, a country, and an
    /// optional encoding and modifier, such as `en_IN`, `en_IN.UTF-8` or
    /// `sr_RS.UTF-8@latin`.
    private static let pattern = #"^[a-z]{2,3}_[A-Z]{2}(\.[A-Za-z0-9-]+)?(@[A-Za-z0-9]+)?$"#

    /// Where macOS keeps the locales `setlocale` can load.
    public static let systemLocaleDirectory = URL(fileURLWithPath: "/usr/share/locale", isDirectory: true)

    /// Whether `identifier` has the form of a POSIX locale name.
    ///
    /// Leading and trailing whitespace is ignored, matching ``normalized(_:)``.
    public static func isValid(_ identifier: String) -> Bool {
        normalized(identifier).range(of: pattern, options: .regularExpression) != nil
    }

    /// The identifier with surrounding whitespace removed.
    public static func normalized(_ identifier: String) -> String {
        identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether macOS has a locale by this name.
    ///
    /// Wine loads the locale with `setlocale`, which falls back to the C
    /// locale (US English in Windows) for a name macOS doesn't have, so a
    /// well-formed name can still have no effect.
    public static func isInstalled(_ identifier: String, in directory: URL = systemLocaleDirectory) -> Bool {
        let name = normalized(identifier)
        guard isValid(name) else { return false }
        return FileManager.default.fileExists(atPath: directory.appending(path: name).path(percentEncoded: false))
    }

    /// The value for `LC_ALL`/`LANG`, or `nil` to leave the locale alone.
    ///
    /// A custom locale, when one is set, wins over the preset. One that is
    /// empty or malformed counts as Auto, so a half-typed value never reaches
    /// Wine. Auto is `nil` too.
    public static func resolve(preset: Locales, custom: String?) -> String? {
        if let custom {
            let name = normalized(custom)
            return isValid(name) ? name : nil
        }
        return preset == .auto || preset.rawValue.isEmpty ? nil : preset.rawValue
    }

    /// The locale for a diagnostics export: the list choice, the custom
    /// identifier when it is well-formed, and a placeholder otherwise, so
    /// whatever text was typed into the field never leaves the Mac.
    public static func diagnosticValue(preset: Locales, custom: String?) -> String {
        guard let custom else { return "\(preset)" }
        let name = normalized(custom)
        return isValid(name) ? name : "custom (not a valid locale)"
    }

    /// The name to show for the locale a program or bottle uses.
    public static func displayName(preset: Locales, custom: String?) -> String {
        if let custom {
            let name = normalized(custom)
            return isValid(name) ? name : Locales.auto.pretty()
        }
        return preset.pretty()
    }
}

/// A Locale Override as the pair the settings store: the list choice and the
/// custom identifier. Changing both through this value is one write to the
/// settings, so a save never lands with only one of them changed.
public struct LocaleOverride: Equatable, Sendable {
    /// The list choice; Auto while ``custom`` is set.
    public var preset: Locales
    /// The typed identifier, or `nil` when the list choice applies.
    public var custom: String?

    public init(preset: Locales, custom: String?) {
        self.preset = preset
        self.custom = custom
    }
}
