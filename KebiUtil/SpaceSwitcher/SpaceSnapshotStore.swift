//
//  SpaceSnapshotStore.swift
//  KebiUtil
//
//  macOS can't render a desktop you aren't on, so each desktop's preview is the screen
//  as it last looked while you were there: captured shortly after every space change
//  (and when the switcher opens), kept in memory and cached to disk so previews
//  survive a relaunch. Also holds the names the user gives desktops.
//

import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class SpaceSnapshotStore {
    static let shared = SpaceSnapshotStore()

    private(set) var images: [String: CGImage] = [:]
    private(set) var names: [String: String]

    private static let namesKey = "SpaceSwitcher.names"
    private static let previewPixelWidth = 640
    private var spaceObserver: NSObjectProtocol?
    private var pendingCapture: DispatchWorkItem?

    private let cacheDirectory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("dev.kebi.util/spaces", isDirectory: true)
    }()

    private init() {
        names = UserDefaults.standard.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
        loadCachedImages()
    }

    // MARK: - Names

    func name(for space: DesktopSpace) -> String {
        if let custom = names[space.key], !custom.isEmpty { return custom }
        if space.isFullscreen {
            if let pid = space.appPIDs.first, let app = NSRunningApplication(processIdentifier: pid) {
                return app.localizedName ?? "전체 화면"
            }
            return "전체 화면"
        }
        return "데스크탑 \(space.desktopNumber ?? space.index + 1)"
    }

    func hasCustomName(_ space: DesktopSpace) -> Bool { !(names[space.key] ?? "").isEmpty }

    func setName(_ name: String, for space: DesktopSpace) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { names[space.key] = nil } else { names[space.key] = trimmed }
        UserDefaults.standard.set(names, forKey: Self.namesKey)
    }

    /// Drops the name and cached preview of a desktop that no longer exists.
    func forget(_ space: DesktopSpace) {
        images[space.key] = nil
        if names[space.key] != nil {
            names[space.key] = nil
            UserDefaults.standard.set(names, forKey: Self.namesKey)
        }
        try? FileManager.default.removeItem(at: fileURL(for: space.key))
    }

    // MARK: - Capture

    func startObserving() {
        guard spaceObserver == nil else { return }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in SpaceSnapshotStore.shared.scheduleCapture(after: 0.8) }
        }
        scheduleCapture(after: 1.0)
    }

    func stopObserving() {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        pendingCapture?.cancel()
    }

    /// Waits out the slide animation so the capture shows the arrived-at desktop.
    func scheduleCapture(after delay: TimeInterval) {
        pendingCapture?.cancel()
        let task = DispatchWorkItem { Task { @MainActor in await SpaceSnapshotStore.shared.captureCurrentSpaces() } }
        pendingCapture = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    /// Captures every display's current space (excluding this app's own windows).
    func captureCurrentSpaces() async {
        guard CGPreflightScreenCaptureAccess() else { return }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }

        for screen in NSScreen.screens {
            guard let displayID = SpaceCatalog.displayID(for: screen),
                  let display = content.displays.first(where: { $0.displayID == displayID }),
                  let current = SpaceCatalog.spaces(for: screen).first(where: \.isCurrent) else { continue }
            let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.width = Self.previewPixelWidth
            config.height = Int(CGFloat(Self.previewPixelWidth) * CGFloat(display.height) / CGFloat(max(display.width, 1)))
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
                continue
            }
            images[current.key] = image
            save(image, key: current.key)
        }
    }

    // MARK: - Disk cache

    private func fileURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent("\(key).jpg")
    }

    private func save(_ image: CGImage, key: String) {
        let url = fileURL(for: key)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { return }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            CGImageDestinationFinalize(destination)
        }
    }

    private func loadCachedImages() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil)
        else { return }
        for file in files where file.pathExtension == "jpg" {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            images[file.deletingPathExtension().lastPathComponent] = image
        }
    }
}
