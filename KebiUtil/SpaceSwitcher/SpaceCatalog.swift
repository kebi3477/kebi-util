//
//  SpaceCatalog.swift
//  KebiUtil
//
//  Reads the Mission Control desktops (Spaces) of a display, which apps have windows on
//  each, and switches between them. macOS has no public Spaces API, so this uses the
//  long-stable CoreGraphics/SkyLight SPI that menu-bar space indicators rely on.
//  Switching sends ⌃← / ⌃→ (Mission Control's "move one space" shortcuts, on by default)
//  as many times as needed, which needs Accessibility — already held for face unlock.
//

import AppKit
import CoreGraphics

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> Unmanaged<CFArray>
@_silgen_name("CGSCopySpacesForWindows")
private func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ windowIDs: CFArray) -> Unmanaged<CFArray>?
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

struct DesktopSpace: Identifiable, Equatable {
    /// ManagedSpaceID — unique while the space exists.
    let id: Int
    /// Persistent across restarts; key for the user's name and the cached preview.
    let key: String
    /// Position in the display's left-to-right order (what ⌃←/⌃→ walk through).
    let index: Int
    /// 1-based desktop number, counting regular desktops only (`nil` for full-screen apps).
    let desktopNumber: Int?
    let isFullscreen: Bool
    let isCurrent: Bool
    /// Apps with windows on this space, frontmost first.
    let appPIDs: [pid_t]
}

enum SpaceCatalog {
    private static let connection = CGSMainConnectionID()

    /// Spaces of the display `screen` belongs to, in Mission Control order.
    static func spaces(for screen: NSScreen) -> [DesktopSpace] {
        guard let displays = CGSCopyManagedDisplaySpaces(connection).takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty else { return [] }
        let uuid = displayUUID(for: screen)
        // One entry ("Main") when "Displays have separate Spaces" is off.
        let display = displays.first { ($0["Display Identifier"] as? String) == uuid } ?? displays[0]
        let currentID = (display["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int
        let rawSpaces = display["Spaces"] as? [[String: Any]] ?? []
        let apps = appsBySpace()

        var desktopCount = 0
        return rawSpaces.enumerated().compactMap { index, raw in
            guard let id = raw["ManagedSpaceID"] as? Int else { return nil }
            let isFullscreen = (raw["type"] as? Int ?? 0) == 4
            if !isFullscreen { desktopCount += 1 }
            let uuidString = raw["uuid"] as? String ?? ""
            return DesktopSpace(
                id: id,
                key: uuidString.isEmpty ? "space-\(id)" : uuidString,
                index: index,
                desktopNumber: isFullscreen ? nil : desktopCount,
                isFullscreen: isFullscreen,
                isCurrent: id == currentID,
                appPIDs: apps[id] ?? []
            )
        }
    }

    static func displayUUID(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    struct SpaceWindow {
        let id: CGWindowID
        let pid: pid_t
        let title: String
        /// CG coordinates (top-left origin).
        let bounds: CGRect
        /// Every space the window is on; more than one for "all desktops" windows, empty when hidden.
        let spaces: [Int]
    }

    /// Real windows of regular apps (not this one), front-to-back, with the spaces each is on.
    static func scanWindows() -> [SpaceWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        var regular = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            regular.insert(app.processIdentifier)
        }
        return infos.compactMap { info in
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID, regular.contains(pid),
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 120, bounds.height >= 80
            else { return nil }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { return nil }
            let spaces = CGSCopySpacesForWindows(connection, 0x7, [number] as CFArray)?
                .takeRetainedValue() as? [Int] ?? []
            return SpaceWindow(id: number, pid: pid, title: info[kCGWindowName as String] as? String ?? "",
                               bounds: bounds, spaces: spaces)
        }
    }

    /// Space ID → apps (by pid) that have a real window there, front-to-back.
    private static func appsBySpace() -> [Int: [pid_t]] {
        var result: [Int: [pid_t]] = [:]
        for window in scanWindows() {
            for space in window.spaces where !(result[space]?.contains(window.pid) ?? false) {
                result[space, default: []].append(window.pid)
            }
        }
        return result
    }

    // MARK: - Switching

    /// Walks from the current space to `target` with ⌃←/⌃→. The steps go to the display
    /// under the cursor, which is the one the switcher was opened on.
    static func switchTo(_ target: DesktopSpace, in spaces: [DesktopSpace]) {
        guard let current = spaces.first(where: \.isCurrent) else { return }
        let steps = target.index - current.index
        guard steps != 0 else { return }
        let keyCode: CGKeyCode = steps > 0 ? 124 : 123 // → / ←
        let source = CGEventSource(stateID: .hidSystemState)
        for step in 0..<abs(steps) {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.07) {
                postArrow(keyCode, source: source)
            }
        }
    }

    private static func postArrow(_ keyCode: CGKeyCode, source: CGEventSource?) {
        // Arrow keys carry the fn and numeric-pad flags when typed on a real keyboard;
        // the WindowServer only matches the shortcut with them present.
        let flags: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Removing a desktop

    private static func currentSpaceID(on screen: NSScreen) -> Int? {
        spaces(for: screen).first(where: \.isCurrent)?.id
    }

    /// Closes every window that lives only on `target`, then removes the desktop through
    /// Mission Control. Windows on another desktop are mostly invisible to Accessibility,
    /// so this first moves to `target`. A full-screen space disappears on its own once
    /// its window closes.
    @MainActor
    static func removeDesktop(_ target: DesktopSpace, on screen: NSScreen) async {
        let before = spaces(for: screen)
        guard let fresh = before.first(where: { $0.id == target.id }) else { return }
        let originID = before.first(where: \.isCurrent).flatMap { $0.id == target.id ? nil : $0.id }

        if !fresh.isCurrent {
            switchTo(fresh, in: before)
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(100))
                if currentSpaceID(on: screen) == target.id { break }
            }
            // Let the slide finish and AX catch up with the newly visible windows.
            try? await Task.sleep(for: .milliseconds(500))
        }

        closeWindows(onSpace: target.id)
        try? await Task.sleep(for: .milliseconds(800))

        if !fresh.isFullscreen {
            let after = spaces(for: screen)
            if after.filter({ !$0.isFullscreen }).count > 1,
               let index = after.firstIndex(where: { $0.id == target.id }) {
                await removeInMissionControl(index: index, expectedCount: after.count)
                try? await Task.sleep(for: .milliseconds(700))
            }
        }

        // macOS lands somewhere of its own choosing (often desktop 1) once the space is
        // gone — go back to the desktop the user was on.
        if let originID {
            let now = spaces(for: screen)
            if let origin = now.first(where: { $0.id == originID }), !origin.isCurrent {
                switchTo(origin, in: now)
            }
        }
    }

    @MainActor
    private static func closeWindows(onSpace spaceID: Int) {
        let all = scanWindows()
        let targets = all.filter { $0.spaces == [spaceID] }
        for (pid, windows) in Dictionary(grouping: targets, by: \.pid) {
            let axApp = AXUIElementCreateApplication(pid)
            var value: CFTypeRef?
            AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value)
            let axWindows = value as? [AXUIElement] ?? []

            var unclosed = 0
            for window in windows {
                if let axWindow = match(window, in: axWindows), pressClose(axWindow) { continue }
                unclosed += 1
            }
            // Couldn't reach a window and the app has nothing on any other desktop — quit it
            // (a normal quit, so apps can still ask about unsaved work).
            let elsewhere = all.contains { $0.pid == pid && !$0.spaces.isEmpty && $0.spaces != [spaceID] }
            if unclosed > 0 && !elsewhere {
                NSRunningApplication(processIdentifier: pid)?.terminate()
            }
        }
    }

    private static func match(_ window: SpaceWindow, in axWindows: [AXUIElement]) -> AXUIElement? {
        for axWindow in axWindows {
            var id: CGWindowID = 0
            if _AXUIElementGetWindow(axWindow, &id) == .success, id == window.id { return axWindow }
        }
        // Fallback: same frame (AX and CG both use top-left origin), then same title.
        if let byFrame = axWindows.first(where: { frame(of: $0).map { $0.equalTo(window.bounds) } ?? false }) {
            return byFrame
        }
        guard !window.title.isEmpty else { return nil }
        return axWindows.first { axWindow in
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(axWindow, kAXTitleAttribute as CFString, &title)
            return (title as? String) == window.title
        }
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionRef, let sizeRef else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionRef as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }

    private static func pressClose(_ window: AXUIElement) -> Bool {
        var button: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &button) == .success,
              let button else { return false }
        return AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
    }

    /// Opens Mission Control, presses "remove" on the desktop's thumbnail in the Spaces
    /// bar (the same action as its × button), and closes Mission Control again. On
    /// macOS 26+ the bar belongs to WindowManager; older systems keep it in the Dock.
    @MainActor
    private static func removeInMissionControl(index: Int, expectedCount: Int) async {
        toggleMissionControl()
        var removed = false
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(100))
            let lists = spacesLists()
            guard !lists.isEmpty else { continue }
            let list = lists.first { children(of: $0).count == expectedCount } ?? lists[0]
            let buttons = children(of: list)
            if index < buttons.count {
                removed = AXUIElementPerformAction(buttons[index], "AXRemoveDesktop" as CFString) == .success
            }
            break
        }
        try? await Task.sleep(for: .milliseconds(removed ? 500 : 100))
        if !spacesLists().isEmpty { toggleMissionControl() }
    }

    private static func toggleMissionControl() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.exposelauncher") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private static func spacesLists() -> [AXUIElement] {
        var result: [AXUIElement] = []
        for bundleID in ["com.apple.WindowManager", "com.apple.dock"] {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                collectLists(in: AXUIElementCreateApplication(app.processIdentifier), depth: 0, into: &result)
            }
            if !result.isEmpty { break }
        }
        return result
    }

    private static func collectLists(in element: AXUIElement, depth: Int, into result: inout [AXUIElement]) {
        guard depth < 6 else { return }
        for child in children(of: element) {
            var identifier: CFTypeRef?
            AXUIElementCopyAttributeValue(child, kAXIdentifierAttribute as CFString, &identifier)
            let role = attribute(child, kAXRoleAttribute) as? String
            if role == kAXListRole as String,
               (identifier as? String) == "mc.spaces.list" || hasRemoveAction(children(of: child).first) {
                result.append(child)
            } else if role != kAXButtonRole as String {
                collectLists(in: child, depth: depth + 1, into: &result)
            }
        }
    }

    private static func hasRemoveAction(_ element: AXUIElement?) -> Bool {
        guard let element else { return false }
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        return (names as? [String])?.contains("AXRemoveDesktop") ?? false
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }
}
