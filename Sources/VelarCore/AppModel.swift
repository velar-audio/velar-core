// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation
import AppKit
import ServiceManagement
import UniformTypeIdentifiers
import CEngine

struct AudioDevice: Identifiable, Hashable {
    let id: UInt32
    let name: String
    let uid: String
    let inputs: Int
    let outputs: Int
    var bluetooth = false
    var rates: [Double] = []                         // unterstützte Sample-Raten
    var isVirtual: Bool { name.localizedCaseInsensitiveContains("BlackHole") }
}

/// Zentrale Steuerung: Räume, Geräte, Engine, automatische Sample-Rate-Umschaltung.
/// Kurze Meldung im Hauptfenster: Ausgabegerät fehlt bzw. ist wieder verbunden
struct DeviceNotice: Equatable {
    let id = UUID()
    let text: String
    let connected: Bool
}

final class AppModel: ObservableObject {
    static let shared = AppModel()

    private let defaults = UserDefaults.standard
    private let engineQ = DispatchQueue(label: "audio.velar.core.engine", qos: .userInitiated)
    private var timer: Timer?
    private var tickCount = 0
    private var previousDefaultOutput: UInt32?
    private var lastRoomsSignature: [Room] = []
    private var suppressFilterReload = false
    // Engine-Buchhaltung für Lautsprechersysteme
    private var activeOutputID: UInt32 = 0                 // Gerät, auf dem die Engine ausgibt (ggf. Aggregat)
    private var activeOutputName = ""
    private var engineSpeakerIndex: [UUID: Int] = [:]      // Lautsprecher → Index in der Engine
    private var engineSystemStructure: [SpeakerConfig.Structure] = []
    private var engineSystemDevices: [String] = []         // tatsächlich benutzte Geräte (Reihenfolge = Kanäle)
    private var engineCorrectionKey = ""
    private var systemsSaveWork: DispatchWorkItem?
    private var systemBuildsPending = 0                    // System wird gerade neu aufgebaut (Live-EQ wartet darauf)
    private var systemEQStale = false                      // EQ während des Aufbaus geändert → danach nachführen
    // Einstellungen je Room / Speaker bzw. System (oberer Teil der Einstellungen)
    private enum PresetKey: Equatable { case room(String), system(UUID) }
    private var loadedPresetKey: PresetKey?                // zu welchem Preset die aktuellen Werte gehören
    private var loadingPreset = false
    private var presetSaveWork: DispatchWorkItem?
    // Ausgabegerät fehlt (z. B. Bluetooth-Kopfhörer aus): Engine aus, kein Ersatzgerät – verbindet sich, sobald es da ist
    private var waitingUIDs: [String] = []
    private var knownOutputNames: [String: String] = [:]   // UID → Name, damit fehlende Geräte benannt werden können
    private var lastWaitStart = Date.distantPast

    // MARK: Einstellungen (gespeichert)

    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "enabled"); let b = enabled; engineQ.async { vc_engine_set_bypass(b ? 0 : 1) } }
    }
    @Published var activeRoomName: String {
        didSet {
            defaults.set(activeRoomName, forKey: "activeRoom")
            guard oldValue != activeRoomName else { return }
            let restarted = presetDidChange(allowRestart: true)      // Einstellungen dieses Room / Speaker laden
            if !suppressFilterReload && !restarted { loadFilter() }
        }
    }
    @Published var gainDb: Double {
        didSet { defaults.set(gainDb, forKey: "gainDb"); let g = Float(gainDb); engineQ.async { vc_engine_set_gain_db(g) }; panelChanged() }
    }
    @Published var autoRouteSystemOutput: Bool {
        didSet { defaults.set(autoRouteSystemOutput, forKey: "autoRoute"); if autoRouteSystemOutput { routeSystemOutput() } }
    }
    // Klangfilter (Hauptfenster)
    // (gespeichert je Room / Speaker bzw. System – panelChanged)
    @Published var lowCutOn: Bool    { didSet { defaults.set(lowCutOn, forKey: "lowCutOn"); pushDSP(); panelChanged() } }
    @Published var lowCutHz: Double  { didSet { defaults.set(lowCutHz, forKey: "lowCutHz"); pushDSP(); panelChanged() } }
    @Published var highCutOn: Bool   { didSet { defaults.set(highCutOn, forKey: "highCutOn"); pushDSP(); panelChanged() } }
    @Published var highCutHz: Double { didSet { defaults.set(highCutHz, forKey: "highCutHz"); pushDSP(); panelChanged() } }
    @Published var mono: Bool        { didSet { defaults.set(mono, forKey: "mono"); pushDSP(); panelChanged() } }
    /// 0 = Dual Mono, 1 = True Mono Left, 2 = True Mono Right
    @Published var monoMode: Int     { didSet { defaults.set(monoMode, forKey: "monoMode"); pushDSP(); panelChanged() } }
    @Published var meterMode: MeterMode { didSet { defaults.set(meterMode.rawValue, forKey: "meterMode") } }
    @Published var midFocus: Bool    { didSet { defaults.set(midFocus, forKey: "midFocus"); pushDSP(); panelChanged() } }
    /// true = 12 dB/Oktave, false = 6 dB/Oktave
    @Published var cutSlope12: Bool  { didSet { defaults.set(cutSlope12, forKey: "cutSlope12"); pushDSP(); panelChanged() } }
    @Published var midSlope12: Bool  { didSet { defaults.set(midSlope12, forKey: "midSlope12"); pushDSP(); panelChanged() } }
    /// Sample-Rate: 0 = Auto (Rate des Ausgabegeräts, folgt Änderungen), sonst fest (gespeichert je Room / Speaker bzw. System)
    @Published var sampleRateSetting: Double {
        didSet {
            defaults.set(sampleRateSetting, forKey: "sampleRate")
            panelChanged()
            if !loadingPreset && oldValue != sampleRateSetting && (engineRunning || waitingForOutput != nil) { startEngine() }
        }
    }
    /// Clock drift compensation between BlackHole (computer clock) and the output device (own crystal)
    @Published var clockSync: Bool   { didSet { defaults.set(clockSync, forKey: "clockSync"); pushDSP() } }

    /// Size of the main window (1.0 = 800 × 522 pt)
    @Published var uiScale: Double { didSet { defaults.set(uiScale, forKey: "uiScale") } }
    /// Size of the goniometer window (own value, 1.0 = 380 × 540 pt)
    @Published var gonioScale: Double { didSet { defaults.set(gonioScale, forKey: "gonioScale") } }
    /// Speaker systems (multi-way with crossover), stored in Systems.json
    @Published var systems: [SpeakerSystem] = [] {
        didSet { if systems != oldValue { scheduleSystemsSave(); systemsDidChange(from: oldValue) } }
    }
    /// Active system – nil = stereo operation with the selected Room / Speaker
    @Published var activeSystemID: UUID? = nil {
        didSet {
            defaults.set(activeSystemID?.uuidString, forKey: "activeSystem")
            if oldValue != activeSystemID {
                presetDidChange(allowRestart: false)    // Einstellungen des Systems (bzw. des Room / Speaker) laden
                startEngine()
            }
        }
    }
    var activeSystem: SpeakerSystem? { systems.first { $0.id == activeSystemID } }
    /// System mode = an active system with at least one speaker
    var isSystemMode: Bool { !(activeSystem?.speakers.isEmpty ?? true) }
    /// Problems with the routing of the active system (missing device, channel out of range …)
    @Published private(set) var systemWarnings: [String] = []

    /// Goniometer source: false = PRE (unprocessed input, like the meter), true = POST (what the speakers get)
    @Published var gonioPost: Bool {
        didSet {
            defaults.set(gonioPost, forKey: "gonioPost")
            vc_scope_set_source(gonioPost ? 1 : 0)
            GonioModel.shared.clearTrace()
        }
    }
    static let uiScales: [Double] = [0.25, 0.5, 0.75, 1.0]

    static let lowCutRange: ClosedRange<Double> = 20...200
    static let highCutRange: ClosedRange<Double> = 2000...20000

    @Published private(set) var inputUID: String
    @Published private(set) var outputUID: String
    @Published private(set) var blockSize: Int
    @Published var launchAtLogin: Bool = false

    // MARK: Zustand

    @Published private(set) var rooms: [Room] = []
    @Published private(set) var devices: [AudioDevice] = []
    @Published private(set) var engineRunning = false
    @Published private(set) var currentRate: Double = 0
    @Published private(set) var activeFilterText = "–"
    @Published private(set) var activeFilterResampled = false
    @Published private(set) var activeFilterRate: Int = 0
    @Published private(set) var warning: String?
    @Published private(set) var filterError: String?
    /// Which kinds of correction run right now (indicator under the Room / Speaker display)
    @Published private(set) var activeCorrection = ActiveCorrection()
    @Published private(set) var systemOutputRouted = true
    /// Name des fehlenden Ausgabegeräts, auf das gewartet wird (nil = nicht wartend). Solange: keine Ausgabe.
    @Published private(set) var waitingForOutput: String?
    /// Kurze Meldung im Hauptfenster (Gerät fehlt / verbunden), verschwindet nach einigen Sekunden
    @Published private(set) var deviceNotice: DeviceNotice?

    var virtualDeviceMissing: Bool { !devices.contains { $0.isVirtual && $0.inputs > 0 } }
    var inputDevices: [AudioDevice] { devices.filter { $0.inputs > 0 } }
    var outputDevices: [AudioDevice] {
        devices.filter { $0.outputs > 0 && $0.uid != inputUID && !$0.isVirtual && !$0.uid.hasPrefix("audio.velar.core.system") }
    }
    var activeRoom: Room? { rooms.first { $0.name == activeRoomName } }

    /// Faltungsblock: mindestens 256 Samples (kleinere Blöcke kosten bei langen Filtern unverhältnismäßig viel CPU)
    static func convBlock(_ blockSize: Int) -> Int { max(blockSize, 256) }

    /// Puffer des Audiogeräts je Callback (Ultra Low 64, Very Low 128, Low 256, sonst 512). Was das Gerät
    /// tatsächlich nimmt, meldet die Engine (Bluetooth: mindestens 512).
    var hwFrames: Int { hwActual > 0 ? hwActual : min(blockSize, 512) }
    @Published private(set) var hwActual: Int = 0

    /// Lautheitsangleich der laufenden Faltungen je Room / Speaker (dB)
    @Published private(set) var levelMatchDb: [String: Float] = [:]

    /// Abstand zwischen BlackHole und Ausgabe; wächst nach Aussetzern von selbst (Engine meldet den aktuellen Wert)
    @Published private(set) var ringFrames: Int = 0

    /// Gesamtlatenz: Eingangspuffer + Sicherheitsabstand + Ausgangspuffer, nur die Faltung braucht zusätzlich einen Block.
    /// Equalizer und „kein Filter“ fügen nichts hinzu.
    var latencyMs: Double {
        let rate = currentRate > 0 ? currentRate : 48000
        let hw = hwFrames
        let ring = ringFrames > 0 ? ringFrames : (hw <= 128 ? 2 * hw : 3 * hw) + 32
        let conv = activeCorrection.convolution ? AppModel.convBlock(blockSize) : 0
        return Double(conv + ring + 2 * hw) / rate * 1000
    }

    var statusLine: String {
        if let w = waitingForOutput { return "Waiting for \(w) – no output" }
        guard engineRunning else { return "Stopped" }
        let rate = RateFormat.text(Int(currentRate))
        if isSystemMode, let sys = activeSystem {
            return "\(sys.name) · \(sys.speakers.count) speakers · \(rate)\(enabled ? "" : " · bypassed")"
        }
        if !enabled { return "Bypassed · \(rate)" }
        if activeFilterRate == 0 { return "No filter · \(rate)" }
        if activeCorrection.equalizer { return "\(activeRoomName) · EQ · \(rate)" }
        return "\(activeRoomName) · \(rate)\(activeFilterResampled ? " (converted)" : "")"
    }

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: ["enabled": true, "gainDb": -6.0, "autoRoute": true, "blockSize": 512,
                               "lowCutHz": 40.0, "highCutHz": 16000.0, "cutSlope12": true, "midSlope12": true,
                               "clockSync": true])
        let sc = d.double(forKey: "uiScale")
        let mainScale = AppModel.uiScales.contains(sc) ? sc : 1.0
        uiScale = mainScale
        let gs = d.double(forKey: "gonioScale")
        gonioScale = AppModel.uiScales.contains(gs) ? gs : mainScale      // bisher folgte es dem Hauptfenster
        lowCutOn = d.bool(forKey: "lowCutOn")
        lowCutHz = min(max(d.double(forKey: "lowCutHz"), AppModel.lowCutRange.lowerBound), AppModel.lowCutRange.upperBound)
        highCutOn = d.bool(forKey: "highCutOn")
        highCutHz = min(max(d.double(forKey: "highCutHz"), AppModel.highCutRange.lowerBound), AppModel.highCutRange.upperBound)
        mono = d.bool(forKey: "mono")
        monoMode = min(max(d.integer(forKey: "monoMode"), 0), 2)
        meterMode = MeterMode(rawValue: d.string(forKey: "meterMode") ?? "") ?? .dbfs
        gonioPost = d.bool(forKey: "gonioPost")
        midFocus = d.bool(forKey: "midFocus")
        cutSlope12 = d.bool(forKey: "cutSlope12")
        midSlope12 = d.bool(forKey: "midSlope12")
        sampleRateSetting = max(0, d.double(forKey: "sampleRate"))
        clockSync = d.bool(forKey: "clockSync")
        enabled = d.bool(forKey: "enabled")
        activeRoomName = d.string(forKey: "activeRoom") ?? "Living Room"
        gainDb = d.double(forKey: "gainDb")
        autoRouteSystemOutput = d.bool(forKey: "autoRoute")
        inputUID = d.string(forKey: "inputUID") ?? ""
        outputUID = d.string(forKey: "outputUID") ?? ""
        knownOutputNames = d.dictionary(forKey: "knownOutputNames") as? [String: String] ?? [:]
        let b = d.integer(forKey: "blockSize")
        blockSize = AppModel.blockSizes.contains(b) ? b : 512
        launchAtLogin = SMAppService.mainApp.status == .enabled
        // Lautsprechersysteme (erst jetzt: alle anderen Eigenschaften sind gesetzt)
        let loadedSystems = SystemStore.load()
        systems = loadedSystems
        if let str = d.string(forKey: "activeSystem"), let id = UUID(uuidString: str),
           loadedSystems.contains(where: { $0.id == id }) {
            activeSystemID = id
        }
    }

    // MARK: Lebenszyklus

    func launch() {
        if !defaults.bool(forKey: "didCreateExamples") {
            _ = RoomLibrary.createRoom(named: "Living Room")
            _ = RoomLibrary.createRoom(named: "Studio")
            defaults.set(true, forKey: "didCreateExamples")
        }
        rescanRooms()
        if activeRoom == nil, let first = rooms.first { activeRoomName = first.name }
        refreshDevices()
        // Einstellungen des aktiven Room / Speaker bzw. Systems laden (erst jetzt sind die Geräte bekannt)
        loadedPresetKey = nil
        presetDidChange(allowRestart: false)

        pushDSP()
        // Typ/EQ eines Room / Speaker geändert → Filter neu oder live nachführen
        RoomSettingsStore.shared.onChange = { name, old, new in
            AppModel.shared.roomSettingsChanged(name, old: old, new: new)
        }
        MidiController.shared.start()                 // der Meter startet, sobald ein Fenster ihn zeigt
        vc_set_devices_callback({ _ in                // Geräte kommen/gehen: CoreAudio meldet es (kein Abfragen)
            DispatchQueue.main.async { AppModel.shared.scheduleDeviceRefresh() }
        }, nil)
        vc_engine_set_rate_callback({ device, rate, _ in
            DispatchQueue.main.async { AppModel.shared.deviceRateChanged(device: device, rate: rate) }
        }, nil)

        startEngine()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    }

    func shutdown() {
        timer?.invalidate()
        let input = device(uid: inputUID), output = device(uid: outputUID)
        engineQ.sync { vc_engine_stop(); vc_aggregate_destroy() }
        // Systemausgabe zurückstellen, damit nach dem Beenden wieder Ton kommt
        if let input, vc_default_output() == input.id {
            let restore = previousDefaultOutput.flatMap { id in devices.first { $0.id == id && !$0.isVirtual }?.id } ?? output?.id
            if let restore { _ = vc_set_default_output(restore) }
        }
    }

    /// 2× pro Sekunde. Setzt veröffentlichte Werte nur, wenn sie sich ändern – jedes Setzen würde
    /// alle Fenster neu zeichnen lassen (das war das Ruckeln beim Tippen).
    private func tick() {
        tickCount += 1
        EngineStats.shared.poll()                     // Ausgangsspitze/Aussetzer: eigenes, kleines Objekt
        engineQ.async { vc_engine_poll() }
        let ring = engineRunning ? Int(vc_engine_ring_frames()) : 0
        if ring != ringFrames { ringFrames = ring }
        let hw = engineRunning ? Int(vc_engine_hw_frames()) : 0
        if hw != hwActual { hwActual = hw }

        if let input = device(uid: inputUID) {
            let routed = vc_default_output() == input.id
            if routed != systemOutputRouted { systemOutputRouted = routed }
        }
        if tickCount % 4 == 0 { rescanRoomsInBackground() }   // alle 2 s, Dateizugriffe nicht auf dem Hauptthread
        // Reserve alle 10 s (sonst meldet CoreAudio Änderungen). Beim Warten auf ein Gerät alle 2 s: Bluetooth-Geräte
        // erscheinen oft erst ohne Ausgänge, und dass die Ausgänge dann bereit sind, meldet CoreAudio nicht.
        if tickCount % 20 == 0 {
            refreshDevices()
        } else if waitingForOutput != nil && tickCount % 4 == 0 {
            refreshDevices(retry: false)
        }
    }

    private var deviceRefreshWork: DispatchWorkItem?

    /// Mehrere Meldungen kurz hintereinander (z. B. beim Zusammenführen von Geräten) → einmal einlesen
    func scheduleDeviceRefresh() {
        deviceRefreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refreshDevices(retry: false) }
        deviceRefreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private var scanInFlight = false
    private let scanQ = DispatchQueue(label: "audio.velar.core.scan", qos: .utility)

    private func rescanRoomsInBackground() {
        guard !scanInFlight else { return }
        scanInFlight = true
        scanQ.async { [weak self] in
            let scanned = RoomLibrary.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanInFlight = false
                self.applyScan(scanned)
            }
        }
    }

    // MARK: Geräte

    func refreshDevices(retry: Bool = true) {
        let n = vc_device_count()
        var list: [AudioDevice] = []
        for i in 0..<n {
            let id = vc_device_id(i)
            var rates = [Double](repeating: 0, count: 16)
            let nr = Int(vc_device_rates(id, &rates, 16))
            list.append(AudioDevice(id: id, name: String(cString: vc_device_name(i)),
                                    uid: String(cString: vc_device_uid(i)),
                                    inputs: Int(vc_device_inputs(i)), outputs: Int(vc_device_outputs(i)),
                                    bluetooth: vc_device_is_bluetooth(id) != 0, rates: Array(rates.prefix(nr))))
        }
        if list != devices { devices = list }
        rememberOutputNames()
        // auf ein fehlendes Gerät warten: sobald eines da ist (mit Ausgängen), starten
        if waitingForOutput != nil {
            let back = waitingUIDs.contains { uid in devices.contains { $0.uid == uid && $0.outputs > 0 } }
            // höchstens alle 1,5 s versuchen (Gerätemeldung und Abfrage können kurz hintereinander kommen)
            if back && !virtualDeviceMissing && Date().timeIntervalSince(lastWaitStart) > 1.5 {
                lastWaitStart = Date()
                startEngine()
            }
            return
        }
        let outputMissing: Bool
        if isSystemMode, let sys = activeSystem {
            // fehlt ein benutztes Gerät – oder ist ein vorher fehlendes zurück? → neu starten
            let available = sys.deviceUIDs.filter { uid in devices.contains { $0.uid == uid && $0.outputs > 0 } }
            outputMissing = available != engineSystemDevices
            if engineRunning && outputMissing { noticeSystemChange(available) }
        } else {
            outputMissing = (device(uid: outputUID)?.outputs ?? 0) == 0
        }
        if engineRunning && (device(uid: inputUID) == nil || outputMissing) {
            warning = isSystemMode ? "The devices of the speaker system changed." : "An audio device was disconnected."
            startEngine()
        } else if retry && !engineRunning && !virtualDeviceMissing && tickCount > 0 && tickCount % 20 == 0 {
            startEngine()                 // alle 10 s erneut versuchen (z. B. BlackHole frisch installiert)
        }
    }

    func device(uid: String) -> AudioDevice? { devices.first { $0.uid == uid } }

    /// Name eines Ausgabegeräts, auch wenn es gerade fehlt (zuletzt gesehener Name)
    func outputName(_ uid: String) -> String {
        device(uid: uid)?.name ?? knownOutputNames[uid] ?? "The output device"
    }

    /// Ist das Ausgabegerät des Room / Speaker gerade nicht da? (für die Einstellungen)
    var outputNotConnected: Bool {
        !isSystemMode && !outputUID.isEmpty && (device(uid: outputUID)?.outputs ?? 0) == 0
    }

    private func rememberOutputNames() {
        var changed = false
        for d in devices where d.outputs > 0 && !d.isVirtual && knownOutputNames[d.uid] != d.name {
            knownOutputNames[d.uid] = d.name; changed = true
        }
        if changed { defaults.set(knownOutputNames, forKey: "knownOutputNames") }
    }

    private func showDeviceNotice(_ text: String, connected: Bool) {
        let n = DeviceNotice(text: text, connected: connected)
        deviceNotice = n
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.deviceNotice?.id == n.id { self?.deviceNotice = nil }
        }
    }

    /// Gerät fehlt: Engine aus (kein Signal, kein Ersatzgerät), warten, bis es wieder da ist
    private func enterWaiting(for uids: [String], name: String) {
        let was = waitingForOutput
        waitingUIDs = uids
        if waitingForOutput != name { waitingForOutput = name }
        engineRunning = false
        activeOutputID = 0
        warning = nil
        engineQ.async { vc_engine_stop(); vc_aggregate_destroy() }
        if was != name {
            showDeviceNotice("\(name) is not connected – no output. Velar Core connects automatically when it is back.",
                             connected: false)
        }
    }

    /// Engine läuft wieder: Warten beenden (Meldung nur, wenn das erwartete Gerät zurück ist)
    private func endWaiting(connected uids: [String], name: String) {
        guard waitingForOutput != nil else { return }
        let expected = uids.contains { waitingUIDs.contains($0) }
        waitingForOutput = nil
        waitingUIDs = []
        if expected { showDeviceNotice("\(name) connected – playback continues.", connected: true) }
    }

    /// Lautsprechersystem: ein Gerät kommt oder geht während der Wiedergabe
    private func noticeSystemChange(_ available: [String]) {
        let gone = engineSystemDevices.filter { !available.contains($0) }
        let back = available.filter { !engineSystemDevices.contains($0) }
        if let g = gone.first {
            showDeviceNotice("\(outputName(g)) is not connected – its speakers are silent.", connected: false)
        } else if let b = back.first {
            showDeviceNotice("\(outputName(b)) connected.", connected: true)
        }
    }

    func selectOutput(_ uid: String) {
        guard uid != outputUID else { return }
        outputUID = uid; defaults.set(uid, forKey: "outputUID")
        panelChanged()
        startEngine()
    }

    func selectInput(_ uid: String) {
        guard uid != inputUID else { return }
        inputUID = uid; defaults.set(uid, forKey: "inputUID")
        startEngine()
    }

    static let blockSizes = [64, 128, 256, 512, 1024, 2048]

    func selectBlockSize(_ size: Int) {
        guard size != blockSize, AppModel.blockSizes.contains(size) else { return }
        blockSize = size; defaults.set(size, forKey: "blockSize")
        startEngine()
    }

    func routeSystemOutput() {
        guard let input = device(uid: inputUID) else { return }
        let current = vc_default_output()
        if current != input.id {
            if devices.contains(where: { $0.id == current && !$0.isVirtual }) { previousDefaultOutput = current }
            _ = vc_set_default_output(input.id)
        }
        systemOutputRouted = vc_default_output() == input.id
    }

    // MARK: Loudness

    func resetLoudness() { vc_loudness_reset() }

    // MARK: MIDI

    /// Applies an incoming MIDI value (0…127) to a target.
    func applyMidi(target: String, value: Int, binding: MidiBinding) {
        let pressed = binding.message == .note ? value > 0 : value >= 64

        func continuous(_ current: Double) -> Double {
            switch binding.faderMode {
            case .absolute:
                return Double(value) / 127
            case .relative:
                let delta = value < 64 ? value : value - 128          // two's complement
                return min(1, max(0, current + Double(delta) / 127))
            }
        }
        func toggle(_ current: Bool) -> Bool? {
            switch binding.buttonMode {
            case .toggle: return pressed ? !current : nil           // releases are ignored
            case .follow: return pressed
            }
        }
        func logPos(_ hz: Double, _ r: ClosedRange<Double>) -> Double { log(hz / r.lowerBound) / log(r.upperBound / r.lowerBound) }
        func logHz(_ pos: Double, _ r: ClosedRange<Double>) -> Double { r.lowerBound * pow(r.upperBound / r.lowerBound, pos) }

        switch target {
        case "lowCut.freq":
            lowCutHz = logHz(continuous(logPos(lowCutHz, AppModel.lowCutRange)), AppModel.lowCutRange)
        case "highCut.freq":
            highCutHz = logHz(continuous(logPos(highCutHz, AppModel.highCutRange)), AppModel.highCutRange)
        case "level":
            gainDb = (-24 + continuous((gainDb + 24) / 30) * 30).rounded(toNearest: 0.5)
        case "lowCut.on":  if let v = toggle(lowCutOn) { lowCutOn = v }
        case "highCut.on": if let v = toggle(highCutOn) { highCutOn = v }
        case "mono":       if let v = toggle(mono) { mono = v }
        case "midFocus":   if let v = toggle(midFocus) { midFocus = v }
        case "bypass":     if let v = toggle(!enabled) { enabled = !v }
        case "monoMode.next": if pressed { monoMode = (monoMode + 1) % 3 }
        case "room.next":  if pressed { stepRoom(+1) }
        case "room.prev":  if pressed { stepRoom(-1) }
        case "meter.reset": if pressed { resetLoudness() }
        case "meter.mode": if let v = toggle(meterMode == .lufsI) { meterMode = v ? .lufsI : .dbfs }
        default:
            if target.hasPrefix("room:"), pressed {
                let name = String(target.dropFirst(5))
                if rooms.contains(where: { $0.name == name }) { selectRoom(name) }
            }
        }
    }

    private func stepRoom(_ delta: Int) {
        guard !rooms.isEmpty else { return }
        let i = rooms.firstIndex { $0.name == activeRoomName } ?? 0
        selectRoom(rooms[(i + delta + rooms.count) % rooms.count].name)
    }

    // MARK: Window size

    /// ⌘+ / ⌘- / ⌘0 change the size of the window in front (main window, goniometer or analyzer)
    private enum SizedWindow { case main, gonio, spectrum }
    private var frontWindow: SizedWindow {
        switch NSApp.keyWindow?.title {
        case "Goniometer": return .gonio
        case "Spectrum Analyzer": return .spectrum
        default: return .main
        }
    }
    private func setScale(_ change: (Double) -> Double?) {
        switch frontWindow {
        case .main:
            if let v = change(uiScale) { uiScale = v }
        case .gonio:
            if let v = change(gonioScale) { gonioScale = v }
        case .spectrum:
            let st = SpectrumSettings.shared
            if let v = change(st.windowScale) { st.windowScale = v }
        }
    }
    func zoomIn()  { setScale { cur in AppModel.uiScales.first { $0 > cur + 0.001 } } }
    func zoomOut() { setScale { cur in AppModel.uiScales.last { $0 < cur - 0.001 } } }
    func zoomActual() { setScale { _ in 1.0 } }

    // MARK: Einstellungen je Room / Speaker bzw. System

    private var activePresetKey: PresetKey {
        if isSystemMode, let id = activeSystemID { return .system(id) }
        return .room(activeRoomName)
    }

    /// Name of the preset the top panel belongs to (Room / Speaker or system)
    var presetName: String { isSystemMode ? (activeSystem?.name ?? "System") : activeRoomName }

    private var currentSpeakerSettings: SpeakerSettings {
        SpeakerSettings(outputUID: outputUID, gainDb: gainDb,
                        lowCutOn: lowCutOn, lowCutHz: lowCutHz, highCutOn: highCutOn, highCutHz: highCutHz,
                        cutSlope12: cutSlope12, mono: mono, monoMode: monoMode, midFocus: midFocus, midSlope12: midSlope12,
                        sampleRate: sampleRateSetting)
    }

    /// Ein Wert des oberen Teils hat sich geändert → kurz danach im aktiven Preset speichern
    private func panelChanged() {
        guard !loadingPreset, loadedPresetKey != nil else { return }
        presetSaveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.storePanel() }
        presetSaveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private func storePanel() {
        presetSaveWork?.cancel(); presetSaveWork = nil
        guard let key = loadedPresetKey else { return }
        store(currentSpeakerSettings, in: key)
    }

    private func store(_ settings: SpeakerSettings, in key: PresetKey) {
        var s = settings
        switch key {
        case .room(let name):
            guard rooms.contains(where: { $0.name == name }) else { return }
            if RoomSettingsStore.shared.settings(for: name).speaker != s {
                RoomSettingsStore.shared.update(name) { $0.speaker = s }
            }
        case .system(let id):
            s.outputUID = nil                           // ein System hat seine eigenen Geräte
            if let i = systems.firstIndex(where: { $0.id == id }), systems[i].speakerSettings != s {
                systems[i].speakerSettings = s
            }
        }
    }

    /// Anderer Room / Speaker bzw. anderes System: Werte des bisherigen speichern, die des neuen laden.
    /// Noch nie gespeichert → die aktuellen Werte übernehmen. Rückgabe true = Engine neu gestartet (anderes Gerät).
    @discardableResult
    private func presetDidChange(allowRestart: Bool) -> Bool {
        let key = activePresetKey
        guard key != loadedPresetKey else { return false }
        let previous = loadedPresetKey
        let leaving = currentSpeakerSettings
        presetSaveWork?.cancel(); presetSaveWork = nil
        loadedPresetKey = key                           // zuerst: Speichern unten löst sonst erneut einen Wechsel aus
        if let previous { store(leaving, in: previous) }

        let saved: SpeakerSettings?
        switch key {
        case .room(let name): saved = RoomSettingsStore.shared.settings(for: name).speaker
        case .system(let id): saved = systems.first { $0.id == id }?.speakerSettings
        }
        guard let s = saved else { storePanel(); return false }

        loadingPreset = true
        gainDb = min(max(s.gainDb.isFinite ? s.gainDb : -6, -24), 6)
        lowCutOn = s.lowCutOn
        lowCutHz = min(max(s.lowCutHz, AppModel.lowCutRange.lowerBound), AppModel.lowCutRange.upperBound)
        highCutOn = s.highCutOn
        highCutHz = min(max(s.highCutHz, AppModel.highCutRange.lowerBound), AppModel.highCutRange.upperBound)
        cutSlope12 = s.cutSlope12
        mono = s.mono
        monoMode = min(max(s.monoMode, 0), 2)
        midFocus = s.midFocus
        midSlope12 = s.midSlope12
        let rateBefore = sampleRateSetting
        sampleRateSetting = s.sampleRate.isFinite ? max(0, s.sampleRate) : 0
        loadingPreset = false

        // Ausgabegerät (nur Room / Speaker). Fehlt es gerade, wird nichts ausgegeben (kein Ersatzgerät),
        // bis es angeschlossen wird – dann verbindet sich Velar Core selbst.
        if case .room = key, let uid = s.outputUID, !uid.isEmpty, uid != outputUID, uid != inputUID {
            outputUID = uid; defaults.set(uid, forKey: "outputUID")
            if allowRestart && (engineRunning || waitingForOutput != nil) { startEngine(); return true }
        }
        // andere Sample-Rate gespeichert: mit dieser Rate neu starten
        if allowRestart && sampleRateSetting != rateBefore && (engineRunning || waitingForOutput != nil) {
            startEngine(); return true
        }
        return false
    }

    // MARK: Klangfilter

    /// Überträgt alle Klangfilter-Einstellungen an die Engine (atomar, threadsicher).
    func pushDSP() {
        vc_engine_set_lowcut(lowCutOn ? 1 : 0, Float(lowCutHz))
        vc_engine_set_highcut(highCutOn ? 1 : 0, Float(highCutHz))
        vc_engine_set_mono(mono ? 1 : 0)
        vc_engine_set_mono_mode(Int32(monoMode))
        vc_engine_set_midfocus(midFocus ? 1 : 0)
        vc_engine_set_slopes(cutSlope12 ? 1 : 0, midSlope12 ? 1 : 0)
        vc_engine_set_clock_sync(clockSync ? 1 : 0)
    }

    // MARK: Engine

    func startEngine() {
        guard let input = device(uid: inputUID) ?? devices.first(where: { $0.isVirtual && $0.inputs > 0 }) else {
            engineRunning = false
            warning = "Virtual sound card “BlackHole” not found."
            engineQ.async { vc_engine_stop() }
            return
        }
        if inputUID != input.uid { inputUID = input.uid; defaults.set(input.uid, forKey: "inputUID") }

        if isSystemMode, let sys = activeSystem {
            startSystemEngine(input: input, system: sys)
            return
        }
        systemWarnings = []
        engineSpeakerIndex = [:]; engineSystemStructure = []; engineSystemDevices = []; engineCorrectionKey = ""

        let fallbackOut: AudioDevice? = {
            let def = vc_default_output()
            if let d = devices.first(where: { $0.id == def && $0.outputs > 0 && $0.uid != input.uid }) { return d }
            return devices.first { $0.outputs > 0 && !$0.isVirtual && $0.uid != input.uid }
        }()
        // Ein gewähltes, aber fehlendes Gerät wird nicht ersetzt: warten. Ersatz nur, wenn noch keines gewählt ist.
        let chosen = outputUID.isEmpty || outputUID == input.uid ? nil : outputUID
        if let uid = chosen, (device(uid: uid)?.outputs ?? 0) == 0 {
            enterWaiting(for: [uid], name: outputName(uid))
            return
        }
        guard let output = chosen.flatMap({ device(uid: $0) }) ?? fallbackOut else {
            engineRunning = false
            warning = "No output device found."
            return
        }
        if outputUID != output.uid { outputUID = output.uid; defaults.set(output.uid, forKey: "outputUID") }

        let block = blockSize, gain = Float(gainDb), bypass = !enabled
        let wanted = sampleRateSetting, supported = commonRates([output, input])
        engineQ.async { [weak self] in
            vc_engine_stop()
            vc_engine_set_system(nil, nil, 0, nil)     // Stereo-Betrieb – vor dem Start, nie ein Sample im alten Modus
            vc_aggregate_destroy()
            // Feste Rate (falls gewählt) am Ausgabegerät einstellen; dessen Rate ist maßgeblich, das virtuelle Gerät folgt.
            let (rate, rateNote) = AppModel.settleRate(input: input.id, output: output.id, outName: output.name,
                                                       wanted: wanted, supported: supported)
            var err = [CChar](repeating: 0, count: 512)
            let ok = vc_engine_start(input.id, output.id, Int32(block), &err, 512) == 0
            vc_engine_set_gain_db(gain)
            vc_engine_set_bypass(bypass ? 1 : 0)
            let message = ok ? rateNote : String(cString: err)
            DispatchQueue.main.async {
                guard let self else { return }
                self.engineRunning = ok
                self.currentRate = rate
                self.warning = message
                self.activeOutputID = output.id
                self.activeOutputName = output.name
                if ok {
                    self.endWaiting(connected: [output.uid], name: output.name)
                    if self.autoRouteSystemOutput { self.routeSystemOutput() }
                    self.loadFilter()
                } else if self.outputUID == output.uid {
                    // z. B. Bluetooth-Kopfhörer gerade erst verbunden und noch nicht bereit: weiter warten, erneut versuchen
                    self.waitingUIDs = [output.uid]
                    if self.waitingForOutput != output.name { self.waitingForOutput = output.name }
                }
            }
        }
    }

    /// Raten, die alle genannten Geräte können (für die Auswahl und die feste Rate)
    func commonRates(_ devs: [AudioDevice]) -> [Double] {
        let lists = devs.map(\.rates).filter { !$0.isEmpty }
        guard var common = lists.first else { return [] }
        for l in lists.dropFirst() { common = common.filter { r in l.contains { abs($0 - r) < 0.5 } } }
        return common
    }

    /// Raten für die Auswahl in den Einstellungen: Ausgabegerät(e) und virtuelles Gerät
    var selectableRates: [Double] {
        let input = device(uid: inputUID)
        if isSystemMode, let sys = activeSystem {
            return commonRates(sys.deviceUIDs.compactMap { device(uid: $0) } + [input].compactMap { $0 })
        }
        guard let out = device(uid: outputUID) else { return [] }
        return commonRates([out] + [input].compactMap { $0 })
    }

    /// Bluetooth-Ausgabe (für Hinweise in den Einstellungen)
    var outputIsBluetooth: Bool {
        if isSystemMode, let sys = activeSystem { return sys.deviceUIDs.contains { device(uid: $0)?.bluetooth ?? false } }
        return device(uid: outputUID)?.bluetooth ?? false
    }

    /// Rate festlegen (Engine-Queue). wanted 0 = Auto: Rate des Ausgabegeräts. Kann das Gerät die gewählte Rate
    /// nicht, wird die nächstliegende genommen. Das virtuelle Gerät folgt dem Ausgabegerät.
    fileprivate static func settleRate(input: UInt32, output: UInt32, outName: String,
                                       wanted: Double, supported: [Double]) -> (Double, String?) {
        var note: String? = nil
        if wanted > 0 {
            let target = supported.min { abs($0 - wanted) < abs($1 - wanted) } ?? wanted
            if vc_device_set_rate(output, target) != 0 {
                note = "“\(outName)” could not switch to \(RateFormat.text(Int(target.rounded())))."
            } else if abs(target - wanted) > 0.5 {
                note = "“\(outName)” does not support \(RateFormat.text(Int(wanted.rounded()))) – using \(RateFormat.text(Int(target.rounded())))."
            }
        }
        var rate = vc_device_rate(output)
        if vc_device_set_rate(input, rate) != 0 {
            rate = vc_device_rate(input)
            _ = vc_device_set_rate(output, rate)
        }
        return (rate, note)
    }

    private var lastRateRevert = Date.distantPast

    /// Wird aufgerufen, wenn sich die Rate eines der beiden Geräte ändert
    /// (z. B. Apple Music mit verlustfreier Wiedergabe, Audio-MIDI-Setup, DAW).
    func deviceRateChanged(device changed: UInt32, rate: Double) {
        guard engineRunning, rate > 0, abs(rate - currentRate) > 0.5,
              let input = device(uid: inputUID), activeOutputID != 0 else { return }
        let outID = activeOutputID, outName = activeOutputName
        // Feste Rate: zurückstellen (höchstens alle 5 s – ändert ein Programm sie immer wieder, folgt Velar Core)
        if sampleRateSetting > 0 && Date().timeIntervalSince(lastRateRevert) > 5 {
            lastRateRevert = Date()
            let keep = currentRate
            warning = "Another app changed the sample rate – Velar Core keeps \(RateFormat.text(Int(keep.rounded()))) (fixed in the settings)."
            engineQ.async {
                _ = vc_device_set_rate(changed, keep)
                _ = vc_device_set_rate(changed == input.id ? outID : input.id, keep)
                vc_engine_reset_buffers()
            }
            return
        }
        let routed = isSystemMode ? routing(for: activeSystem!, devices: engineSystemDevices).routed : []
        let systemMode = isSystemMode
        let correction = (activeSystem?.correctionMode ?? .perSpeaker, activeSystem?.globalCorrection)
        let rooms = self.rooms, block = blockSize, settings = RoomSettingsStore.shared.all
        currentRate = rate
        if systemMode { systemBuildsPending += 1 }
        engineQ.async { [weak self] in
            let other = changed == input.id ? outID : input.id
            var final = rate
            var message: String? = nil
            if vc_device_set_rate(other, rate) != 0 {
                // Ausgabegerät kann diese Rate nicht -> virtuelles Gerät zurückstellen
                final = vc_device_rate(outID)
                _ = vc_device_set_rate(input.id, final)
                message = "“\(outName)” does not support \(RateFormat.text(Int(rate))) – staying at \(RateFormat.text(Int(final)))."
            }
            vc_engine_reset_buffers()
            var built: BuiltSystem? = nil
            if systemMode {                              // Korrekturfilter aller Lautsprecher für die neue Rate
                let b = AppModel.buildSystem(routed, correction: correction, rooms: rooms, settings: settings,
                                             rate: Int(final.rounded()), block: block)
                AppModel.install(b)
                built = b
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentRate = final
                self.warning = message
                if let b = built { self.applyBuilt(b) } else { self.loadFilter() }
            }
        }
    }

    // MARK: Lautsprechersysteme

    /// Gemeinsame Auswahl für Picker: "room:<Name>" (Stereo) oder "sys:<UUID>" (Lautsprechersystem)
    var outputSelection: String {
        get { isSystemMode ? "sys:" + (activeSystemID?.uuidString ?? "") : "room:" + activeRoomName }
        set {
            if newValue.hasPrefix("sys:"), let id = UUID(uuidString: String(newValue.dropFirst(4))) {
                activeSystemID = id
            } else if newValue.hasPrefix("room:") {
                selectRoom(String(newValue.dropFirst(5)))
            }
        }
    }

    /// Room / Speaker wählen (Stereo-Betrieb) – schaltet ein aktives System ab.
    func selectRoom(_ name: String) {
        if activeSystemID != nil { activeSystemID = nil }
        activeRoomName = name
    }

    /// Ordnet jedem Lautsprecher den Kanal im Ausgabegerät zu (bei mehreren Geräten: im Aggregat,
    /// Kanäle in der Reihenfolge der Geräte). Lautsprecher auf fehlenden Geräten/Kanälen fallen weg.
    private func routing(for sys: SpeakerSystem, devices uids: [String]) -> (routed: [(SpeakerConfig, Int)], warnings: [String]) {
        var offset: [String: Int] = [:], total = 0
        for uid in uids { if let d = device(uid: uid) { offset[uid] = total; total += d.outputs } }
        var routed: [(SpeakerConfig, Int)] = [], warnings: [String] = []
        for s in sys.speakers {
            guard let base = offset[s.deviceUID], let d = device(uid: s.deviceUID) else {
                warnings.append("“\(s.name)”: output device not connected – speaker is silent"); continue
            }
            guard s.channel >= 1, s.channel <= d.outputs else {
                warnings.append("“\(s.name)”: \(d.name) has no channel \(s.channel) – speaker is silent"); continue
            }
            guard base + s.channel - 1 < Int(VC_MAX_OUTPUTS), routed.count < Int(VC_MAX_SPEAKERS) else {
                warnings.append("“\(s.name)”: too many speakers / channels – speaker is silent"); continue
            }
            routed.append((s, base + s.channel - 1))
        }
        return (routed, warnings)
    }

    private func startSystemEngine(input: AudioDevice, system sys: SpeakerSystem) {
        let usable = sys.deviceUIDs.compactMap { uid in
            devices.first { $0.uid == uid && $0.outputs > 0 && !$0.isVirtual && $0.uid != input.uid }
        }
        let r = routing(for: sys, devices: usable.map(\.uid))
        systemWarnings = r.warnings
        guard !usable.isEmpty, !r.routed.isEmpty else {
            if usable.isEmpty && !sys.deviceUIDs.isEmpty {
                // kein Gerät des Systems da: nichts ausgeben, warten, sobald eines kommt verbinden
                let names = sys.deviceUIDs.map { outputName($0) }
                enterWaiting(for: sys.deviceUIDs, name: names.count == 1 ? names[0] : "the devices of “\(sys.name)”")
                return
            }
            engineRunning = false
            warning = "None of the speakers of “\(sys.name)” can play."
            engineQ.async { vc_engine_stop(); vc_aggregate_destroy() }
            return
        }
        let uids = usable.map(\.uid)
        let single = usable.count == 1 ? usable[0] : nil
        let names = usable.map(\.name).joined(separator: " + ")
        let rooms = self.rooms, block = blockSize, gain = Float(gainDb), bypass = !enabled
        let settings = RoomSettingsStore.shared.all
        let structure = sys.speakers.map(\.structure)
        let wanted = sampleRateSetting, supported = commonRates(usable + [input])
        systemBuildsPending += 1
        let correction = (sys.correctionMode, sys.globalCorrection), correctionKey = sys.correctionKey
        engineQ.async { [weak self] in
            vc_engine_stop()
            var err = [CChar](repeating: 0, count: 512)
            var outID: UInt32 = 0
            if let d = single {
                vc_aggregate_destroy()
                outID = d.id
            } else {
                // mehrere Geräte: privates Aggregat mit gemeinsamem Takt und Drift-Ausgleich
                let cStrings = uids.map { strdup($0) }
                defer { cStrings.forEach { free($0) } }
                let ptrs: [UnsafePointer<CChar>?] = cStrings.map { $0.map { UnsafePointer($0) } }
                outID = ptrs.withUnsafeBufferPointer { p in vc_aggregate_create(p.baseAddress, Int32(p.count), &err, 512) }
            }
            guard outID != 0 else {
                let message = String(cString: err)
                DispatchQueue.main.async {
                    self?.engineRunning = false; self?.warning = message
                    if let s = self { s.systemBuildsPending = max(0, s.systemBuildsPending - 1) }
                }
                return
            }
            let (rate, rateNote) = AppModel.settleRate(input: input.id, output: outID, outName: names,
                                                       wanted: wanted, supported: supported)
            // System VOR dem Start setzen: Weiche ab dem ersten Sample aktiv
            let built = AppModel.buildSystem(r.routed, correction: correction, rooms: rooms, settings: settings,
                                             rate: Int(rate.rounded()), block: block)
            AppModel.install(built)
            let ok = vc_engine_start(input.id, outID, Int32(block), &err, 512) == 0
            vc_engine_set_gain_db(gain)
            vc_engine_set_bypass(bypass ? 1 : 0)
            let message = ok ? rateNote : String(cString: err)
            DispatchQueue.main.async {
                guard let self else { return }
                self.engineRunning = ok
                self.currentRate = rate
                self.warning = message
                self.activeOutputID = outID
                self.activeOutputName = names
                self.engineSystemDevices = uids
                self.engineSystemStructure = structure
                self.engineCorrectionKey = correctionKey
                self.applyBuilt(built)
                if ok { self.endWaiting(connected: uids, name: names) }
                if ok, self.autoRouteSystemOutput { self.routeSystemOutput() }
            }
        }
    }

    /// Routing oder Korrekturfilter geändert (gleiche Geräte): System neu aufbauen, kurze Blende, kein Neustart.
    private func applySystemStructure() {
        guard let sys = activeSystem else { return }
        let r = routing(for: sys, devices: engineSystemDevices)
        systemWarnings = r.warnings
        engineSystemStructure = sys.speakers.map(\.structure)
        engineCorrectionKey = sys.correctionKey
        let correction = (sys.correctionMode, sys.globalCorrection)
        let rooms = self.rooms, block = blockSize, rate = Int(currentRate.rounded())
        let settings = RoomSettingsStore.shared.all
        systemBuildsPending += 1
        engineQ.async { [weak self] in
            let b = AppModel.buildSystem(r.routed, correction: correction, rooms: rooms, settings: settings, rate: rate, block: block)
            AppModel.install(b)
            DispatchQueue.main.async { self?.applyBuilt(b) }
        }
    }

    private func systemsDidChange(from old: [SpeakerSystem]) {
        if let id = activeSystemID, !systems.contains(where: { $0.id == id }) {
            activeSystemID = nil                       // aktives System gelöscht → Stereo
            return
        }
        // System bekommt den ersten / verliert den letzten Lautsprecher: anderes Preset
        if loadedPresetKey != nil && activePresetKey != loadedPresetKey { presetDidChange(allowRestart: false) }
        guard engineRunning, let sys = activeSystem else { return }
        let before = old.first { $0.id == sys.id }
        let wasSystemMode = !(before?.speakers.isEmpty ?? true)
        if wasSystemMode != isSystemMode { startEngine(); return }
        guard isSystemMode else { return }
        let available = sys.deviceUIDs.filter { uid in devices.contains { $0.uid == uid && $0.outputs > 0 } }
        if available != engineSystemDevices { startEngine(); return }          // andere Geräte → Neustart
        if sys.speakers.map(\.structure) != engineSystemStructure || sys.correctionKey != engineCorrectionKey {
            applySystemStructure(); return
        }
        // nur Pegel, Laufzeit, Weiche, Polarität, Mute: live, ohne Unterbrechung
        for s in sys.speakers {
            guard let i = engineSpeakerIndex[s.id], s != before?.speakers.first(where: { $0.id == s.id }) else { continue }
            let p = s.engineParams(outChannel: 0)
            engineQ.async { withUnsafePointer(to: p) { _ = vc_engine_update_speaker(Int32(i), $0) } }
        }
    }

    private func scheduleSystemsSave() {
        systemsSaveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in if let s = self?.systems { SystemStore.save(s) } }
        systemsSaveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    fileprivate struct BuiltSystem {
        var levelDb: [String: Float] = [:]            // Lautheitsangleich je Room / Speaker (Faltung)
        var params: [VCSpeaker] = []
        var filters: [OpaquePointer?] = []
        var global: OpaquePointer? = nil              // Korrektur für das ganze System (Stereo-Filter)
        var globalName: String? = nil
        var index: [UUID: Int] = [:]
        var errors: [String] = []
        var corrected = 0
        var resampled = false
        var convolution = 0                           // Anzahl Faltungen / Equalizer (für die Anzeige)
        var equalizer = 0
    }

    /// Engine-Parameter und Korrekturfilter je Lautsprecher (läuft auf der Engine-Queue).
    /// Je Room / Speaker entscheidet dessen Typ: Faltung (WAV) oder Equalizer.
    fileprivate static func buildSystem(_ routed: [(SpeakerConfig, Int)], correction: (SystemCorrectionMode, String?),
                                        rooms: [Room], settings: [String: RoomSettings],
                                        rate: Int, block engineBlock: Int) -> BuiltSystem {
        var b = BuiltSystem()
        let block = AppModel.convBlock(engineBlock)
        let (mode, globalName) = correction
        if mode == .wholeSystem, let name = globalName, settings[name]?.correction == .equalizer {
            b.global = EQEngine.makeFilter(settings[name]!.eq, mono: false, right: false)
            if b.global == nil { b.errors.append("\(name): the equalizer could not be created") }
            else { b.globalName = name; b.equalizer += 1 }
        } else if mode == .wholeSystem, let name = globalName {
            if let room = rooms.first(where: { $0.name == name }), let choice = RoomLibrary.choice(for: room, rate: rate) {
                let p = choice.pair
                var err = [CChar](repeating: 0, count: 512)
                // Lautheitsangleich über den Bereich, den alle Lautsprecher zusammen wiedergeben
                let weights = routed.map { $0.0.engineParams(outChannel: 0) }
                var db: Float = 0
                b.global = vc_filter_create_matched(p.left.url.path, p.leftChannel, p.right.url.path, p.rightChannel,
                                                    Int32(rate), Int32(block), settings[name]?.loudnessMatch ?? true ? 1 : 0,
                                                    weights, Int32(weights.count), &db, &err, 512)
                if b.global == nil {
                    b.errors.append("\(name): \(String(cString: err))")
                } else {
                    if settings[name]?.loudnessMatch ?? true { b.levelDb[name] = db }
                    b.globalName = name
                    b.resampled = choice.isResampled
                    b.convolution += 1
                }
            } else {
                b.errors.append("No filter files in “\(name)”")
            }
        }
        for (s, ch) in routed {
            b.index[s.id] = b.params.count
            b.params.append(s.engineParams(outChannel: ch))
            var filter: OpaquePointer? = nil
            if mode == .perSpeaker, let name = s.correction, settings[name]?.correction == .equalizer {
                filter = EQEngine.makeFilter(settings[name]!.eq, mono: true, right: s.usesRightFilter)
                if filter == nil { b.errors.append("\(s.name): the equalizer could not be created") }
                else { b.corrected += 1; b.equalizer += 1 }
            } else if mode == .perSpeaker, let name = s.correction {
                if let room = rooms.first(where: { $0.name == name }), let choice = RoomLibrary.choice(for: room, rate: rate) {
                    let p = choice.pair
                    let useRight = s.usesRightFilter
                    let file = useRight ? p.right : p.left
                    var err = [CChar](repeating: 0, count: 512)
                    let db = settings[name]?.loudnessMatch ?? true
                        ? levelMatch(name, pair: p, routed: routed, rate: rate, into: &b) : 0
                    filter = vc_filter_create_mono_gain(file.url.path, useRight ? p.rightChannel : p.leftChannel,
                                                        Int32(rate), Int32(block), db, &err, 512)
                    if filter == nil {
                        b.errors.append("\(s.name): \(String(cString: err))")
                    } else {
                        b.corrected += 1
                        b.convolution += 1
                        if choice.isResampled { b.resampled = true }
                    }
                } else {
                    b.errors.append("\(s.name): no filter files in “\(name)”")
                }
            }
            b.filters.append(filter)
        }
        return b
    }

    /// Lautheitsangleich für einen Room / Speaker im System: eine Verstärkung für alle Lautsprecher, die ihn nutzen
    /// (Balance zwischen den Wegen bleibt), gewichtet mit deren gemeinsamem Durchlassbereich. Einmal je Aufbau berechnet.
    private static func levelMatch(_ name: String, pair p: FilterPair, routed: [(SpeakerConfig, Int)], rate: Int,
                                   into b: inout BuiltSystem) -> Float {
        if let db = b.levelDb[name] { return db }
        let users = routed.filter { $0.0.correction == name }
        let weights = users.map { $0.0.engineParams(outChannel: 0) }
        let needL = users.contains { !$0.0.usesRightFilter }, needR = users.contains { $0.0.usesRightFilter }
        var err = [CChar](repeating: 0, count: 512)
        let db: Float
        if needL && needR {
            db = vc_filter_match_db(p.left.url.path, p.leftChannel, p.right.url.path, p.rightChannel, Int32(rate),
                                    weights, Int32(weights.count), &err, 512)
        } else {
            let f = needR ? p.right : p.left
            db = vc_filter_match_db(f.url.path, needR ? p.rightChannel : p.leftChannel, nil, 0, Int32(rate),
                                    weights, Int32(weights.count), &err, 512)
        }
        b.levelDb[name] = db
        return db
    }

    /// Übergibt das System an die Engine (die Engine übernimmt die Filter)
    fileprivate static func install(_ b: BuiltSystem) {
        b.params.withUnsafeBufferPointer { p in
            b.filters.withUnsafeBufferPointer { f in
                _ = vc_engine_set_system(p.baseAddress, f.baseAddress, Int32(p.count), b.global)
            }
        }
    }

    private func applyBuilt(_ b: BuiltSystem) {
        systemBuildsPending = max(0, systemBuildsPending - 1)
        guard isSystemMode else { return }            // inzwischen auf Stereo umgeschaltet: Anzeige nicht überschreiben
        engineSpeakerIndex = b.index
        if levelMatchDb != b.levelDb { levelMatchDb = b.levelDb }
        if systemEQStale && systemBuildsPending == 0, let sys = activeSystem {
            systemEQStale = false
            pushSystemEQ(sys, only: nil)              // EQ-Änderungen während des Aufbaus
        }
        filterError = b.errors.first
        activeFilterRate = b.corrected > 0 ? Int(currentRate) : 0
        activeFilterResampled = b.resampled
        setActiveCorrection(convolution: b.convolution > 0, equalizer: b.equalizer > 0)
        let name = activeSystem?.name ?? "System"
        if let g = b.globalName {
            activeFilterRate = Int(currentRate)
            activeFilterText = "\(name): \(b.params.count) speakers, \(b.equalizer > 0 ? "equalizer" : "correction") “\(g)” for the whole system"
                + (b.resampled ? " (converted)" : "")
        } else {
            var kinds: [String] = []
            if b.convolution > 0 { kinds.append("\(b.convolution) convolution") }
            if b.equalizer > 0 { kinds.append("\(b.equalizer) equalizer") }
            activeFilterText = "\(name): \(b.params.count) speakers, "
                + (kinds.isEmpty ? "no correction" : kinds.joined(separator: " + "))
                + (b.resampled ? " (converted)" : "")
        }
    }

    private func setActiveCorrection(convolution: Bool, equalizer: Bool) {
        let new = ActiveCorrection(convolution: convolution, equalizer: equalizer)
        if new != activeCorrection { activeCorrection = new }     // nur bei Änderung veröffentlichen
    }

    // MARK: Equalizer / Korrekturtyp

    /// Typ oder Equalizer eines Room / Speaker geändert. Neuer Typ → Filter neu aufbauen;
    /// nur EQ-Werte → live in der Engine nachführen (gleitend, ohne Überblendung).
    fileprivate func roomSettingsChanged(_ name: String, old: RoomSettings, new: RoomSettings) {
        guard engineRunning else { return }
        if isSystemMode, let sys = activeSystem {
            guard sys.usedRooms.contains(name) else { return }
            if old.correction != new.correction { applySystemStructure(); return }
            if old.loudnessMatch != new.loudnessMatch, new.correction == .convolution { applySystemStructure(); return }
            guard new.correction == .equalizer, old.eq != new.eq else { return }
            // läuft gerade ein Neuaufbau, gelten dessen (alte) Werte und Indizes noch nicht: danach nachführen
            if systemBuildsPending > 0 { systemEQStale = true; return }
            pushSystemEQ(sys, only: name)
            return
        }
        guard name == activeRoomName else { return }
        if old.correction != new.correction { loadFilter(); return }
        if old.loudnessMatch != new.loudnessMatch, new.correction == .convolution { loadFilter(); return }
        guard new.correction == .equalizer, old.eq != new.eq else { return }
        let eq = new.eq
        engineQ.async { [weak self] in
            let ok = EQEngine.update(slot: -1, eq, mono: false, right: false)
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    let text = "Equalizer – \(eq.summary)"
                    if self.activeFilterText != text { self.activeFilterText = text }   // nicht bei jedem Ziehen veröffentlichen
                } else {
                    self.loadFilter()
                }
            }
        }
    }

    /// Führt die Equalizer des laufenden Systems live nach (only: nur die Lautsprecher dieses Room / Speaker).
    /// Kein Equalizer an der erwarteten Stelle → System neu aufbauen.
    private func pushSystemEQ(_ sys: SpeakerSystem, only name: String?) {
        let settings = RoomSettingsStore.shared.all
        var targets: [(slot: Int, eq: EQSettings, mono: Bool, right: Bool)] = []
        if sys.correctionMode == .wholeSystem {
            if let g = sys.globalCorrection, name == nil || name == g, let rs = settings[g], rs.correction == .equalizer {
                targets.append((-1, rs.eq, false, false))
            }
        } else {
            for s in sys.speakers {
                guard let c = s.correction, name == nil || name == c, let rs = settings[c], rs.correction == .equalizer,
                      let i = engineSpeakerIndex[s.id] else { continue }
                targets.append((i, rs.eq, true, s.usesRightFilter))
            }
        }
        guard !targets.isEmpty else { return }
        engineQ.async { [weak self] in
            let ok = targets.allSatisfy { EQEngine.update(slot: $0.slot, $0.eq, mono: $0.mono, right: $0.right) }
            if !ok { DispatchQueue.main.async { self?.applySystemStructure() } }
        }
    }

    private func loadEqualizer(_ eq: EQSettings) {
        engineQ.async { [weak self] in
            let f = EQEngine.makeFilter(eq, mono: false, right: false)
            let ok = f != nil && vc_engine_install_filter(f) == 0
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    self.filterError = nil
                    self.activeFilterRate = Int(self.currentRate.rounded())
                    self.activeFilterResampled = false
                    self.activeFilterText = "Equalizer – \(eq.summary)"
                    self.setActiveCorrection(convolution: false, equalizer: true)
                } else {
                    self.filterError = "The equalizer could not be created."
                    self.activeFilterRate = 0
                    self.activeFilterText = "–"
                    self.setActiveCorrection(convolution: false, equalizer: false)
                }
            }
        }
    }

    // MARK: Filter

    func loadFilter() {
        guard engineRunning, !isSystemMode else { return }     // im Systembetrieb: Filter je Lautsprecher
        if !levelMatchDb.isEmpty { levelMatchDb = [:] }
        let rate = Int(currentRate.rounded())
        guard let room = activeRoom else {
            installNoFilter(reason: rooms.isEmpty ? "No room / speaker created" : "No room / speaker selected"); return
        }
        let roomSettings = RoomSettingsStore.shared.settings(for: room.name)
        if roomSettings.correction == .equalizer { loadEqualizer(roomSettings.eq); return }
        guard let choice = RoomLibrary.choice(for: room, rate: rate) else {
            installNoFilter(reason: "No WAV files in “\(room.name)”"); return
        }
        let block = AppModel.convBlock(blockSize)
        let p = choice.pair
        let match = roomSettings.loudnessMatch, roomName = room.name
        engineQ.async { [weak self] in
            var err = [CChar](repeating: 0, count: 512)
            var db: Float = 0
            let f = vc_filter_create_matched(p.left.url.path, p.leftChannel, p.right.url.path, p.rightChannel,
                                             Int32(rate), Int32(block), match ? 1 : 0, nil, 0, &db, &err, 512)
            let message = f == nil ? String(cString: err) : nil
            let appliedDb = db
            vc_engine_install_filter(f)            // nil -> durchschleifen
            DispatchQueue.main.async {
                guard let self else { return }
                if f != nil {
                    self.filterError = nil
                    self.activeFilterRate = p.sampleRate
                    self.activeFilterResampled = choice.isResampled
                    self.activeFilterText = (choice.isResampled
                        ? "\(p.description) – converted from \(RateFormat.text(p.sampleRate))"
                        : p.description) + (match ? String(format: " · level matched %+.1f dB", appliedDb) : "")
                    self.levelMatchDb = match ? [roomName: appliedDb] : [:]
                    self.setActiveCorrection(convolution: true, equalizer: false)
                } else {
                    self.filterError = message
                    self.activeFilterRate = 0
                    self.activeFilterText = "–"
                    self.setActiveCorrection(convolution: false, equalizer: false)
                }
            }
        }
    }

    private func installNoFilter(reason: String) {
        engineQ.async { vc_engine_install_filter(nil) }
        activeFilterRate = 0
        activeFilterResampled = false
        activeFilterText = reason
        filterError = nil
        setActiveCorrection(convolution: false, equalizer: false)
    }

    // MARK: Räume

    func rescanRooms() { applyScan(RoomLibrary.scan()) }

    private func applyScan(_ scanned: [Room]) {
        guard scanned != lastRoomsSignature else { return }
        let oldActive = lastRoomsSignature.first { $0.name == activeRoomName }
        let oldRooms = lastRoomsSignature
        lastRoomsSignature = scanned
        rooms = scanned
        let newActive = scanned.first { $0.name == activeRoomName }
        if oldActive != newActive { loadFilter() }   // Dateien im aktiven Raum geändert
        if engineRunning, isSystemMode, let sys = activeSystem {
            let used = sys.usedRooms
            let before = oldRooms.filter { used.contains($0.name) }, after = scanned.filter { used.contains($0.name) }
            if before != after { applySystemStructure() }
        }
    }

    @discardableResult
    func addRoom() -> String? {
        let name = RoomLibrary.createRoom(named: "New Room")
        if let name { RoomSettingsStore.shared.remove(name) }      // neu = Faltung, leerer EQ
        rescanRooms()
        return name
    }

    /// Gibt den neuen Namen zurück oder setzt `warning`.
    func renameRoom(_ room: Room, to newName: String) -> String? {
        do {
            let wasActive = room.name == activeRoomName
            if loadedPresetKey == .room(room.name) { storePanel() }      // letzte Änderungen noch unter altem Namen
            let name = try RoomLibrary.rename(room, to: newName)
            RoomSettingsStore.shared.rename(from: room.name, to: name)    // Typ, EQ und Einstellungen wandern mit
            if loadedPresetKey == .room(room.name) { loadedPresetKey = .room(name) }
            MidiController.shared.renameRoomTarget(from: room.name, to: name)
            if wasActive {
                // switch the name first so the filter keeps running without a gap
                suppressFilterReload = true
                activeRoomName = name
                suppressFilterReload = false
            }
            rescanRooms()
            // Lautsprecher, die diesen Raum als Korrektur nutzen, mit umbenennen
            if systems.contains(where: { $0.globalCorrection == room.name || $0.speakers.contains { $0.correction == room.name } }) {
                systems = systems.map { sys in
                    var copy = sys
                    if copy.globalCorrection == room.name { copy.globalCorrection = name }
                    for i in copy.speakers.indices where copy.speakers[i].correction == room.name {
                        copy.speakers[i].correction = name
                    }
                    return copy
                }
            }
            return name
        } catch {
            warning = error.localizedDescription
            return nil
        }
    }

    func trashRoom(_ room: Room) {
        if loadedPresetKey == .room(room.name) {      // nichts mehr unter diesem Namen speichern
            presetSaveWork?.cancel(); presetSaveWork = nil
            loadedPresetKey = nil
        }
        try? FileManager.default.trashItem(at: room.url, resultingItemURL: nil)
        RoomSettingsStore.shared.remove(room.name)
        rescanRooms()
        if room.name == activeRoomName, let first = rooms.first { activeRoomName = first.name }
        else if rooms.isEmpty { loadFilter() }
    }

    func trashFile(_ file: IRFile) {
        try? FileManager.default.trashItem(at: file.url, resultingItemURL: nil)
        rescanRooms()
    }

    func importFiles(_ urls: [URL], into room: Room) {
        RoomLibrary.importFiles(urls, into: room)
        rescanRooms()
    }

    func addFilesWithPanel(to room: Room) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.wav]
        panel.prompt = "Add"
        panel.message = "Choose WAV filters for “\(room.name)” – the sample rate is detected automatically."
        if panel.runModal() == .OK { importFiles(panel.urls, into: room) }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            warning = "Launch at login could not be changed: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

enum RateFormat {
    /// 44.1 kHz · 48 kHz
    static func text(_ rate: Int) -> String {
        guard rate > 0 else { return "–" }
        let k = Double(rate) / 1000
        return k == k.rounded() ? String(format: "%.0f kHz", k) : String(format: "%.1f kHz", k)
    }
}

enum MeterMode: String, CaseIterable {
    case dbfs, lufsI
    var title: String { self == .dbfs ? "dBFS (Sample Peak)" : "LUFS-I (Integrated)" }
}

enum MonoModeName {
    static let titles = ["Dual Mono", "True Mono Left", "True Mono Right"]
    static let short = ["L+R", "L", "R"]
}

extension Double {
    func rounded(toNearest step: Double) -> Double { (self / step).rounded() * step }
}
