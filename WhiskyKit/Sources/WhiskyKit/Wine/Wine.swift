// swiftlint:disable file_length
//
//  Wine.swift
//  Whisky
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
import os.log

private let logger = Logger(subsystem: Bundle.whiskyBundleIdentifier, category: "Wine")

// swiftlint:disable type_body_length

/// The core interface for interacting with Wine on macOS.
///
/// The `Wine` class provides static methods for executing Wine processes, running Windows programs,
/// and managing Wine-related operations within a ``Bottle``. It handles environment configuration,
/// process management, and output streaming.
///
/// ## Overview
///
/// Wine is a compatibility layer that allows Windows applications to run on macOS. This class
/// abstracts the complexity of Wine process management and provides a Swift-friendly API.
///
/// ## Running Programs
///
/// To run a Windows executable:
///
/// ```swift
/// @MainActor
/// func launchGame(at url: URL, in bottle: Bottle) async throws {
///     try await Wine.runProgram(at: url, bottle: bottle)
/// }
/// ```
///
/// ## Wine Commands
///
/// Execute arbitrary Wine commands:
///
/// ```swift
/// @MainActor
/// func getWineVersion() async throws -> String {
///     return try await Wine.wineVersion()
/// }
/// ```
///
/// ## Thread Safety
///
/// Most public methods require `@MainActor` context because they interact with ``Bottle``
/// which is main-actor isolated.
///
/// ## Topics
///
/// ### Running Programs
/// - ``runProgram(at:args:bottle:environment:)``
/// - ``runWine(_:bottle:environment:)``
/// - ``runBatchFile(url:bottle:)``
///
/// ### Wine Processes
/// - ``runWineProcess(name:args:bottle:environment:)``
/// - ``runWineserverProcess(name:args:bottle:environment:)``
///
/// ### Utilities
/// - ``wineVersion()``
/// - ``killBottle(bottle:)``
/// - ``enableDXVK(bottle:)``
/// - ``generateRunCommand(at:bottle:args:environment:)``
/// - ``generateTerminalEnvironmentCommand(bottle:)``
public class Wine {
    /// URL to the installed DXVK folder containing Direct3D-to-Vulkan translation libraries.
    static let dxvkFolder: URL = WhiskyWineInstaller.libraryFolder.appending(path: "DXVK")
    /// URL to the installed DXMT payload containing Direct3D-11-to-Metal translation libraries.
    /// Absent on runtimes older than Wine Libraries 3.1.0.
    static let dxmtFolder: URL = WhiskyWineInstaller.libraryFolder.appending(path: "DXMT")
    /// The URL to the `wine64` binary executable.
    ///
    /// This is the main Wine binary used to execute Windows applications.
    /// The binary is located within the WhiskyWine installation directory.
    public static let wineBinary: URL = WhiskyWineInstaller.binFolder.appending(path: "wine64")
    /// URL to the `wineserver` binary for Wine server management.
    private static let wineserverBinary: URL = WhiskyWineInstaller.binFolder.appending(path: "wineserver")

    /// Run a process on a executable file given by the `executableURL`
    private static func runProcess(
        name: String? = nil, args: [String], environment: [String: String], executableURL: URL, directory: URL? = nil,
        fileHandle: FileHandle?
    ) throws -> AsyncStream<ProcessOutput> {
        let process = makeProcess(
            args: args, environment: environment, executableURL: executableURL, directory: directory
        )
        return try process.runStream(
            name: name ?? args.joined(separator: " "), fileHandle: fileHandle
        )
    }

    /// A process for the executable at `executableURL`, configured but not started.
    static func makeProcess(
        args: [String], environment: [String: String], executableURL: URL, directory: URL? = nil
    ) -> Process {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = args
        process.currentDirectoryURL = directory ?? executableURL.deletingLastPathComponent()
        process.environment = environment
        process.qualityOfService = .userInitiated
        return process
    }

    /// Run a `wine` process with the given arguments and environment variables returning a stream of output
    private static func runWineProcess(
        name: String? = nil, args: [String], environment: [String: String] = [:],
        fileHandle: FileHandle?
    ) throws -> AsyncStream<ProcessOutput> {
        try runProcess(
            name: name, args: args, environment: environment, executableURL: wineBinary,
            fileHandle: fileHandle
        )
    }

    /// Run a `wineserver` process with the given arguments and environment variables returning a stream of output
    private static func runWineserverProcess(
        name: String? = nil, args: [String], environment: [String: String] = [:],
        fileHandle: FileHandle?
    ) throws -> AsyncStream<ProcessOutput> {
        try runProcess(
            name: name, args: args, environment: environment, executableURL: wineserverBinary,
            fileHandle: fileHandle
        )
    }

    /// Runs a Wine process with the given arguments and returns a stream of output.
    ///
    /// This method executes the Wine binary with the specified arguments within the context
    /// of a bottle. The bottle's settings are used to configure the Wine environment.
    ///
    /// - Parameters:
    ///   - name: An optional descriptive name for the process, used in logging.
    ///   - args: The command-line arguments to pass to Wine.
    ///   - bottle: The ``Bottle`` context in which to run the process.
    ///   - environment: Additional environment variables to set for this process.
    /// - Returns: An `AsyncStream` of ``ProcessOutput`` containing stdout, stderr, and lifecycle events.
    /// - Throws: An error if the process cannot be started.
    @MainActor
    public static func runWineProcess(
        name: String? = nil, args: [String], bottle: Bottle, environment: [String: String] = [:]
    ) throws -> AsyncStream<ProcessOutput> {
        let fileHandle = try makeFileHandle()
        fileHandle.writeApplicationInfo()
        fileHandle.writeInfo(for: bottle)

        WineUserProfile.reconcile(bottleURL: bottle.url)
        let wineEnvironment = constructWineEnvironment(for: bottle, environment: environment)

        return try runProcess(
            name: name, args: args, environment: wineEnvironment, executableURL: wineBinary,
            fileHandle: fileHandle
        )
    }

    /// Runs a Wine server process with the given arguments and returns a stream of output.
    ///
    /// The Wine server manages shared resources and state for all Wine processes in a bottle.
    /// This method is typically used for administrative operations like killing all processes.
    ///
    /// - Parameters:
    ///   - name: An optional descriptive name for the process, used in logging.
    ///   - args: The command-line arguments to pass to wineserver.
    ///   - bottle: The ``Bottle`` context in which to run the server process.
    ///   - environment: Additional environment variables to set for this process.
    /// - Returns: An `AsyncStream` of ``ProcessOutput`` containing stdout, stderr, and lifecycle events.
    /// - Throws: An error if the process cannot be started.
    @MainActor
    public static func runWineserverProcess(
        name: String? = nil, args: [String], bottle: Bottle, environment: [String: String] = [:]
    ) throws -> AsyncStream<ProcessOutput> {
        let fileHandle = try makeFileHandle()
        fileHandle.writeApplicationInfo()
        fileHandle.writeInfo(for: bottle)

        let wineserverEnvironment = constructWineEnvironment(for: bottle, environment: environment)

        return try runProcess(
            name: name, args: args, environment: wineserverEnvironment, executableURL: wineserverBinary,
            fileHandle: fileHandle
        )
    }

    /// Result of a Wine program run, providing the exit code and log file URL
    /// for post-run diagnostics.
    public struct ProgramRunResult: Sendable {
        /// The exit code from the `wine start` process.
        public let exitCode: Int32
        /// URL to the log file created for this run.
        public let logFileURL: URL
        /// The UUID of the run log entry created for this run.
        ///
        /// Use this to correlate the run result with the run log history
        /// entry, e.g., to open the correct log entry in the console UI.
        public let runLogEntryId: UUID
        /// Completed once the session's output has closed: the log is then
        /// complete, the run log entry is marked finished, and every late
        /// output event has reached `onOutput`.
        ///
        /// A run returns when the `wine start` launcher exits, seconds after
        /// launch. The program it started, and the bottle's services, keep
        /// writing to the run's log until the bottle's session ends.
        public let outputCompletion: ProcessOutputCompletion
    }

    /// What a program launch runs once its bottle has been prepared for it.
    ///
    /// Returned by `prepareProgramLaunch`, and turned into a shell command by
    /// ``generateRunCommand(for:wineBinary:)``.
    struct PreparedLaunch: Equatable, Sendable {
        /// The environment `wine64` runs with.
        ///
        /// Holds no `WINEDLLOVERRIDES` unless the overrides are meant for a
        /// process this launch spawns: preparation moved the launch's own
        /// overrides into the prefix registry, where no child inherits them.
        let environment: [String: String]
        /// The arguments `wine64` runs with: `start /unix` and the program,
        /// preceded by `start explorer /desktop=...` for a program given its own
        /// virtual desktop or kept out of the bottle's.
        let arguments: [String]
    }

    /// Runs a Windows executable within a Wine bottle.
    ///
    /// This is the primary method for launching Windows applications. It prepares the bottle
    /// with `prepareProgramLaunch` and then executes the program using `wine start /unix`.
    ///
    /// - Note: If DXVK is enabled in the bottle's settings (`bottle.settings.dxvk`),
    ///   the DXVK libraries will be automatically installed into the bottle before
    ///   execution. This ensures Direct3D games use Vulkan translation for better
    ///   performance on macOS.
    ///
    /// ## Example
    ///
    /// ```swift
    /// @MainActor
    /// func launchGame() async throws {
    ///     let gameURL = bottle.url
    ///         .appendingPathComponent("drive_c")
    ///         .appendingPathComponent("Games")
    ///         .appendingPathComponent("MyGame.exe")
    ///
    ///     try await Wine.runProgram(at: gameURL, bottle: bottle)
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - url: The URL to the Windows executable (.exe) file.
    ///   - args: Optional command-line arguments to pass to the program.
    ///   - bottle: The ``Bottle`` in which to run the program.
    ///   - environment: Additional environment variables for this execution.
    ///   - programOverrides: Optional per-program setting overrides. `nil` fields inherit from bottle.
    ///   - programSettings: The program's settings, which carry its diagnostic `WINEDEBUG` preset.
    ///   - gameProfileEnvironment: Environment variables from the game's GameDB profile.
    ///   - overridesApplyToDescendants: Whether the DLL overrides belong to a process this
    ///     one spawns rather than to `url` itself, as when `steam.exe` launches a game.
    ///   - descendantExecutables: The executable names of what this launch starts, when the
    ///     overrides apply to descendants.
    ///   - descendantExecutableURLs: Where the executables of what this launch starts are, when
    ///     the overrides apply to descendants. A launcher carrying a DXMT plan places DXMT's
    ///     trio beside them, since its own `system32` keeps DXVK.
    ///   - ownSettingsExecutables: Executables among what this launch starts that keep their
    ///     own settings instead of the descendants' overrides, when those apply to descendants.
    ///   - descendantLaunchers: Launchers what this launch starts brings up on its own.
    ///   - onOutput: Receives the launch's output events as they arrive, starting with
    ///     ``ProcessOutput/started`` once the `wine64` process is running. ``ProcessOutput/terminated(_:)``
    ///     is not the last event: what the program and the bottle's processes write after the
    ///     launcher exits keeps arriving, after this method has returned, until the result's
    ///     `outputCompletion` completes.
    /// - Returns: The exit code and log file of the run.
    /// - Throws: An error if the program cannot be started or Wine encounters an error.
    @discardableResult
    @MainActor
    public static func runProgram(
        at url: URL, args: [String] = [], bottle: Bottle, environment: [String: String] = [:],
        programOverrides: ProgramOverrides? = nil, programSettings: ProgramSettings? = nil,
        gameProfileEnvironment: [String: String] = [:],
        overridesApplyToDescendants: Bool = false,
        descendantExecutables: [String] = [],
        descendantExecutableURLs: [URL] = [],
        ownSettingsExecutables: [URL] = [],
        descendantLaunchers: [LauncherType] = [],
        onOutput: (@MainActor (ProcessOutput) -> Void)? = nil
    ) async throws -> ProgramRunResult {
        let request = ProgramLaunchRequest(
            args: args, environment: environment,
            programOverrides: programOverrides, programSettings: programSettings,
            gameProfileEnvironment: gameProfileEnvironment,
            overridesApplyToDescendants: overridesApplyToDescendants,
            descendantExecutables: descendantExecutables,
            descendantExecutableURLs: descendantExecutableURLs,
            ownSettingsExecutables: ownSettingsExecutables,
            descendantLaunchers: descendantLaunchers
        )
        return try await runProgram(at: url, bottle: bottle, request: request, onOutput: onOutput)
    }

    /// Runs a program once `prepare` has prepared the bottle for it.
    ///
    /// The public entry point prepares from its parameters. ``Program`` passes
    /// its own preparation instead, the one whose result `WhiskyCmd run --command`
    /// prints, so a program's launches and its printed command apply the same
    /// settings.
    ///
    /// - Parameters:
    ///   - url: The URL to the Windows executable (.exe) file.
    ///   - bottle: The ``Bottle`` in which to run the program.
    ///   - programSettings: The program's settings, whose `WINEDEBUG` preset the run log records.
    ///   - onOutput: Receives the launch's output events as they arrive, including what
    ///     arrives after ``ProcessOutput/terminated(_:)``, until `outputCompletion` completes.
    ///   - prepare: Prepares the bottle for the launch and returns what the launch runs.
    /// - Returns: The exit code and log file of the run.
    /// - Throws: An error if the bottle cannot be prepared or the program cannot be started.
    @MainActor
    static func runProgram(
        at url: URL, bottle: Bottle, programSettings: ProgramSettings?,
        onOutput: (@MainActor (ProcessOutput) -> Void)?,
        prepare: @MainActor () async throws -> PreparedLaunch
    ) async throws -> ProgramRunResult {
        // Note: Launcher detection and fix application happen before this method
        // is called: in Program.launchWithUserMode for a program, and via
        // LauncherFixes.detectAndApply in the app's run-a-file paths
        // (FileOpenView, BottleActionBar).

        // Disable App Nap if requested, so macOS doesn't throttle Whisky while it
        // pumps the session's output: held until the output closes, not only
        // while the `wine start` launcher runs.
        let activity = LaunchActivity(bottle: bottle)
        var sessionHoldsActivity = false
        defer {
            if !sessionHoldsActivity {
                activity.end()
            }
        }

        let launch = try await prepare()

        // Opened after preparation, not before: the registry imports during
        // preparation open logs of their own, and this way the program's log
        // stays the newest in the folder, the one people are asked to attach.
        let (fileHandle, logFileURL) = try makeFileHandleWithURL()
        fileHandle.writeApplicationInfo()
        fileHandle.writeInfo(for: bottle)

        let programName = url.lastPathComponent
        let runLogEntryId = recordRunStart(
            programName: programName, logFileURL: logFileURL, launch: launch,
            programSettings: programSettings, bottle: bottle
        )

        // As late as possible: the bridge holds the prefix open only for a short
        // grace window before standing down, so it wants the smallest gap it can
        // get between itself and the program it is bridging for.
        DiscordIntegration.shared.programLaunching(url, bottle: bottle)

        let session = ProgramSession(onOutput: onOutput)
        var exitCode: Int32 = 0
        let process = makeProcess(args: launch.arguments, environment: launch.environment, executableURL: wineBinary)
        for await output in try startTrackedProgram(
            process, name: programName, bottle: bottle, fileHandle: fileHandle,
            outputCompletion: session.pipeCompletion, lateOutput: session.lateOutput
        ) {
            onOutput?(output)
            if case let .terminated(code) = output {
                exitCode = code
            }
        }
        launcherDidExit(process, exitCode: exitCode)

        sessionHoldsActivity = true
        let completion = session.finish { [exitCode] in
            recordRunEnd(
                id: runLogEntryId, programName: programName, exitCode: exitCode,
                hasWineDebug: launch.environment.keys.contains("WINEDEBUG"), bottle: bottle
            )
            activity.end()
        }
        return ProgramRunResult(
            exitCode: exitCode, logFileURL: logFileURL, runLogEntryId: runLogEntryId, outputCompletion: completion
        )
    }

    /// Prepares a bottle to launch a program, without launching it.
    ///
    /// This is everything `runProgram` does before it starts the process: it
    /// adds the Noto CJK aliases once Source Han Sans is installed, resolves
    /// the effective graphics backend, deploys that backend's files into the
    /// prefix, builds the environment, and writes the launch's DLL overrides
    /// into the prefix registry. What it writes stays in the prefix, so running
    /// the returned arguments with the returned environment later, from a
    /// terminal, starts the program with the DLLs, fonts and settings a launch
    /// from Whisky gives it. What only happens while `runProgram` runs is not
    /// part of it: the log file and run log entry, the App Nap assertion, and
    /// the Discord bridge and presence.
    ///
    /// - Parameters:
    ///   - url: The URL to the Windows executable (.exe) file.
    ///   - args: Command-line arguments to pass to the program.
    ///   - bottle: The ``Bottle`` in which the program will run.
    ///   - environment: Additional environment variables for this execution.
    ///   - programOverrides: Optional per-program setting overrides. `nil` fields inherit from bottle.
    ///   - programSettings: The program's settings, which carry its diagnostic `WINEDEBUG` preset.
    ///   - gameProfileEnvironment: Environment variables from the game's GameDB profile.
    ///   - overridesApplyToDescendants: Whether the DLL overrides belong to a process this one
    ///     spawns. For a launcher they go to `descendantExecutables` and the environment keeps
    ///     none; otherwise they stay in the environment, since the registry can only scope
    ///     overrides to an executable whose name is known.
    ///   - descendantExecutables: The executable names of what this launch starts, when the
    ///     overrides apply to descendants. The overrides go into their `AppDefaults` entries,
    ///     replacing whatever an earlier launch or version left there.
    ///   - descendantExecutableURLs: Where those executables are. A launcher carrying a DXMT
    ///     plan keeps DXVK in `system32` for itself, so DXMT's trio goes beside each of them,
    ///     where Wine's loader finds it first; a later launch on another plan takes it back.
    ///   - ownSettingsExecutables: Executables among what this launch starts that keep their
    ///     own settings: each one the user has tuned gets an entry from its own overrides, as a
    ///     launch of it from the Programs tab writes, and the descendants' overrides skip it.
    ///   - descendantLaunchers: Launchers what this launch starts brings up on its own, such as
    ///     the Rockstar Games Launcher a Rockstar title starts inside the Steam session.
    ///   - recommendedBackend: What `.recommended` resolves to for the bottle's games.
    ///     Defaults to the resolver's answer for the installed runtime; tests pin it.
    ///   - builtinD3D12IsD3DMetal: Whether the runtime's builtin `d3d12` is D3DMetal's.
    ///     Defaults to whether the GPTK payload is deployed; tests pin it.
    ///   - overrideWriter: What writes the DLL overrides into the prefix registry. Tests pass a
    ///     recorder, so they can see what a launch writes without running Wine.
    ///   - importer: What imports the CJK font aliases the prefix is missing. Tests pass a
    ///     recorder here too.
    ///   - virtualDesktopQuery: Whether the bottle's registry turns its virtual desktop on.
    ///     Only asked for a program whose override turns the virtual desktop off. Tests pin it.
    ///   - dxvkFolder: The DXVK payload a launch on DXVK copies into the prefix. Defaults to
    ///     the installed one; tests pass their own, to see which files the prefix ends up with.
    ///   - dxmtFolder: The DXMT payload a launch on DXMT copies into the prefix and, for a
    ///     launcher carrying a DXMT plan or a game with copies already recorded, beside the
    ///     game's executables. Defaults to the installed one; tests pass their own.
    ///   - rockstarRuntime: Where a DXVK launch in a bottle with the Rockstar Games Launcher
    ///     reads Wine's own `d3d11` and `dxgi` for its swapped layout. Defaults to the
    ///     installed runtime and GPTK store; tests pass fixtures, or a runtime holding
    ///     nothing, so a Mac with GPTK deployed cannot swap a test bottle.
    /// - Returns: The environment and `wine64` arguments the launch runs with.
    /// - Throws: An error if a backend's files cannot be deployed or the DLL override import
    ///   cannot be started. A failed font alias import is only logged.
    @MainActor
    static func prepareProgramLaunch(
        at url: URL, args: [String] = [], bottle: Bottle, environment: [String: String] = [:],
        programOverrides: ProgramOverrides? = nil, programSettings: ProgramSettings? = nil,
        gameProfileEnvironment: [String: String] = [:],
        overridesApplyToDescendants: Bool = false,
        descendantExecutables: [String] = [],
        descendantExecutableURLs: [URL] = [],
        ownSettingsExecutables: [URL] = [],
        descendantLaunchers: [LauncherType] = [],
        recommendedBackend: GraphicsBackend = GraphicsBackendResolver.resolve(),
        builtinD3D12IsD3DMetal: Bool = GPTKImporter.isDeployed(),
        overrideWriter: DLLOverrideWriter = { try await syncDLLOverrides(bottle: $0, scopes: $1) },
        importer: RegistryImporter = { try await importRegistry(document: $0, bottle: $1) },
        virtualDesktopQuery: VirtualDesktopQuery = { try await isVirtualDesktopEnabled(bottle: $0) },
        dxvkFolder: URL = Wine.dxvkFolder,
        dxmtFolder: URL = Wine.dxmtFolder,
        rockstarRuntime: RockstarD3DRuntime = .installed
    ) async throws -> PreparedLaunch {
        // Font aliases first, before any setting is read: their import can take
        // a few seconds, and a setting changed during it would leave this launch
        // with one backend's files and another's environment. It must finish
        // before the program starts, since a process reads the aliases once, and
        // like every Wine process it reconciles the user profile before starting.
        await syncCJKFontReplacements(bottle: bottle, importer: importer)

        // The effective backend for this launch: a program-level override wins
        // over the bottle setting, and `.recommended` resolves to its concrete
        // backend. This decides which translation layer's files are deployed;
        // the matching WINEDLLOVERRIDES come from the environment layers.
        // `.recommended` resolves against what is being launched, not just the
        // machine: a launcher is steered to DXVK. Not when the overrides are a
        // descendant's, as with `steam.exe -applaunch`: steam.exe is only the
        // vehicle there and the plan is the game's, so the game resolves the way
        // the bottle's games do. Steered, every game started that way got DXVK's
        // set, `d3d12=` included (#276). The launcher keeps DXVK through its own
        // `AppDefaults` entry, written from the launcher's set. A Chromium front
        // end from the curated table (3DMark) is steered the same way, while
        // the benchmarks and games it starts keep the bottle's backend, and so
        // is an Electron or NW.js app found by its files (#372).
        let launcher = LauncherType.detect(from: url)
        let steering = overridesApplyToDescendants ? nil : DXVKSteering.inspect(executable: url)
        let effectiveBackendChoice = programOverrides?.graphicsBackend ?? bottle.settings.graphicsBackend
        let effectiveBackend = effectiveBackend(
            for: url, choice: effectiveBackendChoice, steering: steering, recommendedBackend: recommendedBackend
        )

        // The bottle composes its overrides from its own resolution, which does
        // not know what is being launched, so pin the decision here or a
        // steered launcher gets DXVK's files and none of its overrides.
        var programOverrides = programOverrides
        if effectiveBackendChoice == .recommended, effectiveBackend != recommendedBackend {
            var pinned = programOverrides ?? ProgramOverrides()
            pinned.graphicsBackend = effectiveBackend
            programOverrides = pinned
        }

        // The profile has to resolve under whichever name this runtime uses
        // before anything in the bottle starts, or the app boots into an empty one.
        WineUserProfile.reconcile(bottleURL: bottle.url)

        try prepareBackendPrefix(effectiveBackend, bottle: bottle, dxmtFolder: dxmtFolder)

        applyLaunchMetalFX(bottle, effectiveBackend, steered: steering != nil, games: recommendedBackend)

        let rockstarLayout = try deployLauncherAndGameLayers(
            bottle: bottle, effectiveBackend: effectiveBackend, programOverrides: programOverrides,
            launcherCarriesDescendantPlan: overridesApplyToDescendants && launcher != nil,
            gameExecutables: overridesApplyToDescendants ? descendantExecutableURLs : [url],
            steamGamesBackend: launcher == .steam ? recommendedBackend : nil,
            dxvkFolder: dxvkFolder, dxmtFolder: dxmtFolder, builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal,
            rockstar: RockstarD3DLaunch(
                url: url, launcher: launcher, descendantLaunchers: descendantLaunchers,
                recommendedBackend: recommendedBackend, payloadDeployed: builtinD3D12IsD3DMetal,
                runtime: rockstarRuntime
            )
        )

        var wineEnvironment = launchEnvironment(
            for: url, bottle: bottle, backend: effectiveBackend, environment: environment,
            programOverrides: programOverrides, programSettings: programSettings, callerProfile: gameProfileEnvironment,
            descendantExecutables: overridesApplyToDescendants ? descendantExecutables : nil,
            recommendedBackend: recommendedBackend, builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal
        )

        try await applyDLLOverrides(
            for: url, bottle: bottle,
            wineEnvironment: &wineEnvironment,
            applyToDescendants: overridesApplyToDescendants,
            descendantExecutables: descendantExecutables, descendantExecutableURLs: descendantExecutableURLs,
            ownSettingsExecutables: ownSettingsExecutables,
            descendantLaunchers: descendantLaunchers,
            recommendedBackend: recommendedBackend,
            builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal,
            rockstarLayout: rockstarLayout, launchesGame: launcher == nil && steering == nil,
            writer: overrideWriter
        )

        let arguments = await launchArguments(
            for: url, args: args, programOverrides: programOverrides, bottle: bottle, query: virtualDesktopQuery
        )
        return PreparedLaunch(environment: wineEnvironment, arguments: arguments)
    }

    /// The concrete backend a launch runs on: an explicit choice as is, and
    /// Recommended resolved for what is launched, which steers a launcher, a
    /// Chromium front end, or an Electron or NW.js app to DXVK. A steered pick
    /// is logged with its evidence.
    ///
    /// - Parameters:
    ///   - url: The executable being launched.
    ///   - choice: The program's backend override, else the bottle's backend.
    ///   - steering: Why `url` needs DXVK, when it does and its overrides are its own.
    ///   - recommendedBackend: What `.recommended` resolves to for the bottle's games.
    static func effectiveBackend(
        for url: URL, choice: GraphicsBackend, steering: DXVKSteering?, recommendedBackend: GraphicsBackend
    ) -> GraphicsBackend {
        guard choice == .recommended else { return choice }
        guard let steering else { return recommendedBackend }
        let executable = url.lastPathComponent
        let evidence = steering.evidence
        logger.info("Recommended -> DXVK for \(executable, privacy: .public) (\(evidence, privacy: .public))")
        return .dxvk
    }

    /// The environment a launch runs with: `constructWineEnvironment` with the
    /// game's stored GameDB profile, plus the executable DXMT's Metal capture
    /// needs named.
    ///
    /// - Parameters:
    ///   - url: The executable being launched.
    ///   - bottle: The bottle it runs in.
    ///   - backend: The launch's effective graphics backend.
    ///   - environment: The program's own environment variables.
    ///   - programOverrides: The program's setting overrides.
    ///   - programSettings: The program's settings.
    ///   - callerProfile: The caller's GameDB profile environment (a Steam launch
    ///     plan's), which wins over a profile stored in the bottle settings.
    ///   - descendantExecutables: The game's executables when the launch only
    ///     carries their plan, or `nil` when `url` is what renders.
    ///   - recommendedBackend: What `.recommended` resolves to for the bottle.
    ///   - builtinD3D12IsD3DMetal: Whether the runtime's builtin `d3d12` is D3DMetal's.
    @MainActor
    static func launchEnvironment(
        for url: URL, bottle: Bottle, backend: GraphicsBackend,
        environment: [String: String] = [:],
        programOverrides: ProgramOverrides? = nil, programSettings: ProgramSettings? = nil,
        callerProfile: [String: String] = [:],
        descendantExecutables: [String]? = nil,
        recommendedBackend: GraphicsBackend? = nil,
        builtinD3D12IsD3DMetal: Bool = GPTKImporter.isDeployed()
    ) -> [String: String] {
        // A game configuration applied before the game was in the bottle keeps
        // its variables in the bottle settings, scoped to the game's executables.
        // The caller's profile (a Steam launch plan) wins where both set one.
        let gameProfileEnvironment = bottle.settings.gameConfigProfile(launching: url, caller: callerProfile)

        // Program overrides flow through the programUser layer.
        var wineEnvironment = constructWineEnvironment(
            for: bottle, environment: environment, programOverrides: programOverrides,
            programSettings: programSettings, gameProfileEnvironment: gameProfileEnvironment,
            recommendedBackend: recommendedBackend, builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal
        )
        nameDXMTCaptureExecutable(
            in: &wineEnvironment, backend: backend, metalTrace: bottle.settings.metalTrace,
            url: url, descendantExecutables: descendantExecutables
        )
        return wineEnvironment
    }

    /// The `AppDefaults` entries for the executables a launch leaves on their
    /// own settings: each one with persisted overrides gets the set a launch
    /// of it from the Programs tab composes from them. One without any is left
    /// out, so the launch keeps off whatever entry it already has.
    ///
    /// - Parameters:
    ///   - executables: The executables that keep their own settings.
    ///   - bottle: The bottle they run in.
    ///   - recommendedBackend: What `.recommended` resolves to for the bottle.
    ///   - builtinD3D12IsD3DMetal: Whether the runtime's builtin `d3d12` is D3DMetal's.
    /// - Returns: Each tuned executable's name and DLL overrides, in the order given.
    @MainActor
    static func ownSettingsDLLOverrides(
        for executables: [URL], bottle: Bottle,
        recommendedBackend: GraphicsBackend?, builtinD3D12IsD3DMetal: Bool
    ) -> [(executable: String, overrides: String)] {
        executables.compactMap { url in
            guard let own = Program.persistedOverrides(for: url, bottleURL: bottle.url) else { return nil }
            let environment = constructWineEnvironment(
                for: bottle, programOverrides: own,
                recommendedBackend: recommendedBackend, builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal
            )
            return (url.lastPathComponent, environment["WINEDLLOVERRIDES"] ?? "")
        }
    }

    /// Names the executable for DXMT's Metal capture, which DXMT ignores the
    /// capture switch without.
    ///
    /// Only when the launch runs on DXMT with Metal trace on, and never over a
    /// value the user set in the program's environment.
    static func nameDXMTCaptureExecutable(
        in environment: inout [String: String], backend: GraphicsBackend, metalTrace: Bool,
        url: URL, descendantExecutables: [String]?
    ) {
        guard backend == .dxmt, metalTrace, environment["DXMT_CAPTURE_EXECUTABLE"] == nil,
              let executable = dxmtCaptureExecutable(for: url, descendantExecutables: descendantExecutables)
        else { return }
        environment["DXMT_CAPTURE_EXECUTABLE"] = executable
    }

    /// The name DXMT's `DXMT_CAPTURE_EXECUTABLE` has to hold for a launch's
    /// Metal capture to happen: the executable that renders, without `.exe`.
    ///
    /// DXMT captures only when the variable equals the name of the executable
    /// it is loaded into. On `steam.exe -applaunch` that is the game, not the
    /// launcher. The game's executables come from a scan of its install folder
    /// in no particular order, with a crash handler or uninstaller among them,
    /// so one is named only when it is the only candidate left once those are
    /// set aside; otherwise naming the wrong one would capture nothing, and
    /// nothing is named.
    ///
    /// Even then it reaches the game only when this `-applaunch` brings up
    /// the Steam client itself: a running client starts the game with its own
    /// environment. Metal trace under DXMT is dependable on a direct launch.
    ///
    /// - Parameters:
    ///   - url: The executable being launched.
    ///   - descendantExecutables: The game's executables when the launch only
    ///     carries their plan, or `nil` when `url` is what renders.
    /// - Returns: The name to set, or `nil` when no single executable is known.
    static func dxmtCaptureExecutable(for url: URL, descendantExecutables: [String]?) -> String? {
        let name: String?
        if let descendantExecutables {
            var seen = Set<String>()
            let candidates = descendantExecutables.filter {
                !$0.isEmpty && !isAuxiliaryExecutable($0) && seen.insert($0.lowercased()).inserted
            }
            name = candidates.count == 1 ? candidates.first : nil
        } else {
            name = url.lastPathComponent
        }
        guard let name, !name.isEmpty else { return nil }
        return name.lowercased().hasSuffix(".exe") ? String(name.dropLast(4)) : name
    }

    /// Whether an executable in a game's folder is one that never renders the
    /// game: a crash handler or reporter, an uninstaller, a redistributable or
    /// prerequisite setup, or a launcher.
    static func isAuxiliaryExecutable(_ name: String) -> Bool {
        let lowercased = name.lowercased()
        let markers = ["crashhandler", "crashreport", "redist", "prereq", "setup", "launcher", "cefsubprocess"]
        return lowercased.hasPrefix("unins") || markers.contains { lowercased.contains($0) }
    }

    /// The `wine64` arguments for a launch, honoring a program's virtual desktop override.
    ///
    /// `explorer /desktop=<name>` starts the program on the named desktop. A
    /// program set to On gets its own virtual desktop at its resolution. `root`
    /// is Wine's name for a desktop with no virtual desktop (Wine 9 and later),
    /// so a program set to Off runs outside the bottle's virtual desktop, even
    /// while the bottle is running; its child processes inherit that desktop.
    /// Off only takes the `root` route when the bottle's virtual desktop is on,
    /// so on a bottle without one the program launches exactly as it would with
    /// no override, on the same desktop as the bottle's other programs. Whether
    /// it is on comes from the registry, which is what Wine reads; the bottle's
    /// setting only mirrors it, and is only refreshed when its Display section
    /// is shown, so it is the fallback when the registry cannot be read.
    ///
    /// The explorer command is itself run through `start`: explorer stays up
    /// until the last program on its desktop quits, and `start` returns once it
    /// has started explorer, the way it returns once it has started a program.
    /// Run directly, the launch would last the whole session. `start /unix`
    /// stays inside the explorer command: explorer would otherwise start the
    /// program in Wine's working directory rather than the program's own folder.
    @MainActor
    private static func launchArguments(
        for url: URL, args: [String], programOverrides: ProgramOverrides?, bottle: Bottle,
        query virtualDesktopQuery: VirtualDesktopQuery
    ) async -> [String] {
        let start = ["start", "/unix", url.path(percentEncoded: false)] + args
        guard let overrides = programOverrides, let enabled = overrides.virtualDesktopEnabled else {
            return start
        }
        if enabled {
            let resolution = Self.resolveVirtualDesktopResolution(from: overrides)
            let desktopName = url.lastPathComponent.replacingOccurrences(of: " ", with: "_")
            return ["start", "explorer", "/desktop=\(desktopName),\(resolution)"] + start
        }
        let bottleHasVirtualDesktop = await (try? virtualDesktopQuery(bottle))
            ?? bottle.settings.virtualDesktopEnabled
        return bottleHasVirtualDesktop ? ["start", "explorer", "/desktop=root"] + start : start
    }

    /// Whether a bottle's virtual desktop is on: ``isVirtualDesktopEnabled(bottle:)``
    /// outside of tests.
    typealias VirtualDesktopQuery = @MainActor (_ bottle: Bottle) async throws -> Bool

    /// Resolves the virtual desktop resolution string from per-program overrides.
    ///
    /// Match Display reads the display the same way the bottle's Display
    /// section does (``ResolutionPreset/resolutionString(customWidth:customHeight:displaySize:)``).
    ///
    /// - Parameters:
    ///   - overrides: The program overrides containing display settings.
    ///   - displaySize: Reads the display size for Match Display. Defaults to the main display.
    /// - Returns: A resolution string like `"1920x1080"`.
    static func resolveVirtualDesktopResolution(
        from overrides: ProgramOverrides,
        displaySize: () -> (width: Int, height: Int)? = MainDisplay.pixelSize
    ) -> String {
        let fallback = ResolutionPreset.fallbackResolution
        return (overrides.resolutionPreset ?? .r1920x1080).resolutionString(
            customWidth: overrides.customResolutionWidth ?? fallback.width,
            customHeight: overrides.customResolutionHeight ?? fallback.height,
            displaySize: displaySize
        )
    }

    /// Generates a shell command string for running a Windows program.
    ///
    /// This method creates a complete shell command that can be copied to a terminal
    /// or used in scripts. It includes all necessary environment variables and properly
    /// escapes arguments to prevent shell injection.
    ///
    /// - Parameters:
    ///   - url: The URL to the Windows executable.
    ///   - bottle: The ``Bottle`` configuration to use.
    ///   - args: Additional arguments as a single string.
    ///   - environment: Custom environment variables.
    ///   - preEscaped: If true, args are already shell-escaped and won't be escaped again.
    ///     Use this when passing an array of arguments that were individually escaped.
    /// - Returns: A shell-safe command string ready for execution.
    @MainActor
    public static func generateRunCommand(
        at url: URL, bottle: Bottle, args: String, environment: [String: String], preEscaped: Bool = false
    ) -> String {
        // Escape args and environment values to prevent shell injection from user-editable settings
        let escapedArgs = preEscaped ? args : args.esc
        WineUserProfile.reconcile(bottleURL: bottle.url)
        let wineEnv = constructWineEnvironment(for: bottle, environment: environment)
        return shellCommand(
            "\(wineBinary.esc) start /unix \(url.esc) \(escapedArgs)", environment: wineEnv
        )
    }

    /// Generates the shell command for a launch that has already been prepared.
    ///
    /// Unlike ``generateRunCommand(at:bottle:args:environment:preEscaped:)``, which
    /// builds the environment from the bottle again, this prints the launch's
    /// environment and arguments exactly as they are, so the command runs the way
    /// the launch would have: without the `WINEDLLOVERRIDES` that preparation moved
    /// into the prefix registry. Leaving the variable out is not enough for that,
    /// since the command only adds to the environment of the shell it runs in, and
    /// that shell may export the bottle's overrides already (`WhiskyCmd shellenv`
    /// and Open in Terminal do). So unless the launch sets the variable itself,
    /// `wine64` runs through `env -u WINEDLLOVERRIDES`.
    ///
    /// - Parameters:
    ///   - launch: A launch from `prepareProgramLaunch`.
    ///   - wineBinary: The `wine64` the command runs. Tests substitute a stub.
    /// - Returns: A shell-safe command string ready for execution.
    static func generateRunCommand(for launch: PreparedLaunch, wineBinary: URL = Wine.wineBinary) -> String {
        var words = [wineBinary.path(percentEncoded: false)] + launch.arguments
        if launch.environment["WINEDLLOVERRIDES"] == nil {
            words = ["env", "-u", "WINEDLLOVERRIDES"] + words
        }
        return shellCommand(words.map(\.esc).joined(separator: " "), environment: launch.environment)
    }

    /// Prefixes `command` with an assignment for each environment variable.
    private static func shellCommand(_ command: String, environment: [String: String]) -> String {
        var wineCmd = command
        for envVar in environment {
            if isValidEnvKey(envVar.key) {
                // Keys are validated to be safe shell identifiers; values are escaped
                // Note: No quotes needed - .esc handles all shell metacharacter escaping
                wineCmd = "\(envVar.key)=\(envVar.value.esc) " + wineCmd
            } else {
                logger.debug("Skipping invalid environment key '\(envVar.key)' in generateRunCommand")
            }
        }

        return wineCmd
    }

    /// Generates shell commands to configure a terminal session for Wine development.
    ///
    /// The generated commands set up the PATH, create convenient aliases for Wine tools,
    /// and export all necessary environment variables for the given bottle. This is the
    /// text `WhiskyCmd shellenv` prints and Open in Terminal evaluates.
    ///
    /// ## Usage
    ///
    /// Evaluate the output in zsh, bash or fish to enable Wine commands:
    ///
    /// ```bash
    /// eval "$(WhiskyCmd shellenv MyBottle)"
    /// # Afterwards you can use:
    /// wine myprogram.exe
    /// winecfg
    /// regedit
    /// ```
    ///
    /// - Parameter bottle: The ``Bottle`` to configure the environment for.
    /// - Returns: A multi-line string of shell export commands and aliases.
    @MainActor
    public static func generateTerminalEnvironmentCommand(bottle: Bottle) -> String {
        generateTerminalEnvironmentCommand(
            binFolder: WhiskyWineInstaller.binFolder,
            environment: constructWineEnvironment(for: bottle)
        )
    }

    /// Renders the terminal environment for a Wine bin folder and a resolved environment.
    ///
    /// Every value, and the bin folder path, is quoted through ``ShellQuoting``, so nothing
    /// in it expands and `eval` sets each variable to exactly the string given here,
    /// control characters included. Apart from the constant `WINE` and alias lines,
    /// only the existing `$PATH` is left in double quotes, because it has to expand.
    /// Variables are emitted in key order so the output is stable from run to run.
    ///
    /// Split out of ``generateTerminalEnvironmentCommand(bottle:)`` so tests can point the
    /// bin folder at a path the installer never uses.
    static func generateTerminalEnvironmentCommand(binFolder: URL, environment: [String: String]) -> String {
        var cmd = """
        export PATH=\(ShellQuoting.quoted(binFolder.path)):\"$PATH\"
        export WINE=\"wine64\"
        alias wine=\"wine64\"
        alias winecfg=\"wine64 winecfg\"
        alias msiexec=\"wine64 msiexec\"
        alias regedit=\"wine64 regedit\"
        alias regsvr32=\"wine64 regsvr32\"
        alias wineboot=\"wine64 wineboot\"
        alias wineconsole=\"wine64 wineconsole\"
        alias winedbg=\"wine64 winedbg\"
        alias winefile=\"wine64 winefile\"
        alias winepath=\"wine64 winepath\"
        """

        for (key, value) in environment.sorted(by: { $0.key < $1.key }) {
            if isValidEnvKey(key) {
                // Keys are validated to be safe shell identifiers. Values are single-quoted,
                // not `.esc`-escaped: `.esc` targets bare words, and inside double quotes the
                // shell keeps most of its backslashes, so `d3d11=n,b;dxgi=n,b` came back as
                // `d3d11\=n,b\;dxgi\=n,b`.
                cmd += "\nexport \(ShellQuoting.assignment(key, value))"
            } else {
                logger.debug("Skipping invalid environment key '\(key)' in generateTerminalEnvironmentCommand")
            }
        }

        return cmd
    }

    /// Run a `wineserver` command with the given arguments and return the output result
    @MainActor
    private static func runWineserver(_ args: [String], bottle: Bottle) async throws -> String {
        var result: [ProcessOutput] = []

        for await output in try Self.runWineserverProcess(args: args, bottle: bottle, environment: [:]) {
            result.append(output)
        }

        return result.compactMap { output -> String? in
            switch output {
            case .started, .terminated:
                nil
            case let .message(message), let .error(message):
                message
            }
        }.joined()
    }

    /// Runs a Wine command and returns the collected output as a string.
    ///
    /// This method executes Wine with the given arguments and waits for completion,
    /// collecting all output into a single string. Use this for commands where you
    /// need the complete result, such as queries or configuration commands.
    ///
    /// - Parameters:
    ///   - args: The command-line arguments to pass to Wine.
    ///   - bottle: Optional ``Bottle`` context. If `nil`, runs without a bottle prefix.
    ///   - environment: Additional environment variables.
    /// - Returns: The combined stdout and stderr output from the Wine process.
    /// - Throws: An error if the process cannot be started.
    ///
    /// - Note: This overload maintains backward compatibility with optional Bottle parameter.
    @discardableResult
    @MainActor
    public static func runWine(
        _ args: [String], bottle: Bottle?, environment: [String: String] = [:]
    ) async throws -> String {
        if let bottle {
            try await runWineWithBottle(args, bottle: bottle, environment: environment)
        } else {
            try await runWineWithoutBottle(args, environment: environment)
        }
    }

    /// Run a `wine` command with the given arguments and a bottle context
    ///
    /// - Parameters:
    ///   - createsLogFile: `false` for polls whose output is parsed rather
    ///     than read, such as `tasklist.exe`: a log file per poll buries the launch
    ///     logs people are asked to attach.
    ///   - isHelper: Whether the run is recorded in ``WineHelperActivity``, so the
    ///     wineserver it brings up does not read as orphaned.
    @discardableResult
    @MainActor
    static func runWineWithBottle(
        _ args: [String], bottle: Bottle, environment: [String: String] = [:], createsLogFile: Bool = true,
        isHelper: Bool = true
    ) async throws -> String {
        let bottleURL = bottle.url
        if isHelper {
            WineHelperActivity.shared.begin(bottleURL: bottleURL)
        }
        defer {
            if isHelper {
                WineHelperActivity.shared.end(bottleURL: bottleURL)
            }
        }
        var result: [String] = []
        let fileHandle = try createsLogFile ? makeFileHandle() : nil
        fileHandle?.writeApplicationInfo()
        fileHandle?.writeInfo(for: bottle)
        WineUserProfile.reconcile(bottleURL: bottle.url)
        let wineEnvironment = constructWineEnvironment(for: bottle, environment: environment)

        for await output in try runWineProcess(args: args, environment: wineEnvironment, fileHandle: fileHandle) {
            switch output {
            case .started, .terminated:
                break
            case let .message(message), let .error(message):
                result.append(message)
            }
        }

        return result.joined()
    }

    /// Run a `wine` command without a bottle context (e.g., for --version queries)
    @discardableResult
    @MainActor
    private static func runWineWithoutBottle(
        _ args: [String], environment: [String: String] = [:]
    ) async throws -> String {
        var result: [String] = []
        let fileHandle = try makeFileHandle()
        fileHandle.writeApplicationInfo()

        for await output in try runWineProcess(args: args, environment: environment, fileHandle: fileHandle) {
            switch output {
            case .started, .terminated:
                break
            case let .message(message), let .error(message):
                result.append(message)
            }
        }

        return result.joined()
    }

    /// Returns the version string of the installed Wine binary.
    ///
    /// This queries Wine for its version and parses the result into a clean version string.
    /// Handles various Wine version formats including CrossOver Wine (WineCX).
    ///
    /// ## Example
    ///
    /// ```swift
    /// @MainActor
    /// func displayVersion() async throws {
    ///     let version = try await Wine.wineVersion()
    ///     print("Wine version: \(version)")  // e.g., "9.0"
    /// }
    /// ```
    ///
    /// - Returns: The Wine version string (e.g., "9.0", "8.0.2").
    /// - Throws: An error if Wine cannot be executed.
    @MainActor
    public static func wineVersion() async throws -> String {
        var output = try await runWineWithoutBottle(["--version"])
        output.replace("wine-", with: "")

        // Deal with WineCX version names
        if let index = output.firstIndex(where: { $0.isWhitespace }) {
            return String(output.prefix(upTo: index))
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `url` is a Windows batch script (`.bat` or `.cmd`, any case),
    /// which runs through ``runBatchFile(url:bottle:)`` rather than as a program.
    public static func isBatchFile(_ url: URL) -> Bool {
        ["bat", "cmd"].contains(url.pathExtension.lowercased())
    }

    /// Executes a Windows batch file (.bat or .cmd) within a bottle.
    ///
    /// This runs the batch file using `cmd /c` through Wine, allowing execution
    /// of Windows batch scripts for installation or configuration tasks.
    ///
    /// - Parameters:
    ///   - url: The URL to the batch file.
    ///   - bottle: The ``Bottle`` in which to run the script.
    /// - Returns: The output from the batch file execution.
    /// - Throws: An error if execution fails.
    @discardableResult
    @MainActor
    public static func runBatchFile(url: URL, bottle: Bottle) async throws -> String {
        // A script can start a launcher too, so it gets the aliases a program launch gets.
        await syncCJKFontReplacements(bottle: bottle)
        await syncAudioRegistry(bottle: bottle)
        // Whatever it starts runs under the bottle's wineserver, which is then Whisky's doing.
        noteUserLaunch(in: bottle)
        return try await runWine(["cmd", "/c", url.path(percentEncoded: false)], bottle: bottle)
    }

    /// Terminates all Wine processes running in a bottle.
    ///
    /// This sends a kill signal to the bottle's Wine server, which terminates all
    /// associated processes. The operation is fire-and-forget: errors are logged
    /// but not propagated to the caller.
    ///
    /// Use this to forcefully stop all programs in a bottle, for example when
    /// a game becomes unresponsive.
    ///
    /// - Parameter bottle: The ``Bottle`` whose processes should be terminated.
    /// - Note: This is intentionally non-blocking. Errors are logged but not propagated.
    @MainActor
    public static func killBottle(bottle: Bottle) {
        Task {
            await terminateBottle(bottle)
        }
    }

    /// Kills a bottle's wineserver and returns once the kill command has.
    ///
    /// The awaitable form of ``killBottle(bottle:)``, for a caller that must
    /// know the bottle is down before it re-checks it.
    ///
    /// `wineserver -k` returns once the server has exited. Afterwards this posts
    /// ``ProcessRegistry/didChangeNotification`` for the bottle, whether or not
    /// the kill worked: views showing it as running or orphaned re-check by
    /// probing the wineserver, so a failed kill still reads as running.
    ///
    /// - Parameter bottle: The ``Bottle`` whose processes should be terminated.
    @MainActor
    public static func terminateBottle(_ bottle: Bottle) async {
        do {
            _ = try await runWineserver(["-k"], bottle: bottle)
        } catch {
            Logger.wineKit.error("Failed to kill bottle '\(bottle.settings.name)': \(error.localizedDescription)")
        }
        // `-k` reaches only processes a running wineserver knows. Ones a dead
        // server left behind are stopped here, or they outlive every Stop.
        let prefix = bottle.url
        await Task.detached(priority: .userInitiated) { StrandedWineProcesses.stop(inPrefix: prefix) }.value
        ProcessRegistry.shared.postChange(for: bottle.url)
    }

    /// Kills a bottle's wineserver and blocks until the kill command returns.
    ///
    /// For `applicationWillTerminate`: a `Task` queued there never runs
    /// because the process exits as soon as the delegate returns, so the
    /// asynchronous ``killBottle(bottle:)`` left every Wine process alive
    /// on quit whatever the kill-on-quit setting said.
    @MainActor
    public static func killBottleAndWait(bottle: Bottle, timeout: TimeInterval = 5) {
        // Also when wineserver can't be started: the sweep doesn't need it.
        defer { StrandedWineProcesses.stop(inPrefix: bottle.url) }
        let process = Process()
        process.executableURL = wineserverBinary
        process.arguments = ["-k"]
        process.currentDirectoryURL = wineserverBinary.deletingLastPathComponent()
        process.environment = constructWineEnvironment(for: bottle, environment: [:])
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            Logger.wineKit.error("Failed to kill bottle '\(bottle.settings.name)': \(error.localizedDescription)")
            return
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Installs DXVK libraries into a bottle's Windows system directories.
    ///
    /// DXVK translates DirectX 9/10/11 calls to Vulkan, often providing better
    /// performance than Wine's built-in DirectX implementation. This method copies
    /// the DXVK DLL files to the bottle's system32 and syswow64 directories.
    ///
    /// - Parameter bottle: The ``Bottle`` to install DXVK into.
    /// - Throws: An error if the DLL files cannot be copied.
    ///
    /// - Note: This is automatically called by ``runProgram(at:args:bottle:environment:)``
    ///   when DXVK is enabled in the bottle settings.
    @MainActor
    public static func enableDXVK(bottle: Bottle) throws {
        try enableDXVK(bottle: bottle, from: dxvkFolder)
    }

    /// Installs the DXVK libraries in `dxvkFolder` into a bottle's Windows
    /// system directories. Tests pass a folder of their own.
    ///
    /// With `system32D3D11Source`, `system32\d3d11.dll` is not DXVK's but
    /// Wine's own `d3d11` from that builtin-marked file, with the marker
    /// stripped (``installStrippedCopy(at:from:)``, a no-op when it already
    /// is): the Rockstar Games Launcher's swapped layout
    /// (``RockstarD3DLayout/swapped(source:)``). The slot is never handed to
    /// DXVK in between, so a process starting during the deploy finds one or
    /// the other, both whole. `syswow64` and every other DLL get DXVK as
    /// without it, and `dxgi.dll` is reconciled after, as on every launch.
    ///
    /// - Parameters:
    ///   - bottle: The bottle to install into.
    ///   - dxvkFolder: The DXVK payload, with an `x64` and an `x32` folder.
    ///   - system32D3D11Source: Wine's builtin-marked `d3d11.dll` for the
    ///     swapped layout, or `nil` for DXVK's own.
    ///   - reconcileDXGI: Puts the right `dxgi.dll` into the prefix at the
    ///     given root. Tests pin the runtime it reads.
    @MainActor
    static func enableDXVK(
        bottle: Bottle, from dxvkFolder: URL, system32D3D11Source: URL? = nil,
        reconcileDXGI: (URL) -> Void = { reconcileDXGIForDXVK(prefixRoot: $0) }
    ) throws {
        let windows = bottle.url.appending(path: "drive_c").appending(path: "windows")
        let system32 = windows.appending(path: "system32")
        try FileManager.default.replaceDLLs(
            in: system32, withContentsIn: dxvkFolder.appending(path: "x64"),
            excluding: system32D3D11Source == nil ? [] : ["d3d11.dll"]
        )
        try FileManager.default.replaceDLLs(
            in: windows.appending(path: "syswow64"), withContentsIn: dxvkFolder.appending(path: "x32")
        )
        if let system32D3D11Source {
            try installStrippedCopy(at: system32.appending(path: "d3d11.dll"), from: system32D3D11Source)
        }
        reconcileDXGI(bottle.url)
    }

    /// Reconciles the prefix's `dxgi.dll` with the GPTK payload state, keyed on
    /// whether that payload is deployed.
    ///
    /// DXVK-macOS ships no `dxgi.dll`, so ``enableDXVK(bottle:)`` never
    /// overwrites one and whatever the prefix already holds stays behind the
    /// `n,b` override. Which copy is correct depends entirely on what the
    /// builtin is right now:
    ///
    /// - Payload deployed: the builtin is Apple's D3DMetal forwarder, which
    ///   cannot pair with DXVK's `d3d11`. The prefix needs Wine's own clean
    ///   dxgi from the store, marker-stripped so the loader takes it as a true
    ///   native PE.
    /// - Payload absent: the builtin is Wine's own, which is the pairing DXVK
    ///   is written against, so any native copy in the prefix is residue and
    ///   must go.
    ///
    /// The store outlives an engine install but the deployed payload does not,
    /// so a populated `originals/` alone does not mean the forwarder is in
    /// place. Keying on the payload rather than the store is what makes the
    /// stale-store case (originals from a previous engine, payload gone) take
    /// the removal path instead of deploying a dxgi the current runtime never
    /// shipped.
    ///
    /// Which file counts as Wine's clean dxgi is ``WineD3DSource``'s call, not
    /// an assumption that `originals/dxgi.dll` is current: backups stamped for
    /// another engine are refused, and the prefix keeps what it has.
    ///
    /// The deployed branch still sweeps `syswow64`: GPTK forwards only the
    /// 64-bit builtin, so the 32-bit one is wine's own and DXMT residue there
    /// is just as wrong as without the payload. The sweep is scoped to
    /// `syswow64` on purpose; the stripped system32 copy is native by design,
    /// and a both-arch sweep would delete it on every launch.
    static func reconcileDXGIForDXVK(
        prefixRoot: URL,
        gptkPayloadIsDeployed: Bool = GPTKImporter.isDeployed(),
        libraryFolder: URL = WhiskyWineInstaller.libraryFolder,
        store: URL = GPTKImporter.storeFolder
    ) {
        guard gptkPayloadIsDeployed else {
            removeStaleNativeDXGI(prefixRoot: prefixRoot, libraryFolder: libraryFolder)
            return
        }
        removeStaleNativeDXGI(prefixRoot: prefixRoot, libraryFolder: libraryFolder, directories: ["syswow64"])
        deployCleanDXGI(
            prefixRoot: prefixRoot,
            source: WineD3DSource.resolve("dxgi.dll", libraryFolder: libraryFolder, store: store)
        )
    }

    /// Removes a native `dxgi.dll` the prefix must not keep under DXVK.
    ///
    /// DXVK-macOS ships no `dxgi.dll`, so ``enableDXVK(bottle:)`` never
    /// overwrites one. After a bottle has launched under DXMT, its system
    /// directories hold DXMT's *native* dxgi, and a DXVK launch then pairs
    /// DXVK's `d3d11` with DXMT's `dxgi` under the `n,b` override. That mix
    /// cannot create window swapchains: Chromium clients fail with
    /// `DXGI_ERROR_UNSUPPORTED` and run with no window at all. Removing the
    /// leftover lets the `,b` half of the override load the builtin, which is
    /// the pairing DXVK is written against.
    ///
    /// Both arches are swept, because a DXMT launch writes both and a 32-bit
    /// title otherwise keeps the bad pairing. A builtin-marked file is never
    /// touched: that is wine's own fake DLL, exactly what DXVK expects to
    /// defer to, and leaving it in place is what keeps this off the
    /// per-launch prefix-mutation path.
    ///
    /// Whether removal is the right answer at all is decided by
    /// ``reconcileDXGIForDXVK(prefixRoot:gptkPayloadIsDeployed:libraryFolder:store:)``,
    /// which owns the payload predicate and picks the `directories` to sweep.
    static func removeStaleNativeDXGI(
        prefixRoot: URL,
        libraryFolder: URL = WhiskyWineInstaller.libraryFolder,
        directories: Set<String> = ["system32", "syswow64"]
    ) {
        let fileManager = FileManager.default
        let builtinDirs = ["system32": "x86_64-windows", "syswow64": "i386-windows"]
        for (dir, arch) in builtinDirs where directories.contains(dir) {
            let dxgi = prefixRoot.appending(path: "drive_c").appending(path: "windows")
                .appending(path: dir).appending(path: "dxgi.dll")
            guard fileManager.fileExists(atPath: dxgi.path(percentEncoded: false)),
                  (try? isNativePE(dxgi)) == true
            else { continue }
            do {
                try fileManager.removeItem(at: dxgi)
                Logger.wineKit.info("Removed stale native dxgi.dll from \(dir, privacy: .public)")
            } catch {
                Logger.wineKit.warning(
                    "Could not remove stale native dxgi.dll: \(error.localizedDescription, privacy: .public)"
                )
                continue
            }
            // The removal must not leave the slot empty. Wine's loader only reaches a
            // builtin through its system32 placeholder (ntdll/loader.c
            // find_builtin_without_file refuses every non-16-bit DLL that has no
            // file), so with nothing here `LoadLibrary("dxgi.dll")` fails outright
            // and Chromium's GPU process cannot bring up D3D11. wineboot would
            // reinstall the placeholder on the next prefix update, but a runtime
            // whose wine.inf matches the prefix stamp never runs one. Put back the
            // runtime's own marked copy, which is what wineboot installs.
            let builtin = libraryFolder.appending(path: "Wine").appending(path: "lib")
                .appending(path: "wine").appending(path: arch).appending(path: "dxgi.dll")
            guard fileManager.fileExists(atPath: builtin.path(percentEncoded: false)) else {
                Logger.wineKit.warning("No builtin dxgi.dll to restore into \(dir, privacy: .public)")
                continue
            }
            do {
                try fileManager.copyItem(at: builtin, to: dxgi)
                Logger.wineKit.info("Restored builtin dxgi.dll placeholder into \(dir, privacy: .public)")
            } catch {
                Logger.wineKit.warning(
                    "Could not restore builtin dxgi.dll: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// winebuild's signature in the 16 bytes at offset 0x40 of every Wine
    /// builtin PE. The loader treats a file carrying it as a placeholder for
    /// the builtin in `lib/wine`, never as a DLL in its own right.
    static let builtinMarker = Data("Wine builtin DLL".utf8)

    /// Whether the PE at `url` carries winebuild's builtin marker.
    ///
    /// Stricter than the inverse of ``isNativePE(_:)``, which also answers
    /// `false` for a file too short to hold the marker: here only a file that
    /// actually holds the marker counts, so a truncated file is never taken
    /// for Wine's build of a DLL.
    static func carriesBuiltinMarker(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: 0x40)) != nil,
              let marker = try? handle.read(upToCount: 16)
        else { return false }
        return marker == builtinMarker
    }

    /// Strips the "Wine builtin DLL" marker at offset 0x40 from a PE file.
    static func stripBuiltinMarker(at fileURL: URL) throws {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }
        let handle = try FileHandle(forUpdating: fileURL)
        defer { try? handle.close() }
        let dosCode: [UInt8] = [
            0x0E, 0x1F, 0xBA, 0x0E, 0x00, 0xB4, 0x09, 0xCD,
            0x21, 0xB8, 0x01, 0x4C, 0xCD, 0x21, 0x90, 0x90
        ]
        try handle.seek(toOffset: 0x40)
        try handle.write(contentsOf: Data(dosCode))
    }

    /// Deploys Wine's clean `dxgi.dll` into the prefix, with the builtin
    /// marker stripped so the loader accepts it as a true native PE.
    ///
    /// Only `system32` is written: GPTK deploys forwarders into
    /// `wine/x86_64-windows` only, so the 32-bit builtin is still Wine's own
    /// and a 64-bit original has no business in `syswow64`.
    ///
    /// `source` is whatever ``WineD3DSource`` resolved for the installed
    /// engine. When it found nothing safe (backups from an older engine, a
    /// missing or unmarked file), the prefix keeps the dxgi it has: an older
    /// engine's dxgi beside this engine's DLLs is worse than no change.
    ///
    /// This runs on every DXVK launch, so a prefix that already holds the
    /// stripped copy is left untouched rather than copied and patched again.
    /// For the same reason an unavailable source logs one info line per
    /// launch, not once per session: the reason can change between launches
    /// (an engine update, a reimport), and the line is what explains why the
    /// prefix kept its dxgi.
    static func deployCleanDXGI(prefixRoot: URL, source: WineD3DSource) {
        let sys32DXGI = prefixRoot.appending(path: "drive_c").appending(path: "windows")
            .appending(path: "system32").appending(path: "dxgi.dll")
        let sourceURL: URL
        switch source {
        case let .libWine(url), let .originals(url):
            sourceURL = url
        case let .unavailable(reason):
            let why = reason.description
            Logger.wineKit.info("Left the prefix's dxgi.dll as it is, no clean dxgi: \(why, privacy: .public)")
            return
        }
        do {
            try installStrippedCopy(at: sys32DXGI, from: sourceURL)
        } catch {
            Logger.wineKit.warning(
                "Could not deploy clean dxgi.dll into prefix: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    /// Whether `deployed` is already what ``installStrippedCopy(at:from:)``
    /// would write: a native PE that matches `original` byte for byte outside
    /// the 16-byte marker window at 0x40, the only bytes the strip rewrites.
    static func isStrippedCopy(_ deployed: URL, of original: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: deployed.path(percentEncoded: false)),
              (try? isNativePE(deployed)) == true,
              let existing = try? Data(contentsOf: deployed),
              let source = try? Data(contentsOf: original),
              existing.count == source.count,
              existing.count >= 0x50
        else { return false }
        let window = 0x40 ..< 0x50
        return existing[..<window.lowerBound] == source[..<window.lowerBound]
            && existing[window.upperBound...] == source[window.upperBound...]
    }

    /// Errors thrown by ``enableDXMT(bottle:)``.
    public enum DXMTError: LocalizedError, Equatable {
        /// The installed runtime has no usable DXMT payload — either absent
        /// (a runtime predating the DXMT payload, or a damaged/truncated
        /// install) or the older builtin-variant payload that cannot be
        /// activated per-bottle.
        case payloadMissing

        public var errorDescription: String? {
            switch self {
            case .payloadMissing:
                String(localized: "wine.dxmt.error.payloadMissing")
            }
        }
    }

    /// DXMT's D3D translation trio — native PEs loaded from the prefix under the
    /// `n,b` override.
    private static let dxmtNativeTrio = ["d3d11.dll", "dxgi.dll", "d3d10core.dll"]

    /// The DXMT files deployed into a bottle: the native D3D trio plus
    /// `winemetal.dll`. `winemetal.dll` is the builtin-marked redirect whose
    /// import resolves to the runtime's `winemetal.dll` builtin in `lib/wine`.
    /// The NVIDIA extras (nvapi64/nvngx) in the payload are deliberately not
    /// deployed — DXMT's vendor spoofing is out of scope.
    private static let dxmtPrefixDLLs = dxmtNativeTrio + ["winemetal.dll"]

    /// Whether the installed runtime carries a DXMT payload that can actually be
    /// activated per-bottle: present **and** the *native* variant. A
    /// builtin-marked trio (the older runtime layout) is silently ignored by the
    /// loader in favor of wined3d, so it does not count as available. Used to
    /// gate the DXMT backend in the pickers. The x64 `d3d11.dll` is sampled as
    /// the trio's representative (the runtime assembles all three together); the
    /// per-launch ``enableDXMT(payloadRoot:prefixRoot:)`` guard verifies the whole
    /// trio.
    public static func isDXMTRuntimeNative() -> Bool {
        isDXMTRuntimeNative(payloadRoot: dxmtFolder)
    }

    /// Capability check against an explicit payload root. Factored out so the
    /// gate can be tested against temporary fixtures (mirrors the
    /// ``enableDXMT(payloadRoot:prefixRoot:)`` seam).
    static func isDXMTRuntimeNative(payloadRoot: URL) -> Bool {
        let d3d11 = payloadRoot.appending(path: "x64").appending(path: "d3d11.dll")
        guard FileManager.default.fileExists(atPath: d3d11.path(percentEncoded: false)) else { return false }
        return (try? isNativePE(d3d11)) ?? false
    }

    /// Returns `true` when the PE at `url` is a markerless *native* DLL — i.e. its
    /// DOS stub does not carry winebuild's "Wine builtin DLL" signature in the 16
    /// bytes at offset 0x40. A builtin-marked copy placed in the prefix is ignored
    /// by the loader, which redirects to the `lib/wine` builtin (wined3d) instead.
    /// A file too short to hold those 16 bytes is treated as **not** native
    /// (fail-closed): a truncated or corrupt payload must not be deployed as if it
    /// were a working native DLL — that would resurrect the silent wined3d
    /// fallback this guard exists to prevent.
    static func isNativePE(_ url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: 0x40)
        guard let marker = try handle.read(upToCount: 16), marker.count == 16 else {
            return false
        }
        return marker != builtinMarker
    }

    /// Places the per-bottle files a backend needs in the prefix before launch.
    ///
    /// DXMT goes first: if launcher auto-DXVK also fires in `runProgram`, DXVK's
    /// file copy deterministically wins, matching the override-layer order where
    /// launcher-managed entries land after bottle-managed ones.
    /// A game whose DXMT plan a launcher carries then gets DXMT's trio in its own
    /// folder (``reconcileDXMTGameFolders(_:executables:bottleURL:payloadRoot:)``).
    @MainActor
    private static func prepareBackendPrefix(
        _ backend: GraphicsBackend, bottle: Bottle, dxmtFolder: URL = Wine.dxmtFolder
    ) throws {
        // Before any backend writes its own files: the bottle's copies of the
        // GPTK payload's DLLs can be from a payload the runtime has since
        // dropped, and nothing else would ever replace them (#463).
        GPTKImporter.refreshPayloadCopies(
            inBottle: bottle.url, fromLibraryFolder: WhiskyWineInstaller.libraryFolder
        )

        switch backend {
        case .dxmt:
            try enableDXMT(payloadRoot: dxmtFolder, prefixRoot: bottle.url)
        case .d3dMetal, .dxvk, .wined3d, .recommended:
            break
        }
    }

    /// ``applyMetalFX(bottle:backend:libraryFolder:)`` for a launch.
    ///
    /// The MetalFX placeholder serves the bottle's games, and only D3DMetal
    /// answers it. A launcher's or front end's own launch says nothing about
    /// them, so it is keyed on what they resolve to: keyed on the launcher's
    /// DXVK, every Steam start took away the placeholder its games need
    /// (#276), and 3DMark's DLSS feature test is a D3DMetal workload.
    ///
    /// - Parameters:
    ///   - bottle: The bottle the launch runs in.
    ///   - launchBackend: The launch's effective backend.
    ///   - steered: Whether Recommended steered the launched executable to DXVK.
    ///   - recommendedBackend: What `.recommended` resolves to for the bottle's games.
    @MainActor
    private static func applyLaunchMetalFX(
        _ bottle: Bottle, _ launchBackend: GraphicsBackend, steered: Bool, games recommendedBackend: GraphicsBackend
    ) {
        let gamesBackend = bottle.settings.graphicsBackend == .recommended
            ? recommendedBackend : bottle.settings.graphicsBackend
        applyMetalFX(bottle: bottle, backend: steered ? gamesBackend : launchBackend)
    }

    /// Opts a bottle in or out of D3DMetal's DLSS-to-MetalFX path, per
    /// ``BottleSettings/metalFX`` and the backend the launch actually resolved
    /// to.
    ///
    /// The bridge itself is a builtin in the shared Wine tree, so it cannot be
    /// installed per bottle. What can is the `system32` entry the loader needs
    /// before it will look in the builtin directory at all: without one,
    /// `LoadLibrary("nvngx.dll")` fails with `ERROR_MOD_NOT_FOUND` however
    /// complete the tree is. So the placeholder is the switch: present means a
    /// game can reach MetalFX, absent means the bridge is inert.
    ///
    /// Only D3DMetal implements the DLSS entry points behind it, so every other
    /// backend clears, setting or no setting. Otherwise a bottle switched away
    /// from D3DMetal with MetalFX still on keeps a placeholder for a bridge
    /// nothing in that prefix can answer, and a DLSS-aware game reaches it under
    /// a backend it was never meant for.
    ///
    /// - Parameters:
    ///   - bottle: The ``Bottle`` whose opt-in state to apply.
    ///   - backend: The backend the games this launch concerns resolve to: the
    ///     program's own, or the bottle's games' when a launcher is started.
    ///   - libraryFolder: The runtime tree holding the bridge.
    ///
    /// - Note: Called by `runProgram` for every launch, in both directions, so
    ///   turning the setting off or switching backend takes effect on the next
    ///   launch without the user having to repair anything.
    @MainActor
    public static func applyMetalFX(
        bottle: Bottle,
        backend: GraphicsBackend,
        libraryFolder: URL = WhiskyWineInstaller.libraryFolder
    ) {
        if backend == .d3dMetal, bottle.settings.metalFX {
            GPTKImporter.seedMetalFXBridgePlaceholder(inBottle: bottle.url, fromLibraryFolder: libraryFolder)
            seedNGXModelConfig(inBottle: bottle.url)
        } else {
            GPTKImporter.clearMetalFXBridgePlaceholder(inBottle: bottle.url)
        }
    }

    /// Where NGX keeps the manifest its updater reads, which a real NVIDIA driver
    /// would have written.
    static let ngxModelConfigPath = ["drive_c", "ProgramData", "NVIDIA", "NGX", "models"]

    /// Writes the NGX manifest a driver install would leave behind.
    ///
    /// Streamline opens this before it does anything else and logs a pair of
    /// errors per launch when it is missing:
    ///
    ///     [streamline][error] File 'C:\ProgramData/NVIDIA/NGX/models/nvngx_config.txt' does not exist
    ///     [streamline][error] readServerManifest: Failed to open manifest file
    ///
    /// Only the over-the-air updater reads what is inside, and that updater
    /// (`nvngx_update.exe`) does not exist here either, so the contents matter
    /// less than the file existing. Left alone once written, so a real one from a
    /// driver install or a user's own edit survives.
    ///
    /// - Parameter bottle: The bottle whose prefix to seed.
    static func seedNGXModelConfig(inBottle bottle: URL) {
        let fileManager = FileManager.default
        let folder = ngxModelConfigPath.reduce(bottle) { $0.appending(path: $1) }
        let config = folder.appending(path: "nvngx_config.txt")
        guard !fileManager.fileExists(atPath: config.path(percentEncoded: false)) else { return }
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try? "[global]\nversion = 1\n".write(to: config, atomically: true, encoding: .utf8)
    }

    /// Installs DXMT into a bottle so its Direct3D-11-to-Metal layer is used.
    ///
    /// Copies the native D3D translation trio (`d3d11`, `dxgi`, `d3d10core`) and
    /// `winemetal.dll` from the runtime's DXMT payload into the bottle's system
    /// directories — the same per-bottle, prefix-local model as ``enableDXVK``,
    /// selected by the `n,b` overrides from ``DLLOverrideResolver/dxmtPreset(builtinD3D12IsD3DMetal:)``.
    /// The runtime ships DXMT's `winemetal.dll` builtin (paired with its
    /// `winemetal.so` unixlib) in `lib/wine`, so this method never touches the
    /// shared Wine tree; the prefix `winemetal.dll` is the builtin-marked
    /// redirect that resolves the trio's import to that builtin.
    ///
    /// - Parameter bottle: The ``Bottle`` to install DXMT into.
    /// - Throws: ``DXMTError/payloadMissing`` when the runtime has no usable
    ///   (present and native) DXMT payload, or a `CocoaError` if a copy fails.
    ///
    /// - Note: This is automatically called by `runProgram` when the effective
    ///   graphics backend is `.dxmt`.
    @MainActor
    public static func enableDXMT(bottle: Bottle) throws {
        try enableDXMT(payloadRoot: Wine.dxmtFolder, prefixRoot: bottle.url)
    }

    /// Performs the DXMT installation against explicit roots. Factored out of
    /// ``enableDXMT(bottle:)`` so the file placement can be tested against
    /// temporary directories (mirrors `enableDXVK`'s prefix-local copy).
    static func enableDXMT(payloadRoot: URL, prefixRoot: URL) throws {
        let fileManager = FileManager.default
        let x64Payload = payloadRoot.appending(path: "x64")
        let x32Payload = payloadRoot.appending(path: "x32")

        let windowsDir = prefixRoot.appending(path: "drive_c").appending(path: "windows")
        let system32 = windowsDir.appending(path: "system32")
        let syswow64 = windowsDir.appending(path: "syswow64")
        let deploy32Bit = fileManager.fileExists(atPath: syswow64.path(percentEncoded: false))

        // Validate every source BEFORE touching the prefix, and require the whole
        // trio to be the native variant. A damaged runtime (a file missing or
        // truncated) or the older builtin-variant payload (which the loader would
        // ignore in favor of wined3d) must fail with the actionable payloadMissing
        // error rather than half-deploy, or launch a bottle that silently isn't
        // using DXMT.
        var sources = dxmtPrefixDLLs.map { x64Payload.appending(path: $0) }
        if deploy32Bit {
            sources += dxmtPrefixDLLs.map { x32Payload.appending(path: $0) }
        }
        let allPresent = sources.allSatisfy { fileManager.fileExists(atPath: $0.path(percentEncoded: false)) }
        let trioIsNative = dxmtNativeTrio.allSatisfy {
            (try? isNativePE(x64Payload.appending(path: $0))) == true
        }
        guard allPresent, trioIsNative else {
            throw DXMTError.payloadMissing
        }

        for name in dxmtPrefixDLLs {
            try fileManager.installFileIfContentDiffers(
                at: system32.appending(path: name),
                from: x64Payload.appending(path: name)
            )
        }

        // 32-bit half: only when the prefix actually has a syswow64 tree.
        if deploy32Bit {
            for name in dxmtPrefixDLLs {
                try fileManager.installFileIfContentDiffers(
                    at: syswow64.appending(path: name),
                    from: x32Payload.appending(path: name)
                )
            }
        }
    }
}

// MARK: - Environment Key Validation

extension Wine {
    /// Reinitializes a Wine prefix to repair missing user directories.
    ///
    /// This method runs `wineboot --init` to reinitialize the Wine prefix,
    /// which creates any missing user profile directories that may have been
    /// deleted or never properly created during initial bottle setup.
    ///
    /// Use this method when winetricks or other dependency installations fail
    /// due to missing `%AppData%` or user profile directories.
    ///
    /// - Parameter bottle: The ``Bottle`` whose prefix should be repaired.
    /// - Throws: An error if wineboot fails to initialize the prefix.
    ///
    /// - Note: This operation may take several seconds as Wine reinitializes
    ///   the prefix and creates missing directories.
    @discardableResult
    @MainActor
    public static func repairPrefix(bottle: Bottle) async throws -> String {
        logger.info("Repairing Wine prefix for bottle '\(bottle.settings.name)'")
        return try await runWine(["wineboot", "--init"], bottle: bottle)
    }

    /// Checks if an environment variable key is a valid POSIX shell identifier.
    ///
    /// Valid names must start with an ASCII letter or underscore, followed by
    /// any combination of ASCII letters, digits, or underscores.
    /// This prevents shell injection through malicious environment variable keys.
    ///
    /// - Note: Uses explicit ASCII checks rather than Swift's Unicode-aware
    ///   `isLetter`/`isNumber` methods, since POSIX shells only accept ASCII
    ///   identifiers (`[A-Za-z_][A-Za-z0-9_]*`).
    ///
    /// - Parameter key: The environment variable name to validate.
    /// - Returns: `true` if the key is safe to use in shell commands.
    static func isValidEnvKey(_ key: String) -> Bool {
        guard let first = key.first else { return false }
        guard isAsciiLetter(first) || first == "_" else { return false }
        return key.allSatisfy { isAsciiLetter($0) || isAsciiDigit($0) || $0 == "_" }
    }

    /// Checks if a character is an ASCII letter (A-Z, a-z).
    static func isAsciiLetter(_ char: Character) -> Bool {
        guard let ascii = char.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122) // A-Z or a-z
    }

    /// Checks if a character is an ASCII digit (0-9).
    static func isAsciiDigit(_ char: Character) -> Bool {
        guard let ascii = char.asciiValue else { return false }
        return ascii >= 48 && ascii <= 57 // 0-9
    }
}

/// Errors that can occur during Wine interface operations.
enum WineInterfaceError: Error {
    /// The response from Wine was invalid or could not be parsed.
    case invalidResponse
}

// MARK: - Logging Support

public extension Wine {
    /// Maximum size of a single Whisky log file written by Wine process logging.
    ///
    /// Policy: cap each individual log at 20 MiB.
    static let maxLogFileBytes: Int64 = 20 * 1_024 * 1_024

    /// Maximum total size allowed for all Whisky log files in `logsFolder`.
    ///
    /// Policy: cap total disk usage of Whisky's log directory at 200 MiB.
    static let maxLogsFolderBytes: Int64 = 200 * 1_024 * 1_024

    /// How much of the start of a log, the launch header and the early output
    /// after it, survives when the log reaches ``maxLogFileBytes``.
    static let logHeadBytes = 256 * 1_024

    /// How much of the newest output a log keeps after its truncation marker
    /// when it reaches ``maxLogFileBytes``. More than crash classification reads
    /// of a log's tail.
    static let logTailBytes = 1_024 * 1_024

    /// Marker written between a log's head and its newest output once the log
    /// has reached its cap.
    ///
    /// The line after it counts the log's truncations, so a reader following the log can
    /// tell one from the next (``WineLogFollower``).
    ///
    /// - Important: A truncated log holds this marker exactly once: each truncation cuts the
    ///   file back to its head, which ends before the marker. It counts toward `maxLogFileBytes`.
    static let logTruncationMarker =
        "\n[Whisky] Log truncated: output between the start of the log and the lines below "
            + "was dropped to keep the log under 20 MiB.\n"

    /// The URL to the directory where Wine process logs are stored.
    ///
    /// Logs are stored in `~/Library/Logs/{bundle-identifier}/` with ISO 8601
    /// timestamps as filenames.
    static let logsFolder = FileManager.default.urls(
        for: .libraryDirectory, in: .userDomainMask
    )[0].appending(path: "Logs").appending(path: Bundle.whiskyBundleIdentifier)

    /// Enforces log retention policy by deleting the oldest `.log` files until total size is under the limit.
    ///
    /// - Important: This method only operates on the provided folder and only deletes regular files with a `.log`
    ///   extension. It is intentionally best-effort: errors are logged but do not throw.
    static func enforceLogRetention(in folder: URL, maxTotalBytes: Int64) {
        do {
            let keys: [URLResourceKey] = [
                .isRegularFileKey,
                .contentModificationDateKey,
                .creationDateKey,
                .fileSizeKey
            ]
            let urls = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )

            struct LogFile {
                let url: URL
                let size: Int64
                let date: Date
            }

            var files: [LogFile] = []
            files.reserveCapacity(urls.count)

            for url in urls {
                guard url.pathExtension.lowercased() == "log" else { continue }
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isRegularFile == true else { continue }
                let size = Int64(values.fileSize ?? 0)
                let date = values.contentModificationDate ?? values.creationDate ?? .distantPast
                files.append(LogFile(url: url, size: size, date: date))
            }

            var total: Int64 = files.reduce(0) { $0 + $1.size }
            guard total > maxTotalBytes else { return }

            // Oldest first
            files.sort { $0.date < $1.date }

            for file in files {
                guard total > maxTotalBytes else { break }
                do {
                    try FileManager.default.removeItem(at: file.url)
                    total -= file.size
                } catch {
                    let logPath = file.url.path(percentEncoded: false)
                    let errorDescription = error.localizedDescription
                    Logger.wineKit.error(
                        "Failed to remove log \(logPath, privacy: .public): \(errorDescription, privacy: .public)"
                    )
                }
            }
        } catch {
            let folderPath = folder.path(percentEncoded: false)
            let errorDescription = error.localizedDescription
            Logger.wineKit.error(
                "Failed to enforce retention in \(folderPath, privacy: .public): \(errorDescription, privacy: .public)"
            )
        }
    }

    /// Creates a new file handle for logging Wine process output.
    ///
    /// Each call creates a new log file with the current timestamp.
    /// The log directory is created if it doesn't exist.
    ///
    /// - Returns: A `FileHandle` open for writing to the new log file.
    /// - Throws: An error if the log directory or file cannot be created.
    static func makeFileHandle() throws -> FileHandle {
        let (handle, _) = try makeFileHandleWithURL()
        return handle
    }

    /// Creates a new file handle for logging and returns both the handle and the log file URL.
    ///
    /// This variant is used when the caller needs to track the log file location
    /// (e.g., for post-run crash classification).
    ///
    /// - Returns: A tuple of the open `FileHandle` and its log file `URL`.
    /// - Throws: An error if the log directory or file cannot be created.
    static func makeFileHandleWithURL() throws -> (FileHandle, URL) {
        try makeLogFile(in: logsFolderOverride ?? logsFolder, date: .now)
    }

    /// The folder ``makeFileHandleWithURL()`` creates logs in, instead of ``logsFolder``,
    /// for as long as a task binds it. Tests bind a temporary folder of their own, so the
    /// helper runs they make never write under `~/Library/Logs`, and test processes
    /// running in parallel never share a logs folder.
    @TaskLocal internal static var logsFolderOverride: URL?

    /// Creates a new log file in `folder`, named for `date`, and opens it for writing.
    ///
    /// The name is the ISO 8601 timestamp to the millisecond, with `-2`, `-3` and so on
    /// appended while that name is taken, and the file is only ever created, never
    /// replaced. Names used to stop at the second and the file was written atomically,
    /// so a helper started in the same second as a launch, such as the DLL override
    /// import, replaced the launch's log: the program went on writing to a file that
    /// was no longer on disk, and the log recorded for the run held only the helper's
    /// output.
    ///
    /// - Parameters:
    ///   - folder: The directory to create the log in. It is created if missing.
    ///   - date: The time the log is named for.
    /// - Returns: A tuple of the open `FileHandle` and its log file `URL`.
    /// - Throws: An error if the log directory or file cannot be created.
    internal static func makeLogFile(in folder: URL, date: Date) throws -> (FileHandle, URL) {
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }

        // Enforce retention before creating a new log file.
        // This is best-effort and only impacts Whisky's own log directory.
        enforceLogRetention(in: folder, maxTotalBytes: maxLogsFolderBytes)

        let timestamp = date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        for attempt in 1 ... maxLogNameAttempts {
            let name = attempt == 1 ? timestamp : "\(timestamp)-\(attempt)"
            let fileURL = folder.appending(path: name).appendingPathExtension("log")
            if let handle = try createNewFile(at: fileURL) {
                return (handle, fileURL)
            }
        }
        throw POSIXError(.EEXIST)
    }

    /// How many names ``makeLogFile(in:date:)`` tries for one timestamp.
    private static let maxLogNameAttempts = 100

    /// Creates a file at `url` and opens it for writing, or returns `nil` when
    /// something already exists there. `O_EXCL` makes the check and the creation
    /// one step, so two writers can never end up sharing a path.
    private static func createNewFile(at url: URL) throws -> FileHandle? {
        let (descriptor, error) = url.withUnsafeFileSystemRepresentation { path -> (Int32, Int32) in
            guard let path else {
                return (-1, EINVAL)
            }
            let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
            return (descriptor, descriptor < 0 ? errno : 0)
        }
        if descriptor >= 0 {
            return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        }
        guard error == EEXIST else {
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        return nil
    }

    /// Classifies the output from a Wine process run for crash patterns.
    ///
    /// Reads the head and the tail of the log, not the tail alone: missing-DLL
    /// (`import_dll`) and backend-init failures are head-of-log events, and a
    /// long session buries them under hours of output a tail-only window never
    /// sees. Runs on a background task to avoid blocking the UI.
    ///
    /// - Parameters:
    ///   - logFileURL: URL to the Wine log file to analyze.
    ///   - exitCode: The Wine process exit code, or `nil` when no process has reported one.
    ///   - classifier: Optional pre-configured classifier. If `nil`, creates one
    ///     with default patterns.
    /// - Returns: A ``CrashDiagnosis`` if the log was readable, or `nil` on failure.
    static func classifyLastRun(
        logFileURL: URL,
        exitCode: Int32?,
        classifier: CrashClassifier? = nil
    ) async -> CrashDiagnosis? {
        await Task.detached(priority: .utility) {
            guard let logText = try? classificationWindow(of: logFileURL), !logText.isEmpty else {
                return nil
            }
            let resolvedClassifier = classifier ?? CrashClassifier()
            return resolvedClassifier.classify(log: logText, exitCode: exitCode)
        }.value
    }

    /// The head and tail of a log, joined into the window classification reads.
    private nonisolated static func classificationWindow(of logFileURL: URL) throws -> String? {
        let maxTailBytes = 256 * 1_024
        let maxHeadBytes = 64 * 1_024
        let maxTailLines = 500
        let maxHeadLines = 200

        let handle = try FileHandle(forReadingFrom: logFileURL)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()

        if end <= UInt64(maxHeadBytes + maxTailBytes) {
            try handle.seek(toOffset: 0)
            let data = try handle.readToEnd() ?? Data()
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.count <= maxHeadLines + maxTailLines {
                return text
            }
            return (lines.prefix(maxHeadLines) + lines.suffix(maxTailLines)).joined(separator: "\n")
        }

        try handle.seek(toOffset: 0)
        let headData = try handle.read(upToCount: maxHeadBytes) ?? Data()
        var head = String(data: headData, encoding: .utf8) ?? ""
        // Drop the trailing partial line of the head window.
        if let lastNewline = head.lastIndex(of: "\n") {
            head = String(head[..<lastNewline])
        }
        let headLines = head
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(maxHeadLines)

        try handle.seek(toOffset: end - UInt64(maxTailBytes))
        let tailData = try handle.readToEnd() ?? Data()
        var tail = String(data: tailData, encoding: .utf8) ?? ""
        // Drop the leading partial line of the tail window.
        if let firstNewline = tail.firstIndex(of: "\n") {
            tail = String(tail[tail.index(after: firstNewline)...])
        }
        let tailLines = tail
            .split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(maxTailLines)

        return (headLines + tailLines).joined(separator: "\n")
    }
}

// swiftlint:enable type_body_length
