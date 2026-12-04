// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit

@main
struct VelarCoreApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    init() {
        // vor allem anderen: Einstellungen und Daten früherer Versionen übernehmen
        LegacyMigration.run()
    }

    var body: some Scene {
        // Main window: analog faceplate
        Window("Velar Core", id: "main") {
            MainPanelView()
                .environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands { AppCommands() }

        // Goniometer + correlation meter (opened by clicking „Velar.Audio“, ⌘G or the menu bar)
        Window("Goniometer", id: "gonio") {
            GonioWindowView()
                .environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.trailing)

        // Spectrum analyzer (opened by clicking „Velar Core“, ⇧⌘A or the menu bar)
        Window("Spectrum Analyzer", id: "spectrum") {
            SpectrumWindowView()
                .environmentObject(model)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.bottom)

        // Settings: rooms / speakers, devices, level, filter slopes
        Window("Velar Core – Settings", id: "prefs") {
            ContentView()
                .environmentObject(model)
                // sidebar (≥ 280) + settings (≥ 1100) – nothing is cut off or slides under the sidebar
                .frame(minWidth: 1400, minHeight: 820)
        }
        .defaultSize(width: 1520, height: 980)

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.enabled ? "waveform.circle.fill" : "waveform.circle")
        }
    }
}

struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: "prefs") }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .toolbar) {
            WindowSizeCommands()
            Divider()
            Button("Goniometer") {
                openWindow(id: "gonio")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("g", modifiers: .command)
            Button("Spectrum Analyzer") {
                openWindow(id: "spectrum")
                NSApp.activate(ignoringOtherApps: true)
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.launch()
    }
    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.shutdown()
    }
    /// Closing the window does not quit – Velar Core keeps running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle("Room Correction", isOn: $model.enabled)
        Text(model.statusLine)
        Divider()
        Picker("Room / Speaker", selection: $model.outputSelection) {
            ForEach(model.rooms) { room in Text(room.name).tag("room:" + room.name) }
            if model.systems.contains(where: { !$0.speakers.isEmpty }) {
                Divider()
                ForEach(model.systems.filter { !$0.speakers.isEmpty }) { sys in
                    Text("\(sys.name) (system)").tag("sys:" + sys.id.uuidString)
                }
            }
        }
        .pickerStyle(.inline)
        Divider()
        Toggle("Low Cut", isOn: $model.lowCutOn)
        Toggle("High Cut", isOn: $model.highCutOn)
        Toggle("Mono", isOn: $model.mono)
        Toggle("Mid Focus", isOn: $model.midFocus)
        Divider()
        Picker("Meter", selection: $model.meterMode) {
            ForEach(MeterMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Divider()
        Picker("Window Size", selection: $model.uiScale) {
            ForEach(AppModel.uiScales.reversed(), id: \.self) { scale in
                Text("\(Int(scale * 100)) %").tag(scale)
            }
        }
        Divider()
        Button("Open Velar Core…") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Goniometer…") {
            openWindow(id: "gonio")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Spectrum Analyzer…") {
            openWindow(id: "spectrum")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Settings…") {
            openWindow(id: "prefs")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit Velar Core") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

/// View › Window Size (observes the model so the checkmarks stay current)
struct WindowSizeCommands: View {
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        Picker("Main Window Size", selection: $model.uiScale) {
            ForEach(AppModel.uiScales.reversed(), id: \.self) { scale in
                Text("\(Int(scale * 100)) %").tag(scale)
            }
        }
        // apply to the window in front: main window, goniometer or analyzer
        Button("Actual Size") { model.zoomActual() }
            .keyboardShortcut("0", modifiers: .command)
        Button("Larger") { model.zoomIn() }
            .keyboardShortcut("+", modifiers: .command)
        Button("Smaller") { model.zoomOut() }
            .keyboardShortcut("-", modifiers: .command)
    }
}
