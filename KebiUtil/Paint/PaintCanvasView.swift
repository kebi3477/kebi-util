//
//  PaintCanvasView.swift
//  KebiUtil
//
//  The drawing surface of the paint window: a white page you draw on with a pen or
//  erase, plus pictures pasted (⌘V) or dropped in. A freshly pasted picture stays
//  selected so it can be moved or resized by its corners; clicking elsewhere puts it
//  down, double-clicking it picks it up again. The select tool picks lines and
//  pictures by clicking (⇧ adds) or by dragging a box around them, to move or delete
//  them. ⌘C copies the whole page as an image.
//
//  Shortcuts: ⌘V paste · ⌘C copy page · ⌘Z / ⌘⇧Z undo / redo · ⌘S save PNG ·
//  ⌘A select all · ⌫ delete the selection · Esc drop it · hold ⇧ for a straight line ·
//  ⇧-click draws a straight line from the end of the last line ·
//  V select · P pen · H highlighter · E eraser · [ ] preset thinner / thicker ·
//  − + one pixel thinner / thicker.
//

import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// What the toolbar shows and sets; the canvas reads it for each new stroke.
@MainActor
@Observable
final class PaintModel {
    enum Tool { case select, pen, highlighter, eraser }

    struct Swatch {
        let name: String
        let color: NSColor
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// Ink colors picked to read well on white and to stay distinct from each other,
    /// also as a translucent highlighter.
    static let palette: [Swatch] = [
        Swatch(name: "검정", color: rgb(0x1F2328)),
        Swatch(name: "빨강", color: rgb(0xE5484D)),
        Swatch(name: "주황", color: rgb(0xF76B15)),
        Swatch(name: "노랑", color: rgb(0xFFC53D)),
        Swatch(name: "초록", color: rgb(0x30A46C)),
        Swatch(name: "파랑", color: rgb(0x0090FF)),
        Swatch(name: "보라", color: rgb(0x8E4EC6)),
        Swatch(name: "분홍", color: rgb(0xD6409F)),
    ]
    static let widths: [CGFloat] = [2, 4, 8, 14]

    var tool: Tool = .pen { didSet { canvas?.toolDidChange() } }
    /// Index into `palette`, or nil while the custom color is in use.
    var colorIndex: Int? = 0 { didSet { canvas?.refreshCursor() } }
    var customColor: NSColor = rgb(0x12A594) { didSet { canvas?.refreshCursor() } }
    var width: CGFloat = 4 { didSet { canvas?.refreshCursor() } }
    var canUndo = false
    var canRedo = false
    var isEmpty = true
    var hasSelection = false
    /// Short confirmation shown in the toolbar ("복사했어요").
    var notice: String?

    var color: NSColor { colorIndex.map { Self.palette[$0].color } ?? customColor }

    /// What a stroke started now looks like.
    var strokeColor: NSColor {
        switch tool {
        case .pen, .select: return color
        case .highlighter: return color.withAlphaComponent(0.35)
        case .eraser: return PaintCanvasView.background
        }
    }

    var strokeWidth: CGFloat {
        switch tool {
        case .pen, .select: return width
        case .highlighter: return max(width * 3, 6)
        case .eraser: return max(width * 4, 8)
        }
    }

    static let widthRange: ClosedRange<CGFloat> = 1...60

    /// [ ]: jumps to the next preset up or down from wherever the width is now.
    func stepWidth(_ step: Int) {
        if step > 0 {
            width = Self.widths.first { $0 > width } ?? width
        } else {
            width = Self.widths.last { $0 < width } ?? width
        }
    }

    /// + −: one pixel at a time, anywhere in `widthRange`.
    func nudgeWidth(_ delta: CGFloat) {
        width = min(max(width + delta, Self.widthRange.lowerBound), Self.widthRange.upperBound)
    }

    weak var canvas: PaintCanvasView?

    /// Picks a palette color (nil: the custom one). With lines selected it recolors
    /// them; otherwise it gets a drawing tool ready in that color.
    func pick(colorIndex index: Int?) {
        colorIndex = index
        if tool == .select, hasSelection {
            canvas?.recolorSelection(color)
        } else if tool == .eraser || tool == .select {
            tool = .pen
        }
    }

    private let colorPanelBridge = PaintColorPanelBridge()

    /// The system color panel, wired to the custom color. Our own button opens it,
    /// because SwiftUI's ColorPicker draws a square well that doesn't fit the bar.
    func openColorPanel() {
        colorPanelBridge.model = self
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = customColor
        panel.setTarget(colorPanelBridge)
        panel.setAction(#selector(PaintColorPanelBridge.colorChanged(_:)))
        pick(colorIndex: nil)
        panel.orderFront(nil)
    }

    private var noticeTask: DispatchWorkItem?

    func flash(_ text: String) {
        notice = text
        noticeTask?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.notice = nil }
        noticeTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: task)
    }
}

/// Target of the shared color panel (an @Observable class can't be one itself).
final class PaintColorPanelBridge: NSObject {
    weak var model: PaintModel?

    @objc func colorChanged(_ sender: NSColorPanel) {
        guard let model else { return }
        model.customColor = sender.color.usingColorSpace(.sRGB) ?? sender.color
        model.pick(colorIndex: nil)
    }
}

final class PaintCanvasView: NSView {
    struct Stroke {
        var points: [CGPoint]
        var color: NSColor
        var width: CGFloat
        var isEraser = false
    }

    struct Picture {
        var image: NSImage
        var rect: CGRect
    }

    enum Item {
        case stroke(Stroke)
        case picture(Picture)

        var isEraser: Bool {
            if case .stroke(let stroke) = self { return stroke.isEraser }
            return false
        }

        /// What it covers on the page, ink width included.
        var frame: CGRect {
            switch self {
            case .picture(let picture):
                return picture.rect
            case .stroke(let stroke):
                let xs = stroke.points.map(\.x), ys = stroke.points.map(\.y)
                guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
                return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    .insetBy(dx: -stroke.width / 2, dy: -stroke.width / 2)
            }
        }

        func contains(_ point: CGPoint) -> Bool {
            switch self {
            case .picture(let picture):
                return picture.rect.contains(point)
            case .stroke(let stroke):
                // A little slack around thin lines so they're easy to click.
                let reach = stroke.width / 2 + 5
                guard stroke.points.count > 1 else {
                    return stroke.points.first.map { hypot($0.x - point.x, $0.y - point.y) <= reach } ?? false
                }
                guard frame.insetBy(dx: -5, dy: -5).contains(point) else { return false }
                return PaintCanvasView.smoothPath(stroke.points).cgPath
                    .copy(strokingWithWidth: reach * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
                    .contains(point)
            }
        }

        func intersects(_ rect: CGRect) -> Bool {
            switch self {
            case .picture(let picture):
                return picture.rect.intersects(rect)
            case .stroke(let stroke):
                return stroke.points.contains { rect.contains($0) }
            }
        }

        func offsetBy(dx: CGFloat, dy: CGFloat) -> Item {
            switch self {
            case .picture(var picture):
                picture.rect = picture.rect.offsetBy(dx: dx, dy: dy)
                return .picture(picture)
            case .stroke(var stroke):
                stroke.points = stroke.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                return .stroke(stroke)
            }
        }
    }

    private enum DragMode {
        case none
        case draw(start: CGPoint)
        case move(start: CGPoint, originals: [Int: Item], moved: Bool)
        case resize(anchor: CGPoint, original: CGRect)
        case marquee(start: CGPoint, base: Set<Int>)
    }

    static let background = NSColor.white
    private static let handleSize: CGFloat = 10
    private static let undoLimit = 100

    let model: PaintModel
    private var items: [Item] = []
    private var undoStack: [[Item]] = []
    private var redoStack: [[Item]] = []
    private var current: Stroke?
    /// Indices into `items` of what's selected (moved, deleted, recolored together).
    private var selection: Set<Int> = []
    /// The box being dragged out with the select tool.
    private var marquee: CGRect?
    /// Where the last drawn line ended, for ⇧-click straight lines.
    private var lastPoint: CGPoint?

    /// The one selected picture, which also gets resize handles.
    private var singlePicture: (index: Int, picture: Picture)? {
        guard selection.count == 1, let index = selection.first, case .picture(let picture) = items[index] else { return nil }
        return (index, picture)
    }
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
        addCursorRect(bounds, cursor: brushCursor ?? .crosshair)
    }

    private var brushCursor: NSCursor?

    /// A ring the size and color of the brush, so you see where and how thick it lands.
    func refreshCursor() {
        if model.tool == .select {
            brushCursor = .arrow
            window?.invalidateCursorRects(for: self)
            return
        }
        let diameter = max(model.strokeWidth, 6)
        let side = ceil(diameter + 4)
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: (side - diameter) / 2, dy: (side - diameter) / 2))
            if self.model.tool == .eraser {
                NSColor.white.withAlphaComponent(0.6).setFill()
                ring.fill()
                NSColor.black.withAlphaComponent(0.55).setStroke()
                ring.lineWidth = 1
                ring.stroke()
            } else {
                self.model.strokeColor.setFill()
                ring.fill()
                // White halo keeps a dark or tiny brush visible on any color.
                NSColor.white.setStroke()
                ring.lineWidth = 1.5
                ring.stroke()
                NSColor.black.withAlphaComponent(0.35).setStroke()
                let outer = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                outer.lineWidth = 0.75
                outer.stroke()
            }
            return true
        }
        brushCursor = NSCursor(image: image, hotSpot: CGPoint(x: side / 2, y: side / 2))
        window?.invalidateCursorRects(for: self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshCursor()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        Self.background.setFill()
        dirtyRect.fill()
        for item in items { draw(item) }
        if let current { draw(.stroke(current)) }
        guard !isExporting else { return }
        if let (_, picture) = singlePicture {
            drawSelection(around: picture.rect, handles: true)
        } else {
            for index in selection.sorted() {
                drawSelection(around: items[index].frame.insetBy(dx: -4, dy: -4), handles: false)
            }
        }
        if let marquee {
            let box = NSBezierPath(rect: marquee)
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            box.fill()
            box.lineWidth = 1
            box.setLineDash([4, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            box.stroke()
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
    fileprivate static func smoothPath(_ points: [CGPoint]) -> NSBezierPath {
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

    private func drawSelection(around rect: CGRect, handles: Bool) {
        let frame = NSBezierPath(rect: rect.insetBy(dx: -1, dy: -1))
        frame.lineWidth = 1.5
        frame.setLineDash([5, 4], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        frame.stroke()
        guard handles else { return }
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
        let shift = event.modifierFlags.contains(.shift)

        if let (_, picture) = singlePicture {
            let corners = Self.corners(of: picture.rect)
            if let hit = corners.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) <= Self.handleSize }) {
                recordUndo()
                dragMode = .resize(anchor: corners[3 - hit], original: picture.rect)
                return
            }
        }

        // Grabbing something already selected moves the whole selection.
        if !shift, selection.contains(where: { items[$0].contains(point) }) {
            beginMove(at: point)
            return
        }

        if model.tool == .select {
            if let index = itemIndex(at: point) {
                if shift {
                    if selection.contains(index) { selection.remove(index) } else { selection.insert(index) }
                    dragMode = .none
                } else {
                    selection = [index]
                    beginMove(at: point)
                }
            } else {
                if !shift { selection = [] }
                dragMode = .marquee(start: point, base: selection)
            }
            needsDisplay = true
            syncModel()
            return
        }

        deselect()

        if event.clickCount == 2, let index = itemIndex(at: point, picturesOnly: true) {
            // The first click of the double-click left a dot; take it back.
            if case .stroke(let last) = items.last, last.points.count == 1 {
                items.removeLast()
                if !undoStack.isEmpty { undoStack.removeLast() }
            }
            selection = [index]
            dragMode = .none
            needsDisplay = true
            syncModel()
            return
        }

        recordUndo()
        // ⇧-click: a straight line from where the last line ended to here.
        let start = shift ? (lastPoint ?? point) : point
        current = Stroke(points: start == point ? [point] : [start, point], color: model.strokeColor,
                         width: model.strokeWidth, isEraser: model.tool == .eraser)
        dragMode = .draw(start: start)
        needsDisplay = true
    }

    private func beginMove(at point: CGPoint) {
        recordUndo()
        var originals: [Int: Item] = [:]
        for index in selection { originals[index] = items[index] }
        dragMode = .move(start: point, originals: originals, moved: false)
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
        case .move(let start, let originals, _):
            let dx = point.x - start.x, dy = point.y - start.y
            for (index, original) in originals { items[index] = original.offsetBy(dx: dx, dy: dy) }
            dragMode = .move(start: start, originals: originals, moved: true)
        case .resize(let anchor, let original):
            guard let (index, grabbed) = singlePicture else { return }
            var picture = grabbed
            // Keeps the picture's proportions; the opposite corner stays put.
            let aspect = original.width / max(original.height, 1)
            let dx = point.x - anchor.x, dy = point.y - anchor.y
            let width = max(abs(dx), abs(dy) * aspect, 24)
            let height = width / aspect
            picture.rect = CGRect(x: dx < 0 ? anchor.x - width : anchor.x,
                                  y: dy < 0 ? anchor.y - height : anchor.y,
                                  width: width, height: height)
            items[index] = .picture(picture)
        case .marquee(let start, let base):
            let box = CGRect(x: min(start.x, point.x), y: min(start.y, point.y),
                             width: abs(point.x - start.x), height: abs(point.y - start.y))
            marquee = box
            selection = base.union(items.indices.filter { !items[$0].isEraser && items[$0].intersects(box) })
            syncModel()
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .draw:
            if let current {
                items.append(.stroke(current))
                lastPoint = current.points.last
                self.current = nil
            }
        case .move(_, _, let moved):
            // A plain click on the selection shouldn't leave an empty undo step.
            if !moved, !undoStack.isEmpty { undoStack.removeLast() }
        case .marquee:
            marquee = nil
        default:
            break
        }
        dragMode = .none
        needsDisplay = true
        syncModel()
    }

    /// Topmost line or picture under the point. Eraser strokes aren't pickable: they
    /// only exist to cover things up.
    private func itemIndex(at point: CGPoint, picturesOnly: Bool = false) -> Int? {
        items.indices.reversed().first { index in
            let item = items[index]
            if item.isEraser { return false }
            if picturesOnly, case .stroke = item { return false }
            return item.contains(point)
        }
    }

    private func deselect() {
        guard !selection.isEmpty else { return }
        selection = []
        needsDisplay = true
        syncModel()
    }

    func toolDidChange() {
        if model.tool != .select { deselect() }
        refreshCursor()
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
        case kVK_ANSI_A: selectAll()
        case kVK_ANSI_W: window?.performClose(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch Int(event.keyCode) {
        case kVK_ANSI_V: model.tool = .select
        case kVK_ANSI_P: model.tool = .pen
        case kVK_ANSI_H: model.tool = .highlighter
        case kVK_ANSI_E: model.tool = .eraser
        case kVK_ANSI_LeftBracket: model.stepWidth(-1)
        case kVK_ANSI_RightBracket: model.stepWidth(1)
        case kVK_ANSI_Equal, kVK_ANSI_KeypadPlus: model.nudgeWidth(1)
        case kVK_ANSI_Minus, kVK_ANSI_KeypadMinus: model.nudgeWidth(-1)
        case kVK_Delete, kVK_ForwardDelete:
            deleteSelection()
        case kVK_Escape:
            deselect()
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Actions (toolbar and shortcuts)

    func undo() {
        guard let previous = undoStack.popLast() else { NSSound.beep(); return }
        redoStack.append(items)
        items = previous
        selection = []
        needsDisplay = true
        syncModel()
    }

    func redo() {
        guard let next = redoStack.popLast() else { NSSound.beep(); return }
        undoStack.append(items)
        items = next
        selection = []
        needsDisplay = true
        syncModel()
    }

    func clear() {
        guard !items.isEmpty else { return }
        recordUndo()
        items.removeAll()
        lastPoint = nil
        selection = []
        needsDisplay = true
        syncModel()
    }

    func deleteSelection() {
        guard !selection.isEmpty else { NSSound.beep(); return }
        recordUndo()
        for index in selection.sorted(by: >) { items.remove(at: index) }
        selection = []
        needsDisplay = true
        syncModel()
    }

    func selectAll() {
        let all = Set(items.indices.filter { !items[$0].isEraser })
        guard !all.isEmpty else { return }
        model.tool = .select
        selection = all
        needsDisplay = true
        syncModel()
    }

    /// Gives the selected lines a new color (highlighter lines stay see-through).
    func recolorSelection(_ color: NSColor) {
        let strokes = selection.filter { if case .stroke = items[$0] { return true }; return false }
        guard !strokes.isEmpty else { return }
        recordUndo()
        for index in strokes {
            guard case .stroke(var stroke) = items[index] else { continue }
            stroke.color = color.withAlphaComponent(stroke.color.alphaComponent)
            items[index] = .stroke(stroke)
        }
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
        selection = [items.count - 1]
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
        model.hasSelection = !selection.isEmpty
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
