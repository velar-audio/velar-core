// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI

struct RoomDetailView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = RoomSettingsStore.shared
    let room: Room
    let onRename: () -> Void
    @State private var dropTargeted = false

    private var isActive: Bool { !model.isSystemMode && room.name == model.activeRoomName }
    private var correction: CorrectionType { store.settings(for: room.name).correction }
    private var keptFilesNote: String {
        let n = room.files.count
        return n == 1 ? "The WAV file of this entry is kept, but not used while the equalizer is selected."
                      : "The \(n) WAV files of this entry are kept, but not used while the equalizer is selected."
    }
    private var pairs: [Int: FilterPair] { RoomLibrary.pairs(for: room) }
    private var displayRates: [Int] {
        Array(Set(RoomLibrary.standardRates).union(pairs.keys)).sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                correctionSection
                if correction == .equalizer {
                    EQEditorView(roomName: room.name)
                    if !room.files.isEmpty {
                        Label(keptFilesNote, systemImage: "info.circle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } else {
                    rateSection
                    fileSection
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.importFiles(urls, into: room)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.08))
                    .overlay(Text("Drop WAV files into “\(room.name)”").font(.title3.weight(.medium)))
                    .padding(8)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ROOM / SPEAKER").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(room.name)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(1)
                    .onTapGesture(count: 2, perform: onRename)
                    .help("Double-click to rename")
            }
            Button(action: onRename) { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .help("Rename this room / speaker")
                .padding(.top, 14)
            Spacer()
            if isActive {
                Label("Active", systemImage: "speaker.wave.2.fill")
                    .foregroundStyle(Color.accentColor)
            } else {
                Button("Use This Room / Speaker") { model.selectRoom(room.name) }
                    .buttonStyle(.borderedProminent)
            }
            Button(action: onRename) { Label("Rename…", systemImage: "character.cursor.ibeam") }
            Button { model.addFilesWithPanel(to: room) } label: { Label("Add Files…", systemImage: "plus") }
            Button { model.reveal(room.url) } label: { Image(systemName: "folder") }
                .help("Show folder in Finder – WAV files placed there are detected automatically")
        }
    }

    // MARK: Correction type

    private var correctionSection: some View {
        GroupBox {
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Picker("", selection: Binding(get: { correction },
                                              set: { t in store.update(room.name) { $0.correction = t } })) {
                    ForEach(CorrectionType.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 420)
                Text(correction == .convolution
                     ? "WAV impulse responses per sample rate (e.g. from REW, Acourate or DRC). Adds one block of latency."
                     : "Classic parametric equalizer – up to \(EQSettings.maxBands) bands per channel, no added latency, any sample rate.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(6)
            if correction == .convolution {
                Divider()
                loudnessRow.padding(6)
            }
          }
        } label: {
            Text("Correction").font(.headline)
        }
        .help("Switch between convolution and equalizer – takes effect immediately with a short crossfade. "
              + "Speaker systems that use this entry follow the choice.")
    }

    private var loudnessMatch: Bool { store.settings(for: room.name).loudnessMatch }

    private var loudnessRow: some View {
        HStack(spacing: 14) {
            Toggle("Match loudness to bypass", isOn: Binding(get: { loudnessMatch },
                                                             set: { on in store.update(room.name) { $0.loudnessMatch = on } }))
                .toggleStyle(.switch)
            Group {
                if !loudnessMatch {
                    Text("Off – the filter plays at the level it was exported with.")
                } else if let db = model.levelMatchDb[room.name] {
                    Text(String(format: "Applied: %+.1f dB – with correction it is as loud as without (bypass).", db))
                } else {
                    Text("The level is measured when this entry is in use.")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .monospacedDigit()
            Spacer(minLength: 0)
        }
        .help("Correction filters mostly cut room modes and are exported with headroom, so corrected playback sounds quieter. "
              + "Velar Core measures the filter's loudness (pink spectrum, K-weighted like LUFS, 20 Hz – 20 kHz; in a speaker "
              + "system only the range its speakers play) and raises or lowers it by that amount, up to −12 … +18 dB. "
              + "Left and right get the same gain, so the balance stays. If “Output Peak” turns red, lower the level.")
    }

    // MARK: Sample rates

    private var rateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sample Rates").font(.headline)
            Text("The sample rate of every file is detected automatically. If playback runs at a rate without a matching file, the nearest filter is converted.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                ForEach(displayRates, id: \.self) { rate in
                    RateRow(rate: rate, room: room, pair: pairs[rate],
                            isPlaying: isActive && model.engineRunning && Int(model.currentRate.rounded()) == rate)
                    if rate != displayRates.last { Divider() }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
        }
    }

    // MARK: Files

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Files").font(.headline)
            if room.files.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 34)).foregroundStyle(.secondary)
                    Text("Drop WAV files here").font(.title3)
                    Text("e.g. “\(room.name)_L_48k.wav” and “\(room.name)_R_48k.wav” – or one stereo file per rate.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(30)
                .background(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6])))
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Text("File").frame(maxWidth: .infinity, alignment: .leading)
                        Text("Rate").frame(width: 80, alignment: .leading)
                        Text("Channel").frame(width: 110, alignment: .leading)
                        Text("Length").frame(width: 150, alignment: .leading)
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    Divider()
                    ForEach(room.files) { file in
                        HStack {
                            Label(file.name, systemImage: "waveform").lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(RateFormat.text(file.sampleRate)).frame(width: 80, alignment: .leading)
                            Text(file.side.rawValue).frame(width: 110, alignment: .leading)
                            Text(file.durationText).foregroundStyle(.secondary).frame(width: 150, alignment: .leading)
                        }
                        .font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Show in Finder") { model.reveal(file.url) }
                            Button("Move to Trash", role: .destructive) { model.trashFile(file) }
                        }
                        Divider()
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
                Text("Channel detection by file name: “L”, “left”, “links” or “R”, “right”, “rechts” as a separate word. Stereo files: channel 1 = left, channel 2 = right.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct RateRow: View {
    let rate: Int
    let room: Room
    let pair: FilterPair?
    let isPlaying: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text(RateFormat.text(rate)).font(.body.weight(.medium)).monospacedDigit().frame(width: 80, alignment: .leading)
            Image(systemName: icon).foregroundStyle(color).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(detail).lineLimit(1).truncationMode(.middle)
                if let note = pair?.note {
                    Text(note).font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            if isPlaying {
                Label("playing", systemImage: "play.fill")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.green.opacity(0.18), in: Capsule())
                    .foregroundStyle(.green)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(isPlaying ? Color.green.opacity(0.06) : Color.clear)
    }

    private var fallback: FilterChoice? {
        pair == nil ? RoomLibrary.choice(for: room, rate: rate) : nil
    }
    private var icon: String {
        if pair != nil { return "checkmark.circle.fill" }
        return fallback != nil ? "arrow.triangle.2.circlepath" : "minus.circle"
    }
    private var color: Color {
        if pair != nil { return .green }
        return fallback != nil ? .orange : .secondary
    }
    private var detail: String {
        if let pair { return pair.description }
        if let f = fallback { return "no file – converted from \(RateFormat.text(f.pair.sampleRate))" }
        return "no file"
    }
}
