//
//  WindowCatalog.swift
//  KebiUtil
//
//  Lists other apps' windows, captures preview thumbnails, and brings a chosen window
//  to the front. Listing uses CGWindowList (window titles need Screen Recording);
//  thumbnails use ScreenCaptureKit (also Screen Recording); focusing uses Accessibility,
//  which the app already holds for face unlock.
//

import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Private but long-stable AX SPI that maps an AX window element to its CGWindowID.
/// Used by most window switchers; without it windows could only be matched by title.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

struct SwitcherWindow: Identifiable, Equatable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let title: String
    /// False for windows that are minimized, hidden, or on another desktop.
    let isOnScreen: Bool
    /// CG coordinates (top-left origin), used to size the preview.
    let bounds: CGRect

    var displayTitle: String { title.isEmpty ? appName : title }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.isOnScreen == rhs.isOnScreen
    }
}

enum WindowCatalog {
    /// Front-to-back order of visible windows first, then off-screen ones.
    static func currentWindows() -> [SwitcherWindow] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }

        var regularApps: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            regularApps[app.processIdentifier] = app
        }

        var onScreen: [SwitcherWindow] = []
        var offScreen: [SwitcherWindow] = []
        for info in infos {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let app = regularApps[pid],
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 120, bounds.height >= 80
            else { continue }
            if let alpha = info[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }

            let title = (info[kCGWindowName as String] as? String) ?? ""
            let visible = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
            // Off-screen windows without a title are almost always an app's hidden helper
            // windows, not something the user would switch to.
            if !visible && title.isEmpty { continue }

            let window = SwitcherWindow(
                id: number,
                pid: pid,
                appName: app.localizedName ?? (info[kCGWindowOwnerName as String] as? String) ?? "",
                title: title,
                isOnScreen: visible,
                bounds: bounds
            )
            if visible { onScreen.append(window) } else { offScreen.append(window) }
        }
        return onScreen + offScreen
    }

    static func icon(for pid: pid_t) -> NSImage? {
        NSRunningApplication(processIdentifier: pid)?.icon
    }

    // MARK: - Thumbnails

    /// One capture per window, concurrently. Windows ScreenCaptureKit can't see (e.g. on
    /// another desktop in some macOS versions) simply get no thumbnail.
    static func captureThumbnails(for windows: [SwitcherWindow], maxPixelWidth: CGFloat) async -> [CGWindowID: CGImage] {
        guard CGPreflightScreenCaptureAccess(), !windows.isEmpty else { return [:] }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else {
            return [:]
        }
        var scWindows: [CGWindowID: SCWindow] = [:]
        for window in content.windows { scWindows[window.windowID] = window }

        return await withTaskGroup(of: (CGWindowID, CGImage?).self) { group in
            for window in windows {
                guard let scWindow = scWindows[window.id] else { continue }
                group.addTask {
                    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                    let config = SCStreamConfiguration()
                    let frame = scWindow.frame
                    let scale = min(1, maxPixelWidth / max(frame.width, 1))
                    config.width = max(Int(frame.width * scale), 1)
                    config.height = max(Int(frame.height * scale), 1)
                    config.showsCursor = false
                    config.ignoreShadowsSingleWindow = true
                    let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    return (window.id, image)
                }
            }
            var result: [CGWindowID: CGImage] = [:]
            for await (id, image) in group {
                if let image { result[id] = image }
            }
            return result
        }
    }

    // MARK: - Focus

    /// Raises the exact window (un-minimizing it if needed) and brings its app forward.
    /// If the window isn't reachable through Accessibility (e.g. it's on another desktop),
    /// activating the app still lets macOS switch to the desktop it lives on.
    static func focus(_ window: SwitcherWindow) {
        let axApp = AXUIElementCreateApplication(window.pid)
        if let axWindow = axWindow(for: window, in: axApp) {
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(axWindow, kAXMinimizedAttribute as CFString, &minimized) == .success,
               (minimized as? Bool) == true {
                AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
            AXUIElementSetAttributeValue(axWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
        }
        let app = NSRunningApplication(processIdentifier: window.pid)
        if app?.isHidden == true { app?.unhide() }
        // Setting AXFrontmost works from a background (accessory) app where
        // `activate()` alone can be refused by cooperative activation.
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        app?.activate()
    }

    private static func axWindow(for window: SwitcherWindow, in axApp: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let axWindows = value as? [AXUIElement] else { return nil }
        for axWindow in axWindows {
            var id: CGWindowID = 0
            if _AXUIElementGetWindow(axWindow, &id) == .success, id == window.id {
                return axWindow
            }
        }
        // Fallback: match by title when the SPI fails.
        guard !window.title.isEmpty else { return nil }
        return axWindows.first { axWindow in
            var title: CFTypeRef?
            AXUIElementCopyAttributeValue(axWindow, kAXTitleAttribute as CFString, &title)
            return (title as? String) == window.title
        }
    }
}
