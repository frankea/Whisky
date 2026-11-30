//
//  EngineDownloadSources.swift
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

/// One place the engine archive can be downloaded from.
public struct EngineDownloadSource: Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// GitHub Releases, where every engine is published.
        case github
        /// A mirror named by the version feed.
        case mirror
    }

    public let url: URL
    public let kind: Kind

    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }
}

/// Decides where the engine archive downloads from, and in what order.
///
/// Engines are published on GitHub Releases. Downloads from there are slow
/// enough in mainland China that a large share of installs there fail, so the
/// version feed can name mirrors (its `mirrors` key) to fall back to.
///
/// A mirror is only ever used when the expected SHA-256 of the archive is
/// known. The digest comes from the version feed (or GitHub's asset digest for
/// a beta), never from the mirror, and the archive is checked against it before
/// install, so a mirror that serves different bytes is rejected and the next
/// source is tried. Without a digest there is nothing to check a mirror
/// against, so only GitHub is used.
public enum EngineDownloadSources {
    /// Mainland China time zones. Most Macs there use `Asia/Shanghai`; the
    /// others are legacy aliases or the far west.
    static let mainlandChinaTimeZones: Set<String> = [
        "Asia/Shanghai", "Asia/Chongqing", "Asia/Chungking", "Asia/Harbin", "Asia/Urumqi", "PRC"
    ]

    /// Whether this Mac looks like it is in mainland China, judged by its
    /// region setting or its time zone. Either one is enough: plenty of users
    /// there run an English system with the region left at its default.
    public static func prefersMirrors(
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> Bool {
        if locale.region?.identifier == "CN" {
            return true
        }
        return mainlandChinaTimeZones.contains(timeZone.identifier)
    }

    /// Expands one mirror template into a download URL.
    ///
    /// Templates may use `{url}` (the full GitHub download URL, for proxies
    /// that take one), `{tag}` (the release tag, such as `v4.8.7`) and
    /// `{version}` (the tag without its `v`). Only `https` results are allowed.
    ///
    /// - Returns: The mirror URL, or `nil` for a template that is malformed,
    ///   uses no placeholder, or doesn't produce an `https` URL.
    public static func expand(template: String, githubURL: URL, tag: String) -> URL? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let placeholders = ["{url}", "{tag}", "{version}"]
        guard placeholders.contains(where: trimmed.contains) else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let expanded = trimmed
            .replacingOccurrences(of: "{url}", with: githubURL.absoluteString)
            .replacingOccurrences(of: "{tag}", with: tag)
            .replacingOccurrences(of: "{version}", with: version)
        guard let url = URL(string: expanded),
              url.scheme?.lowercased() == "https",
              let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }

    /// The sources to try, in order.
    ///
    /// - Parameters:
    ///   - githubURL: The GitHub Releases download URL.
    ///   - tag: The release tag the archive belongs to.
    ///   - mirrorTemplates: The feed's `mirrors` entries.
    ///   - expectedSHA256: The archive's expected digest. Mirrors are dropped
    ///     when this is `nil`.
    ///   - preferMirrors: Try mirrors before GitHub (see ``prefersMirrors(locale:timeZone:)``).
    public static func ordered(
        githubURL: URL,
        tag: String,
        mirrorTemplates: [String],
        expectedSHA256: String?,
        preferMirrors: Bool
    ) -> [EngineDownloadSource] {
        let github = EngineDownloadSource(url: githubURL, kind: .github)
        guard expectedSHA256 != nil else { return [github] }

        var seen: Set<URL> = [githubURL]
        let mirrors = mirrorTemplates
            .compactMap { expand(template: $0, githubURL: githubURL, tag: tag) }
            .filter { seen.insert($0).inserted }
            .map { EngineDownloadSource(url: $0, kind: .mirror) }

        return preferMirrors ? mirrors + [github] : [github] + mirrors
    }

    /// The mirror templates the version feed names, for downloads that don't
    /// otherwise read the feed (an opt-in beta). Best effort: an unreachable or
    /// unreadable feed means no mirrors, never an error.
    public static func feedMirrorTemplates(
        session: URLSession = URLSession(configuration: .ephemeral)
    ) async -> [String] {
        guard let url = URL(string: DistributionConfig.versionPlistURL),
              let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse).map({ (200 ... 299).contains($0.statusCode) }) ?? false,
              let feed = try? PropertyListDecoder().decode(WhiskyWineVersion.self, from: data)
        else { return [] }
        return feed.mirrors ?? []
    }
}
