import AppKit
import Foundation
import PostixCore

/// Tabs and tab groups (Chrome-style), carried over from Curlix.
extension AppModel {
    func addTab() {
        let t = RequestTab()
        tabs.append(t)
        selectedId = t.id
    }

    /// A new tab filled from a curl command, as if it were pasted into the URL; false when it doesn't parse.
    @discardableResult
    func addTab(curl: String) -> Bool {
        guard let spec = try? RequestSpec(pastedCurl: curl) else { return false }
        var t = RequestTab()
        t.spec = spec
        t.editor = spec.body.mode != .none ? .body : (spec.params.isEmpty ? .headers : .params)
        tabs.append(t)
        selectedId = t.id
        return true
    }

    /// `postix://curl?c=…` from another app (Snifix "Open in Postix"): opens the request in a new tab, never sends it.
    func open(url: URL) {
        guard let curl = CurlLink.curl(from: url) else {
            Log.info("link", "ignored \(url.scheme ?? "?")://\(url.host ?? "")")
            return
        }
        if addTab(curl: curl) {
            Log.info("link", "opened a request from another app in a new tab")
        } else {
            Log.error("link", "could not parse the curl command from the link")
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A new tab right after `id`, in the same group.
    func addTab(rightOf id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return addTab() }
        var t = RequestTab()
        t.groupId = tabs[i].groupId
        tabs.insert(t, at: i + 1)
        selectedId = t.id
    }

    func duplicate(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        var t = tabs[i]
        t.id = UUID()
        if let n = t.customName { t.customName = n + " Copy" }
        t.source = nil
        t.saved = nil
        if t.kind != .request { return select(id) }
        tabs.insert(t, at: i + 1)
        selectedId = t.id
    }

    func closeTab(_ id: UUID) {
        cancel(id)
        dropRunner(id)
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: i)
        if tabs.isEmpty { tabs = [RequestTab()] }
        dropEmptyGroups()
        if selectedId == id { select(nearVisible: i) }
    }

    func closeOthers(_ id: UUID) {
        for t in tabs where t.id != id { cancel(t.id) }
        tabs.removeAll { $0.id != id }
        dropEmptyGroups()
        selectedId = id
    }

    func select(_ id: UUID) {
        if let g = tabs.first(where: { $0.id == id })?.groupId, let gi = groups.firstIndex(where: { $0.id == g }), groups[gi].collapsed {
            groups[gi].collapsed = false
        }
        selectedId = id
    }

    /// Picks the visible tab closest to position `i`; makes a new one if every tab is in a collapsed group.
    func select(nearVisible i: Int) {
        let visible = tabs.indices.filter { !isHidden(tabs[$0]) }
        if let best = visible.min(by: { abs($0 - i) < abs($1 - i) }) { selectedId = tabs[best].id }
        else { addTab() }
    }

    func isHidden(_ t: RequestTab) -> Bool {
        guard let g = t.groupId else { return false }
        return groups.first { $0.id == g }?.collapsed ?? false
    }

    // MARK: Groups (tabs of a group are always next to each other)

    func group(_ id: UUID?) -> TabGroup? { id.flatMap { g in groups.first { $0.id == g } } }

    /// Puts the tab into a new group and returns the group's id.
    @discardableResult
    func newGroup(with tabId: UUID) -> UUID {
        let used = Set(groups.map(\.color))
        let color = GroupColor.allCases.first { !used.contains($0) && $0 != .grey } ?? .blue
        let g = TabGroup(color: color)
        groups.append(g)
        move(tabId, into: g.id)
        return g.id
    }

    /// Drag and drop onto another tab: take its place and join its group (Chrome's behaviour).
    func moveTab(_ id: UUID, onto targetId: UUID) {
        guard id != targetId, let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == targetId }) else { return }
        var t = tabs.remove(at: from)
        t.groupId = tabs[tabs.firstIndex { $0.id == targetId }!].groupId
        // Coming from the left lands after the target, from the right before it: the two swap.
        let target = tabs.firstIndex { $0.id == targetId }!
        tabs.insert(t, at: from < to ? target + 1 : target)
        dropEmptyGroups()
    }

    /// Drag and drop onto the empty strip: last tab, outside any group.
    func moveToEnd(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        var t = tabs.remove(at: i)
        t.groupId = nil
        tabs.append(t)
        dropEmptyGroups()
    }

    func move(_ tabId: UUID, into groupId: UUID?) {
        guard let i = tabs.firstIndex(where: { $0.id == tabId }) else { return }
        var t = tabs.remove(at: i)
        let old = t.groupId
        t.groupId = groupId
        if let g = groupId, let last = tabs.lastIndex(where: { $0.groupId == g }) {
            tabs.insert(t, at: last + 1)
        } else if groupId == nil, let g = old, let last = tabs.lastIndex(where: { $0.groupId == g }) {
            tabs.insert(t, at: last + 1)   // leaving a group: step out to its right
        } else {
            tabs.insert(t, at: min(i, tabs.count))
        }
        dropEmptyGroups()
        if !isHidden(t) || selectedId != tabId { return }
        select(nearVisible: i)
    }

    func toggleCollapsed(_ groupId: UUID) {
        guard let gi = groups.firstIndex(where: { $0.id == groupId }) else { return }
        groups[gi].collapsed.toggle()
        if groups[gi].collapsed, let sel = tabs.firstIndex(where: { $0.id == selectedId }), tabs[sel].groupId == groupId {
            select(nearVisible: sel)
        }
    }

    func updateGroup(_ groupId: UUID, _ change: (inout TabGroup) -> Void) {
        guard let gi = groups.firstIndex(where: { $0.id == groupId }) else { return }
        change(&groups[gi])
    }

    func ungroup(_ groupId: UUID) {
        for i in tabs.indices where tabs[i].groupId == groupId { tabs[i].groupId = nil }
        groups.removeAll { $0.id == groupId }
    }

    func closeGroup(_ groupId: UUID) {
        let ids = tabs.filter { $0.groupId == groupId }.map(\.id)
        ids.forEach { cancel($0) }
        let first = tabs.firstIndex { $0.groupId == groupId } ?? 0
        tabs.removeAll { $0.groupId == groupId }
        groups.removeAll { $0.id == groupId }
        if tabs.isEmpty { tabs = [RequestTab()] }
        if ids.contains(selectedId) { select(nearVisible: first) }
    }

    func addTab(inGroup groupId: UUID) {
        var t = RequestTab()
        t.groupId = groupId
        updateGroup(groupId) { $0.collapsed = false }
        if let last = tabs.lastIndex(where: { $0.groupId == groupId }) { tabs.insert(t, at: last + 1) } else { tabs.append(t) }
        selectedId = t.id
    }

    func dropEmptyGroups() {
        let used = Set(tabs.compactMap(\.groupId))
        if groups.contains(where: { !used.contains($0.id) }) { groups.removeAll { !used.contains($0.id) } }
    }

}
