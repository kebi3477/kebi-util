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

    /// Space ID → apps (by pid) that have a real window there, front-to-back.
    private static func appsBySpace() -> [Int: [pid_t]] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let infos = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [:] }
        var regular = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            regular.insert(app.processIdentifier)
        }

        var result: [Int: [pid_t]] = [:]
        for info in infos {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID, regular.contains(pid),
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 120, bounds.height >= 80
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            guard let spaces = CGSCopySpacesForWindows(connection, 0x7, [number] as CFArray)?
                    .takeRetainedValue() as? [Int] else { continue }
            for space in spaces where !(result[space]?.contains(pid) ?? false) {
                result[space, default: []].append(pid)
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
}
