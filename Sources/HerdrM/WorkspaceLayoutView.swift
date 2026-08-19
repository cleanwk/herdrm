import AppKit
import HerdrKit
import SwiftUI

/// Tab strip + tiled pane layout for the workspace currently on screen.
struct WorkspaceLayoutView: View {
    @ObservedObject var model: AppModel
    let space: AppModel.SpaceEntry

    @AppStorage(TerminalDefaults.fontNameKey) private var terminalFontName = ""
    @AppStorage(TerminalDefaults.fontSizeKey) private var terminalFontSize = TerminalDefaults.defaultFontSize
    @AppStorage("terminal.mouseReporting") private var terminalMouseReporting = true
    @Environment(\.colorScheme) private var colorScheme

    private var tabs: [TabInfo] { model.tabs(in: space.ref) }
    private var selectedTabID: String? { model.presentedTab?.tabID }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Rectangle().fill(Theme.hairline).frame(height: 1)
            mosaic
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.terminalBackground)
    }

    // MARK: - Tab bar

    private var tabBar: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(tabs) { tab in
                        tabChip(tab)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            TitlebarIconButton(systemName: "plus", help: "New Tab (⌘T)") {
                model.createTab(in: space.ref)
            }
            .padding(.trailing, 8)
        }
        .frame(height: 34)
        .background(Theme.statusBarBackground)
        .contextMenu {
            Button("New Tab") { model.createTab(in: space.ref) }
        }
    }

    private func tabChip(_ tab: TabInfo) -> some View {
        let selected = tab.tabID == selectedTabID
        let entry = AppModel.TabEntry(device: space.device, tab: tab)
        return HStack(spacing: 6) {
            statusDot(tab.status)
            Text(tab.label)
                .font(.system(size: 12, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.textSecondary)
                .lineLimit(1)
            if (tab.paneCount ?? 0) > 1 {
                Text("\(tab.paneCount ?? 0)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textGhost)
            }
            Button {
                model.requestCloseTab(entry)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.textGhost)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close Tab")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 24)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(selected ? AnyShapeStyle(Theme.itemWashSelected) : AnyShapeStyle(.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .onTapGesture {
            model.selectTab(entry.ref)
        }
        .contextMenu {
            Button("New Tab") { model.createTab(in: space.ref) }
            Button("Rename Tab…") { model.tabToRename = entry }
            Divider()
            Button("Split Right") {
                if let pane = focusedPane(in: tab) {
                    model.splitPane(pane, direction: .right)
                }
            }
            Button("Split Down") {
                if let pane = focusedPane(in: tab) {
                    model.splitPane(pane, direction: .down)
                }
            }
            Divider()
            Button("Close Tab", role: .destructive) {
                model.requestCloseTab(entry)
            }
        }
    }

    private func focusedPane(in tab: TabInfo) -> PaneRef? {
        let tabRef = TabRef(deviceID: space.device.id, tabID: tab.tabID)
        let layout = model.layout(for: tabRef)
        let paneID = layout.focusedPaneID
            ?? layout.visiblePanes.first?.paneID
            ?? model.panes(in: tabRef).first?.paneID
        return paneID.map { PaneRef(deviceID: space.device.id, paneID: $0) }
    }

    @ViewBuilder
    private func statusDot(_ status: AgentStatus) -> some View {
        switch status {
        case .working:
            SpinnerView(color: Theme.working).frame(width: 8, height: 8)
        case .blocked:
            Circle().fill(Theme.warning).frame(width: 7, height: 7)
        case .done:
            Circle().fill(Theme.success).frame(width: 7, height: 7)
        case .idle, .unknown:
            Circle().fill(Theme.textGhost).frame(width: 6, height: 6)
        }
    }

    // MARK: - Mosaic

    @ViewBuilder
    private var mosaic: some View {
        if let tab = model.presentedTab {
            let tabRef = TabRef(deviceID: space.device.id, tabID: tab.tabID)
            let layout = model.layout(for: tabRef)
            PaneMosaicView(
                model: model,
                device: space.device,
                layout: layout,
                fontName: terminalFontName,
                fontSize: terminalFontSize,
                dark: colorScheme == .dark,
                mouseReporting: terminalMouseReporting
            )
        } else {
            VStack(spacing: 10) {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Theme.textGhost)
                Text("No tabs in this space yet")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textTertiary)
                Button("New Tab") { model.createTab(in: space.ref) }
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct PaneMosaicView: View {
    @ObservedObject var model: AppModel
    let device: Device
    let layout: PaneLayoutSnapshot
    var fontName: String
    var fontSize: Double
    var dark: Bool
    var mouseReporting: Bool

    var body: some View {
        GeometryReader { geo in
            let tiles = layout.visiblePanes
            if tiles.isEmpty {
                Color.clear
            } else if tiles.count == 1 || layout.area.isEmpty {
                paneChrome(tiles[0].paneID)
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(tiles) { tile in
                        let frame = Self.scaled(tile.rect, in: layout.area, to: geo.size)
                        paneChrome(tile.paneID)
                            .frame(width: max(frame.width - 1, 48), height: max(frame.height - 1, 48))
                            .offset(x: frame.origin.x, y: frame.origin.y)
                    }
                }
            }
        }
    }

    private func paneChrome(_ paneID: String) -> some View {
        let ref = PaneRef(deviceID: device.id, paneID: paneID)
        let selected = model.selectedPane == ref
        let title = model.paneTitle(ref)
        let pane = model.paneInfo(ref)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                if let pane {
                    paneStatus(pane.status)
                }
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                if let kind = pane?.agentKindRaw {
                    AgentKindBadge(kind: kind, iconSize: 10, fontSize: 10.5)
                }
                Spacer(minLength: 4)
                IconAction(systemName: "rectangle.split.2x1", help: "Split Right") {
                    model.splitPane(ref, direction: .right)
                }
                IconAction(systemName: "rectangle.split.1x2", help: "Split Down") {
                    model.splitPane(ref, direction: .down)
                }
                IconAction(systemName: "xmark", help: "Close Pane") {
                    model.requestClosePane(ref, name: title)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(selected ? Theme.accentWash : Theme.statusBarBackground)
            .contentShape(Rectangle())
            .onTapGesture { model.selectPane(ref) }
            .contextMenu { paneMenu(ref, title: title) }

            Rectangle().fill(Theme.hairline).frame(height: 1)

            AttachTerminalView(
                device: device,
                paneID: paneID,
                fontName: fontName,
                fontSize: fontSize,
                dark: dark,
                mouseReporting: mouseReporting
            )
            .id("attach-\(device.id.uuidString)-\(paneID)")
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.terminalBackground)
            .overlay(
                RightClickMenuView {
                    paneNSMenu(ref, title: title)
                }
            )
        }
        .background(Theme.terminalBackground)
        .overlay(
            Rectangle()
                .strokeBorder(selected ? Theme.accent.opacity(0.55) : Theme.hairline, lineWidth: selected ? 1.5 : 1)
        )
        .clipped()
    }

    @ViewBuilder
    private func paneMenu(_ ref: PaneRef, title: String) -> some View {
        Button("Split Right") { model.splitPane(ref, direction: .right) }
        Button("Split Down") { model.splitPane(ref, direction: .down) }
        Divider()
        Button("New Tab") {
            if let space = model.presentedSpace {
                model.createTab(in: space)
            }
        }
        Divider()
        Button("Close Pane", role: .destructive) {
            model.requestClosePane(ref, name: title)
        }
    }

    private func paneNSMenu(_ ref: PaneRef, title: String) -> NSMenu {
        let menu = NSMenu()
        func item(_ label: String, key: String = "", _ action: @escaping () -> Void) -> NSMenuItem {
            MenuAction.item(label, keyEquivalent: key, action)
        }
        menu.addItem(item("Split Right") { model.splitPane(ref, direction: .right) })
        menu.addItem(item("Split Down") { model.splitPane(ref, direction: .down) })
        menu.addItem(.separator())
        menu.addItem(item("New Tab") {
            if let space = model.presentedSpace { model.createTab(in: space) }
        })
        menu.addItem(.separator())
        menu.addItem(item("Close Pane") { model.requestClosePane(ref, name: title) })
        return menu
    }

    @ViewBuilder
    private func paneStatus(_ status: AgentStatus) -> some View {
        switch status {
        case .working:
            SpinnerView(color: Theme.working).frame(width: 9, height: 9)
        case .blocked:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.warning)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.success)
        case .idle, .unknown:
            Circle().fill(Theme.textGhost).frame(width: 6, height: 6)
        }
    }

    static func scaled(_ rect: PaneLayoutRect, in area: PaneLayoutRect, to size: CGSize) -> CGRect {
        let frame = rect.scaled(in: area, to: Double(size.width), sizeHeight: Double(size.height))
        return CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }
}

private struct IconAction: View {
    let systemName: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(hovered ? AnyShapeStyle(Theme.itemWash) : AnyShapeStyle(.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}
