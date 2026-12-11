//
//  SpaceToast.swift
//  KebiUtil
//
//  When the desktop changes (trackpad swipe, ⌃arrows, Mission Control, or the notch
//  switcher), the notch briefly grows downward and shows the new desktop's number and
//  name. Rapid switches reuse the visible toast and just swap the text, restarting the
//  timer, so every name shows without stacking windows. Opening the notch switcher
//  dismisses it at once.
//

import AppKit
import SwiftUI

@MainActor
@Observable
final class SpaceToast {
    static let shared = SpaceToast()

    enum Layout {
        static let bandHeight: CGFloat = 30
        static let sidePadding: CGFloat = 18
        static let minWidth: CGFloat = 150
        static let windowWidth: CGFloat = 520
        static let shadowPadding: CGFloat = 24
        static let visibleSeconds: Double = 1.4
        static let detectRetries = 4
    }

    // MARK: State read by the view

    private(set) var isVisible = false
    private(set) var title = ""
    private(set) var number: Int?
    /// Bumped on every switch so the text cross-fades even when the name repeats.
    private(set) var revision = 0
    private(set) var closedSize = CGSize(width: 200, height: 32)
    private(set) var openSize = CGSize(width: 260, height: 62)

    private var panel: NSPanel?
    private var observer: NSObjectProtocol?
    private var hideTask: DispatchWorkItem?
    private var retryTask: DispatchWorkItem?
    private var orderOutTask: DispatchWorkItem?
    /// Last current space per display, so only the display that changed shows a toast.
    private var lastSpaceByDisplay: [String: Int] = [:]

    private init() {}

    func applySettings() {
        let settings = GlanceSettings.shared
        if settings.notchSwitcherEnabled && settings.spaceToastEnabled {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        guard observer == nil else { return }
        recordCurrentSpaces()
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in SpaceToast.shared.spaceDidChange() }
        }
    }

    private func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        retryTask?.cancel()
        dismiss()
    }

    private func recordCurrentSpaces() {
        for screen in NSScreen.screens {
            guard let key = SpaceCatalog.displayUUID(for: screen),
                  let current = SpaceCatalog.spaces(for: screen).first(where: \.isCurrent) else { continue }
            lastSpaceByDisplay[key] = current.id
        }
    }

    private func spaceDidChange(attempt: Int = 0) {
        // Find the display whose desktop actually changed.
        var changed: (NSScreen, DesktopSpace)?
        for screen in NSScreen.screens {
            let spaces = SpaceCatalog.spaces(for: screen)
            guard let key = SpaceCatalog.displayUUID(for: screen),
                  let current = spaces.first(where: \.isCurrent) else { continue }
            if lastSpaceByDisplay[key] != current.id, changed == nil {
                changed = (screen, current)
            }
            lastSpaceByDisplay[key] = current.id
        }
        if changed == nil {
            // The notification can arrive before the WindowServer reports the new current
            // space — look again shortly before giving up.
            if attempt < Layout.detectRetries {
                retryTask?.cancel()
                let task = DispatchWorkItem { [weak self] in self?.spaceDidChange(attempt: attempt + 1) }
                retryTask = task
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: task)
                return
            }
            // Still nothing: name the desktop of the display under the cursor.
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main,
                  let current = SpaceCatalog.spaces(for: screen).first(where: \.isCurrent) else { return }
            changed = (screen, current)
        }
        retryTask?.cancel()
        guard let (screen, space) = changed else { return }

        // Stay out of the way of the switcher sheet, desktop removal, and face unlock.
        let switcher = NotchSpaceSwitcher.shared
        guard !switcher.isExpanded, !switcher.isBusy,
              NotchOverlayController.shared.phase == .closed else { return }

        show(space: space, on: screen)
    }

    private func show(space: DesktopSpace, on screen: NSScreen) {
        let store = SpaceSnapshotStore.shared
        let newTitle = store.name(for: space)
        let newNumber = space.index + 1

        let notch = NotchGeometry.forScreen(screen)
        closedSize = notch.isPhysicalNotch ? notch.closedSize : CGSize(width: 120, height: 0)
        let textWidth = (newTitle as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
        let width = min(max(textWidth + 22 + 8 + Layout.sidePadding * 2, Layout.minWidth, closedSize.width + 24),
                        Layout.windowWidth - Layout.shadowPadding * 2)

        let panel = self.panel ?? makePanel()
        let size = CGSize(width: Layout.windowWidth, height: closedSize.height + Layout.bandHeight + Layout.shadowPadding)
        panel.setFrame(CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                              width: size.width, height: size.height), display: false)
        orderOutTask?.cancel()
        panel.orderFrontRegardless()

        let wasVisible = isVisible
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            title = newTitle
            number = newNumber
            revision += 1
            openSize = CGSize(width: width, height: closedSize.height + Layout.bandHeight)
            if !wasVisible { isVisible = true }
        }

        hideTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.hide() }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + Layout.visibleSeconds, execute: task)
    }

    private func hide() {
        withAnimation(.spring(response: 0.3, dampingFraction: 1.0)) { isVisible = false }
        let task = DispatchWorkItem { [weak self] in
            guard let self, !self.isVisible else { return }
            self.panel?.orderOut(nil)
        }
        orderOutTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32, execute: task)
    }

    /// Removes the toast immediately (no animation) — used when the switcher sheet opens.
    func dismiss() {
        hideTask?.cancel()
        orderOutTask?.cancel()
        isVisible = false
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: Layout.windowWidth, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false

        let host = NSHostingView(rootView: SpaceToastView(toast: self))
        host.sizingOptions = []
        // Container keeps SwiftUI from driving the window's constraints (see NotchSpaceSwitcher).
        let container = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
        self.panel = panel
        return panel
    }
}

private struct SpaceToastView: View {
    let toast: SpaceToast

    var body: some View {
        let visible = toast.isVisible
        let size = visible ? toast.openSize : toast.closedSize

        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                NotchShape(
                    topRadius: visible ? 10 : NotchGeometry.closedTopRadius,
                    bottomRadius: visible ? 16 : NotchGeometry.closedBottomRadius,
                    style: .notch
                )
                .fill(Color.black)
                .shadow(color: .black.opacity(visible ? 0.35 : 0), radius: 12, y: 5)

                HStack(spacing: 8) {
                    if let number = toast.number {
                        Text("\(number)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.black)
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.white.opacity(0.9)))
                    }
                    Text(toast.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .id(toast.revision)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 6)),
                    removal: .opacity.combined(with: .offset(y: -6))
                ))
                .frame(height: SpaceToast.Layout.bandHeight)
                .opacity(visible ? 1 : 0)
            }
            .frame(width: size.width, height: size.height)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }
}
