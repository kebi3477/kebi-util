//
//  NotchWindowSwitcher.swift
//  KebiUtil
//
//  Hover the notch (or the top-center edge on displays without one) and a black sheet
//  drops out of it listing open windows with their titles and live previews. Clicking a
//  card jumps to that window; moving the mouse away folds the sheet back into the notch.
//
//  Hover is detected with global/local mouse-moved monitors (no permission needed).
//  While open, a short timer watches the cursor so the sheet closes once it leaves.
//

import AppKit
import SwiftUI

@MainActor
@Observable
final class NotchWindowSwitcher {
    static let shared = NotchWindowSwitcher()

    // MARK: Layout — EDIT HERE

    enum Layout {
        static let cardWidth: CGFloat = 208
        static let thumbHeight: CGFloat = 124
        static let labelHeight: CGFloat = 40
        static var cardHeight: CGFloat { thumbHeight + labelHeight }
        static let spacing: CGFloat = 12
        static let sidePadding: CGFloat = 20
        static let topGap: CGFloat = 10
        static let bottomPadding: CGFloat = 18
        static let bannerHeight: CGFloat = 34
        static let maxVisibleRows = 3
        static let maxWidth: CGFloat = 1180
        static let emptySize = CGSize(width: 300, height: 56)
        static let shadowPadding: CGFloat = 30
        static let topRadius: CGFloat = 14
        static let bottomRadius: CGFloat = 26
        /// Hover band height on displays without a notch.
        static let edgeTriggerHeight: CGFloat = 3
        static let edgeTriggerWidth: CGFloat = 260
    }

    // MARK: State read by the view

    private(set) var windows: [SwitcherWindow] = []
    private(set) var thumbnails: [CGWindowID: CGImage] = [:]
    private(set) var icons: [pid_t: NSImage] = [:]
    private(set) var isExpanded = false
    private(set) var hasScreenCapture = false
    private(set) var closedSize = CGSize(width: 200, height: 32)
    private(set) var openSize = CGSize(width: 300, height: 200)
    private(set) var columns = 1
    private(set) var needsScroll = false

    // MARK: Private

    private var panel: SwitcherPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var watchTimer: Timer?
    private var openTask: DispatchWorkItem?
    private var closeTask: DispatchWorkItem?
    private var thumbnailTask: Task<Void, Never>?
    private var activeScreen: NSScreen?
    private var outsideSince: Date?
    /// Set when the sheet closes, so the cursor still resting on the notch doesn't reopen it at once.
    private var suppressUntilLeave = false

    private init() {}

    // MARK: - Settings

    func applySettings() {
        if GlanceSettings.shared.notchSwitcherEnabled {
            startMonitoring()
        } else {
            stopMonitoring()
            close(animated: false)
        }
    }

    static func requestScreenCaptureAccess() {
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startMonitoring() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
            Task { @MainActor in NotchWindowSwitcher.shared.mouseMoved() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { event in
            Task { @MainActor in NotchWindowSwitcher.shared.mouseMoved() }
            return event
        }
    }

    private func stopMonitoring() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        openTask?.cancel()
    }

    // MARK: - Hover detection

    private func triggerRect(for screen: NSScreen) -> CGRect {
        let frame = screen.frame
        let notch = NotchGeometry.forScreen(screen)
        if notch.isPhysicalNotch {
            let size = notch.closedSize
            return CGRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height, width: size.width, height: size.height)
        }
        return CGRect(
            x: frame.midX - Layout.edgeTriggerWidth / 2, y: frame.maxY - Layout.edgeTriggerHeight,
            width: Layout.edgeTriggerWidth, height: Layout.edgeTriggerHeight
        )
    }

    private func screenWithTrigger(containing point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { triggerRect(for: $0).insetBy(dx: 0, dy: -1).contains(point) }
    }

    private func mouseMoved() {
        guard panel?.isVisible != true || !isExpanded else { return }
        let point = NSEvent.mouseLocation
        guard let screen = screenWithTrigger(containing: point) else {
            suppressUntilLeave = false
            openTask?.cancel()
            openTask = nil
            return
        }
        guard !suppressUntilLeave, openTask == nil else { return }
        // The notch is busy with face unlock or onboarding — don't cover it.
        guard NotchOverlayController.shared.phase == .closed else { return }
        // Short dwell so sweeping across the top of the screen doesn't pop the sheet.
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.openTask = nil
            guard self.screenWithTrigger(containing: NSEvent.mouseLocation) == screen,
                  NotchOverlayController.shared.phase == .closed else { return }
            self.open(on: screen)
        }
        openTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task)
    }

    // MARK: - Open / close

    private func open(on screen: NSScreen) {
        closeTask?.cancel()
        activeScreen = screen
        hasScreenCapture = CGPreflightScreenCaptureAccess()
        windows = WindowCatalog.currentWindows()
        var newIcons: [pid_t: NSImage] = [:]
        for window in windows where newIcons[window.pid] == nil {
            newIcons[window.pid] = icons[window.pid] ?? WindowCatalog.icon(for: window.pid)
        }
        icons = newIcons
        // Keep cached previews so the sheet isn't blank while fresh ones are captured.
        thumbnails = thumbnails.filter { id, _ in windows.contains { $0.id == id } }
        computeLayout(for: screen)

        let panel = self.panel ?? makePanel()
        let size = CGSize(width: openSize.width + Layout.shadowPadding * 2, height: openSize.height + Layout.shadowPadding)
        panel.setFrame(CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: false)
        panel.orderFrontRegardless()

        if GlanceSettings.shared.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { self.isExpanded = true }
        }
        startWatching()
        refreshThumbnails()
    }

    func close(animated: Bool = true) {
        stopWatching()
        thumbnailTask?.cancel()
        guard let panel, panel.isVisible else {
            isExpanded = false
            return
        }
        if NotchWindowSwitcher.isCursorOnAnyTrigger() { suppressUntilLeave = true }
        guard animated else {
            isExpanded = false
            panel.orderOut(nil)
            return
        }
        withAnimation(.spring(response: 0.32, dampingFraction: 1.0)) { isExpanded = false }
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.isExpanded else { return }
            self.panel?.orderOut(nil)
        }
        closeTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: task)
    }

    func select(_ window: SwitcherWindow) {
        close(animated: false)
        suppressUntilLeave = true
        WindowCatalog.focus(window)
    }

    private static func isCursorOnAnyTrigger() -> Bool {
        shared.screenWithTrigger(containing: NSEvent.mouseLocation) != nil
    }

    // MARK: - Layout

    private func computeLayout(for screen: NSScreen) {
        let notch = NotchGeometry.forScreen(screen)
        closedSize = notch.isPhysicalNotch ? notch.closedSize : CGSize(width: Layout.edgeTriggerWidth, height: 0)
        let headerHeight = max(notch.isPhysicalNotch ? notch.closedSize.height : 0, 6) + Layout.topGap
        let bannerHeight = hasScreenCapture ? 0 : Layout.bannerHeight

        guard !windows.isEmpty else {
            columns = 1
            needsScroll = false
            openSize = CGSize(
                width: max(Layout.emptySize.width, closedSize.width + 40),
                height: headerHeight + Layout.emptySize.height + bannerHeight
            )
            return
        }

        let available = min(screen.visibleFrame.width - 80, Layout.maxWidth) - Layout.sidePadding * 2
        let maxColumns = max(1, Int((available + Layout.spacing) / (Layout.cardWidth + Layout.spacing)))
        columns = min(windows.count, maxColumns)
        let rows = Int((Double(windows.count) / Double(columns)).rounded(.up))
        let visibleRows = min(rows, Layout.maxVisibleRows)
        needsScroll = rows > Layout.maxVisibleRows

        let gridWidth = CGFloat(columns) * Layout.cardWidth + CGFloat(columns - 1) * Layout.spacing
        var gridHeight = CGFloat(visibleRows) * Layout.cardHeight + CGFloat(visibleRows - 1) * Layout.spacing
        // Peek half a row so it's obvious the list scrolls.
        if needsScroll { gridHeight += Layout.cardHeight * 0.35 }
        openSize = CGSize(
            width: max(gridWidth + Layout.sidePadding * 2, closedSize.width + 40),
            height: headerHeight + bannerHeight + gridHeight + Layout.bottomPadding
        )
    }

    var headerHeight: CGFloat { max(closedSize.height, 6) + Layout.topGap }

    // MARK: - Thumbnails

    private func refreshThumbnails() {
        thumbnailTask?.cancel()
        guard hasScreenCapture else { return }
        let targets = windows
        let pixelWidth = Layout.cardWidth * (activeScreen?.backingScaleFactor ?? 2)
        thumbnailTask = Task { [weak self] in
            let images = await WindowCatalog.captureThumbnails(for: targets, maxPixelWidth: pixelWidth)
            guard !Task.isCancelled, let self else { return }
            self.thumbnails.merge(images) { _, new in new }
        }
    }

    // MARK: - Leave detection

    private func startWatching() {
        stopWatching()
        outsideSince = nil
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { _ in
            Task { @MainActor in NotchWindowSwitcher.shared.checkCursor() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
    }

    private func checkCursor() {
        guard let screen = activeScreen else { return }
        let point = NSEvent.mouseLocation
        let sheet = CGRect(
            x: screen.frame.midX - openSize.width / 2, y: screen.frame.maxY - openSize.height,
            width: openSize.width, height: openSize.height
        ).insetBy(dx: -10, dy: -10)
        if sheet.contains(point) || triggerRect(for: screen).contains(point) {
            outsideSince = nil
            return
        }
        if let outsideSince {
            if Date().timeIntervalSince(outsideSince) > 0.25 { close() }
        } else {
            outsideSince = Date()
        }
    }

    // MARK: - Panel

    private func makePanel() -> SwitcherPanel {
        let panel = SwitcherPanel()
        let host = NSHostingView(rootView: NotchWindowSwitcherView(switcher: self))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

/// Borderless, non-activating panel above the menu bar. Never activates this app, so
/// the app you switch away from stays frontmost until a window is picked.
final class SwitcherPanel: NSPanel {
    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        NotchWindowSwitcher.shared.close()
    }
}
