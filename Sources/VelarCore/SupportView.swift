// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit

/// Ko-fi button at the top right of the settings window, drawn natively in the orange of the panel.
/// Ko-fi's own web widget (JavaScript, images and fonts from their servers) cannot run in a native app –
/// and should not: this button loads nothing and only opens the Ko-fi page in the browser when clicked.
struct KofiButton: View {
    @State private var hover = false

    var body: some View {
        if let url = URL(string: AboutInfo.supportURL), !AboutInfo.supportURL.isEmpty {
            Button { NSWorkspace.shared.open(url) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cup.and.saucer.fill")
                        .font(.system(size: 12, weight: .bold))
                    Text(AboutInfo.supportLabel)
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(Panel.orange.opacity(hover ? 0.85 : 1)))
                .contentShape(RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help("Opens your Ko-fi page in the browser")
        }
    }
}

/// Info button next to it: a few words about the author, Instagram, and the license notice the GPL asks for.
/// Nothing is loaded from the internet: links open in the browser only when clicked.
struct AboutButton: View {
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 14, weight: .semibold))
        }
        .help("About Velar Core and its author")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            SupportPopover()
        }
    }
}

struct SupportPopover: View {
    private let coffee = Panel.orange

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !AboutInfo.about.isEmpty {
                Text(AboutInfo.about)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            links
            Divider()
            license
        }
        .padding(18)
        .frame(width: 360)
    }

    // MARK: Who made it

    private var header: some View {
        HStack(spacing: 12) {
            photo
            VStack(alignment: .leading, spacing: 2) {
                Text(AboutInfo.authorName.isEmpty ? "Velar Core" : AboutInfo.authorName)
                    .font(.headline)
                if !AboutInfo.tagline.isEmpty {
                    Text(AboutInfo.tagline).font(.callout).foregroundStyle(.secondary)
                } else if !AboutInfo.authorName.isEmpty {
                    Text("Maker of Velar Core").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var photo: some View {
        if let image = NSImage(named: "AboutPhoto") {
            Image(nsImage: image)
                .resizable().scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.quaternary, lineWidth: 1))
        } else {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(coffee)
                .frame(width: 52, height: 52)
                .background(coffee.opacity(0.14), in: Circle())
        }
    }

    // MARK: Support, Instagram, website

    @ViewBuilder private var links: some View {
        if let url = URL(string: AboutInfo.supportURL), !AboutInfo.supportURL.isEmpty {
            Button { NSWorkspace.shared.open(url) } label: {
                Label(AboutInfo.supportLabel, systemImage: "cup.and.saucer.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(coffee)
            .controlSize(.large)
            .help("Opens \(url.host ?? AboutInfo.supportURL) in your browser")
            Text("Velar Core is free. If it makes your music sound better, a coffee on Ko-fi keeps the development going.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        let handle = AboutInfo.instagramHandle.trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        if !handle.isEmpty || !AboutInfo.websiteURL.isEmpty {
            HStack(spacing: 16) {
                if !handle.isEmpty, let url = URL(string: "https://www.instagram.com/\(handle)/") {
                    Link(destination: url) { Label("@\(handle)", systemImage: "camera") }
                        .help("Instagram – opens in your browser")
                }
                if let url = URL(string: AboutInfo.websiteURL), !AboutInfo.websiteURL.isEmpty {
                    Link(destination: url) { Label(url.host ?? "Website", systemImage: "globe") }
                }
            }
            .font(.callout)
        }
    }

    // MARK: License notice (GPL: shown in interactive programs)

    private var license: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Velar Core \(Self.version)")
                .font(.callout.weight(.semibold))
            Text("\(AboutInfo.copyright)\nVelar Core is free software: you can redistribute it and/or modify it under the terms of "
                 + "the GNU General Public License, version 3 or (at your option) any later version. "
                 + "It comes with ABSOLUTELY NO WARRANTY.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                Button("License") { Self.openLicense() }
                if let url = URL(string: AboutInfo.sourceURL), !AboutInfo.sourceURL.isEmpty {
                    Link("Source Code", destination: url)
                }
            }
            .buttonStyle(.link)
            .font(.caption)
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "–"
        let b = info?["CFBundleVersion"] as? String
        return b.map { "\(v) (\($0))" } ?? v
    }

    /// The license text inside the app (copied there by build_app.sh); online as a fallback
    static func openLicense() {
        if let url = Bundle.main.url(forResource: "LICENSE", withExtension: "txt") {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "https://www.gnu.org/licenses/gpl-3.0.html") {
            NSWorkspace.shared.open(url)
        }
    }
}
