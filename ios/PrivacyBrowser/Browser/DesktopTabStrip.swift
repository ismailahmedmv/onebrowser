import SwiftUI
import UIKit

/// Sizes and colours of the Mac window: tabs along the top, one row of
/// buttons with the address, then the page, as in other desktop browsers.
enum Desktop {
    static let stripHeight: CGFloat = 36
    static let tabHeight: CGFloat = 31
    static let toolbarHeight: CGFloat = 40
    static let addressHeight: CGFloat = 32
    /// Room for the window's close, minimise and zoom buttons.
    static let windowButtons: CGFloat = 76

    static let strip = dynamic(light: 0xDDE3EA, dark: 0x1D1F21)
    static let toolbar = dynamic(light: 0xFFFFFF, dark: 0x35373A)
    static let field = dynamic(light: 0xEEF1F5, dark: 0x232528)
    static let line = dynamic(light: 0xDADCE0, dark: 0x4A4C50)
    static let hover = Color(uiColor: .label).opacity(0.09)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }

    /// How wide the tabs are when `count` of them share `width`. They shrink
    /// together, down to their icon. The selected one keeps room for its title.
    static func tabWidths(count: Int, in width: CGFloat) -> (selected: CGFloat, other: CGFloat) {
        let even = (width / CGFloat(max(count, 1))).rounded(.down)
        if even >= 64 { return (min(even, 240), min(even, 240)) }
        return (64, max(((width - 64) / CGFloat(max(count - 1, 1))).rounded(.down), 28))
    }
}

private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

/// A round button without a frame, that darkens under the pointer.
struct DesktopButtonStyle: ButtonStyle {
    var size: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, size: size) }

    private struct Face: View {
        let configuration: Configuration
        let size: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: size > 24 ? 15 : 10, weight: .medium))
                .foregroundStyle(Color(uiColor: .label).opacity(isEnabled ? 0.75 : 0.25))
                .frame(width: size, height: size)
                .background(isEnabled && (hovering || configuration.isPressed) ? Desktop.hover : .clear, in: Circle())
                .contentShape(Circle())
                .onHover { hovering = $0 }
        }
    }
}

/// The tabs along the top of the window: normal tabs, each group after its
/// coloured name, and private tabs last.
struct DesktopTabStrip: View {
    /// Space kept free at the left, for the window's own buttons.
    let leading: CGFloat

    @Environment(TabStore.self) private var store
    @Environment(ProfileStore.self) private var profiles
    @Environment(WindowUI.self) private var ui

    /// Next to the tabs: the New Tab button, and All Tabs at the far right.
    private static let buttons: CGFloat = 80

    var body: some View {
        GeometryReader { area in
            let groups = profiles.groups.filter { !store.tabs(in: $0).isEmpty }
            let names = groups.reduce(0) { $0 + Self.width(of: $1) }
                + (showsLock ? Self.lockWidth : 0)
            let room = max(area.size.width - leading - Self.buttons, 0)
            let count = store.stripTabs.count
            let width = Desktop.tabWidths(count: count, in: room - names)
            let needed = CGFloat(max(count - 1, 0)) * width.other + width.selected + names
            // With more tabs than fit, the row moves so that the selected one shows.
            let position = CGFloat(store.stripTabs.firstIndex { $0.id == store.selectedID } ?? 0)
            let hidden = min(max(position * width.other + names + width.selected - room, 0), max(needed - room, 0))

            HStack(alignment: .bottom, spacing: 0) {
                Color.clear.frame(width: leading).allowsHitTesting(false)
                if needed <= room {
                    row(groups, width: width)
                } else {
                    row(groups, width: width)
                        .fixedSize()
                        .offset(x: -hidden)
                        .frame(width: room, alignment: .leading)
                        .clipped()
                        .contentShape(Rectangle())
                }
                newTabButton
                    .padding(.leading, 6)
                    .padding(.bottom, 3)
                // The rest of the strip moves the window.
                Spacer(minLength: 0).allowsHitTesting(false)
                Button { ui.openTabOverview() } label: { Image(systemName: "chevron.down") }
                    .buttonStyle(DesktopButtonStyle(size: 28))
                    .accessibilityLabel("Tabs")
                    .help("Show All Tabs")
                    .padding(.trailing, 8)
                    .padding(.bottom, 3)
            }
            .frame(width: area.size.width, height: area.size.height, alignment: .bottomLeading)
        }
        .frame(height: Desktop.stripHeight)
        .background(Desktop.strip)
    }

    private var showsLock: Bool { store.privateLocked && !store.privateTabs.isEmpty }
    private static let lockWidth: CGFloat = 130

    /// Wide enough for the group's name, up to a limit. Set, not measured, so
    /// the tabs know how much room is left.
    private static func width(of group: TabGroup) -> CGFloat {
        let text = (group.name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 11, weight: .semibold)])
        return min(text.width.rounded(.up), 120) + 26
    }

    private func row(_ groups: [TabGroup], width: (selected: CGFloat, other: CGFloat)) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            tabs(store.ungroupedTabs, width: width)
            ForEach(groups) { group in
                Text(group.name)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(group.colour.color, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .frame(width: Self.width(of: group), height: Desktop.tabHeight)
                tabs(store.tabs(in: group), width: width, colour: group.colour.color)
            }
            if showsLock {
                Button { Task { await store.unlockPrivateTabs() } } label: {
                    Label("Private tabs", systemImage: "lock.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.purple)
                        .frame(width: Self.lockWidth, height: Desktop.tabHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Unlock Private Tabs")
            } else {
                tabs(store.privateTabs, width: width)
            }
        }
    }

    private func tabs(_ tabs: [BrowserTab], width: (selected: CGFloat, other: CGFloat), colour: Color? = nil) -> some View {
        ForEach(tabs) { tab in
            DesktopTab(tab: tab, width: tab.id == store.selectedID ? width.selected : width.other, groupColour: colour)
        }
    }

    private var newTabButton: some View {
        Button { store.newDefaultTab() } label: { Image(systemName: "plus") }
            .buttonStyle(DesktopButtonStyle(size: 28))
            .accessibilityLabel("New Tab")
            .help("New Tab")
            .contextMenu {
                Button("New Tab", systemImage: "plus.square.on.square") { store.newDefaultTab() }
                Button("New Private Tab", systemImage: "hand.raised") { store.newTab(isPrivate: true) }
                ForEach(profiles.groups) { group in
                    Button("New Tab in \(group.name)", systemImage: "square.stack") { store.newTab(groupID: group.id) }
                }
            }
    }
}

/// One tab in the strip.
private struct DesktopTab: View {
    let tab: BrowserTab
    let width: CGFloat
    let groupColour: Color?

    @Environment(TabStore.self) private var store
    @State private var hovering = false

    private var selected: Bool { store.selectedID == tab.id }

    var body: some View {
        HStack(spacing: 0) {
            Button { store.select(tab) } label: {
                HStack(spacing: 8) {
                    // A narrow tab keeps its close button, so the icon goes.
                    if width >= 90 || !selected { icon }
                    if selected || width >= 72 {
                        Text(tab.displayTitle)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .foregroundStyle(Color(uiColor: .label).opacity(selected ? 1 : 0.75))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, min(12, (width - 16) / 2))
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.displayTitle)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if selected || width >= 90 || (hovering && width >= 72) {
                Button { store.close(tab) } label: { Image(systemName: "xmark") }
                    .buttonStyle(DesktopButtonStyle(size: 18))
                    .accessibilityLabel("Close \(tab.displayTitle)")
                    .padding(.trailing, 8)
            }
        }
        .frame(width: width, height: Desktop.tabHeight)
        .background {
            if selected {
                DesktopTabShape().fill(Desktop.toolbar)
            } else if hovering {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Desktop.hover)
                    .padding(.horizontal, 2)
                    .padding(.bottom, 5)
                    .padding(.top, 1)
            }
        }
        .overlay(alignment: .bottom) {
            if let groupColour { groupColour.frame(height: 2) }
        }
        .overlay(alignment: .trailing) {
            if !selected, !hovering {
                Color(uiColor: .label).opacity(0.18).frame(width: 1, height: 16)
            }
        }
        .zIndex(selected ? 1 : 0)
        .onHover { hovering = $0 }
        .help(tab.displayTitle)
        .contextMenu { TabMenu(tab: tab) }
    }

    @ViewBuilder
    private var icon: some View {
        if tab.isLoading {
            ProgressView().controlSize(.mini).frame(width: 16, height: 16)
        } else {
            SiteIcon(host: tab.host, isPrivate: tab.isPrivate, size: 16)
        }
    }
}

/// The first letter of a site on its own colour. Not the site's real icon:
/// getting that would mean one more request to the site.
struct SiteIcon: View {
    let host: String?
    var isPrivate = false
    let size: CGFloat

    var body: some View {
        if let host, let letter = Site.base(of: Site.normalized(host)).first {
            Text(String(letter).uppercased())
                .font(.system(size: size * 0.62, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(isPrivate ? .purple : Self.colour(for: host),
                            in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Image(systemName: isPrivate ? "hand.raised.fill" : "globe")
                .font(.system(size: size * 0.8))
                .foregroundStyle(isPrivate ? Color.purple : Color.secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    /// The same for a site every time (hashValue changes with each launch).
    private static func colour(for host: String) -> Color {
        let sum = Site.base(of: host).unicodeScalars.reduce(0) { ($0 * 31 + Int($1.value)) % 360 }
        return Color(hue: Double(sum) / 360, saturation: 0.6, brightness: 0.62)
    }
}

/// Round at the top, and curving out into the toolbar at the bottom.
private struct DesktopTabShape: Shape {
    func path(in rect: CGRect) -> Path {
        let top: CGFloat = 9, foot: CGFloat = 8
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - foot, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - foot), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + top), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - foot))
        path.addQuadCurve(to: CGPoint(x: rect.maxX + foot, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
