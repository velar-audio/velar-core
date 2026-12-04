// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation

/// Takes over settings and data of earlier versions on the first start of this version.
///
/// Earlier builds used a different bundle identifier and data folder. macOS keys the settings
/// (UserDefaults) by the bundle identifier, so without this step all rooms, speaker systems,
/// MIDI assignments and panel settings would appear to be gone. Runs once, before anything else.
enum LegacyMigration {
    /// Identifier and data folder of the earlier builds – only needed here, to find their data.
    private static let previousBundleID = "de.roomcorrect.app"
    private static let previousFolder = "RoomCorrect"
    private static let doneKey = "legacyMigrationDone"

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }

        // Settings: copy the earlier domain, but only into an empty one (never overwrite)
        if let bundleID = Bundle.main.bundleIdentifier, bundleID != previousBundleID,
           defaults.persistentDomain(forName: bundleID)?.isEmpty ?? true,
           let old = defaults.persistentDomain(forName: previousBundleID), !old.isEmpty {
            defaults.setPersistentDomain(old, forName: bundleID)
        }

        // Data (Rooms, RoomSettings.json, Systems.json): rename the folder if the new one does not exist yet
        let fm = FileManager.default
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let oldDir = support.appendingPathComponent(previousFolder, isDirectory: true)
            let newDir = support.appendingPathComponent(RoomLibrary.folderName, isDirectory: true)
            if fm.fileExists(atPath: oldDir.path) && !fm.fileExists(atPath: newDir.path) {
                try? fm.moveItem(at: oldDir, to: newDir)
            }
        }
        defaults.set(true, forKey: doneKey)
    }
}
