import Foundation

/// Editing the collection tree by item id (what the sidebar does).
extension RequestCollection {
    public func item(_ id: UUID) -> CollectionItem? {
        func find(_ items: [CollectionItem]) -> CollectionItem? {
            for it in items {
                if it.id == id { return it }
                if case .folder(let f) = it, let hit = find(f.items) { return hit }
            }
            return nil
        }
        return find(items)
    }

    /// The folder holding this item; nil when it sits at the top (or doesn't exist).
    public func parent(of id: UUID) -> UUID? {
        func find(_ items: [CollectionItem], _ parent: UUID?) -> UUID?? {
            for it in items {
                if it.id == id { return .some(parent) }
                if case .folder(let f) = it, let hit = find(f.items, f.id) { return hit }
            }
            return nil
        }
        return find(items, nil) ?? nil
    }

    public mutating func update(_ id: UUID, _ change: (inout CollectionItem) -> Void) {
        func walk(_ items: inout [CollectionItem]) -> Bool {
            for i in items.indices {
                if items[i].id == id { change(&items[i]); return true }
                if case .folder(var f) = items[i], walk(&f.items) { items[i] = .folder(f); return true }
            }
            return false
        }
        _ = walk(&items)
    }

    @discardableResult
    public mutating func remove(_ id: UUID) -> CollectionItem? {
        func walk(_ items: inout [CollectionItem]) -> CollectionItem? {
            if let i = items.firstIndex(where: { $0.id == id }) { return items.remove(at: i) }
            for i in items.indices {
                if case .folder(var f) = items[i], let hit = walk(&f.items) { items[i] = .folder(f); return hit }
            }
            return nil
        }
        return walk(&items)
    }

    /// Into a folder (nil = top level), at a position (nil = the end).
    public mutating func insert(_ item: CollectionItem, into folderId: UUID?, at index: Int?) {
        func put(_ list: inout [CollectionItem]) { list.insert(item, at: min(max(index ?? list.count, 0), list.count)) }
        guard let folderId else { put(&items); return }
        update(folderId) { it in if case .folder(var f) = it { put(&f.items); it = .folder(f) } }
    }

    /// False when the target doesn't exist or is the item itself or inside it.
    @discardableResult
    public mutating func move(_ id: UUID, into folderId: UUID?, at index: Int?) -> Bool {
        guard let moving = item(id) else { return false }
        if let folderId {
            guard folderId != id, case .folder? = item(folderId) else { return false }
            if case .folder(let f) = moving, RequestCollection(name: "", items: f.items).item(folderId) != nil { return false }
        }
        remove(id)
        insert(moving, into: folderId, at: index)
        return true
    }

    /// A copy right after the original, with new ids all the way down. Returns the copy's id.
    public mutating func duplicate(_ id: UUID) -> UUID? {
        guard let original = item(id) else { return nil }
        func fresh(_ it: CollectionItem) -> CollectionItem {
            switch it {
            case .request(var r): r.id = UUID(); r.examples = r.examples.map { var e = $0; e.id = UUID(); return e }; return .request(r)
            case .folder(var f): f.id = UUID(); f.items = f.items.map(fresh); return .folder(f)
            }
        }
        var copy = fresh(original)
        switch copy {
        case .request(var r): r.name += " Copy"; copy = .request(r)
        case .folder(var f): f.name += " Copy"; copy = .folder(f)
        }
        let parentId = parent(of: id)
        let siblings = parentId.flatMap { p -> [CollectionItem]? in if case .folder(let f)? = item(p) { return f.items }; return nil } ?? items
        let at = (siblings.firstIndex { $0.id == id } ?? siblings.count - 1) + 1
        insert(copy, into: parentId, at: at)
        return copy.id
    }

    /// Every folder, depth first (for "Move to…" menus and the runner).
    public var allFolders: [Folder] {
        func walk(_ items: [CollectionItem]) -> [Folder] {
            items.flatMap { it -> [Folder] in if case .folder(let f) = it { return [f] + walk(f.items) }; return [] }
        }
        return walk(items)
    }
}

extension CollectionItem {
    public var isFolder: Bool { if case .folder = self { return true }; return false }
}
