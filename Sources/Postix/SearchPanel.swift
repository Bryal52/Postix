import AppKit
import PostixCore
import SwiftUI

/// ⌘K: one field over collections, environments, flows, history and response bodies.
struct SearchPanel: View {
    @EnvironmentObject var app: AppModel
    @State private var query = ""
    @State private var result = Search.Result()
    @State private var selection = 0
    @State private var searching = false
    @State private var generation = 0
    @FocusState private var focused: Bool
    /// Text to start with (ui-check).
    var initialQuery = ""

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { close() }
            card
                .padding(.top, 72)
        }
        .onAppear { focused = true; if !initialQuery.isEmpty { query = initialQuery } }
        .onChange(of: query) { schedule() }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                TextField("Search requests, folders, environments, history, responses…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($focused)
                    .onSubmit { openSelected() }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onExitCommand { close() }
                if searching { ProgressView().controlSize(.small) }
                Text("esc").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Palette.textTertiary)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Palette.border))
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Divider().overlay(Palette.border)
                results
            }
        }
        .frame(width: 660)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.borderStrong))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
    }

    @ViewBuilder private var results: some View {
        if result.isEmpty && !searching {
            Text("Nothing found for “\(query.trimmingCharacters(in: .whitespaces))”")
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(result.hits.enumerated()), id: \.element.id) { i, hit in
                            if i == 0 || result.hits[i - 1].section != hit.section { header(hit.section) }
                            row(hit, selected: i == selection)
                                .id(hit.id)
                                .onTapGesture { selection = i; openSelected() }
                        }
                    }
                    .padding(.bottom, 6)
                }
                .frame(height: listHeight)
                .onChange(of: selection) {
                    if result.hits.indices.contains(selection) { proxy.scrollTo(result.hits[selection].id) }
                }
            }
        }
    }

    /// As tall as the rows, up to 430.
    private var listHeight: CGFloat {
        var h: CGFloat = 6
        for (i, hit) in result.hits.enumerated() {
            if i == 0 || result.hits[i - 1].section != hit.section { h += 30 }
            h += hit.snippet == nil ? 34 : 52
            if h > 430 { return 430 }
        }
        return h
    }

    private func header(_ s: Search.Section) -> some View {
        let total = result.totals[s] ?? 0
        let shown = result.hits.filter { $0.section == s }.count
        return HStack {
            Text(s.title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.4)
            Spacer()
            if total > shown { Text("\(shown) of \(total) — refine the search").font(.system(size: 10.5)) }
        }
        .foregroundStyle(Palette.textTertiary)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private func row(_ hit: Search.Hit, selected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            badge(hit).frame(width: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    marked(hit.title, range: hit.snippet == nil ? hit.match : nil)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if !hit.subtitle.isEmpty {
                        Text(hit.subtitle).font(.system(size: 11)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    }
                }
                if let s = hit.snippet {
                    HStack(spacing: 6) {
                        Text(hit.field).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Palette.surfaceAlt))
                        marked(s, range: hit.match)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
            if selected { Image(systemName: "return").font(.system(size: 10.5)).foregroundStyle(Palette.textTertiary) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(selected ? Palette.selected : Color.clear)
        .contentShape(Rectangle())
    }

    private func badge(_ hit: Search.Hit) -> Text {
        if let m = hit.method {
            return Text(m).font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(Palette.method(m))
        }
        return Text(Image(systemName: icon(hit.section))).font(.system(size: 11)).foregroundColor(Palette.textSecondary)
    }

    /// The text with the match in bold accent.
    private func marked(_ s: String, range: NSRange?) -> Text {
        guard let range, let r = Range(range, in: s) else { return Text(s) }
        return Text(s[..<r.lowerBound]) + Text(s[r]).bold().foregroundColor(Brand.accent) + Text(s[r.upperBound...])
    }

    private func icon(_ s: Search.Section) -> String {
        switch s {
        case .requests: return "arrow.up.right"
        case .collections: return "folder"
        case .environments: return "slider.horizontal.3"
        case .flows: return "point.3.connected.trianglepath.dotted"
        case .history: return "clock"
        case .responses: return "doc.text"
        }
    }

    private func move(_ d: Int) {
        guard !result.hits.isEmpty else { return }
        selection = max(0, min(result.hits.count - 1, selection + d))
    }

    /// Runs off the main thread, a moment after typing stops; a newer query cancels the older one.
    private func schedule() {
        generation += 1
        let gen = generation, q = query, ws = app.workspace, hist = app.history
        if q.trimmingCharacters(in: .whitespaces).isEmpty { result = Search.Result(); searching = false; return }
        searching = true
        let current = SearchGeneration.shared
        current.value = gen
        Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard current.value == gen else { return }
            let r = Search.run(q, workspace: ws, history: hist, cancelled: { current.value != gen })
            await MainActor.run {
                guard gen == generation else { return }
                result = r; selection = 0; searching = false
            }
        }
    }

    private func openSelected() {
        guard result.hits.indices.contains(selection) else { return }
        app.openSearchTarget(result.hits[selection].target)
        close()
    }

    private func close() { app.searchOpen = false }
}

/// The newest search; older ones see a different value and stop.
final class SearchGeneration: @unchecked Sendable {
    static let shared = SearchGeneration()
    private let lock = NSLock()
    private var _value = 0
    var value: Int {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

extension AppModel {
    func openSearchTarget(_ t: Search.Target) {
        switch t {
        case let .request(c, r):
            sidebar = .collections
            open(request: r, in: c)
        case .collection(let id):
            sidebar = .collections
            open(.collection(id))
        case let .folder(_, f):
            sidebar = .collections
            open(.folder(f))
        case .environment(let id):
            sidebar = .environments
            open(.environment(id))
        case .globals:
            sidebar = .environments
            open(.globals)
        case .flow(let id):
            sidebar = .flows
            open(.flow(id))
        case .history(let id):
            sidebar = .history
            if let h = history.first(where: { $0.id == id }) { openHistory(h) }
        }
    }
}
