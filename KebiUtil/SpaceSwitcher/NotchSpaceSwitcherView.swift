//
//  NotchSpaceSwitcherView.swift
//  KebiUtil
//
//  The sheet that grows out of the notch: one card per desktop with its last-seen
//  preview, its name (editable via the pencil) and the icons of the apps open there.
//  Press and hold a card to pick it up and drag it to a new position; the last card
//  adds a desktop.
//

import SwiftUI

struct NotchSpaceSwitcherView: View {
    let switcher: NotchSpaceSwitcher
    let store: SpaceSnapshotStore
    typealias Layout = NotchSpaceSwitcher.Layout

    var body: some View {
        let expanded = switcher.isExpanded
        let size = expanded ? switcher.openSize : switcher.closedSize

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                NotchShape(
                    topRadius: expanded ? Layout.topRadius : NotchGeometry.closedTopRadius,
                    bottomRadius: expanded ? Layout.bottomRadius : NotchGeometry.closedBottomRadius,
                    style: .notch
                )
                .fill(Color.black)
                .shadow(color: .black.opacity(expanded ? 0.45 : 0), radius: 18, y: 8)

                content
                    .opacity(expanded ? 1 : 0)
                    .scaleEffect(expanded ? 1 : 0.9, anchor: .top)
                    .blur(radius: expanded ? 0 : 6)
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
    }

    private var content: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: switcher.headerHeight)
            if !switcher.hasScreenCapture {
                permissionBanner
                    .frame(height: Layout.bannerHeight)
            }
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.fixed(switcher.cardWidth), spacing: Layout.spacing),
                    count: switcher.columns
                ),
                spacing: Layout.spacing
            ) {
                ForEach(switcher.displayedSpaces) { space in
                    SpaceCard(switcher: switcher, store: store, space: space)
                        .zIndex(switcher.draggingKey == space.key ? 1 : 0)
                }
                AddDesktopCard(switcher: switcher)
                    .opacity(switcher.draggingKey == nil ? 1 : 0.3)
                PaintCard(switcher: switcher)
                    .opacity(switcher.draggingKey == nil ? 1 : 0.3)
            }
            .coordinateSpace(name: SpaceCard.gridSpace)
            Spacer(minLength: 0)
        }
        .frame(width: switcher.openSize.width, height: switcher.openSize.height, alignment: .top)
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.system(size: 11, weight: .semibold))
            Text("화면 기록 권한을 켜면 데스크탑 미리보기가 보여요")
                .font(.system(size: 11.5, weight: .medium))
            Button("권한 켜기") {
                NotchSpaceSwitcher.shared.close(animated: false)
                NotchSpaceSwitcher.requestScreenCaptureAccess()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(.white))
        }
        .foregroundStyle(.white.opacity(0.75))
    }
}

private struct SpaceCard: View {
    let switcher: NotchSpaceSwitcher
    let store: SpaceSnapshotStore
    let space: DesktopSpace

    @State private var hovering = false
    @State private var draft = ""
    /// Press tracking for click vs. hold-to-drag on the preview.
    @State private var holdTask: DispatchWorkItem?
    @State private var pressLocation: CGPoint = .zero
    @State private var pressMoved = false
    static let gridSpace = "spaceGrid"
    private static let holdDuration = 0.3
    @FocusState private var fieldFocused: Bool
    typealias Layout = NotchSpaceSwitcher.Layout

    private var isEditing: Bool { switcher.editingKey == space.key }
    private var isConfirmingRemoval: Bool { switcher.pendingRemovalKey == space.key }
    private var isDragging: Bool { switcher.draggingKey == space.key }

    /// Keeps the lifted card under the cursor while the grid reflows beneath it.
    private var dragOffset: CGSize {
        guard isDragging, let index = switcher.dropIndex else { return .zero }
        let slot = switcher.slotCenter(index)
        return CGSize(width: switcher.dragPoint.x - switcher.dragGrabOffset.width - slot.x,
                      height: switcher.dragPoint.y - switcher.dragGrabOffset.height - slot.y)
    }

    /// A click selects; holding still for a moment picks the card up to drag.
    private var pressGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.gridSpace))
            .onChanged { value in
                if isDragging {
                    switcher.updateDrag(to: value.location)
                    return
                }
                pressLocation = value.location
                if holdTask == nil && !pressMoved {
                    let task = DispatchWorkItem {
                        guard !pressMoved, !isConfirmingRemoval else { return }
                        switcher.beginDrag(space, at: pressLocation)
                    }
                    holdTask = task
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDuration, execute: task)
                }
                if hypot(value.translation.width, value.translation.height) > 6 {
                    pressMoved = true
                    holdTask?.cancel()
                }
            }
            .onEnded { _ in
                holdTask?.cancel()
                holdTask = nil
                if isDragging {
                    switcher.finishDrag()
                } else if !pressMoved && !isConfirmingRemoval {
                    switcher.select(space)
                }
                pressMoved = false
            }
    }

    /// Second step after ×, since removing closes every window on the desktop.
    private var removalConfirmation: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.black.opacity(0.78))
            VStack(spacing: 8) {
                Text(space.isFullscreen ? "이 창을 닫을까요?" : "창을 모두 닫고\n데스크탑을 지울까요?")
                    .font(.system(size: 11.5, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                HStack(spacing: 6) {
                    Button("취소") { switcher.pendingRemovalKey = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                    Button("삭제") { switcher.remove(space) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.red.opacity(0.9)))
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            preview
                .frame(width: switcher.cardWidth - 8, height: switcher.previewHeight)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: space.isCurrent || hovering ? 2 : 1)
                )
                .overlay(alignment: .topLeading) {
                    if space.isCurrent {
                        Text("현재")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor))
                            .padding(6)
                    }
                }
                // Before the overlays below, so the × and the confirmation buttons stay clickable.
                .contentShape(Rectangle())
                .gesture(pressGesture)
                .overlay {
                    if isConfirmingRemoval { removalConfirmation }
                }
                .overlay(alignment: .topTrailing) {
                    if hovering && !isConfirmingRemoval && !isEditing && switcher.draggingKey == nil && switcher.canRemove(space) {
                        Button {
                            switcher.pendingRemovalKey = space.key
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Circle().fill(Color.black.opacity(0.75)))
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .padding(6)
                        .help("이 데스크탑의 창을 모두 닫고 데스크탑 삭제")
                    }
                }

            label
                .padding(.horizontal, 2)
        }
        .padding(4)
        .frame(width: switcher.cardWidth, height: switcher.cardHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(isDragging ? 0.14 : (showsHover ? 0.1 : 0)))
                .shadow(color: .black.opacity(isDragging ? 0.6 : 0), radius: 14, y: 6)
        )
        .scaleEffect(isDragging ? 1.07 : (showsHover ? 1.03 : 1))
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        .animation(.spring(response: 0.25, dampingFraction: 0.75), value: isDragging)
        .offset(dragOffset)
        // The lifted card tracks the cursor exactly; only the others glide into place.
        .transaction { if isDragging { $0.animation = nil } }
        .onHover { hovering = $0 }
    }

    private var showsHover: Bool { hovering && !isEditing && switcher.draggingKey == nil }

    private var borderColor: Color {
        if space.isCurrent { return .accentColor }
        return .white.opacity(showsHover || isDragging ? 0.5 : 0.08)
    }

    @ViewBuilder
    private var label: some View {
        if isEditing {
            TextField("이름", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.12)))
                .focused($fieldFocused)
                .onSubmit { switcher.rename(space, to: draft) }
                .onAppear {
                    draft = store.hasCustomName(space) ? store.name(for: space) : ""
                    DispatchQueue.main.async { fieldFocused = true }
                }
        } else {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(store.name(for: space))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    appIcons
                }
                .contentShape(Rectangle())
                .onTapGesture { switcher.select(space) }
                Spacer(minLength: 0)
                if showsHover {
                    Button {
                        switcher.editingKey = space.key
                    } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help("이름 바꾸기")
                }
            }
        }
    }

    private var appIcons: some View {
        HStack(spacing: 3) {
            let maxIcons = max(1, Int((switcher.cardWidth - 40) / 17))
            ForEach(space.appPIDs.prefix(maxIcons), id: \.self) { pid in
                if let icon = switcher.icons[pid] {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 14, height: 14)
                }
            }
            if space.appPIDs.isEmpty {
                Text("열린 앱 없음")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.4))
            } else if space.appPIDs.count > maxIcons {
                Text("+\(space.appPIDs.count - maxIcons)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(height: 14)
    }

    @ViewBuilder
    private var preview: some View {
        if let image = store.images[space.key] {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            VStack(spacing: 6) {
                Image(systemName: space.isFullscreen ? "arrow.up.left.and.arrow.down.right" : "rectangle.on.rectangle")
                    .font(.system(size: 22))
                    .foregroundStyle(.white.opacity(0.35))
                Text("한 번 들르면 미리보기가 생겨요")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }
}

/// Last card in the grid: adds a desktop at the end, like Mission Control's "+".
private struct AddDesktopCard: View {
    let switcher: NotchSpaceSwitcher
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.1 : 0.04))
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(hovering ? 0.5 : 0.2), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.5))
            }
            .frame(width: switcher.cardWidth - 8, height: switcher.previewHeight)
            Text("데스크탑 추가")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(hovering ? 0.9 : 0.55))
                .padding(.horizontal, 2)
        }
        .padding(4)
        .frame(width: switcher.cardWidth, height: switcher.cardHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .scaleEffect(hovering ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { switcher.addDesktop() }
        .help("Mission Control에 새 데스크탑 추가")
    }
}

/// Opens the paint window (see PaintWindowController).
private struct PaintCard: View {
    let switcher: NotchSpaceSwitcher
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.92 : 0.82))
                Image(systemName: "scribble.variable")
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(Color(red: 0.9, green: 0.28, blue: 0.3))
            }
            .frame(width: switcher.cardWidth - 8, height: switcher.previewHeight)
            HStack(spacing: 6) {
                Text("그림판")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(hovering ? 1 : 0.8))
                Text(PaintWindowController.shortcutLabel)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 2)
        }
        .padding(4)
        .frame(width: switcher.cardWidth, height: switcher.cardHeight, alignment: .topLeading)
        .contentShape(Rectangle())
        .scaleEffect(hovering ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        .onHover { hovering = $0 }
        .onTapGesture { switcher.openPaint() }
        .help("그림판 열기")
    }
}
