//
//  Redactor.swift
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
import SystemConfiguration

/// Composable redaction pipeline for privacy-safe diagnostic exports.
///
/// Scrubs home directory paths and filters sensitive environment variable
/// keys before content is included in diagnostic reports or clipboard copies.
/// Follows the ``GPUDetection`` caseless-enum pattern.
///
/// ## Redaction Rules
///
/// - Home paths (`/Users/<username>`) are replaced with `/Users/<redacted>`
/// - Wine profile paths (`C:\users\<name>`, `drive_c/users/<name>`) lose the
///   account name, except the shared `crossover`, `Public` and `Shared` profiles
/// - Environment variable keys matching ``sensitiveKeyPatterns`` are removed
///   unless explicitly included
/// - Free text (launch arguments, log lines) has common secret shapes scrubbed
///   by ``redactSecrets(_:)``: `token=...` and `--password ...` forms,
///   `Bearer`/`Basic` credentials, URL user info, sensitive query parameters,
///   and JWTs. Best effort by nature; a secret with no recognizable shape
///   passes through, which is why the export UI says so.
/// - The Mac's computer name, local host name and the user's full name are
///   replaced by ``redactIdentity(_:)``, in any of the forms macOS derives
///   from them (`Adam's MacBook Pro`, `Adams-MacBook-Pro.local`).
public enum Redactor {
    /// Substrings that identify sensitive environment variable keys.
    ///
    /// Keys whose uppercased form contains any of these substrings
    /// are removed during environment redaction.
    public static let sensitiveKeyPatterns = ["TOKEN", "KEY", "SECRET", "PASSWORD", "AUTH"]

    /// Replaces user-profile paths with a redacted placeholder.
    ///
    /// Detects the actual home directory at runtime and replaces all occurrences
    /// of it with `/Users/<redacted>`. Wine logs also name the account inside
    /// the bottle, so `C:\users\<name>` (any drive letter, either slash) and
    /// `drive_c/users/<name>` lose the name too. The shared profiles
    /// (`crossover`, `Public`, `Shared`) carry no personal data and stay
    /// visible, so a support log still shows which profile was in use.
    ///
    /// - Parameter text: The text to redact.
    /// - Returns: The text with home paths replaced.
    public static func redactHomePaths(_ text: String) -> String {
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        // Remove trailing slash if present for consistent matching
        let normalizedHome = homePath.hasSuffix("/") ? String(homePath.dropLast()) : homePath
        var result = text
        if !normalizedHome.isEmpty {
            result = result.replacingOccurrences(of: normalizedHome, with: "/Users/<redacted>")
        }
        for pattern in profilePathPatterns {
            result = result.replacingOccurrences(
                of: pattern, with: "$1<redacted>", options: [.regularExpression, .caseInsensitive]
            )
        }
        return result
    }

    /// Keeps the profiles that are the same on every machine readable. The name
    /// has to end there, so `Publicity` is still redacted.
    private static let sharedProfileLookahead = #"(?!(?:crossover|public|shared)(?:[\\/\s"'<>;,:)\]|]|$))"#

    /// One path component: anything up to a separator, whitespace, quote, angle
    /// bracket, or the punctuation that ends a path in a list or parentheses.
    /// Windows does not allow `; , : ] |` in an account name, and a `)` there
    /// almost always closes a parenthesised path.
    private static let profileName = #"[^\\/\s"'<>;,:)\]|]+"#

    /// Windows-side profile paths that Wine prints in its logs.
    private static let profilePathPatterns: [String] = [
        // C:\users\name, Z:/Users/name
        #"\b([a-z]:[\\/]+users[\\/]+)"# + sharedProfileLookahead + profileName,
        // .../drive_c/users/name
        #"(drive_c[\\/]+users[\\/]+)"# + sharedProfileLookahead + profileName
    ]

    /// Redacts an environment variable dictionary for safe export.
    ///
    /// By default (when `includeSensitive` is `false`):
    /// - Home paths in values are replaced with `/Users/<redacted>`
    /// - Keys matching ``sensitiveKeyPatterns`` (case-insensitive contains) are removed
    ///
    /// When `includeSensitive` is `true`:
    /// - Home paths in values are still redacted
    /// - Sensitive keys are kept (not removed)
    ///
    /// - Parameters:
    ///   - env: The environment dictionary to redact.
    ///   - includeSensitive: When `true`, keeps sensitive keys. Defaults to `false`.
    /// - Returns: The redacted environment dictionary.
    public static func redactEnvironment(
        _ env: [String: String],
        includeSensitive: Bool = false
    ) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in env {
            if !includeSensitive, isSensitiveKey(key) {
                continue
            }
            result[key] = redactIdentity(redactHomePaths(value))
        }
        return result
    }

    /// Redacts home directory paths and common secret shapes throughout free
    /// text such as a log or a launch argument string.
    ///
    /// - Parameter text: The text to redact.
    /// - Returns: The text with home paths and recognizable secrets replaced.
    public static func redactLogText(_ text: String) -> String {
        redactIdentity(redactSecrets(redactHomePaths(text)))
    }

    // MARK: - Machine and user names

    /// Names shorter than this are left alone, so a one- or two-letter name
    /// can't turn every matching word in a log into `<redacted>`.
    public static let minimumIdentityLength = 3

    /// The names that identify this Mac and its user, in every form
    /// ``identityVariants(of:)`` derives, longest first. Read once: none of
    /// them changes while the app runs often enough to matter, and the
    /// lookups are not free.
    static let machineIdentities: [String] = identityVariants(of: currentIdentityNames())

    /// Replaces the Mac's computer name, host name and the user's full name
    /// with `<redacted>`.
    ///
    /// These turn up in Wine logs (`Adams-MacBook-Pro.local`), in crash
    /// reports, and in paths outside the home folder. Matching ignores case
    /// and needs the name to stand on its own, so a name that is part of a
    /// longer word is not touched.
    ///
    /// - Parameter text: The text to redact.
    /// - Returns: The text with this Mac's identifying names replaced.
    public static func redactIdentity(_ text: String) -> String {
        redact(names: machineIdentities, in: text)
    }

    /// Replaces each of `names` that stands on its own in `text` with
    /// `<redacted>`, longest first, ignoring case. Names shorter than
    /// `minimumLength` are skipped.
    ///
    /// - Parameters:
    ///   - names: The exact strings to remove, such as a bottle name.
    ///   - text: The text to redact.
    ///   - placeholder: What replaces each match.
    ///   - minimumLength: The shortest name that is replaced. Defaults to
    ///     ``minimumIdentityLength`` for names found automatically; a name the
    ///     reporter chose to leave out is honored at any length by passing 1.
    /// - Returns: The redacted text.
    public static func redact(
        names: [String],
        in text: String,
        placeholder: String = "<redacted>",
        minimumLength: Int = minimumIdentityLength
    ) -> String {
        let candidates = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { $0.count >= max(minimumLength, 1) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        guard !candidates.isEmpty, !text.isEmpty else { return text }
        var result = text
        let template = NSRegularExpression.escapedTemplate(for: placeholder)
        for name in candidates {
            // Letters or digits on either side mean the name is part of a longer word.
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: name)
                + "(?![\\p{L}\\p{N}])"
            result = result.replacingOccurrences(
                of: pattern, with: template, options: [.regularExpression, .caseInsensitive]
            )
        }
        return result
    }

    /// Every form macOS and Wine write a name in.
    ///
    /// For `Adam’s MacBook Pro` that is the name with either apostrophe, the
    /// local host name macOS derives from it (`Adams-MacBook-Pro`), and that
    /// with `.local`. A host name given with `.local` also yields the bare
    /// name. Names shorter than ``minimumIdentityLength`` are dropped.
    ///
    /// - Parameter names: The computer name, host names and full name.
    /// - Returns: The distinct variants, longest first.
    static func identityVariants(of names: [String]) -> [String] {
        var variants = Set<String>()
        for raw in names {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.count >= minimumIdentityLength else { continue }
            var forms: Set<String> = [name]
            forms.insert(name.replacingOccurrences(of: "\u{2019}", with: "'"))
            forms.insert(name.replacingOccurrences(of: "'", with: "\u{2019}"))
            // The local host name macOS derives: apostrophes dropped, runs of
            // anything else that isn't a letter or digit become one dash.
            let dashed = name
                .replacingOccurrences(of: "['\u{2019}]", with: "", options: .regularExpression)
                .replacingOccurrences(of: "[^\\p{L}\\p{N}.]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            forms.insert(dashed)
            for form in forms {
                let bare = form.lowercased().hasSuffix(".local") ? String(form.dropLast(".local".count)) : form
                variants.insert(bare)
                variants.insert(bare + ".local")
            }
        }
        return variants
            .filter { $0.count >= minimumIdentityLength && !genericHostNames.contains($0.lowercased()) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    }

    /// Host names that say nothing about the Mac. A Mac with no name set
    /// reports `localhost`, and redacting that would mangle every log line
    /// about a local connection.
    static let genericHostNames: Set<String> = ["localhost", "localhost.local", "localdomain"]

    /// The computer name, local host name, BSD host name and the user's full
    /// name, as this Mac reports them.
    ///
    /// `gethostname(3)` stands in for `ProcessInfo.hostName`, which can
    /// stall on a DNS lookup; on a Mac they name the same host.
    static func currentIdentityNames() -> [String] {
        var names: [String] = []
        if let computerName = SCDynamicStoreCopyComputerName(nil, nil) as String? {
            names.append(computerName)
        }
        if let localHostName = SCDynamicStoreCopyLocalHostName(nil) as String? {
            names.append(localHostName)
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        if gethostname(&buffer, buffer.count - 1) == 0 {
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            if let hostName = String(bytes: bytes, encoding: .utf8) {
                names.append(hostName)
            }
        }
        names.append(NSFullUserName())
        return names
    }

    /// Replaces the value of anything that looks like a credential with
    /// `<redacted>`, leaving the key or flag in place so the line still reads.
    ///
    /// Shapes covered, in order:
    /// 1. `name=value`, `name: value` and JSON's `"name": "value"` where the name ends in a sensitive
    ///    word (token, secret, password, passwd, pwd, pass, auth, credential,
    ///    api key, access key, private key, key)
    /// 2. `--name value` and `-name value` flags with the same names
    /// 3. `Bearer <token>` and `Basic <base64>`
    /// 4. `scheme://user:pass@host` user info
    /// 5. `?name=value` query parameters with the same names, plus `sig`
    /// 6. JWTs (three base64url segments starting with `eyJ`)
    /// 7. PEM private key blocks (`-----BEGIN … PRIVATE KEY-----` to the
    ///    matching END line), on their own, applied first
    ///
    /// Prose is deliberately not matched: "auth failed" has no separator, so
    /// it stays. A key whose name merely contains a sensitive word
    /// ("keyboard") is not a match either; the word has to end the name.
    public static func redactSecrets(_ text: String) -> String {
        var result = text
        for (pattern, template) in secretPatterns {
            result = result.replacingOccurrences(
                of: pattern, with: template, options: [.regularExpression, .caseInsensitive]
            )
        }
        return result
    }

    private static let sensitiveWord =
        "(?:token|secret|password|passwd|pwd|pass|auth|credential|api[_-]?key|access[_-]?key|private[_-]?key|key)"

    /// Regex and replacement template pairs, applied in order.
    private static let secretPatterns: [(String, String)] = [
        // 0. Private key blocks wherever they appear, whatever surrounds them.
        ("-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\\s\\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----", "<redacted>"),
        // 1. name=value, name: value, name := value, and JSON's "name": value; the
        //    value runs to whitespace or a quote.
        (
            "\\b([\\w.-]*" + sensitiveWord + ")([\"']?\\s*(?::=|[:=])\\s*)"
                // In order: a quoted PEM block, which spans lines; a quoted value
                // up to its closing quote on the same line, escapes included; a
                // quote that never closes, to the end of its line; a bare value.
                // Only the PEM branch crosses lines, so an unclosed quote can't
                // swallow the key of a later assignment.
                + "([\"']\\s*-----BEGIN [A-Z0-9 ]+-----[\\s\\S]*?-----END [A-Z0-9 ]+-----\\s*[\"']"
                + "|\"(?:[^\"\\\\\\n]|\\\\.)*\"|'(?:[^'\\\\\\n]|\\\\.)*'|[\"'][^\\n]*|[^\\s\"'&]+)",
            "$1$2<redacted>"
        ),
        // 2. --name value / -name value
        ("(?<![\\w-])(--?[\\w-]*" + sensitiveWord + ")(\\s+)([^\\s\"'-][^\\s\"']*)", "$1$2<redacted>"),
        // 3. HTTP authorization credentials
        ("\\b(Bearer|Basic)(\\s+)[A-Za-z0-9._~+/=-]{8,}", "$1$2<redacted>"),
        // 4. URL user info
        ("([a-z][a-z0-9+.-]*://)[^/\\s:@]+(?::[^/\\s@]*)?@", "$1<redacted>@"),
        // 5. sensitive query parameters
        ("([?&][\\w-]*(?:" + sensitiveWord + "|sig|signature)=)([^&\\s\"']+)", "$1<redacted>"),
        // 6. JWTs
        ("\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}", "<redacted>")
    ]

    // MARK: - Private

    /// Checks whether an environment variable key matches any sensitive pattern.
    private static func isSensitiveKey(_ key: String) -> Bool {
        let upper = key.uppercased()
        return sensitiveKeyPatterns.contains { upper.contains($0) }
    }
}
