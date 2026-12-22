//
//  PaintWindowController.swift
//  KebiUtil
//
//  A quick paint window (like Windows Paint) for sketching while explaining: a white
//  page, a pen in a few colors and widths, an eraser, and image copy/paste. Opens
//  from the notch switcher's "그림판" card or with ⌃⌥D (Carbon hotkey, no permission
//  needed) on whatever desktop you're on. Closing only hides it, so the drawing is
//  still there next time until you clear it.
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class PaintWindowController: NSObject, NSWindowDelegate {
    static let shared = PaintWindowController()

    static let shortcutLabel = "⌃⌥D"
    private static let hotKeySignature: OSType = 0x5041_4E54 // 'PANT'

    let model = PaintModel()
    private var window: NSWindow?
    private var canvas: PaintCanvasView?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    private override init() {}

    // MARK: - Hotkey

    func applySettings() {
        unregisterHotKey()
        if GlanceSettings.shared.paintHotkeyEnabled { registerHotKey() }
    }

    private func registerHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == PaintWindowController.hotKeySignature
            else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { PaintWindowController.shared.toggle() }
            return noErr
        }, 1, &eventType, nil, &handlerRef)

        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.hotKeySignature, id: 1)
        if RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &ref) == noErr {
            hotKeyRef = ref
        } else {
            NSLog("Paint: \(Self.shortcutLabel) is already taken by another app")
        }
    }

    private func unregisterHotKey() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
    }

    // MARK: - Window

    /// The shortcut opens the window, and hides it again if it's already in front.
    func toggle() {
        if let window, window.isVisible, window.isKeyWindow, NSApp.isActive {
            window.orderOut(nil)
        } else {
            show()
        }
    }

    func show() {
        let window = self.window ?? makeWindow()
        if !window.isVisible {
            // Centre on the screen you're working on (the one under the cursor).
            let mouse = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                var frame = window.frame
                frame.size.width = min(frame.width, visible.width - 40)
                frame.size.height = min(frame.height, visible.height - 40)
                frame.origin = CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2)
                window.setFrame(frame, display: false)
            }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if let canvas { window.makeFirstResponder(canvas) }
    }

    private func makeWindow() -> NSWindow {
        let canvas = PaintCanvasView(model: model)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 960, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "그림판"
        // The page runs under the title bar; the toolbars float on top of it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = PaintCanvasView.background
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 680, height: 420)
        // Comes to the desktop you're on instead of pulling you back to where it was opened.
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.delegate = self

        let host = NSHostingView(rootView: PaintRootView(model: model, canvas: canvas))
        host.sizingOptions = []
        // Plain container as content view so SwiftUI doesn't drive the window's size
        // constraints (see NotchSpaceSwitcher.makePanel).
        let container = NSView(frame: window.contentRect(forFrameRect: window.frame))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        window.contentView = container

        self.window = window
        self.canvas = canvas
        return window
    }
}

// MARK: - Views

private struct PaintRootView: View {
    let model: PaintModel
    let canvas: PaintCanvasView

    var body: some View {
        ZStack {
            CanvasHost(canvas: canvas)
            VStack {
                PaintToolBar(model: model)
                    .padding(.top, 34)
                Spacer()
                PaintActionBar(model: model)
                    .padding(.bottom, 16)
            }
            .padding(.horizontal, 16)
        }
        .tint(Color(red: 0.0, green: 0.45, blue: 0.95))
    }
}

private struct CanvasHost: NSViewRepresentable {
    let canvas: PaintCanvasView
    func makeNSView(context: Context) -> PaintCanvasView { canvas }
    func updateNSView(_ nsView: PaintCanvasView, context: Context) {}
}

/// Floating capsule shared by both bars.
private struct PaintFloatingBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 10) { content }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.12), radius: 14, y: 4)
                    .shadow(color: .black.opacity(0.06), radius: 1, y: 0.5)
            )
            .overlay(Capsule(style: .continuous).strokeBorder(Color.black.opacity(0.07), lineWidth: 0.5))
    }
}

private struct PaintBarDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 20)
    }
}

/// Top bar: tool, color, thickness, undo/redo.
private struct PaintToolBar: View {
    @Bindable var model: PaintModel

    var body: some View {
        PaintFloatingBar {
            HStack(spacing: 2) {
                PaintToolButton(model: model, tool: .select, symbol: "cursorarrow", help: "선택 (V) — 클릭하거나 끌어서 고르고 ⌫ 로 지우기")
                PaintToolButton(model: model, tool: .pen, symbol: "pencil.tip", help: "펜 (P)")
                PaintToolButton(model: model, tool: .highlighter, symbol: "highlighter", help: "형광펜 (H)")
                PaintToolButton(model: model, tool: .eraser, symbol: "eraser", help: "지우개 (E)")
            }

            PaintBarDivider()

            HStack(spacing: 4) {
                ForEach(PaintModel.palette.indices, id: \.self) { index in
                    PaintSwatchButton(color: PaintModel.palette[index].color,
                                 isSelected: model.colorIndex == index && model.tool != .eraser,
                                 help: PaintModel.palette[index].name) {
                        model.pick(colorIndex: index)
                    }
                }
                PaintCustomColorButton(model: model)
            }

            PaintBarDivider()

            HStack(spacing: 2) {
                ForEach(PaintModel.widths, id: \.self) { width in
                    PaintWidthButton(model: model, width: width)
                }
                Text("\(Int(model.strokeWidth))px")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 34)
                    .help("− + 로 1px씩, [ ] 로 단계별 조절")
            }

            PaintBarDivider()

            HStack(spacing: 2) {
                PaintIconButton(symbol: "arrow.uturn.backward", help: "되돌리기 (⌘Z)", enabled: model.canUndo) {
                    model.canvas?.undo()
                }
                PaintIconButton(symbol: "arrow.uturn.forward", help: "다시 하기 (⌘⇧Z)", enabled: model.canRedo) {
                    model.canvas?.redo()
                }
                PaintIconButton(symbol: "delete.left", help: "선택한 것 지우기 (⌫)", enabled: model.hasSelection) {
                    model.canvas?.deleteSelection()
                }
                PaintIconButton(symbol: "trash", help: "모두 지우기", enabled: !model.isEmpty) {
                    model.canvas?.clear()
                }
            }
        }
    }
}

/// Bottom bar: image in and out.
private struct PaintActionBar: View {
    let model: PaintModel

    var body: some View {
        PaintFloatingBar {
            if let notice = model.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                PaintBarDivider()
            }
            PaintPillButton(symbol: "doc.on.clipboard", title: "붙여넣기", help: "이미지 붙여넣기 (⌘V)") {
                model.canvas?.paste()
            }
            PaintPillButton(symbol: "square.and.arrow.down", title: "저장", help: "PNG로 저장 (⌘S)") {
                model.canvas?.save()
            }
            PaintPillButton(symbol: "doc.on.doc.fill", title: "이미지 복사", help: "그림 전체를 이미지로 복사 (⌘C)", prominent: true) {
                model.canvas?.copyPage()
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: model.notice)
    }
}

private struct PaintToolButton: View {
    let model: PaintModel
    let tool: PaintModel.Tool
    let symbol: String
    let help: String
    @State private var hovering = false

    var body: some View {
        let selected = model.tool == tool
        Button {
            model.tool = tool
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                .frame(width: 34, height: 30)
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(selected ? Color.accentColor : Color.primary.opacity(hovering ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .animation(.easeOut(duration: 0.12), value: selected)
    }
}

private struct PaintSwatchButton: View {
    let color: NSColor
    let isSelected: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color(nsColor: color))
                    .frame(width: 20, height: 20)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                if isSelected {
                    Circle()
                        .strokeBorder(Color(nsColor: color), lineWidth: 2)
                        .frame(width: 28, height: 28)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 28, height: 28)
            .scaleEffect(hovering && !isSelected ? 1.12 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isSelected)
        .help(help)
    }
}

/// Rainbow ring around the custom color; opens the system color panel.
private struct PaintCustomColorButton: View {
    let model: PaintModel
    @State private var hovering = false

    private static let rainbow = AngularGradient(
        colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red],
        center: .center
    )

    var body: some View {
        let isSelected = model.colorIndex == nil && model.tool != .eraser
        Button {
            model.openColorPanel()
        } label: {
            ZStack {
                Circle()
                    .strokeBorder(Self.rainbow, lineWidth: isSelected ? 3 : 2.5)
                    .frame(width: isSelected ? 28 : 22, height: isSelected ? 28 : 22)
                Circle()
                    .fill(Color(nsColor: model.customColor))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
                if isSelected {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 5, height: 5)
                }
            }
            .frame(width: 28, height: 28)
            .scaleEffect(hovering && !isSelected ? 1.12 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isSelected)
        .help("다른 색 고르기")
    }
}

private struct PaintWidthButton: View {
    let model: PaintModel
    let width: CGFloat
    @State private var hovering = false

    var body: some View {
        let selected = model.width == width
        Button {
            model.width = width
        } label: {
            Capsule()
                .fill(model.tool == .eraser ? Color.primary.opacity(0.7) : Color(nsColor: model.color))
                .frame(width: 16, height: min(width, 12))
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(selected ? 0.12 : (hovering ? 0.06 : 0)))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("굵기 \(Int(width))px — [ ] 단계, − + 1px씩")
    }
}

private struct PaintIconButton: View {
    let symbol: String
    let help: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 30)
                .foregroundStyle(Color.primary.opacity(0.8))
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.primary.opacity(hovering && enabled ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.3)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct PaintPillButton: View {
    let symbol: String
    let title: String
    let help: String
    var prominent = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .foregroundStyle(prominent ? Color.white : Color.primary.opacity(0.85))
                .background(
                    Capsule(style: .continuous)
                        .fill(prominent
                              ? Color.accentColor.opacity(hovering ? 0.88 : 1)
                              : Color.primary.opacity(hovering ? 0.1 : 0.05))
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
