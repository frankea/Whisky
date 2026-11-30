//
//  EngineArchiveFetcherTests.swift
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

import CryptoKit
@testable import WhiskyKit
import XCTest

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func append(_ message: String) {
        lock.withLock { stored.append(message) }
    }

    var messages: [String] {
        lock.withLock { stored }
    }
}

final class EngineArchiveFetcherTests: XCTestCase {
    private var tempDir: URL!
    private var destination: URL!
    private let payload = Data((0 ..< 50_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    private var digest: String {
        SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }

    private let github = EngineDownloadSource(
        url: URL(string: "https://github.example/Libraries.tar.gz") ?? URL(fileURLWithPath: "/"), kind: .github
    )
    private let mirror = EngineDownloadSource(
        url: URL(string: "https://mirror.example/Libraries.tar.gz") ?? URL(fileURLWithPath: "/"), kind: .mirror
    )

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory.appending(path: "EngineArchiveFetcherTests-\(UUID())")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        destination = tempDir.appending(path: "Libraries.tar.gz")
        HTTPStubProtocol.reset()
    }

    override func tearDownWithError() throws {
        HTTPStubProtocol.reset()
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    private func makeFetcher() -> EngineArchiveFetcher {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HTTPStubProtocol.self]
        return EngineArchiveFetcher(downloader: ResumableDownloader(
            sessionConfiguration: config,
            retryPolicy: ResumableDownloadRetryPolicy(maxAttempts: 1, initialRetryDelay: 0, maxRetryDelay: 0)
        ))
    }

    /// Serves `body` with byte-range support, like a static file server.
    private static func serve(_ body: Data, request: URLRequest) -> HTTPStubProtocol.StubResponse {
        if let range = request.value(forHTTPHeaderField: "Range"),
           let offset = range.split(separator: "=").last?.split(separator: "-").first.flatMap({ Int($0) }) {
            let rest = body.subdata(in: offset ..< body.count)
            return HTTPStubProtocol.StubResponse(
                statusCode: 206,
                headers: [
                    "Content-Range": "bytes \(offset)-\(body.count - 1)/\(body.count)",
                    "Content-Length": "\(rest.count)"
                ],
                body: rest
            )
        }
        return HTTPStubProtocol.StubResponse(statusCode: 200, headers: ["Content-Length": "\(body.count)"], body: body)
    }

    func testFallsBackToMirrorWhenGithubFails() async throws {
        let payload = payload
        HTTPStubProtocol.handler = { request in
            request.url?.host() == "github.example"
                ? HTTPStubProtocol.StubResponse(statusCode: 404)
                : Self.serve(payload, request: request)
        }
        let source = try await makeFetcher().fetch(sources: [github, mirror], expectedSHA256: digest, to: destination)
        XCTAssertEqual(source, mirror)
        XCTAssertEqual(try Data(contentsOf: destination), payload)
    }

    func testRejectsTamperedMirrorAndMovesOn() async throws {
        let payload = payload
        var tampered = payload
        tampered[100] ^= 0xFF
        let bad = tampered
        HTTPStubProtocol.handler = { request in
            request.url?.host() == "mirror.example"
                ? Self.serve(bad, request: request)
                : Self.serve(payload, request: request)
        }
        let log = EventLog()
        let source = try await makeFetcher().fetch(
            sources: [mirror, github], expectedSHA256: digest, to: destination, onEvent: { log.append($0) }
        )
        XCTAssertEqual(source, github)
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertTrue(log.messages.contains { $0.contains("failed its integrity check") })
        // The rejected bytes were discarded, so GitHub served the whole file.
        let githubRequest = HTTPStubProtocol.requests.last { $0.url?.host() == "github.example" }
        XCTAssertNil(githubRequest?.value(forHTTPHeaderField: "Range"))
    }

    func testPartialCarriesOverToNextSource() async throws {
        let payload = payload
        HTTPStubProtocol.handler = { request in
            if request.url?.host() == "github.example" {
                var stub = Self.serve(payload, request: request)
                stub.deliverOnly = 20_000
                return stub
            }
            return Self.serve(payload, request: request)
        }
        let source = try await makeFetcher().fetch(sources: [github, mirror], expectedSHA256: digest, to: destination)
        XCTAssertEqual(source, mirror)
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        let mirrorRequest = HTTPStubProtocol.requests.first { $0.url?.host() == "mirror.example" }
        XCTAssertEqual(mirrorRequest?.value(forHTTPHeaderField: "Range"), "bytes=20000-")
    }

    func testBadInheritedBytesGetACleanRetry() async throws {
        let payload = payload
        var corrupted = payload
        corrupted[100] ^= 0xFF
        let bad = corrupted
        HTTPStubProtocol.handler = { request in
            if request.url?.host() == "mirror.example" {
                var stub = Self.serve(bad, request: request)
                stub.deliverOnly = 20_000
                return stub
            }
            return Self.serve(payload, request: request)
        }
        let source = try await makeFetcher().fetch(sources: [mirror, github], expectedSHA256: digest, to: destination)
        XCTAssertEqual(source, github)
        XCTAssertEqual(try Data(contentsOf: destination), payload)
        let githubRequests = HTTPStubProtocol.requests.filter { $0.url?.host() == "github.example" }
        XCTAssertEqual(githubRequests.count, 2)
        XCTAssertEqual(githubRequests.first?.value(forHTTPHeaderField: "Range"), "bytes=20000-")
        XCTAssertNil(githubRequests.last?.value(forHTTPHeaderField: "Range"))
    }

    func testVerificationFailureOnLastSourceKeepsFile() async throws {
        let junk = Data("<html>blocked</html>".utf8)
        HTTPStubProtocol.handler = { request in Self.serve(junk, request: request) }
        do {
            _ = try await makeFetcher().fetch(sources: [github, mirror], expectedSHA256: digest, to: destination)
            XCTFail("expected a verification failure")
        } catch let EngineArchiveFetchError.verification(_, source) {
            XCTAssertEqual(source, mirror)
            XCTAssertEqual(try Data(contentsOf: destination), junk)
        }
    }

    func testDownloadFailureNamesLastSource() async throws {
        HTTPStubProtocol.handler = { _ in HTTPStubProtocol.StubResponse(statusCode: 403) }
        do {
            _ = try await makeFetcher().fetch(sources: [github, mirror], expectedSHA256: digest, to: destination)
            XCTFail("expected a download failure")
        } catch let EngineArchiveFetchError.download(underlying, source) {
            XCTAssertEqual(source, mirror)
            guard case ResumableDownloadError.httpStatus(403) = underlying else {
                return XCTFail("unexpected error \(underlying)")
            }
        }
    }

    func testCancelledFetchNeverReturnsAnArchive() async throws {
        let payload = payload
        HTTPStubProtocol.handler = { request in Self.serve(payload, request: request) }
        let fetcher = makeFetcher()
        let (github, digest) = (github, digest)
        let destination = try XCTUnwrap(destination)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fetcher.fetch(sources: [github], expectedSHA256: digest, to: destination)
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled fetch returned a source")
        } catch is CancellationError {}
    }

    func testWithoutDigestAcceptsSingleSourceUnchecked() async throws {
        let payload = payload
        HTTPStubProtocol.handler = { request in Self.serve(payload, request: request) }
        let source = try await makeFetcher().fetch(sources: [github], expectedSHA256: nil, to: destination)
        XCTAssertEqual(source, github)
        XCTAssertEqual(try Data(contentsOf: destination), payload)
    }
}
