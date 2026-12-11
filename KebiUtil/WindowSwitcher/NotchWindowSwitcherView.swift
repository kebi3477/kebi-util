//
//  NotchWindowSwitcherView.swift
//  KebiUtil
//
//  The sheet that grows out of the notch: a grid of window cards, each a live preview
//  with the app icon, window title and app name underneath.
//

import SwiftUI

struct NotchWindowSwitcherView: View {
    let switcher: NotchWindowSwitcher
    typealias Layout = NotchWindowSwitcher.Layout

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
                    .padding(.horizontal, Layout.topRadius)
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

    @ViewBuilder
    private var content: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: switcher.headerHeight)
            if !switcher.hasScreenCapture {
                permissionBanner
                    .frame(height: Layout.bannerHeight)
            }
            if switcher.windows.isEmpty {
                Text("열린 창이 없어요")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(height: Layout.emptySize.height)
            } else if switcher.needsScroll {
                ScrollView(.vertical, showsIndicators: false) {
                    grid.padding(.bottom, Layout.bottomPadding)
                }
            } else {
                grid
            }
            Spacer(minLength: 0)
        }
        .frame(width: switcher.openSize.width - Layout.topRadius * 2)
    }

    private var grid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(Layout.cardWidth), spacing: Layout.spacing), count: switcher.columns),
            spacing: Layout.spacing
        ) {
            ForEach(switcher.windows) { window in
                WindowCard(
                    window: window,
                    thumbnail: switcher.thumbnails[window.id],
                    icon: switcher.icons[window.pid]
                ) {
                    switcher.select(window)
                }
            }
        }
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash")
                .font(.system(size: 11, weight: .semibold))
            Text("화면 기록 권한을 켜면 창 이름과 미리보기가 보여요")
                .font(.system(size: 11.5, weight: .medium))
            Button("권한 켜기") {
                NotchWindowSwitcher.shared.close(animated: false)
                NotchWindowSwitcher.requestScreenCaptureAccess()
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

private struct WindowCard: View {
    let window: SwitcherWindow
    let thumbnail: CGImage?
    let icon: NSImage?
    let action: () -> Void

    @State private var hovering = false
    typealias Layout = NotchWindowSwitcher.Layout

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                preview
                    .frame(width: Layout.cardWidth - 8, height: Layout.thumbHeight - 8)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(hovering ? 0.5 : 0.08), lineWidth: hovering ? 1.5 : 1)
                    )
                    .opacity(window.isOnScreen ? 1 : 0.55)

                HStack(spacing: 6) {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 16, height: 16)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(window.displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 2)
            }
            .padding(4)
            .frame(width: Layout.cardWidth, height: Layout.cardHeight, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.12 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .scaleEffect(hovering ? 1.03 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(window.displayTitle)
    }

    private var subtitle: String {
        let base = window.title.isEmpty ? "" : window.appName
        guard !window.isOnScreen else { return base }
        return base.isEmpty ? "최소화됨 또는 다른 데스크탑" : "\(base) · 최소화됨 또는 다른 데스크탑"
    }

    @ViewBuilder
    private var preview: some View {
        if let thumbnail {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(4)
        } else if let icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 56, height: 56)
                .opacity(0.9)
        } else {
            Image(systemName: "macwindow")
                .font(.system(size: 30))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}
