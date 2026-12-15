//
//  GPTKImporter+BottleCopies.swift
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

/// Keeps a bottle's own copies of the payload's DLLs in step with the runtime.
///
/// A prefix update copies every builtin in `lib/wine` into the bottle's
/// `system32`, the real file rather than a stub. Those copies are not
/// placeholders the loader looks past: a copy the runtime no longer has is
/// loaded as it is, and one that differs from the runtime's can be loaded in
/// its place. A prefix update only runs when the runtime's `wine.inf` changes,
/// and deploying, swapping or removing a payload never changes it, so the
/// copies a bottle took from one payload stay after the runtime has moved on.
///
/// That is frankea/Whisky#463: a bottle updated while GPTK 4.0 beta 2 had the
/// D3D12 interposer in the slot kept the interposer as its `d3d12.dll`, and
/// the `d3dmt.dll` it forwards to, after beta 4 went in without them. The
/// interposer then loaded Apple's DLL under a name whose unix half was gone,
/// and every D3D12 game failed with `d3dmt.dll err=1114`. Beta 2's
/// `nvapi64.dll` and `nvngx.dll` stayed behind the same way.
extension GPTKImporter {
    /// Every `system32` name a payload, its bridges or the interposers can put
    /// a builtin under.
    static let bottleCopyNames: [String] = forwarderDLLNames
        + [nvapiBridgeName, metalFXBridgeName]
        + interposers.map(\.renamedName)

    /// The names only a payload puts in the runtime: Wine ships no `nvngx.dll`
    /// and no renamed interposer target, so a runtime without one of these has
    /// had it taken out. Wine ships the forwarders and an `nvapi64.dll` of its
    /// own, so a runtime missing one of those is incomplete, say from a deploy
    /// that stopped halfway, and a bottle's copy is all that still works.
    static let payloadOnlyCopyNames: Set<String> = Set([metalFXBridgeName] + interposers.map(\.renamedName))

    /// Brings `bottle`'s copies of the payload's DLLs in line with the runtime,
    /// the way a prefix update would.
    ///
    /// Only builtin-marked copies are touched: those are what a prefix update
    /// or this app wrote. A native DLL under one of the names is someone's own,
    /// or a backend's, like DXVK's or the Rockstar launcher's stripped copy of
    /// Wine's `d3d11`, and stays.
    ///
    /// - A copy whose name the runtime has as a builtin becomes the runtime's
    ///   file, when it differs.
    /// - A copy of a payload-only name the runtime has no file for is removed.
    ///   Nothing in the runtime backs it any more, and the loader would run it
    ///   as it is. A copy of a name Wine ships stays when the runtime lacks it,
    ///   and while a forwarder is missing from the runtime nothing is removed.
    ///
    /// No other copy is created, so which bottles have a MetalFX placeholder,
    /// say, stays ``Wine/applyMetalFX(bottle:backend:libraryFolder:)``'s call.
    /// The exception is each installed interposer's renamed placeholder, which
    /// its shim cannot work without.
    /// Nothing happens without a runtime to compare against, and nothing while
    /// a deploy, import or removal holds the runtime: launches run on the main
    /// actor and must not wait for one, and the next launch catches up.
    ///
    /// Cheap enough for every launch: one read of each of a handful of small
    /// files, and a write only when something changed.
    ///
    /// - Returns: The names that were replaced or removed.
    @discardableResult
    static func refreshPayloadCopies(inBottle bottle: URL, fromLibraryFolder folder: URL) -> [String] {
        guard mutationLock.try() else {
            logger.info("Left the bottle's payload DLLs for the next launch, the runtime is being changed")
            return []
        }
        defer { mutationLock.unlock() }
        return refreshPayloadCopiesHoldingLock(inBottle: bottle, fromLibraryFolder: folder)
    }

    /// The body of ``refreshPayloadCopies(inBottle:fromLibraryFolder:)``, for a
    /// caller that already holds ``mutationLock`` or, in tests, owns the
    /// runtime outright.
    @discardableResult
    static func refreshPayloadCopiesHoldingLock(inBottle bottle: URL, fromLibraryFolder folder: URL) -> [String] {
        let fileManager = FileManager.default
        let peDir = folder.appending(path: "Wine").appending(path: "lib").appending(path: "wine")
            .appending(path: "x86_64-windows")
        let system32 = bottle.appending(path: "drive_c").appending(path: "windows").appending(path: "system32")
        guard fileManager.fileExists(atPath: peDir.path(percentEncoded: false)),
              fileManager.fileExists(atPath: system32.path(percentEncoded: false))
        else { return [] }

        let runtimeIsWhole = hasEveryForwarder(peDir)
        var changed: [String] = []
        for name in bottleCopyNames {
            let copy = system32.appending(path: name)
            guard fileManager.fileExists(atPath: copy.path(percentEncoded: false)),
                  Wine.carriesBuiltinMarker(copy)
            else { continue }

            let runtimeFile = peDir.appending(path: name)
            if fileManager.fileExists(atPath: runtimeFile.path(percentEncoded: false)) {
                // A runtime file that is not a builtin is not what a prefix
                // update would copy, so it is not this method's to copy either.
                if Wine.carriesBuiltinMarker(runtimeFile), replaceCopy(copy, with: runtimeFile, named: name) {
                    changed.append(name)
                }
            } else if runtimeIsWhole, payloadOnlyCopyNames.contains(name),
                      !slotStillNeeds(name, system32: system32, libraryFolder: folder) {
                do {
                    try fileManager.removeItem(at: copy)
                    changed.append(name)
                    logger.info("Removed the bottle's \(name, privacy: .public), the runtime no longer has it")
                } catch {
                    let failed = "Removing the bottle's \(name) failed"
                    logger.error("\(failed, privacy: .public): \(error.localizedDescription)")
                }
            }
        }
        // A bottle whose d3d12.dll or dxgi.dll just became an interposer needs
        // the placeholder that lets the shim reach the renamed DLL: without it
        // the loader never looks in the builtin directory for that name.
        for interposer in interposers where isInstalled(interposer, inLibraryFolder: folder) {
            seedPlaceholder(for: interposer, inBottle: bottle, fromLibraryFolder: folder)
        }
        return changed
    }

    /// Whether `peDir` holds every forwarder Wine ships. One missing means an
    /// incomplete runtime, say from a deploy that stopped halfway, and nothing
    /// is removed from a bottle then: its copies may be all that still lets
    /// D3D load, and an interposer kept in a bottle needs its renamed DLL.
    private static func hasEveryForwarder(_ peDir: URL) -> Bool {
        let missing = forwarderDLLNames.filter {
            !FileManager.default.fileExists(atPath: peDir.appending(path: $0).path(percentEncoded: false))
        }
        guard missing.isEmpty else {
            let names = missing.joined(separator: ", ")
            logger.error("The runtime is missing \(names, privacy: .public), so no bottle DLL was removed")
            return false
        }
        return true
    }

    /// Whether an interposer's renamed DLL has to stay in the bottle although
    /// the runtime has none. The bottle's slot is a builtin that may be the
    /// shim forwarding to it: one that is not the runtime's, because replacing
    /// it failed or the runtime's file is not a builtin, or one that is, while
    /// the runtime's slot is the interposer itself and the runtime has lost
    /// the renamed DLL beside it.
    private static func slotStillNeeds(_ name: String, system32: URL, libraryFolder folder: URL) -> Bool {
        guard let interposer = interposers.first(where: { $0.renamedName == name }) else { return false }
        let slot = system32.appending(path: interposer.slotName)
        let runtimeSlot = folder.appending(path: "Wine").appending(path: "lib").appending(path: "wine")
            .appending(path: "x86_64-windows").appending(path: interposer.slotName)
        guard FileManager.default.fileExists(atPath: slot.path(percentEncoded: false)),
              Wine.carriesBuiltinMarker(slot)
        else { return false }
        let slotIsRuntimes = FileManager.default.contentsEqual(
            atPath: slot.path(percentEncoded: false), andPath: runtimeSlot.path(percentEncoded: false)
        )
        guard !slotIsRuntimes || isInstalled(interposer, inLibraryFolder: folder) else { return false }
        let kept = "Kept the bottle's \(name), its \(interposer.slotName) still needs it"
        logger.error("\(kept, privacy: .public)")
        return true
    }

    /// Makes `copy` the runtime's file when they differ.
    ///
    /// - Returns: Whether the copy was replaced.
    private static func replaceCopy(_ copy: URL, with runtimeFile: URL, named name: String) -> Bool {
        do {
            guard try FileManager.default.installFileIfContentDiffers(at: copy, from: runtimeFile) else {
                return false
            }
            logger.info("Replaced the bottle's stale \(name, privacy: .public) with the runtime's")
            return true
        } catch {
            let failed = "Replacing the bottle's \(name) failed"
            logger.error("\(failed, privacy: .public): \(error.localizedDescription)")
            return false
        }
    }
}
