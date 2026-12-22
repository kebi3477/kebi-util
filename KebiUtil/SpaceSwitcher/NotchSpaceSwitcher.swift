//
//  NotchSpaceSwitcher.swift
//  KebiUtil
//
//  Hover the notch (or the top-center edge on displays without one) and a black sheet
//  drops out of it showing that display's desktops (Spaces): a preview, the name you
//  gave it, and the apps open there. Click one to move to that desktop; move the mouse
//  away and the sheet folds back into the notch.
//
//  Hover is detected with global/local mouse-moved monitors (no permission needed),
//  backed by a light cursor poll: monitors miss moves now and then, and a cursor
//  pinned against the top edge sends none. While open, a short timer watches the
//  cursor so the sheet closes once it leaves.
//
//  Long-press a card and drag it to reorder desktops; the "+" card adds one. Both are
//  carried out in Mission Control (see SpaceCatalog), after the sheet is gone.
//

import AppKit
import OSLog
import SwiftUI

private let log = Logger(subsystem: "dev.kebi.util", category: "SpaceSwitcher")

@MainActor
@Observable
final class NotchSpaceSwitcher {
    static let shared = NotchSpaceSwitcher()

    // MARK: Layout — EDIT HERE

    enum Layout {
        static let maxCardWidth: CGFloat = 230
        static let minCardWidth: CGFloat = 160
        static let labelHeight: CGFloat = 46
        static let spacing: CGFloat = 12
        static let sidePadding: CGFloat = 20
        static let topGap: CGFloat = 10
        static let bottomPadding: CGFloat = 16
        static let bannerHeight: CGFloat = 34
        static let maxWidth: CGFloat = 1500
        static let shadowPadding: CGFloat = 30
        static let topRadius: CGFloat = 14
        static let bottomRadius: CGFloat = 26
        /// Hover band on displays without a notch.
        static let edgeTriggerHeight: CGFloat = 3
        static let edgeTriggerWidth: CGFloat = 260
    }

    // MARK: State read by the view

    private(set) var spaces: [DesktopSpace] = []
    private(set) var icons: [pid_t: NSImage] = [:]
    private(set) var isExpanded = false
    private(set) var hasScreenCapture = false
    private(set) var closedSize = CGSize(width: 200, height: 32)
    private(set) var openSize = CGSize(width: 300, height: 200)
    private(set) var columns = 1
    private(set) var cardWidth: CGFloat = Layout.maxCardWidth
    private(set) var previewHeight: CGFloat = 140
    /// While a name is being edited the sheet stays open and takes keyboard focus.
    var editingKey: String? {
        didSet { if editingKey != nil { panel?.makeKey() } }
    }
    /// The desktop whose × was pressed and is waiting for "삭제" to be confirmed.
    var pendingRemovalKey: String?
    /// True while a desktop is being added, moved or removed; hovering the notch is ignored meanwhile.
    private(set) var isBusy = false {
        didSet { busySince = isBusy ? Date() : nil }
    }
    /// The card being dragged to a new position, and the slot it would drop into.
    private(set) var draggingKey: String?
    private(set) var dropIndex: Int?
    /// Cursor position in the grid while dragging, and where on the card it grabbed.
    private(set) var dragPoint: CGPoint = .zero
    private(set) var dragGrabOffset: CGSize = .zero
    /// Cards in the order shown: Mission Control order, or the live order while dragging.
    var displayedSpaces: [DesktopSpace] {
        guard let key = draggingKey, let dropIndex,
              let from = spaces.firstIndex(where: { $0.key == key }) else { return spaces }
        var order = spaces
        let moved = order.remove(at: from)
        order.insert(moved, at: min(dropIndex, order.count))
        return order
    }

    // MARK: Private

    private var panel: SwitcherPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var watchTimer: Timer?
    private var pollTimer: Timer?
    private var openTask: DispatchWorkItem?
    private var closeTask: DispatchWorkItem?
    private var activeScreen: NSScreen?
    private var outsideSince: Date?
    /// Set when the sheet closes, so the cursor still resting on the notch doesn't reopen it at once.
    private var suppressUntilLeave = false
    private var lastBlockReason: String?
    private var lastMouseUpAt: Date?
    private var dragStartedAt: Date?
    /// When `isBusy` was last set, so a Mission Control step that never returns can't block hovering for good.
    private var busySince: Date?

    private init() {}

    // MARK: - Settings

    func applySettings() {
        if GlanceSettings.shared.notchSwitcherEnabled {
            startMonitoring()
            SpaceSnapshotStore.shared.startObserving()
        } else {
            stopMonitoring()
            SpaceSnapshotStore.shared.stopObserving()
            close(animated: false)
        }
        SpaceToast.shared.applySettings()
    }

    static func requestScreenCaptureAccess() {
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func startMonitoring() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .leftMouseUp]) { event in
            let isUp = event.type == .leftMouseUp
            Task { @MainActor in
                if isUp { NotchSpaceSwitcher.shared.lastMouseUpAt = Date() } else { NotchSpaceSwitcher.shared.mouseMoved() }
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp]) { event in
            let isUp = event.type == .leftMouseUp
            Task { @MainActor in
                if isUp { NotchSpaceSwitcher.shared.lastMouseUpAt = Date() } else { NotchSpaceSwitcher.shared.mouseMoved() }
            }
            return event
        }
        let poll = Timer(timeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in NotchSpaceSwitcher.shared.mouseMoved() }
        }
        RunLoop.main.add(poll, forMode: .common)
        pollTimer = poll
    }

    private func stopMonitoring() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        pollTimer?.invalidate()
        pollTimer = nil
        openTask?.cancel()
        openTask = nil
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
        if isBusy, let busySince, Date().timeIntervalSince(busySince) > 20 {
            log.error("busy for over 20s — releasing")
            isBusy = false
        }
        if panel?.isVisible == true && isExpanded {
            // Open but nobody watching for the cursor to leave — resume, or it never closes.
            if watchTimer == nil {
                log.error("sheet open without leave watcher — restarting it")
                startWatching()
            }
            return
        }
        let point = NSEvent.mouseLocation
        guard let screen = screenWithTrigger(containing: point) else {
            suppressUntilLeave = false
            lastBlockReason = nil
            openTask?.cancel()
            openTask = nil
            return
        }
        guard openTask == nil else { return }
        // The notch is busy with face unlock or onboarding — don't cover it.
        // A sheet opened mid-slide would be carried off with the desktop being left.
        let blocked: String? = suppressUntilLeave ? "suppressUntilLeave"
            : isBusy ? "busy"
            : SpaceToast.shared.isDesktopSliding ? "desktopSliding"
            : NotchOverlayController.shared.isOccupyingNotch ? "faceUnlockOverlay(\(NotchOverlayController.shared.phase))"
            : nil
        if let blocked {
            // Logged once per hover so a stuck state can be read back with `log show`.
            if blocked != lastBlockReason {
                log.notice("hover ignored: \(blocked, privacy: .public)")
                lastBlockReason = blocked
            }
            return
        }
        lastBlockReason = nil
        // Short dwell so sweeping across the top of the screen doesn't pop the sheet.
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.openTask = nil
            guard self.screenWithTrigger(containing: NSEvent.mouseLocation) == screen,
                  !NotchOverlayController.shared.isOccupyingNotch else { return }
            self.open(on: screen)
        }
        openTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task)
    }

    // MARK: - Open / close

    private func open(on screen: NSScreen) {
        closeTask?.cancel()
        SpaceToast.shared.dismiss()
        activeScreen = screen
        editingKey = nil
        hasScreenCapture = CGPreflightScreenCaptureAccess()
        reloadSpaces(on: screen)
        // Refresh the desktop you're on so its preview is current.
        Task { await SpaceSnapshotStore.shared.captureCurrentSpaces() }
        // Right after a slide the WindowServer can still name the old desktop as current
        // for a moment — read the list again shortly so "현재" lands on the right card.
        for delay in [0.25, 0.7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isExpanded, self.draggingKey == nil, self.activeScreen == screen else { return }
                let fresh = SpaceCatalog.spaces(for: screen)
                guard fresh.map(\.id) == self.spaces.map(\.id),
                      fresh.map(\.isCurrent) != self.spaces.map(\.isCurrent) else { return }
                self.spaces = fresh
            }
        }

        pendingRemovalKey = nil
        let size = CGSize(width: openSize.width + Layout.shadowPadding * 2, height: openSize.height + Layout.shadowPadding)
        let frame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        var panel = self.panel ?? makePanel()
        panel.alphaValue = 1
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        // The window can end up pinned to a single desktop (seen after desktop slides and
        // Mission Control trips), and then only opens there. Start over with a fresh one.
        if !panel.isOnActiveSpace {
            log.error("sheet window stuck on another desktop — recreating it")
            panel.orderOut(nil)
            self.panel = nil
            panel = makePanel()
            panel.setFrame(frame, display: false)
            panel.orderFrontRegardless()
        }

        if GlanceSettings.shared.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { self.isExpanded = true }
        }
        startWatching()
    }

    private func reloadSpaces(on screen: NSScreen) {
        spaces = SpaceCatalog.spaces(for: screen)
        var newIcons: [pid_t: NSImage] = [:]
        for pid in Set(spaces.flatMap(\.appPIDs)) {
            newIcons[pid] = icons[pid] ?? NSRunningApplication(processIdentifier: pid)?.icon
        }
        icons = newIcons
        computeLayout(for: screen)
    }

    func close(animated: Bool = true) {
        stopWatching()
        editingKey = nil
        endDrag()
        guard let panel, panel.isVisible else {
            isExpanded = false
            return
        }
        if screenWithTrigger(containing: NSEvent.mouseLocation) != nil { suppressUntilLeave = true }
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

    func select(_ space: DesktopSpace) {
        let all = spaces
        hideImmediately()
        // Give the WindowServer a beat to drop the panel before the slide starts; otherwise
        // the slide's snapshot still contains the black sheet and it lingers on screen.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            SpaceCatalog.switchTo(space, in: all)
        }
    }

    /// Whether `space` can be removed: full-screen spaces always (closing their window
    /// ends them), regular desktops only while at least one other remains.
    func canRemove(_ space: DesktopSpace) -> Bool {
        space.isFullscreen || spaces.filter { !$0.isFullscreen }.count > 1
    }

    /// Closes every window on `space` and removes it. Runs after the sheet is gone.
    func remove(_ space: DesktopSpace) {
        guard let screen = activeScreen, !isBusy else { return }
        hideImmediately()
        isBusy = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            await SpaceCatalog.removeDesktop(space, on: screen)
            SpaceSnapshotStore.shared.forget(space)
            self.isBusy = false
        }
    }

    private func hideImmediately() {
        stopWatching()
        editingKey = nil
        endDrag()
        pendingRemovalKey = nil
        closeTask?.cancel()
        panel?.alphaValue = 0
        panel?.orderOut(nil)
        isExpanded = false
        suppressUntilLeave = true
    }

    /// Opens the paint window on this desktop.
    func openPaint() {
        hideImmediately()
        PaintWindowController.shared.show()
    }

    /// Adds a desktop at the end (Mission Control's "+").
    func addDesktop() {
        guard !isBusy else { return }
        hideImmediately()
        isBusy = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            await SpaceCatalog.addDesktop()
            self.isBusy = false
        }
    }

    // MARK: - Drag to reorder

    func beginDrag(_ space: DesktopSpace, at point: CGPoint) {
        guard !isBusy, editingKey == nil, let index = spaces.firstIndex(where: { $0.key == space.key }) else { return }
        pendingRemovalKey = nil
        let slot = slotCenter(index)
        dragGrabOffset = CGSize(width: point.x - slot.x, height: point.y - slot.y)
        dragPoint = point
        draggingKey = space.key
        dropIndex = index
        dragStartedAt = Date()
        if GlanceSettings.shared.hapticFeedbackEnabled {
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
    }

    /// `point` is in the grid's coordinate space.
    func updateDrag(to point: CGPoint) {
        guard draggingKey != nil else { return }
        dragPoint = point
        // Decide the slot by the card's centre, not the cursor, so it feels anchored to the card.
        let point = CGPoint(x: point.x - dragGrabOffset.width, y: point.y - dragGrabOffset.height)
        let column = min(max(Int((point.x / (cardWidth + Layout.spacing)).rounded(.down)), 0), columns - 1)
        let row = max(Int((point.y / (cardHeight + Layout.spacing)).rounded(.down)), 0)
        let index = min(row * columns + column, spaces.count - 1)
        if index != dropIndex {
            if GlanceSettings.shared.hapticFeedbackEnabled {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dropIndex = index }
        }
    }

    /// Centre of grid slot `index`, in the grid's coordinate space.
    func slotCenter(_ index: Int) -> CGPoint {
        let column = index % max(columns, 1)
        let row = index / max(columns, 1)
        return CGPoint(x: CGFloat(column) * (cardWidth + Layout.spacing) + cardWidth / 2,
                       y: CGFloat(row) * (cardHeight + Layout.spacing) + cardHeight / 2)
    }

    func finishDrag() {
        guard let key = draggingKey, let to = dropIndex,
              let from = spaces.firstIndex(where: { $0.key == key }), from != to,
              let screen = activeScreen, !isBusy else {
            endDrag()
            return
        }
        hideImmediately()
        isBusy = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            await SpaceCatalog.moveDesktop(from: from, to: to, on: screen)
            self.isBusy = false
        }
    }

    private func endDrag() {
        draggingKey = nil
        dropIndex = nil
    }

    func rename(_ space: DesktopSpace, to name: String) {
        SpaceSnapshotStore.shared.setName(name, for: space)
        editingKey = nil
    }

    // MARK: - Layout

    var headerHeight: CGFloat { max(closedSize.height, 6) + Layout.topGap }
    var cardHeight: CGFloat { previewHeight + Layout.labelHeight }

    private func computeLayout(for screen: NSScreen) {
        let notch = NotchGeometry.forScreen(screen)
        closedSize = notch.isPhysicalNotch ? notch.closedSize : CGSize(width: Layout.edgeTriggerWidth, height: 0)
        let bannerHeight = hasScreenCapture ? 0 : Layout.bannerHeight
        let aspect = screen.frame.height / max(screen.frame.width, 1)

        // Extra slots for the "+" (add desktop) and "그림판" cards.
        let count = spaces.count + 2
        let available = min(screen.visibleFrame.width - 60, Layout.maxWidth) - Layout.sidePadding * 2
        // Prefer one row; shrink cards down to the minimum before wrapping.
        let oneRowWidth = (available - Layout.spacing * CGFloat(count - 1)) / CGFloat(count)
        if oneRowWidth >= Layout.minCardWidth {
            columns = count
            cardWidth = min(Layout.maxCardWidth, oneRowWidth.rounded(.down))
        } else {
            cardWidth = Layout.minCardWidth
            columns = max(1, Int((available + Layout.spacing) / (cardWidth + Layout.spacing)))
        }
        previewHeight = ((cardWidth - 8) * aspect).rounded()
        let rows = Int((Double(count) / Double(columns)).rounded(.up))

        let gridWidth = CGFloat(columns) * cardWidth + CGFloat(columns - 1) * Layout.spacing
        let gridHeight = CGFloat(rows) * cardHeight + CGFloat(rows - 1) * Layout.spacing
        openSize = CGSize(
            width: max(gridWidth + Layout.sidePadding * 2, closedSize.width + 40),
            height: headerHeight + bannerHeight + gridHeight + Layout.bottomPadding
        )
    }

    // MARK: - Leave detection

    private func startWatching() {
        stopWatching()
        outsideSince = nil
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { _ in
            Task { @MainActor in NotchSpaceSwitcher.shared.checkCursor() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
    }

    private func checkCursor() {
        // A drag whose mouse-up never reached the card (e.g. released outside the panel).
        // A drag whose mouse-up was seen but never reached the card's gesture. Goes by the
        // event, not the live button state: trackpad drags (three-finger, tap-and-drag)
        // can read as "no button down" mid-drag.
        if draggingKey != nil, let up = lastMouseUpAt, let start = dragStartedAt, up > start,
           Date().timeIntervalSince(up) > 0.4 {
            log.notice("drag ended without reaching the card — cancelling it")
            endDrag()
        }
        guard let screen = activeScreen, editingKey == nil, draggingKey == nil else {
            outsideSince = nil
            return
        }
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
        let host = NSHostingView(rootView: NotchSpaceSwitcherView(switcher: self, store: SpaceSnapshotStore.shared))
        host.sizingOptions = []
        // A plain container as the content view keeps SwiftUI from driving the window's size
        // constraints; as the direct content view it re-requested a constraint pass while one
        // was running and AppKit threw.
        let container = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        self.panel = panel
        return panel
    }
}

/// Borderless, non-activating panel above the menu bar. Can take keyboard focus for
/// renaming without activating this app, so the app you were in stays frontmost.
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
        if NotchSpaceSwitcher.shared.editingKey != nil {
            NotchSpaceSwitcher.shared.editingKey = nil
        } else {
            NotchSpaceSwitcher.shared.close()
        }
    }
}
