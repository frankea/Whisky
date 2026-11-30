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
            do {
                try await downloader.download(
                    from: source.url,
                    to: destination,
                    resumeIdentity: resumeIdentity,
                    onEvent: onEvent,
                    progress: progress
                )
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

            guard let expectedSHA256 else { return source }
            onEvent("Verifying runtime archive (SHA-256)")
            // Hashed off the caller's actor: the archive is hundreds of megabytes.
            let result = await Task.detached {
                WhiskyWineInstaller.integrityResult(forFileAt: destination, expectedSHA256: expectedSHA256)
            }.value
            let detail: String
            switch result {
            case .match:
                onEvent("Integrity check passed")
                return source
            case let .mismatch(actual):
                detail = "expected \(expectedSHA256), got \(actual)"
            case .unreadable:
                detail = "expected \(expectedSHA256), archive unreadable"
            }
            if isLast {
                throw EngineArchiveFetchError.verification(detail: detail, source: source)
            }
            onEvent("Archive from \(host) failed its integrity check (\(detail)); trying the next source")
            // Start the next source clean: these bytes are not the archive.
            ResumableDownloader.discardArtifacts(at: destination)
        }
        preconditionFailure("unreachable: the last source always returns or throws")
    }
}
