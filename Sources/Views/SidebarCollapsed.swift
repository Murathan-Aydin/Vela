import AppKit
import SwiftUI

// MARK: - Barre réduite (icônes seules)

struct CollapsedSidebar: View {
    @EnvironmentObject private var store: BrowserStore
    @EnvironmentObject private var layout: SidebarLayout

    var body: some View {
        let pinned = store.space.pinnedCollapsed ? [] : store.pinnedTabs
        VStack(spacing: 6) {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(store.essentials) { tab in IconTab(tab: tab) }
                    if !store.essentials.isEmpty { Divider().padding(.horizontal, 8) }
                    ForEach(pinned) { tab in IconTab(tab: tab) }
                    if !pinned.isEmpty { Divider().padding(.horizontal, 8) }
                    IconButton(symbol: "plus", help: "Nouvel onglet (⌘T)") {
                        store.openCommandBar(.newTab)
                    }
                    .frame(height: 34)
                    ForEach(store.regularTabs) { tab in IconTab(tab: tab) }
                }
                .padding(.top, 4)
            }
            .scrollIndicators(.never)

            VStack(spacing: 4) {
                SpacePicker()
                    .frame(width: 26, height: 26)
                IconButton(symbol: layout.onRight ? "sidebar.right" : "sidebar.left",
                           help: "Étendre la barre latérale (⌥⌘S)") {
                    withAnimation(.spring(duration: 0.25)) { layout.toggleExpanded() }
                }
            }
            .contextMenu { SidebarLayoutMenu() }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 10)
    }
}

struct IconTab: View {
    @EnvironmentObject private var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @State private var hover = false

    var body: some View {
        let selected = store.space.selectedTabID == tab.id
        Button {
            store.select(tab)
        } label: {
            Favicon(url: tab.url, size: 16)
                .opacity(tab.isHibernated && !selected ? 0.5 : 1)
                .frame(width: 42, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.14) : hover ? Color.primary.opacity(0.06) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(tab.displayTitle)
        .accessibilityLabel(tab.displayTitle)
        .contextMenu { TabMenu(tab: tab) }
        .tabDrag(tab)
    }
}
