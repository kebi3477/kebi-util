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
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "그림판"
        window.isReleasedWhenClosed = false
        window.minSize = CGSize(width: 560, height: 360)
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
        VStack(spacing: 0) {
            PaintToolbar(model: model)
            Divider()
            CanvasHost(canvas: canvas)
        }
    }
}

private struct CanvasHost: NSViewRepresentable {
    let canvas: PaintCanvasView
    func makeNSView(context: Context) -> PaintCanvasView { canvas }
    func updateNSView(_ nsView: PaintCanvasView, context: Context) {}
}

private struct PaintToolbar: View {
    @Bindable var model: PaintModel

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 2) {
                toolButton(.pen, symbol: "pencil.tip", help: "펜")
                toolButton(.eraser, symbol: "eraser", help: "지우개")
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))

            HStack(spacing: 6) {
                ForEach(PaintModel.palette.indices, id: \.self) { index in
                    let isSelected = model.tool == .pen && model.colorIndex == index
                    Button {
                        model.colorIndex = index
                        model.tool = .pen
                    } label: {
                        Circle()
                            .fill(Color(nsColor: PaintModel.palette[index]))
                            .frame(width: 18, height: 18)
                            .padding(3)
                            .overlay(Circle().strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 4) {
                ForEach(PaintModel.widths, id: \.self) { width in
                    Button {
                        model.width = width
                    } label: {
                        Circle()
                            .fill(Color.primary)
                            .frame(width: min(width + 3, 15), height: min(width + 3, 15))
                            .frame(width: 26, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(model.width == width ? Color.accentColor.opacity(0.18) : .clear))
                    }
                    .buttonStyle(.plain)
                    .help("굵기 \(Int(width))")
                }
            }

            Divider().frame(height: 22)

            iconButton("arrow.uturn.backward", help: "되돌리기 (⌘Z)", enabled: model.canUndo) { model.canvas?.undo() }
            iconButton("arrow.uturn.forward", help: "다시 하기 (⌘⇧Z)", enabled: model.canRedo) { model.canvas?.redo() }
            iconButton("trash", help: "모두 지우기", enabled: !model.isEmpty) { model.canvas?.clear() }

            Spacer(minLength: 8)

            if let notice = model.notice {
                Text(notice)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }

            labeledButton("doc.on.clipboard", title: "붙여넣기", help: "이미지 붙여넣기 (⌘V)") { model.canvas?.paste() }
            labeledButton("doc.on.doc", title: "복사", help: "그림 전체를 이미지로 복사 (⌘C)", prominent: true) {
                model.canvas?.copyPage()
            }
            iconButton("square.and.arrow.down", help: "PNG로 저장 (⌘S)", enabled: true) { model.canvas?.save() }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .animation(.easeOut(duration: 0.15), value: model.notice)
    }

    private func toolButton(_ tool: PaintModel.Tool, symbol: String, help: String) -> some View {
        Button {
            model.tool = tool
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(model.tool == tool ? Color.accentColor.opacity(0.2) : .clear))
                .foregroundStyle(model.tool == tool ? Color.accentColor : .primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func iconButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 26)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(help)
    }

    private func labeledButton(_ symbol: String, title: String, help: String, prominent: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(prominent ? Color.accentColor : Color.primary.opacity(0.08)))
                .foregroundStyle(prominent ? Color.white : .primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
