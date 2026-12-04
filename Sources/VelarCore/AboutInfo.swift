// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import Foundation

/// Everything the info popover shows (person icon at the top right of the settings window) and the
/// link of the Ko-fi button next to it.
///
/// Fill in the lines below and rebuild. An empty string hides its line or button, so the popover
/// never shows placeholders. Optional photo: put a square `AboutPhoto.png` (e.g. 256 × 256) into
/// `Resources/` – the build script copies it into the app.
enum AboutInfo {
    /// Your name (or the name of your business), shown as the headline.
    static let authorName = ""

    /// One short line under the name, e.g. "Audio engineer and developer".
    static let tagline = ""

    /// Two or three sentences about you and why you made Velar Core.
    static let about = ""

    /// Instagram user name without "@", e.g. "yourname".
    static let instagramHandle = ""

    /// Link for support payments: Ko-fi, Buy Me a Coffee, PayPal.me or GitHub Sponsors.
    static let supportURL = "https://ko-fi.com/I8T22BRUOR"

    /// Text on the support button.
    static let supportLabel = "Support me on Ko-fi"

    /// Public source code of exactly this version (GPL: required when you hand out the app), e.g. GitHub.
    static let sourceURL = "https://github.com/velar-audio/velar-core"

    /// Optional website (with legal notice / Impressum).
    static let websiteURL = ""

    /// Copyright line shown in the app (the full list of authors is in AUTHORS.md).
    static let copyright = "Copyright © 2026 The Velar Core Authors"
}
