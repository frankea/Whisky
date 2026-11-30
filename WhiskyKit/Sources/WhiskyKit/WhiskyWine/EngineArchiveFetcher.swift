//
//  EngineArchiveFetcher.swift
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

/// Why ``EngineArchiveFetcher/fetch(sources:expectedSHA256:to:onEvent:progress:)`` gave up.
/// Each case names the last source tried.
public enum EngineArchiveFetchError: Error {
    /// The last source failed to download.
    case download(underlying: Error, source: EngineDownloadSource)
    /// The last source's archive didn't match the expected digest. The file is
    /// left at the destination so the caller can inspect it before discarding it.
    case verification(detail: String, source: EngineDownloadSource)
}

/// Downloads the engine archive from a list of sources, moving to the next
/// one when a source fails or serves an archive that doesn't verify.
///
/// With a known digest, bytes already fetched carry over from one source to
/// the next (the partial is keyed by the digest, not the URL), and the finished
/// archive is checked against the digest before it is accepted, so it doesn't
/// matter which servers the bytes came from. Without one there is a single
/// source and nothing is checked, as before mirrors existed.
public struct EngineArchiveFetcher: Sendable {
    let downloader: ResumableDownloader

    public init(downloader: ResumableDownloader) {
        self.downloader = downloader
    }

    /// Fetches the archive to `destination`.
    ///
    /// - Returns: The source the accepted archive came from.
    /// - Throws: `CancellationError` when cancelled, otherwise
    ///   ``EngineArchiveFetchError`` for the last source tried.
    public func fetch(
        sources: [EngineDownloadSource],
        expectedSHA256: String?,
        to destination: URL,
        onEvent: @escaping @Sendable (String) -> Void = { _ in },
        progress: @escaping @Sendable (ResumableDownloadProgress) -> Void = { _ in }
    ) async throws -> EngineDownloadSource {
        precondition(!sources.isEmpty, "EngineArchiveFetcher needs at least one source")
        let resumeIdentity = expectedSHA256.map { "sha256:\($0)" }

        for (index, source) in sources.enumerated() {
            let isLast = index == sources.count - 1
            let host = source.url.host() ?? "unknown host"
            onEvent("Downloading from \(source.kind.rawValue) (\(host)), source \(index + 1) of \(sources.count)")
            // Bytes an earlier source left behind, which this source resumes from.
            let inheritsBytes = index > 0 && Self.hasPartial(at: destination)
            let attempt = Attempt(
                downloader: downloader, source: source, destination: destination,
                resumeIdentity: resumeIdentity, expectedSHA256: expectedSHA256,
                onEvent: onEvent, progress: progress
            )
            var failure: String?
            do {
                failure = try await attempt.run()
                if failure != nil, inheritsBytes {
                    // The inherited bytes may be what's wrong. Give this source one clean try.
                    onEvent("Archive failed its integrity check after resuming another source's bytes;"
                        + " downloading it from \(host) from the start")
                    ResumableDownloader.discardArtifacts(at: destination)
                    failure = try await attempt.run()
                }
            } catch {
                try Task.checkCancellation()
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    throw CancellationError()
                }
                if isLast {
                    throw EngineArchiveFetchError.download(underlying: error, source: source)
                }
                onEvent("Download from \(host) failed (\(error.localizedDescription)); trying the next source")
                continue
            }

            guard let failure else { return source }
            if isLast {
                throw EngineArchiveFetchError.verification(detail: failure, source: source)
            }
            onEvent("Archive from \(host) failed its integrity check (\(failure)); trying the next source")
            // Start the next source clean: these bytes are not the archive.
            ResumableDownloader.discardArtifacts(at: destination)
        }
        preconditionFailure("unreachable: the last source always returns or throws")
    }

    static func hasPartial(at destination: URL) -> Bool {
        let path = ResumableDownloader.partialURL(for: destination).path(percentEncoded: false)
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        return size > 0
    }

    /// One download from one source, then the check against the digest.
    private struct Attempt {
        let downloader: ResumableDownloader
        let source: EngineDownloadSource
        let destination: URL
        let resumeIdentity: String?
        let expectedSHA256: String?
        let onEvent: @Sendable (String) -> Void
        let progress: @Sendable (ResumableDownloadProgress) -> Void

        /// - Returns: `nil` when the archive is accepted, otherwise why it failed the check.
        func run() async throws -> String? {
            try await downloader.download(
                from: source.url,
                to: destination,
                resumeIdentity: resumeIdentity,
                onEvent: onEvent,
                progress: progress
            )
            // A retry or quit that lands now must not let the archive through to install.
            try Task.checkCancellation()
            guard let expectedSHA256 else { return nil }
            onEvent("Verifying runtime archive (SHA-256)")
            // Hashed off the caller's actor: the archive is hundreds of megabytes.
            let destination = destination
            let result = await Task.detached {
                WhiskyWineInstaller.integrityResult(forFileAt: destination, expectedSHA256: expectedSHA256)
            }.value
            try Task.checkCancellation()
            switch result {
            case .match:
                onEvent("Integrity check passed")
                return nil
            case let .mismatch(actual):
                return "expected \(expectedSHA256), got \(actual)"
            case .unreadable:
                return "expected \(expectedSHA256), archive unreadable"
            }
        }
    }
}
