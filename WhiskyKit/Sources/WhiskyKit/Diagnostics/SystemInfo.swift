//
//  SystemInfo.swift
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
import Metal
import SemanticVersion

/// The app, engine and Mac a report comes from, in one place.
///
/// The stability report, the diagnostic export and Report a Problem all read
/// it, so a bug report says the same thing whichever of them produced it.
/// Labels stay English: they end up in GitHub issues the maintainer reads.
public struct SystemInfo: Equatable, Sendable {
    /// The app's marketing version, such as `3.10.4`. Empty when the process
    /// has no app bundle to read (a test runner).
    public var appVersion: String
    /// The app's build number, such as `52`. Empty when unknown.
    public var appBuild: String
    /// The installed engine, with the beta tag when a beta is installed
    /// (`4.8.10-beta.1`), otherwise `major.minor.patch`. `nil` when no engine
    /// is installed.
    public var engineVersion: String?
    /// Whether ``engineVersion`` names a beta build.
    public var engineIsBeta: Bool
    /// The DXVK version the engine bundles, if it records one.
    public var dxvkVersion: String?
    /// The DXMT version the engine bundles, if it records one.
    public var dxmtVersion: String?
    /// The macOS version, such as `15.2.0`.
    public var macOSVersion: String
    /// Whether the Mac is Apple Silicon, whatever slice is running.
    public var isAppleSilicon: Bool
    /// The Mac's model identifier from `hw.model`, such as `Mac15,6`.
    public var macModel: String?
    /// The CPU's name from `machdep.cpu.brand_string`, such as `Apple M3 Pro`.
    public var chip: String?
    /// Installed memory in whole gigabytes.
    public var memoryGB: Int
    /// The default Metal device's name, such as `AMD Radeon Pro 5500M`.
    public var gpu: String?

    public init(
        appVersion: String,
        appBuild: String,
        engineVersion: String?,
        engineIsBeta: Bool,
        dxvkVersion: String?,
        dxmtVersion: String?,
        macOSVersion: String,
        isAppleSilicon: Bool,
        macModel: String?,
        chip: String?,
        memoryGB: Int,
        gpu: String?
    ) {
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.engineVersion = engineVersion
        self.engineIsBeta = engineIsBeta
        self.dxvkVersion = dxvkVersion
        self.dxmtVersion = dxmtVersion
        self.macOSVersion = macOSVersion
        self.isAppleSilicon = isAppleSilicon
        self.macModel = macModel
        self.chip = chip
        self.memoryGB = memoryGB
        self.gpu = gpu
    }

    // MARK: - Reading the current system

    /// The system this process runs on.
    ///
    /// Reads the engine's version plist and beta record from disk, so call it
    /// when a report is built rather than caching it across an engine switch.
    ///
    /// - Parameter bundle: The bundle whose version is the app's. Defaults to
    ///   the main bundle.
    public static func current(bundle: Bundle = .main) -> SystemInfo {
        let info = WhiskyWineInstaller.whiskyWineInfo()
        let beta = BetaEngine.installedBeta()
        let gpu: String? = MTLCreateSystemDefaultDevice()?.name
        return SystemInfo(
            appVersion: bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            appBuild: bundle.infoDictionary?["CFBundleVersion"] as? String ?? "",
            engineVersion: engineVersionString(installed: info?.version, beta: beta),
            engineIsBeta: info != nil && beta != nil,
            dxvkVersion: info?.dxvkVersion,
            dxmtVersion: info?.dxmtVersion,
            macOSVersion: MacOSVersion.current.description,
            isAppleSilicon: HostArchitecture.isAppleSilicon,
            macModel: sysctlString("hw.model"),
            chip: sysctlString("machdep.cpu.brand_string"),
            memoryGB: gigabytes(ProcessInfo.processInfo.physicalMemory),
            gpu: gpu
        )
    }

    /// The engine version to report.
    ///
    /// Engine plists stamp only `major.minor.patch`, so a beta reads the same
    /// as the stable build it is a candidate for. The beta record keeps the
    /// full tag, and that is what a report needs to say.
    ///
    /// - Returns: The beta's version (`4.8.10-beta.1`) when a beta is
    ///   installed, otherwise `major.minor.patch`, or `nil` with no engine.
    static func engineVersionString(installed: SemanticVersion?, beta: InstalledBetaRecord?) -> String? {
        guard let installed else { return nil }
        if let beta {
            if let version = beta.version {
                return String(version)
            }
            return beta.tag.hasPrefix("v") ? String(beta.tag.dropFirst()) : beta.tag
        }
        return "\(installed.major).\(installed.minor).\(installed.patch)"
    }

    /// A string-valued sysctl, or `nil` when the name is unknown or empty.
    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        guard let value = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty
        else { return nil }
        return value
    }

    /// Bytes as whole gigabytes, rounded to the nearest one.
    static func gigabytes(_ bytes: UInt64) -> Int {
        Int((Double(bytes) / 1_073_741_824).rounded())
    }

    // MARK: - Formatting

    /// `3.10.4 (52)`, or just the version when the build is unknown.
    public var appVersionDescription: String {
        guard !appVersion.isEmpty else { return "unknown" }
        return appBuild.isEmpty ? appVersion : "\(appVersion) (\(appBuild))"
    }

    /// `4.8.10-beta.1 (beta)`, `4.8.7`, or `not installed`.
    public var engineDescription: String {
        guard let engineVersion else { return "not installed" }
        return engineIsBeta ? "\(engineVersion) (beta)" : engineVersion
    }

    /// `Apple Silicon (arm64)` or `Intel (x86_64)`.
    public var architectureDescription: String {
        isAppleSilicon ? "Apple Silicon (arm64)" : "Intel (x86_64)"
    }

    /// The Mac in one line: `Mac15,6, Apple M3 Pro, 18 GB`.
    public var macDescription: String {
        [macModel, chip, "\(memoryGB) GB"].compactMap(\.self).joined(separator: ", ")
    }

    /// Label and value pairs in report order. Values that are unknown are
    /// left out rather than printed as blanks.
    public var fields: [(label: String, value: String)] {
        var fields: [(String, String)] = [
            ("Whisky", appVersionDescription),
            ("Engine", engineDescription)
        ]
        if let dxvkVersion {
            fields.append(("DXVK", dxvkVersion))
        }
        if let dxmtVersion {
            fields.append(("DXMT", dxmtVersion))
        }
        fields.append(("macOS", macOSVersion))
        fields.append(("Architecture", architectureDescription))
        if let macModel {
            fields.append(("Mac", macModel))
        }
        if let chip {
            fields.append(("Chip", chip))
        }
        fields.append(("Memory", "\(memoryGB) GB"))
        if let gpu, gpu != chip {
            fields.append(("GPU", gpu))
        }
        return fields
    }

    /// The fields as a Markdown bullet list, one `- **Label:** value` per line.
    public var markdownList: String {
        fields.map { "- **\($0.label):** \($0.value)\n" }.joined()
    }

    /// The fields as a JSON-ready dictionary with camel-case keys.
    public var dictionary: [String: String] {
        var info: [String: String] = [
            "whiskyVersion": appVersion,
            "whiskyBuild": appBuild,
            "macOS": macOSVersion,
            "architecture": isAppleSilicon ? "arm64" : "x86_64",
            "memoryGB": "\(memoryGB)"
        ]
        info["whiskyWineVersion"] = engineVersion
        info["engineIsBeta"] = engineVersion == nil ? nil : "\(engineIsBeta)"
        info["dxvkVersion"] = dxvkVersion
        info["dxmtVersion"] = dxmtVersion
        info["macModel"] = macModel
        info["chip"] = chip
        info["gpu"] = gpu
        return info
    }
}
