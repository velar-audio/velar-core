// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

import SwiftUI
import AppKit

/// Weak reference to the NSWindow that hosts a SwiftUI view.
final class WindowBox: ObservableObject {
    weak var window: NSWindow? {
        didSet { if window !== oldValue { observeWindow() } }
    }
    /// Height of the (hidden) title bar that macOS still adds to the window – compensated in the layout.
    @Published var topInset: CGFloat = 0
    /// The window can actually be seen: open, not minimized, not completely covered, app not hidden.
    /// Goniometer and analyzer only run while this is true.
    @Published private(set) var isVisible = false

    private var observers: [NSObjectProtocol] = []

    private func observeWindow() {
        let nc = NotificationCenter.default
        for o in observers { nc.removeObserver(o) }
        observers = []
        guard let w = window else { setVisible(false); return }
        let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification,
                                          NSWindow.didMiniaturizeNotification,
                                          NSWindow.didDeminiaturizeNotification,
                                          NSWindow.willCloseNotification]
        for name in names {
            observers.append(nc.addObserver(forName: name, object: w, queue: .main) { [weak self] note in
                self?.updateVisibility(closing: note.name == NSWindow.willCloseNotification)
            })
        }
        updateVisibility(closing: false)
    }

    func updateVisibility(closing: Bool = false) {
        guard let w = window else { setVisible(false); return }
        setVisible(!closing && w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible))
    }

    private func setVisible(_ v: Bool) {
        if v != isVisible { isVisible = v }
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }
}

/// Turns the hosting window into a frameless "device": no title bar, no traffic lights,
/// transparent background (so the rounded corners of the panel are the window's shape)
/// and a shadow that follows the panel.
struct FramelessWindow: NSViewRepresentable {
    let box: WindowBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { configure(view.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let w = window else { return }
        box.window = w
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.styleMask.insert(.fullSizeContentView)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            w.standardWindowButton(button)?.isHidden = true
        }
        // The invisible title bar would still catch clicks along the top edge – hide its container.
        w.standardWindowButton(.closeButton)?.superview?.superview?.isHidden = true
        w.isMovableByWindowBackground = false          // moving is done by the panel itself (see MainPanelView)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.contentView?.wantsLayer = true
        w.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
        w.hasShadow = true
        w.invalidateShadow()                           // shadow follows the rounded panel

        let inset = w.frame.height - w.contentLayoutRect.height
        if inset >= 0, inset < 100, abs(inset - box.topInset) > 0.5 { box.topInset = inset }
        box.updateVisibility()
    }
}

extension View {
    /// Fully transparent window background (macOS 15+), so only the panel itself is visible.
    @ViewBuilder
    func clearWindowBackground() -> some View {
        if #available(macOS 15.0, *) {
            self.containerBackground(.clear, for: .window)
        } else {
            self
        }
    }
}
