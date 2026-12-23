import AppKit
import PostixCore
import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Chrome's tab outline: rounded top corners and small outward curves where it meets the page.
struct ChromeTabShape: Shape {
    var radius: CGFloat = 8
    var flare: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height, r = radius, f = flare
        var p = Path()
        p.move(to: CGPoint(x: 0, y: h))
        p.addQuadCurve(to: CGPoint(x: f, y: h - f), control: CGPoint(x: f, y: h))
        p.addLine(to: CGPoint(x: f, y: r))
        p.addQuadCurve(to: CGPoint(x: f + r, y: 0), control: CGPoint(x: f, y: 0))
        p.addLine(to: CGPoint(x: w - f - r, y: 0))
        p.addQuadCurve(to: CGPoint(x: w - f, y: r), control: CGPoint(x: w - f, y: 0))
        p.addLine(to: CGPoint(x: w - f, y: h - f))
        p.addQuadCurve(to: CGPoint(x: w, y: h), control: CGPoint(x: w - f, y: h))
        p.closeSubpath()
        return p
    }
}

struct TabStrip: View {
    @EnvironmentObject var app: AppModel
    /// Preview only: open this tab's name for editing right away.
    var previewEditing: UUID? = nil
    /// Preview only: show this tab mid-drag at this x.
    var previewDrag: (id: UUID, x: CGFloat)? = nil
    @UIState private var hovered: UUID?
    /// Group whose name is being edited in place on its label.
    @UIState private var editingGroup: UUID?
    @UIState private var confirmClose: UUID?
    @UIState private var confirmCloseGroup: UUID?
    /// Tab whose name is being edited in place (double-click).
    @UIState private var editingTab: UUID?
    /// "+" open: choose HTTP or gRPC.
    @UIState private var newTabMenu = false
    @UIState private var editText = ""
    @FocusState private var editFocused: Bool
    /// Tab being dragged, where the mouse is, where it grabbed the tab, and the tab's width.
    @UIState private var dragId: UUID?
    @UIState private var dragX: CGFloat = 0
    @UIState private var dragGrab: CGFloat = 0
    @UIState private var dragWidth: CGFloat = 0
    /// Frames of tabs and group labels in the strip (tab or group id → frame).
    /// Where tabs and labels are (for dragging). Kept outside SwiftUI state: they change on every scroll step,
    /// and the strip only needs redrawing when a label's width or an edge fade changes.
    @UIState private var box = FrameBox()
    @UIState private var labelWidths: [UUID: CGFloat] = [:]
    @UIState private var fadeLeading = false
    @UIState private var fadeTrailing = false

    /// Where everything sat in the strip the last time it was laid out (window check).
    static var lastFrames: [UUID: CGRect] = [:]
    static var lastWidth: CGFloat = 0
    static var lastHovered: UUID?
    /// Window check: a tab drawn as hovered (synthetic mouse moves don't reach SwiftUI's hover tracking).
    static var forcedHover: UUID?
    static let plusId = UUID()

    private let height: CGFloat = 36
    private let flare: CGFloat = 6

    /// Narrowest a tab gets; past that the strip scrolls (Chrome shrinks tabs to an icon, then scrolls).
    static let minTab: CGFloat = 44
    private let plusWidth: CGFloat = 36

    var body: some View {
        GeometryReader { geo in
            let visible = app.tabs.filter { !app.isHidden($0) }
            // Labels keep their natural width (measured; 90 until first measured).
            let labels = app.groups.reduce(CGFloat(0)) { $0 + (labelWidths[$1.id] ?? 90) }
            let lead: CGFloat = 8
            // Each tab overlaps its neighbours by the flare, so n tabs take n × (width − flare).
            let room = geo.size.width - lead - plusWidth - labels
            let fit = room / CGFloat(max(visible.count, 1)) + flare
            let width = max(Self.minTab, min(220, fit))
            let content = lead + labels + CGFloat(visible.count) * (width - flare) + flare
            let overflow = content > geo.size.width - plusWidth + 0.5
            // For every tab's right-click menu; worked out once, not per tab.
            let groupTitles = app.groups.map { groupTitle($0) }
            let _ = box.update(first: visible.first?.id, last: visible.last?.id, width: min(content, geo.size.width - plusWidth), overflow: overflow)
            HStack(alignment: .bottom, spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .bottom, spacing: 0) {
                            ForEach(Array(app.tabs.enumerated()), id: \.element.id) { i, tab in
                                if let g = app.group(tab.groupId), i == 0 || app.tabs[i - 1].groupId != tab.groupId {
                                    groupLabel(g)
                                }
                                // Tabs of a collapsed group shrink to nothing instead of vanishing, so the change animates.
                                let hidden = app.isHidden(tab)
                                tabView(tab, index: i, width: hidden ? 0 : width, groupTitles: groupTitles)
                                    .frame(width: hidden ? 0 : nil, alignment: .leading)
                                    .clipped()
                                    .opacity(hidden ? 0 : 1)
                                    .allowsHitTesting(!hidden)
                                    .id(tab.id)
                            }
                        }
                        .padding(.leading, lead)
                        .padding(.trailing, flare / 2)
                        .frame(height: height + 6, alignment: .bottom)
                    }
                    // Fits: as wide as the tabs, so + sits right after them. Too many: the rest of the strip, scrolling.
                    .frame(width: max(0, min(content, geo.size.width - plusWidth)))
                    // Too many to fit: the cut-off tabs at the edges fade out instead of being sliced.
                    .mask {
                        if overflow {
                            HStack(spacing: 0) {
                                // Only the side that has tabs hidden past it fades.
                                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: fadeLeading ? 12 : 0)
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: fadeTrailing ? 16 : 0)
                            }
                        } else {
                            Color.black
                        }
                    }
                    .onAppear { proxy.scrollTo(app.selectedId) }
                    .onChange(of: app.selectedId) { _, id in reveal(id, proxy) }
                    .onChange(of: app.tabs.count) { _, _ in
                        DispatchQueue.main.async { reveal(app.selectedId, proxy) }
                    }
                }
                Button { if Feature.grpc.isOn { newTabMenu = true } else { app.addTab() } } label: {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 28, height: 28)
                }
                .buttonStyle(StripButtonStyle())
                .focusable(false)
                .focusEffectDisabled()
                .help("New tab: HTTP or gRPC request (⌘T: HTTP)")
                .popover(isPresented: $newTabMenu, arrowEdge: .bottom) { NewTabMenu { newTabMenu = false }.environmentObject(app) }
                .background(FrameReporter(id: TabStrip.plusId, report: setFrame))
                .padding(.leading, overflow ? 4 : -4)   // close to the last tab, as in Chrome; clear of the scrolling strip when it overflows
                .padding(.bottom, 4)
                .frame(width: plusWidth, alignment: .leading)
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width, height: height + 6, alignment: .bottomLeading)
            .overlay(alignment: .topLeading) { floatingTab }
            .clipped()
            .coordinateSpace(name: "strip")
            .onAppear { TabStrip.lastWidth = geo.size.width }
            .onChange(of: geo.size.width) { _, w in TabStrip.lastWidth = w }
        }
        .frame(height: height + 6)
        .background(Palette.strip)
        .onAppear {
            if let d = previewDrag { dragId = d.id; dragX = d.x; dragGrab = 0; dragWidth = 210 }
            if let id = previewEditing, let t = app.tabs.first(where: { $0.id == id }) { editText = t.name; editingTab = id }
            if let id = previewEditing, let g = app.groups.first(where: { $0.id == id }) { editText = g.name; editingGroup = id }
        }
        .confirmationDialog(closeTitle, isPresented: flag($confirmClose)) {
            if let id = confirmClose, app.tab(id)?.source != nil {
                Button("Save and Close") { app.save(id); app.closeTab(id); confirmClose = nil }
                    .keyboardShortcut(.defaultAction)
            }
            Button("Don't Save", role: .destructive) { if let id = confirmClose { app.closeTab(id) }; confirmClose = nil }
        } message: { Text(closeMessage) }
        .confirmationDialog("Close group?", isPresented: flag($confirmCloseGroup)) {
            Button("Close All Tabs in Group", role: .destructive) {
                if let id = confirmCloseGroup { app.closeGroup(id) }
                confirmCloseGroup = nil
            }
        } message: { Text("Unsaved changes in the group's tabs will be lost. History stays.") }
    }

    /// Scrolls the tab into view smoothly, then once more without animation: an animated scroll may not run
    /// (a window that isn't on a display, some external monitors), and the selected tab must never stay hidden.
    private func reveal(_ id: UUID, _ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard app.selectedId == id else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { proxy.scrollTo(id) }
        }
    }

    private func setFrame(_ id: UUID, _ f: CGRect) {
        box.frames[id] = f
        TabStrip.lastFrames[id] = f
        if app.groups.contains(where: { $0.id == id }), labelWidths[id] != f.width { labelWidths[id] = f.width }
        let (l, r) = box.edges()
        if l != fadeLeading { fadeLeading = l }
        if r != fadeTrailing { fadeTrailing = r }
    }

    private func flag(_ b: Binding<UUID?>) -> Binding<Bool> {
        Binding(get: { b.wrappedValue != nil }, set: { if !$0 { b.wrappedValue = nil } })
    }

    // MARK: Tab

    /// Every keystroke in a request changes `app.tabs`, so the strip's body runs again. Each tab is compared by what it
    /// shows and only a changed one is built anew: with 120 tabs, typing took 90 ms per character without this.
    private func tabView(_ tab: RequestTab, index: Int, width: CGFloat, groupTitles: [String]) -> some View {
        let selected = tab.id == app.selectedId
        let isHovered = (hovered ?? TabStrip.forcedHover) == tab.id && dragId == nil
        // Chrome hides the separator next to the selected, hovered or dragged tab.
        let next = app.tabs.dropFirst(index + 1).first { !app.isHidden($0) }
        let separator = width > 0 && !selected && !isHovered && tab.id != dragId
            && next.map { $0.id != app.selectedId && $0.id != hovered && $0.id != dragId } ?? false

        let key = TabCell.Key(
            title: (tab.isUnsaved ? "*" : "") + app.title(tab), unsaved: tab.isUnsaved, kind: tab.kind, method: tab.method,
            running: app.runningTabs.contains(tab.id), groupId: tab.groupId, groups: app.groups, groupTitles: groupTitles,
            onlyTab: app.tabs.count < 2, width: width, selected: selected, hovered: isHovered, separator: separator,
            dragged: dragId == tab.id, editing: editingTab == tab.id)
        return TabCell(key: key) {
            AnyView(tabCell(tab, width: width, selected: selected, hovered: isHovered, separator: separator))
        }
        .equatable()
    }

    /// A tab with its clicks, dragging and menu. It isn't rebuilt while it looks the same, so `tab` may be old here:
    /// actions pass its id and look the tab up again.
    private func tabCell(_ tab: RequestTab, width: CGFloat, selected: Bool, hovered isHovered: Bool, separator: Bool) -> some View {
        tabFace(tab, width: width, selected: selected, hovered: isHovered, separator: separator)
            // The dragged tab is drawn floating above the strip; its slot stays as an empty gap.
            .opacity(dragId == tab.id ? 0 : 1)
            .background(FrameReporter(id: tab.id, report: setFrame))
            .zIndex(selected ? 1 : 0)
            .contentShape(ChromeTabShape(flare: flare))
            .onHover { hovered = $0 ? tab.id : (hovered == tab.id ? nil : hovered); if $0 { TabStrip.lastHovered = tab.id } }
            .simultaneousGesture(TapGesture().onEnded { app.select(tab.id) })
            .simultaneousGesture(TapGesture(count: 2).onEnded { startRename(tab.id) })
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("strip"))
                .onChanged { v in dragChanged(tab.id, v) }
                .onEnded { _ in dragEnded() })
            .help((tab.isUnsaved ? "*" : "") + app.title(tab) + (tab.isUnsaved ? " (not saved)" : ""))
            .contextMenu { tabMenu(tab) }
    }

    /// How a tab looks; used in the strip and for the floating copy while dragging.
    private func tabFace(_ tab: RequestTab, width: CGFloat, selected: Bool, hovered isHovered: Bool, separator: Bool) -> some View {
        let running = app.runningTabs.contains(tab.id)
        let group = app.group(tab.groupId)
        return ZStack(alignment: .bottom) {
            ChromeTabShape(flare: flare)
                .fill(selected ? Palette.page : (isHovered ? Palette.hover : Color.clear))
            // Wide: icon, name, ×. Medium: icon and ×. Narrow: just the icon, or just × on the selected tab (as Chrome).
            // Every part keeps its place whether hovered or not, so nothing shifts under the mouse.
            let full = width >= 110 || editingTab == tab.id, medium = !full && width >= 70
            HStack(spacing: 6) {
                if full || medium {
                    tabIcon(tab, running: running)
                    if full { tabTitle(tab, selected: selected) }
                    Spacer(minLength: 0)
                    closeSlot(tab, show: selected || isHovered, dot: !full)
                } else {
                    Spacer(minLength: 0)
                    if selected { closeButton(tab) } else { tabIcon(tab, running: running) }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, full ? flare + 10 : flare + 3)
            .frame(width: max(width, 0), height: height, alignment: .leading)
            .clipped()
            if let g = group {
                Rectangle().fill(Color(hex: g.color.hex)).frame(height: 2)
                    .padding(.horizontal, selected ? flare + 4 : 0)
            }
        }
        .frame(width: width, height: height)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1, height: 18)
                .padding(.bottom, 4)
                .opacity(separator ? 1 : 0)
        }
        .padding(.horizontal, -flare / 2)
    }

    @ViewBuilder
    private func tabIcon(_ tab: RequestTab, running: Bool) -> some View {
        if running {
            LoadingRing().frame(width: 12, height: 12)
        } else if let icon = app.icon(tab) {
            Image(systemName: icon).font(.system(size: 10, weight: .medium)).foregroundStyle(Brand.accent)
        } else if let m = tab.method {
            Text(m.count > 4 ? String(m.prefix(3)) : m)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.method(m))
                .lineLimit(1)
                .fixedSize()
        } else {
            Image(systemName: "doc").font(.system(size: 10)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func tabTitle(_ tab: RequestTab, selected: Bool) -> some View {
        if editingTab == tab.id {
            TextField("Name", text: $editText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 19, maxHeight: 19)
                .background(Capsule().fill(Palette.surface))
                .padding(1.5)
                .background(Capsule().fill(Brand.accent))
                .layoutPriority(1)
                .focused($editFocused)
                .onSubmit { commitRename() }
                .onExitCommand { editingTab = nil }
                .onChange(of: editFocused) { _, focused in if !focused { commitRename() } }
        } else {
            Text((tab.isUnsaved ? "*" : "") + app.title(tab))
                .font(.system(size: 12))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    /// × on the selected or hovered tab. Without room for the name (where the "*" goes), the unsaved dot. Same size either way.
    private func closeSlot(_ tab: RequestTab, show: Bool, dot: Bool) -> some View {
        ZStack {
            if dot && tab.isUnsaved && !show { Circle().fill(Brand.accent).frame(width: 7, height: 7) }
            closeButton(tab).opacity(show ? 1 : 0).allowsHitTesting(show)
        }
        .frame(width: 16, height: 16)
    }

    private func closeButton(_ tab: RequestTab) -> some View {
        Button { close(tab.id) } label: {
            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 16, height: 16)
        }
        .buttonStyle(StripButtonStyle(round: true))
        .focusable(false)
        .focusEffectDisabled()
        .help("Close Tab")
    }

    // MARK: Dragging (Chrome-like: the tab follows the mouse, neighbours slide out of the way)

    private static let slide = Animation.spring(response: 0.28, dampingFraction: 0.84)
    private static let collapse = Animation.spring(response: 0.34, dampingFraction: 0.9)

    private func dragChanged(_ id: UUID, _ v: DragGesture.Value) {
        if dragId == nil {
            guard let f = box.frames[id] else { return }
            if editingTab == id { return }
            dragGrab = v.startLocation.x - f.midX
            dragWidth = f.width
            dragId = id
            app.select(id)
        }
        dragX = v.location.x
        let center = dragX - dragGrab
        let visible = app.tabs.filter { !app.isHidden($0) }
        guard let i = visible.firstIndex(where: { $0.id == id }) else { return }
        // Swap with a neighbour once the dragged tab's centre passes the neighbour's centre.
        if i + 1 < visible.count, let n = box.frames[visible[i + 1].id], center > n.midX {
            withAnimation(Self.slide) { app.moveTab(id, onto: visible[i + 1].id) }
        } else if i > 0, let p = box.frames[visible[i - 1].id], center < p.midX {
            withAnimation(Self.slide) { app.moveTab(id, onto: visible[i - 1].id) }
        } else if i == visible.count - 1, let f = box.frames[id], center > f.maxX + 24,
                  app.tabs.first(where: { $0.id == id })?.groupId != nil {
            // Pulled past the last tab: out of its group, to the end.
            withAnimation(Self.slide) { app.moveToEnd(id) }
        }
    }

    private func dragEnded() {
        guard let id = dragId else { return }
        let center = dragX - dragGrab
        // Released on a group label: join that group.
        if let g = app.groups.first(where: { box.frames[$0.id].map { $0.minX - 4 ... $0.maxX + 4 ~= center } ?? false }),
           app.tabs.first(where: { $0.id == id })?.groupId != g.id {
            withAnimation(Self.slide) { app.move(id, into: g.id) }
        }
        withAnimation(Self.slide) { dragId = nil }
    }

    /// The dragged tab, following the mouse.
    @ViewBuilder
    private var floatingTab: some View {
        if let id = dragId, let tab = app.tabs.first(where: { $0.id == id }) {
            tabFace(tab, width: dragWidth, selected: true, hovered: false, separator: false)
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                .position(x: dragX - dragGrab, y: (height + 6) - height / 2)
                .allowsHitTesting(false)
                .transition(.identity)
        }
    }

    @ViewBuilder
    private func tabMenu(_ tab: RequestTab) -> some View {
        Button("New Tab to the Right") { app.addTab(rightOf: tab.id) }
        Divider()
        Button("Add Tab to New Group") {
            let g = app.newGroup(with: tab.id)
            startGroupRename(g, name: "")
        }
        let others = app.groups.filter { $0.id != tab.groupId }
        if !others.isEmpty {
            Menu("Add Tab to Group") {
                ForEach(others) { g in Button(groupTitle(g)) { app.move(tab.id, into: g.id) } }
            }
        }
        if tab.groupId != nil {
            Button("Remove from Group") { app.move(tab.id, into: nil) }
        }
        Divider()
        Button("Rename") { startRename(tab.id) }
        Button("Duplicate") { app.duplicate(tab.id) }
        Divider()
        Button("Close") { close(tab.id) }
        Button("Close Other Tabs") { app.closeOthers(tab.id) }
            .disabled(app.tabs.count < 2)
    }

    private func startRename(_ id: UUID) {
        guard let tab = app.tab(id) else { return }
        if tab.kind == .globals { return }
        if case .runner = tab.kind { return }
        editingGroup = nil
        app.select(tab.id)
        editText = tab.kind == .request ? (tab.customName ?? tab.name) : app.title(tab)
        editingTab = tab.id
        DispatchQueue.main.async { editFocused = true }
    }

    /// Saves the typed name; an empty name goes back to the one taken from the request.
    private func commitRename() {
        guard let id = editingTab else { return }
        editingTab = nil
        if let i = app.tabs.firstIndex(where: { $0.id == id }) {
            let n = editText.trimmingCharacters(in: .whitespaces)
            switch app.tabs[i].kind {
            case .request:
                // A request from a collection keeps a name; a free tab can go back to the one from the URL.
                if n.isEmpty && app.tabs[i].source != nil { return }
                app.tabs[i].customName = n.isEmpty ? nil : n
            case .environment(let e): app.rename(e, to: n)
            case .collection(let c): app.rename(c, to: n)
            case .folder(let f): app.rename(f, to: n)
            case .flow(let f): app.renameFlow(f, to: n)
            case .example(let e): app.rename(e, to: n)
            case .globals, .runner, .mock: break
            }
        }
    }

    private func startGroupRename(_ id: UUID, name: String) {
        editingTab = nil
        editText = name
        editingGroup = id
        DispatchQueue.main.async { editFocused = true }
    }

    private func commitGroupRename() {
        guard let id = editingGroup else { return }
        editingGroup = nil
        app.updateGroup(id) { $0.name = editText.trimmingCharacters(in: .whitespaces) }
    }

    private var closeTitle: String {
        confirmClose.flatMap { app.tab($0) }.map { "Save changes to “\($0.name)”?" } ?? "Close tab?"
    }

    private var closeMessage: String {
        confirmClose.flatMap { app.tab($0) }?.source == nil
            ? "This request isn't saved to a collection and will be lost. History stays."
            : "Your changes will be lost if you don't save them."
    }

    private func close(_ id: UUID) {
        guard let tab = app.tab(id) else { return }
        let unsaved = tab.source == nil ? !tab.isEmpty : tab.isDirty
        if !unsaved { app.closeTab(tab.id) } else { confirmClose = tab.id }
    }

    // MARK: Group label

    private func groupTitle(_ g: TabGroup) -> String {
        if !g.name.isEmpty { return g.name }
        let n = app.tabs.filter { $0.groupId == g.id }.count
        return "\(g.color.title) group (\(n))"
    }

    private func groupLabel(_ g: TabGroup) -> some View {
        let color = Color(hex: g.color.hex)
        let count = app.tabs.filter { $0.groupId == g.id }.count
        return HStack(spacing: 4) {
            if editingGroup == g.id {
                TextField("Group name", text: $editText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 120)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(Capsule().fill(color))
                    .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1.5))
                    .focused($editFocused)
                    .onSubmit { commitGroupRename() }
                    .onExitCommand { editingGroup = nil }
                    .onChange(of: editFocused) { _, focused in if !focused { commitGroupRename() } }
            } else if g.name.isEmpty {
                Circle().fill(color).frame(width: 12, height: 12)
            } else {
                Text(g.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(color))
            }
            if g.collapsed {
                Text("\(count)").font(.system(size: 10, weight: .semibold)).foregroundStyle(color)
                    .transition(.opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: height)
        .overlay(alignment: .bottom) {
            if !g.collapsed { Rectangle().fill(color).frame(height: 2).padding(.leading, 8).transition(.opacity) }
        }
        .contentShape(Rectangle())
        // Click: fold/unfold only. Renaming is in the right-click menu.
        .onTapGesture { if editingGroup != g.id { withAnimation(Self.collapse) { app.toggleCollapsed(g.id) } } }
        .background(FrameReporter(id: g.id, report: setFrame))
        .fixedSize()
        .help(g.collapsed ? "Expand Group" : "Collapse Group")
        .contextMenu {
            Button("Rename Group") { startGroupRename(g.id, name: g.name) }
            Menu("Color") {
                ForEach(GroupColor.allCases) { c in
                    // A toggle gives the system checkmark; the coloured dot is a non-template image so menus keep its colour.
                    Toggle(isOn: Binding(get: { c == g.color }, set: { _ in app.updateGroup(g.id) { $0.color = c } })) {
                        Label { Text(c.title) } icon: { Image(nsImage: c.dot) }
                    }
                }
            }
            Divider()
            Button("New Tab in Group") { app.addTab(inGroup: g.id) }
            Button(g.collapsed ? "Expand" : "Collapse") { withAnimation(Self.collapse) { app.toggleCollapsed(g.id) } }
            Button("Ungroup") { app.ungroup(g.id) }
            Divider()
            Button("Close Group") { confirmCloseGroup = g.id }
        }
    }
}

/// One tab of the strip, built again only when something it shows (or its menu needs) has changed.
struct TabCell: View, Equatable {
    struct Key: Equatable {
        var title: String, unsaved: Bool, kind: TabKind, method: String?, running: Bool
        var groupId: UUID?, groups: [TabGroup], groupTitles: [String], onlyTab: Bool
        var width: CGFloat, selected: Bool, hovered: Bool, separator: Bool, dragged: Bool, editing: Bool
    }

    let key: Key
    let content: () -> AnyView
    /// How many tabs were built so far (window check).
    static var built = 0

    // A name being typed always redraws.
    nonisolated static func == (a: TabCell, b: TabCell) -> Bool { !a.key.editing && !b.key.editing && a.key == b.key }

    var body: some View {
        let _ = { TabCell.built += 1 }()
        content()
    }
}

/// Flat round-ish buttons for the strip (+ and ✕), highlighted on hover like Chrome's.
struct StripButtonStyle: ButtonStyle {
    var round = false
    @UIState private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.secondary)
            .background(
                Group {
                    if round { Circle().fill(Color.secondary.opacity(configuration.isPressed ? 0.35 : (hover ? 0.2 : 0))) }
                    else { RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(configuration.isPressed ? 0.3 : (hover ? 0.15 : 0))) }
                }
            )
            .onHover { hover = $0 }
    }
}

/// Chrome-style loading ring shown on a tab while its requests are running.
struct LoadingRing: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in   // 30 fps is smooth for a spinner, half the work of 60–120
            let angle = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(angle))
        }
    }
}


/// Frames of tabs and group labels, reported up to the strip for dragging.
/// Tells the strip where a tab, label or button is, when it appears and whenever it moves.
/// (Preferences from inside the scrolling strip don't reliably reach the outside, so each view reports itself.)
private struct FrameReporter: View {
    let id: UUID
    let report: (UUID, CGRect) -> Void

    var body: some View {
        GeometryReader { g in
            let f = g.frame(in: .named("strip"))
            Color.clear
                .onAppear { report(id, f) }
                .onChange(of: f) { _, new in report(id, new) }
        }
    }
}

/// Frames of the strip's tabs and labels, and what is needed to tell whether tabs hide past either edge.
final class FrameBox {
    var frames: [UUID: CGRect] = [:]
    private var first: UUID?, last: UUID?
    private var width: CGFloat = 0
    private var overflow = false

    func update(first: UUID?, last: UUID?, width: CGFloat, overflow: Bool) {
        self.first = first; self.last = last; self.width = width; self.overflow = overflow
    }

    /// (tabs hidden past the leading edge, tabs hidden past the trailing edge)
    func edges() -> (Bool, Bool) {
        guard overflow else { return (false, false) }
        let l = first.flatMap { frames[$0] }.map { $0.minX < -1 } ?? false
        let r = last.flatMap { frames[$0] }.map { $0.maxX > width + 1 } ?? true
        return (l, r)
    }
}
