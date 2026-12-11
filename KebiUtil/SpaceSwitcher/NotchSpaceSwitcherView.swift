//
//  NotchSpaceSwitcherView.swift
//  KebiUtil
//
//  The sheet that grows out of the notch: one card per desktop with its last-seen
//  preview, its name (editable via the pencil) and the icons of the apps open there.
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
                ForEach(switcher.spaces) { space in
                    SpaceCard(switcher: switcher, store: store, space: space)
                }
            }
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
    @FocusState private var fieldFocused: Bool
    typealias Layout = NotchSpaceSwitcher.Layout

    private var isEditing: Bool { switcher.editingKey == space.key }
    private var isConfirmingRemoval: Bool { switcher.pendingRemovalKey == space.key }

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
                .overlay {
                    if isConfirmingRemoval { removalConfirmation }
                }
                .overlay(alignment: .topTrailing) {
                    if hovering && !isConfirmingRemoval && !isEditing && switcher.canRemove(space) {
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
                .contentShape(Rectangle())
                .onTapGesture {
                    if !isConfirmingRemoval { switcher.select(space) }
                }

            label
                .padding(.horizontal, 2)
        }
        .padding(4)
        .frame(width: switcher.cardWidth, height: switcher.cardHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(hovering && !isEditing ? 0.1 : 0))
        )
        .scaleEffect(hovering && !isEditing ? 1.03 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        .onHover { hovering = $0 }
    }

    private var borderColor: Color {
        if space.isCurrent { return .accentColor }
        return .white.opacity(hovering ? 0.5 : 0.08)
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
                if hovering {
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
