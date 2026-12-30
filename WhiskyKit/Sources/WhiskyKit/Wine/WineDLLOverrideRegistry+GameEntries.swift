//
//  WineDLLOverrideRegistry+GameEntries.swift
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

/// The `AppDefaults` entries Whisky wrote for games, and what each one was
/// composed from.
///
/// A game's entry is written only when Whisky starts the game: a launch of it
/// from the Programs tab, or the Library's `steam.exe -applaunch`. Play in
/// Steam's own window starts it with whatever entry it already has, so once
/// the bottle's backend changed, the game kept the old backend's set while
/// the bottle showed the new one (#470). With this record every launch in the
/// bottle can tell which of those entries no longer match their inputs.
struct GameDLLOverrideRecord: Codable, Equatable {
    struct Entry: Codable, Equatable {
        /// The executable name the key holds.
        var executable: String
        /// What the entry was composed from: `Wine.gamePlanInputs` for a plan,
        /// `Wine.ownSettingsInputs` for a program's own settings.
        var inputs: String
        /// The executable's path relative to the bottle, when it is known.
        var program: String?
        /// Whether the entry holds the set the program's own persisted overrides compose.
        var ownSettings: Bool
    }

    /// Lowercased executable name to its entry.
    var entries: [String: Entry] = [:]

    static func url(in bottleURL: URL) -> URL {
        bottleURL.appending(path: ".dll-override-games.plist")
    }

    /// The bottle's record, or an empty one when there is none or it cannot be read.
    static func load(from bottleURL: URL) -> GameDLLOverrideRecord {
        guard let data = try? Data(contentsOf: url(in: bottleURL)),
              let record = try? PropertyListDecoder().decode(GameDLLOverrideRecord.self, from: data)
        else { return GameDLLOverrideRecord() }
        return record
    }

    func save(to bottleURL: URL) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(self).write(to: Self.url(in: bottleURL), options: .atomic)
    }

    /// The record once `scopes` are written: each executable they write holds
    /// the game entry they give it, and loses its entry when they give none
    /// (a launcher's, a helper's, or a take-back). Every other entry is kept.
    func updated(with scopes: Wine.DLLOverrideScopes) -> GameDLLOverrideRecord {
        var record = self
        for case let .program(executable) in scopes.entries.map(\.scope) {
            let key = executable.lowercased()
            record.entries[key] = scopes.games[key]
        }
        return record
    }

    /// This record with what `written` changed from `previous` put back, for
    /// a write that failed. An entry something else changed since is kept.
    func reverting(_ written: GameDLLOverrideRecord, to previous: GameDLLOverrideRecord) -> GameDLLOverrideRecord {
        var record = self
        for key in Set(written.entries.keys).union(previous.entries.keys)
            where written.entries[key] != previous.entries[key] && entries[key] == written.entries[key] {
            record.entries[key] = previous.entries[key]
        }
        return record
    }
}

extension Wine {
    /// The scopes one launch writes, each executable at most once: the first
    /// set given for an executable wins, compared without case as Wine does.
    public struct DLLOverrideScopes {
        private(set) var entries: [(scope: DLLOverrideScope, overrides: String)]
        private var taken: Set<String> = []
        /// The game entries among `entries`, by lowercased executable name.
        private(set) var games: [String: GameDLLOverrideRecord.Entry] = [:]

        init(bottle overrides: String) {
            entries = [(scope: .bottle, overrides: overrides)]
        }

        mutating func add(_ executables: [String], _ overrides: String) {
            for executable in executables
                where Self.isKeySegment(executable) && taken.insert(executable.lowercased()).inserted {
                entries.append((scope: .program(executable), overrides: overrides))
            }
        }

        /// Adds a game's entry, recorded with what it was composed from, unless
        /// its executable already has a set.
        mutating func add(game entry: GameDLLOverrideRecord.Entry, _ overrides: String) {
            guard !contains(entry.executable) else { return }
            add([entry.executable], overrides)
            if contains(entry.executable) {
                games[entry.executable.lowercased()] = entry
            }
        }

        /// Adds a key of settings (``DLLOverrideScope/ownedValueNames``) once, and nothing else.
        mutating func add(settings scope: DLLOverrideScope, _ values: String) {
            guard scope.ownedValueNames != nil, !entries.contains(where: { $0.scope == scope }) else { return }
            entries.append((scope: scope, overrides: values))
        }

        /// Whether `executable` already has its set, compared without case.
        func contains(_ executable: String) -> Bool {
            taken.contains(executable.lowercased())
        }

        /// Whether the name can go into an `AppDefaults` key header. A macOS
        /// file name can hold a line break, which ends the header early in
        /// the `.reg` document: Wine drops it, and that program's values land
        /// in the key before it. A backslash would make a subkey. Neither can
        /// be a Windows image name, so no process would match the entry. Only
        /// control codes count, not format characters: a zero-width non-joiner
        /// is an ordinary part of Persian words, and a file name with one is a
        /// real program.
        static func isKeySegment(_ executable: String) -> Bool {
            !executable.isEmpty && !executable.contains("\\")
                && !executable.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
    }

    /// The GameDB configuration applied to a bottle, with the executables of
    /// the game it is for.
    struct AppliedGameConfiguration: Equatable {
        /// The applied entry and variant.
        let id: String
        /// The lowercased executable names of the applied entry's game.
        let executables: Set<String>
    }

    /// The configuration applied to the bottle at `bottleURL`, or `nil` when none is.
    static func appliedGameConfiguration(
        bottleURL: URL, entries: () -> [GameDBEntry] = GameDBLoader.loadDefaults
    ) -> AppliedGameConfiguration? {
        guard let snapshot = GameConfigSnapshot.load(from: bottleURL) else { return nil }
        let names = entries().first { $0.id == snapshot.appliedEntryId }?.exeNames ?? []
        return AppliedGameConfiguration(
            id: "\(snapshot.appliedEntryId)/\(snapshot.appliedVariantId)",
            executables: Set(names.map { $0.lowercased() })
        )
    }

    /// What a game's plan entry is composed from beyond the plan itself: the
    /// bottle's own set (its backend, what Recommended resolves to, its custom
    /// overrides), the GameDB configuration applied to the bottle when it is
    /// this game's, and which builtin is behind `d3d12`. A change to any of
    /// them can change the plan. Another game's configuration cannot: a launch
    /// uses an applied variant only for the game it belongs to.
    static func gamePlanInputs(
        bottleOverrides: String, applied: AppliedGameConfiguration?, executable: String, builtinD3D12IsD3DMetal: Bool
    ) -> String {
        let gamedb = applied.flatMap { $0.executables.contains(executable.lowercased()) ? $0.id : nil } ?? "none"
        return "bottle=\(canonicalDLLOverrides(bottleOverrides))|gamedb=\(gamedb)|d3d12=\(builtinD3D12IsD3DMetal)"
    }

    /// What a program's own-settings entry is composed from: the set its
    /// persisted overrides compose over the bottle's.
    static func ownSettingsInputs(_ overrides: String) -> String {
        "own=\(canonicalDLLOverrides(overrides))"
    }

    /// An override string in one spelling, whatever order and case it was built in.
    static func canonicalDLLOverrides(_ overrides: String) -> String {
        let parsed = parseDLLOverrides(overrides)
        return parsed.keys.sorted { $0.lowercased() < $1.lowercased() }
            .map { "\($0.lowercased())=\(parsed[$0] ?? "")" }.joined(separator: ";")
    }

    /// Where `url` is, relative to the bottle, or `nil` outside it.
    static func gameProgramPath(_ url: URL, bottleURL: URL) -> String? {
        let bottle = bottleURL.standardizedFileURL.path(percentEncoded: false)
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let prefix = bottle.hasSuffix("/") ? bottle : bottle + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
    }

    /// The game entry for an executable written with `overrides`, or `nil` for
    /// one that is not recorded: the Rockstar chain keeps its own entries, and
    /// an own-settings entry needs a program in the bottle, since a later
    /// launch reads those settings back from there to tell whether they changed.
    static func gameEntry(
        _ executable: String, inputs: String, program: URL?, bottleURL: URL, ownSettings: Bool = false
    ) -> GameDLLOverrideRecord.Entry? {
        guard !LauncherType.rockstar.chainExecutables.contains(where: { $0.lowercased() == executable.lowercased() })
        else { return nil }
        let path = program.flatMap { gameProgramPath($0, bottleURL: bottleURL) }
        guard path != nil || !ownSettings else { return nil }
        return GameDLLOverrideRecord.Entry(
            executable: executable,
            inputs: inputs,
            program: path,
            ownSettings: ownSettings
        )
    }

    /// Brings the game entries an earlier launch wrote in step with what they
    /// would be composed from now, for each one this launch does not write.
    ///
    /// A program that has persisted overrides gets the set they compose, as a
    /// launch of it from the Programs tab writes. Any other entry whose inputs
    /// changed is taken back: Whisky removes what it wrote there, and the game
    /// follows the bottle's own overrides until its next launch from Whisky
    /// writes its plan again. Values another tool wrote stay, since a take-back
    /// removes only the names Whisky could have written
    /// (``registryDocument(for:record:ownedValues:)``).
    ///
    /// - Parameters:
    ///   - scopes: This launch's scopes, which the entries are added after.
    ///   - record: The game entries earlier launches wrote.
    ///   - planInputs: What an executable's plan entry would be composed from now.
    ///   - bottleURL: The bottle the entries are in.
    ///   - ownSettings: The set a program's persisted overrides compose, or
    ///     `nil` for one without any, as `ownSettingsDLLOverrides` composes it.
    static func addStaleGameEntryScopes(
        to scopes: inout DLLOverrideScopes, record: GameDLLOverrideRecord, planInputs: (String) -> String,
        bottleURL: URL, ownSettings: (URL) -> String?
    ) {
        for key in record.entries.keys.sorted() {
            guard let entry = record.entries[key], !scopes.contains(entry.executable) else { continue }
            if let url = entry.program.map({ bottleURL.appending(path: $0) }), let own = ownSettings(url) {
                let inputs = ownSettingsInputs(own)
                guard !entry.ownSettings || entry.inputs != inputs else { continue }
                var rewritten = entry
                rewritten.inputs = inputs
                rewritten.ownSettings = true
                scopes.add(game: rewritten, own)
                dllOverrideLogger.info("\(entry.executable, privacy: .public): rewritten from its own settings")
            } else if entry.ownSettings || entry.inputs != planInputs(entry.executable) {
                scopes.add([entry.executable], "")
                dllOverrideLogger.info(
                    "\(entry.executable, privacy: .public): its plan's inputs changed, taking back its entry"
                )
            }
        }
    }

    /// Records this launch's game entries before they are written, and writes
    /// them, putting the record back if the write fails. A record that cannot
    /// be saved fails the launch before anything is written, as a failed write
    /// does: an entry written without its record could never be taken back.
    ///
    /// Before rather than after the write: a launch decides from the record
    /// what is stale, and the per-bottle sync imports in the order launches
    /// hand their scopes over. Recorded only after its import, a launch that
    /// rewrote a game's plan could be followed by one that, deciding from the
    /// older record, took that fresh plan back in the next import.
    @MainActor
    static func writeRecordingGameEntries(
        _ scopes: DLLOverrideScopes, record: GameDLLOverrideRecord, bottle: Bottle, writer: DLLOverrideWriter
    ) async throws {
        let written = record.updated(with: scopes)
        let changed = written != record
        if changed {
            do {
                try written.save(to: bottle.url)
            } catch {
                dllOverrideLogger.error("Could not record the game entries to write: \(error.localizedDescription)")
                throw error
            }
        }
        do {
            try await writer(bottle, scopes.entries)
        } catch {
            if changed {
                try? GameDLLOverrideRecord.load(from: bottle.url).reverting(written, to: record).save(to: bottle.url)
            }
            throw error
        }
    }
}

extension Wine {
    /// One launch's view of the bottle's game entries: what a game's entry is
    /// composed from now, and what earlier launches recorded.
    @MainActor
    struct GameEntries {
        let bottle: Bottle
        let record: GameDLLOverrideRecord
        let planInputs: (String) -> String
        let ownSettings: (URL) -> String?

        /// - Parameters:
        ///   - bottle: The bottle the launch is in.
        ///   - bottleOverrides: The bottle scope's set this launch writes.
        ///   - recommendedBackend: What `.recommended` resolves to for the bottle.
        ///   - builtinD3D12IsD3DMetal: Whether the runtime's builtin `d3d12` is D3DMetal's.
        init(
            bottle: Bottle, bottleOverrides: String, recommendedBackend: GraphicsBackend?, builtinD3D12IsD3DMetal: Bool
        ) {
            self.bottle = bottle
            record = GameDLLOverrideRecord.load(from: bottle.url)
            let applied = appliedGameConfiguration(bottleURL: bottle.url)
            planInputs = { executable in
                gamePlanInputs(
                    bottleOverrides: bottleOverrides, applied: applied, executable: executable,
                    builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal
                )
            }
            ownSettings = { program in
                ownSettingsDLLOverrides(
                    for: [program], bottle: bottle,
                    recommendedBackend: recommendedBackend, builtinD3D12IsD3DMetal: builtinD3D12IsD3DMetal
                ).first?.overrides
            }
        }

        /// The entry of a directly launched executable, recorded when it is a game.
        func add(launched url: URL, _ overrides: String, isGame: Bool, to scopes: inout DLLOverrideScopes) {
            let own = isGame ? ownSettings(url) : nil
            guard isGame, let game = gameEntry(
                url.lastPathComponent, inputs: own.map(ownSettingsInputs) ?? planInputs(url.lastPathComponent),
                program: url, bottleURL: bottle.url, ownSettings: own != nil
            )
            else {
                scopes.add([url.lastPathComponent], overrides)
                return
            }
            scopes.add(game: game, overrides)
        }

        /// The entries of the executables a launch leaves on their own settings.
        func add(ownSettings executables: [URL], to scopes: inout DLLOverrideScopes) {
            for program in executables {
                guard let own = ownSettings(program) else { continue }
                let name = program.lastPathComponent
                if let game = gameEntry(
                    name, inputs: ownSettingsInputs(own), program: program, bottleURL: bottle.url, ownSettings: true
                ) {
                    scopes.add(game: game, own)
                } else {
                    scopes.add([name], own)
                }
            }
        }

        /// A game's plan, in the entries of the executables it runs as.
        func add(plan: String, executables: [String], at urls: [URL], to scopes: inout DLLOverrideScopes) {
            for executable in executables {
                let program = urls.first { $0.lastPathComponent.lowercased() == executable.lowercased() }
                let inputs = planInputs(executable)
                if let game = gameEntry(executable, inputs: inputs, program: program, bottleURL: bottle.url) {
                    scopes.add(game: game, plan)
                } else {
                    scopes.add([executable], plan)
                }
            }
        }

        /// ``Wine/addStaleGameEntryScopes(to:record:planInputs:bottleURL:ownSettings:)`` for this launch.
        func addStaleEntries(to scopes: inout DLLOverrideScopes) {
            addStaleGameEntryScopes(
                to: &scopes, record: record, planInputs: planInputs, bottleURL: bottle.url, ownSettings: ownSettings
            )
        }

        /// ``Wine/writeRecordingGameEntries(_:record:bottle:writer:)`` for this launch.
        func write(_ scopes: DLLOverrideScopes, writer: DLLOverrideWriter) async throws {
            try await writeRecordingGameEntries(scopes, record: record, bottle: bottle, writer: writer)
        }
    }
}
