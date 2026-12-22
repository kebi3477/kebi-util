//
//  PaintCanvasView.swift
//  KebiUtil
//
//  The drawing surface of the paint window: a white page you draw on with a pen or
//  erase, plus pictures pasted (⌘V) or dropped in. A freshly pasted picture stays
//  selected so it can be moved or resized by its corners; clicking elsewhere puts it
//  down, double-clicking it picks it up again. ⌘C copies the whole page as an image.
//
//  Shortcuts: ⌘V paste · ⌘C copy page · ⌘Z / ⌘⇧Z undo / redo · ⌘S save PNG ·
//  ⌫ delete the selected picture · Esc put it down · hold ⇧ for a straight line.
//

import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// What the toolbar shows and sets; the canvas reads it for each new stroke.
@MainActor
@Observable
final class PaintModel {
    enum Tool { case pen, eraser }

    static let palette: [NSColor] = [
        .black,
        NSColor(srgbRed: 0.90, green: 0.28, blue: 0.30, alpha: 1),
        NSColor(srgbRed: 0.18, green: 0.44, blue: 0.92, alpha: 1),
        NSColor(srgbRed: 0.18, green: 0.64, blue: 0.31, alpha: 1),
        NSColor(srgbRed: 0.96, green: 0.62, blue: 0.04, alpha: 1),
        NSColor(srgbRed: 0.55, green: 0.36, blue: 0.96, alpha: 1),
    ]
    static let widths: [CGFloat] = [2, 4, 8, 14]

    var tool: Tool = .pen
    var colorIndex = 0
    var width: CGFloat = 4
    var canUndo = false
    var canRedo = false
    var isEmpty = true
    /// Short confirmation shown in the toolbar ("복사했어요").
    var notice: String?

    var color: NSColor { Self.palette[colorIndex] }

    weak var canvas: PaintCanvasView?

    private var noticeTask: DispatchWorkItem?

    func flash(_ text: String) {
        notice = text
        noticeTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: task)
    }
}

final class PaintCanvasView: NSView {
    struct Stroke {
        var points: [CGPoint]
        var color: NSColor
        var width: CGFloat
    }

    struct Picture {
        var image: NSImage
        var rect: CGRect
    }

    enum Item {
        case stroke(Stroke)
        case picture(Picture)
    }

    private enum DragMode {
        case none
        case draw(start: CGPoint)
        case move(start: CGPoint, original: CGRect)
        case resize(anchor: CGPoint, original: CGRect)
    }

    static let background = NSColor.white
    private static let handleSize: CGFloat = 10
    private static let undoLimit = 100

    let model: PaintModel
    private var items: [Item] = []
    private var undoStack: [[Item]] = []
    private var redoStack: [[Item]] = []
    private var current: Stroke?
    /// Index into `items` of the picture that can be moved/resized right now.
    private var selected: Int?
    private var dragMode: DragMode = .none
    /// True while rendering for copy/save, so the selection frame stays out of the image.
    private var isExporting = false

    init(model: PaintModel) {
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 560))
        model.canvas = self
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Self.background.setFill()
        dirtyRect.fill()
        for item in items { draw(item) }
        if let current { draw(.stroke(current)) }
        if !isExporting, let selected, case .picture(let picture) = items[selected] {
            drawSelection(around: picture.rect)
        }
    }

    private func draw(_ item: Item) {
        switch item {
        case .picture(let picture):
            picture.image.draw(in: picture.rect, from: .zero, operation: .sourceOver, fraction: 1,
                               respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        case .stroke(let stroke):
            guard let first = stroke.points.first else { return }
            if stroke.points.count == 1 {
                stroke.color.setFill()
                let r = stroke.width / 2
                NSBezierPath(ovalIn: CGRect(x: first.x - r, y: first.y - r, width: stroke.width, height: stroke.width)).fill()
                return
            }
            stroke.color.setStroke()
            let path = Self.smoothPath(stroke.points)
            path.lineWidth = stroke.width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
    }

    /// Curves through the midpoints of the sampled points, so fast strokes don't look jagged.
    private static func smoothPath(_ points: [CGPoint]) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: points[0])
        guard points.count > 2 else {
            path.line(to: points[points.count - 1])
            return path
        }
        for i in 1..<points.count - 1 {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.curve(to: mid, controlPoint: points[i])
        }
        path.line(to: points[points.count - 1])
        return path
    }

    private func drawSelection(around rect: CGRect) {
        let frame = NSBezierPath(rect: rect.insetBy(dx: -1, dy: -1))
        frame.lineWidth = 1.5
        frame.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        frame.stroke()
        for corner in Self.corners(of: rect) {
            let s = Self.handleSize
            let handle = NSBezierPath(rect: CGRect(x: corner.x - s / 2, y: corner.y - s / 2, width: s, height: s))
            NSColor.white.setFill()
            handle.fill()
            NSColor.controlAccentColor.setStroke()
            handle.lineWidth = 1.5
            handle.stroke()
        }
    }

    private static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)

        if let selected, case .picture(let picture) = items[selected] {
            let corners = Self.corners(of: picture.rect)
            if let hit = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) <= Self.handleSize }) {
                recordUndo()
                dragMode = .resize(anchor: corners[3 - hit], original: picture.rect)
                return
            }
            if picture.rect.contains(point) {
                recordUndo()
                dragMode = .move(start: point, original: picture.rect)
                return
            }
            deselect()
        }

        if event.clickCount == 2, let index = pictureIndex(at: point) {
            // The first click of the double-click left a dot; take it back.
            if case .stroke(let last) = items.last, last.points.count == 1 {
                items.removeLast()
                if !undoStack.isEmpty { undoStack.removeLast() }
            }
            selected = index
            dragMode = .none
            needsDisplay = true
            syncModel()
            return
        }

        recordUndo()
        let isEraser = model.tool == .eraser
        current = Stroke(points: [point],
                         color: isEraser ? Self.background : model.color,
                         width: isEraser ? max(model.width * 4, 16) : model.width)
        dragMode = .draw(start: point)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch dragMode {
        case .none:
            return
        case .draw(let start):
            if event.modifierFlags.contains(.shift) {
                current?.points = [start, point]
            } else {
                current?.points.append(point)
            }
        case .move(let start, let original):
            guard let selected, case .picture(var picture) = items[selected] else { return }
            picture.rect = original.offsetBy(dx: point.x - start.x, dy: point.y - start.y)
            items[selected] = .picture(picture)
        case .resize(let anchor, let original):
            guard let selected, case .picture(var picture) = items[selected] else { return }
            // Keeps the picture's proportions; the opposite corner stays put.
            let aspect = original.width / max(original.height, 1)
            let dx = point.x - anchor.x, dy = point.y - anchor.y
            let width = max(abs(dx), abs(dy) * aspect, 24)
            let height = width / aspect
            picture.rect = CGRect(x: dx < 0 ? anchor.x - width : anchor.x,
                                  y: dy < 0 ? anchor.y - height : anchor.y,
                                  width: width, height: height)
            items[selected] = .picture(picture)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if case .draw = dragMode, let current {
            items.append(.stroke(current))
            self.current = nil
        }
        dragMode = .none
        needsDisplay = true
        syncModel()
    }

    private func pictureIndex(at point: CGPoint) -> Int? {
        items.indices.reversed().first { index in
            if case .picture(let picture) = items[index] { return picture.rect.contains(point) }
            return false
        }
    }

    private func deselect() {
        guard selected != nil else { return }
        selected = nil
        needsDisplay = true
    }

    // MARK: - Keyboard

    /// Handled here, by key code: this app has no Edit menu, and with a Korean input
    /// source the characters of ⌘C etc. aren't Latin letters.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), window?.isKeyWindow == true else { return super.performKeyEquivalent(with: event) }
        let shift = flags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_ANSI_C: copyPage()
        case kVK_ANSI_V: paste()
        case kVK_ANSI_Z: shift ? redo() : undo()
        case kVK_ANSI_S: save()
        case kVK_ANSI_W: window?.performClose(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case kVK_Delete, kVK_ForwardDelete:
            deleteSelection()
        case kVK_Escape:
            deselect()
            syncModel()
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Actions (toolbar and shortcuts)

    func undo() {
        guard let previous = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(items)
        items = previous
        selected = nil
        needsDisplay = true
        syncModel()
    }

    func redo() {
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(items)
        items = next
        selected = nil
        needsDisplay = true
        syncModel()
    }

    func clear() {
        guard !items.isEmpty else { return }
        recordUndo()
        items.removeAll()
        selected = nil
        needsDisplay = true
        syncModel()
    }

    func deleteSelection() {
        guard let selected else { NSSound.beep(); return }
        recordUndo()
        items.remove(at: selected)
        self.selected = nil
        needsDisplay = true
        syncModel()
    }

    /// The whole page as an image (what you see, without the selection frame).
    func pageImage() -> (image: NSImage, rep: NSBitmapImageRep)? {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        isExporting = true
        cacheDisplay(in: bounds, to: rep)
        isExporting = false
        needsDisplay = true
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return (image, rep)
    }

    func copyPage() {
        guard let (_, rep) = pageImage(), let png = rep.representation(using: .png, properties: [:]) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // PNG and TIFF both: chat apps and editors differ in which one they read.
        pasteboard.declareTypes([.png, .tiff], owner: nil)
        pasteboard.setData(png, forType: .png)
        if let tiff = rep.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
        model.flash("복사했어요")
    }

    func paste() {
        guard let image = Self.image(from: NSPasteboard.general) else {
            model.flash("붙여넣을 이미지가 없어요")
            NSSound.beep()
            return
        }
        place(image, centeredAt: nil)
    }

    func save() {
        guard let window, let (_, rep) = pageImage(), let png = rep.representation(using: .png, properties: [:]) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "그림 \(formatter.string(from: Date())).png"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url)
                self?.model.flash("저장했어요")
            } catch {
                self?.model.flash("저장하지 못했어요")
            }
        }
    }

    /// Adds a picture, scaled down to fit the page, and selects it so it can be placed.
    func place(_ image: NSImage, centeredAt center: CGPoint?) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        recordUndo()
        let scale = min(1, bounds.width * 0.9 / image.size.width, bounds.height * 0.9 / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let mid = center ?? CGPoint(x: bounds.midX, y: bounds.midY)
        items.append(.picture(Picture(image: image,
                                      rect: CGRect(x: mid.x - size.width / 2, y: mid.y - size.height / 2,
                                                   width: size.width, height: size.height))))
        selected = items.count - 1
        needsDisplay = true
        syncModel()
    }

    private static func image(from pasteboard: NSPasteboard) -> NSImage? {
        // A copied image file (Finder) comes as a file URL, not image data.
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                             options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]) as? [URL],
           let url = urls.first, let image = NSImage(contentsOf: url) {
            return image
        }
        return NSImage(pasteboard: pasteboard)
    }

    private func recordUndo() {
        undoStack.append(items)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private func syncModel() {
        model.canUndo = !undoStack.isEmpty
        model.canRedo = !redoStack.isEmpty
        model.isEmpty = items.isEmpty
    }

    // MARK: - Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.image(from: sender.draggingPasteboard) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let image = Self.image(from: sender.draggingPasteboard) else { return false }
        deselect()
        place(image, centeredAt: convert(sender.draggingLocation, from: nil))
        return true
    }
}
