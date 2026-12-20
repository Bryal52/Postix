import AppKit
import PostixCore
import SwiftUI

/// Something a response can be compared with.
struct CompareSource: Identifiable, Hashable {
    var id: String
    var title: String
    var detail: String
    var response: HTTPResponse
    static func == (a: CompareSource, b: CompareSource) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

extension AppModel {
    /// What the tab's response can be compared with, best first: the response before this one,
    /// saved examples of the request, then history of the same method and URL, then the rest of history.
    func compareSources(for tabId: UUID) -> [CompareSource] {
        guard let tab = tabs.first(where: { $0.id == tabId }), let current = executions[tabId] else { return [] }
        let time = DateFormatter()
        time.locale = EN.locale
        time.dateFormat = "d MMM HH:mm:ss"
        var out: [CompareSource] = []
        if let prev = previousExecutions[tabId], let r = prev.response {
            out.append(CompareSource(id: "prev", title: "Previous response in this tab", detail: "\(r.status) · \(time.string(from: prev.date))", response: r))
        }
        if let rid = tab.source?.requestId {
            for e in examples(for: rid).reversed() {
                let r = HTTPResponse(status: e.status, headers: e.headers, body: e.bodyData, durationMs: e.durationMs)
                out.append(CompareSource(id: "e-\(e.id)", title: "Example: \(e.name)", detail: "\(e.status)", response: r))
            }
        }
        var same: [CompareSource] = [], other: [CompareSource] = []
        for h in history {
            guard let r = h.execution.response, h.execution.id != current.id, h.execution.date != current.date else { continue }
            let s = CompareSource(id: "h-\(h.id)", title: h.name, detail: "\(h.spec.method) \(r.status) · \(time.string(from: h.execution.date))", response: r)
            if h.spec.method == tab.spec.method && h.spec.url == tab.spec.url { same.append(s) } else { other.append(s) }
        }
        return out + same.prefix(30) + other.prefix(30)
    }
}

struct CompareSheet: View {
    @EnvironmentObject var app: AppModel
    let tabId: UUID
    @State private var sources: [CompareSource] = []
    @State private var picked: String = ""
    @State private var mode = Mode.fields
    @State private var allHeaders = false
    @State private var diff: ResponseDiff.Result?

    enum Mode: String, CaseIterable, Identifiable { case fields = "Fields", lines = "Lines", headers = "Headers"; var id: String { rawValue } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top
            Divider().overlay(Palette.border)
            if sources.isEmpty {
                empty("Nothing to compare with yet", "Send the request again, save an example, or send it from history — then compare.")
            } else if let diff {
                summary(diff)
                Divider().overlay(Palette.border)
                content(diff)
            }
            Divider().overlay(Palette.border)
            HStack {
                Text("Was").foregroundStyle(Brand.red) + Text(" — the picked response, ").foregroundStyle(Palette.textSecondary)
                    + Text("now").foregroundStyle(Brand.green) + Text(" — this tab's response").foregroundStyle(Palette.textSecondary)
                Spacer()
                Button("Done") { app.compareTab = nil }.keyboardShortcut(.defaultAction)
            }
            .font(.system(size: 11.5))
            .padding(12)
        }
        .frame(width: 860, height: 600)
        .background(Palette.page)
        .onAppear {
            sources = app.compareSources(for: tabId)
            picked = sources.first?.id ?? ""
            recompute()
        }
        .onChange(of: picked) { recompute() }
        .onChange(of: allHeaders) { recompute() }
    }

    private var top: some View {
        HStack(spacing: 12) {
            Text("Compare responses").font(.system(size: 15, weight: .semibold))
            Spacer()
            if !sources.isEmpty {
                Text("Was:").foregroundStyle(Palette.textSecondary)
                Picker("", selection: $picked) {
                    ForEach(sources) { s in Text("\(s.title) — \(s.detail)").tag(s.id) }
                }
                .labelsHidden()
                .frame(maxWidth: 420)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func summary(_ d: ResponseDiff.Result) -> some View {
        HStack(spacing: 8) {
            if d.identical {
                Pill(text: "Identical", color: Brand.green)
                Text(allHeaders ? "Status, headers and body are the same." : "Status, headers and body are the same (changing headers like Date are left out).")
                    .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
            } else {
                if let s = d.status { Pill(text: "Status \(s.old) → \(s.new)", color: Brand.amber) }
                if let f = d.fields { Pill(text: "\(f.count) field\(f.count == 1 ? "" : "s") changed", color: f.isEmpty ? Palette.textSecondary : Brand.accent) }
                Pill(text: "\(d.headers.count) header\(d.headers.count == 1 ? "" : "s")", color: d.headers.isEmpty ? Palette.textSecondary : Brand.accent)
                let added = d.lines.filter { $0.op == .added }.count, removed = d.lines.filter { $0.op == .removed }.count
                if added + removed > 0 { Pill(text: "+\(added) −\(removed) lines", color: Palette.textSecondary) }
            }
            Spacer()
            Picker("", selection: $mode) {
                ForEach(Mode.allCases) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 230)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private func content(_ d: ResponseDiff.Result) -> some View {
        switch mode {
        case .fields:
            if let fields = d.fields {
                if fields.isEmpty { empty("No field changed", "The two JSON bodies hold the same values.") }
                else { changeList(fields) }
            } else {
                empty("Not JSON", "Field comparison needs JSON on both sides — see Lines.")
            }
        case .lines:
            if d.linesTooLarge { empty("Too large to compare line by line", "Over \(ResponseDiff.maxLines) lines. The bodies differ.") }
            else { LinesView(lines: d.lines) }
        case .headers:
            VStack(spacing: 0) {
                HStack {
                    Toggle("Include headers that change on every call (Date, ETag, request ids…)", isOn: $allHeaders)
                        .toggleStyle(.checkbox).font(.system(size: 11.5))
                    Spacer()
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                if d.headers.isEmpty { empty("Headers are the same", "") } else { changeList(d.headers) }
            }
        }
    }

    private func changeList(_ changes: [ResponseDiff.Change]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(changes) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(c.kind == .added ? "+" : c.kind == .removed ? "−" : "~")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(color(c.kind))
                            .frame(width: 14)
                        Text(c.path).font(.system(size: 12, weight: .medium, design: .monospaced))
                            .frame(width: 260, alignment: .leading)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        VStack(alignment: .leading, spacing: 2) {
                            if let o = c.old { Text(o).foregroundStyle(Brand.red).strikethrough(c.kind == .changed, color: Brand.red.opacity(0.5)) }
                            if let n = c.new { Text(n).foregroundStyle(Brand.green) }
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(4)
                        .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    Divider().overlay(Palette.border.opacity(0.6))
                }
            }
        }
        .background(Palette.surface)
    }

    private func color(_ k: ResponseDiff.Kind) -> Color {
        switch k { case .added: return Brand.green; case .removed: return Brand.red; case .changed: return Brand.amber }
    }

    private func empty(_ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if !text.isEmpty { Text(text).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func recompute() {
        guard let now = app.executions[tabId]?.response, let was = sources.first(where: { $0.id == picked })?.response else { diff = nil; return }
        let d = ResponseDiff.compare(old: was, new: now, allHeaders: allHeaders)
        diff = d
        if d.fields == nil && mode == .fields { mode = .lines }
    }
}

/// Unified diff; long runs of unchanged lines fold into one row.
private struct LinesView: View {
    let lines: [ResponseDiff.Line]
    @State private var opened: Set<Int> = []

    enum Row: Identifiable {
        case line(Int, ResponseDiff.Line)
        case fold(start: Int, count: Int)
        var id: Int { switch self { case .line(let i, _): return i; case .fold(let s, _): return -s - 1 } }
    }

    private var rows: [Row] {
        let context = 3
        var keep = [Bool](repeating: false, count: lines.count)
        for (i, l) in lines.enumerated() where l.op != .same {
            for j in max(0, i - context)...min(lines.count - 1, i + context) { keep[j] = true }
        }
        var out: [Row] = []
        var i = 0
        while i < lines.count {
            if keep[i] || opened.contains(i) { out.append(.line(i, lines[i])); i += 1; continue }
            var j = i
            while j < lines.count && !keep[j] { j += 1 }
            if j - i < 6 { for k in i..<j { out.append(.line(k, lines[k])) } } else { out.append(.fold(start: i, count: j - i)) }
            i = j
        }
        return out
    }

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { r in
                    switch r {
                    case let .line(_, l): lineRow(l)
                    case let .fold(start, count):
                        Button { for k in start..<(start + count) { opened.insert(k) } } label: {
                            Text("⋯ \(count) unchanged lines").font(.system(size: 11)).foregroundStyle(Palette.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 90).padding(.vertical, 3)
                                .background(Palette.surfaceAlt)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(minWidth: 820, alignment: .leading)
        }
        .background(Palette.surface)
    }

    private func lineRow(_ l: ResponseDiff.Line) -> some View {
        HStack(spacing: 0) {
            Text(l.oldNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing)
            Text(l.newNumber.map(String.init) ?? "").frame(width: 38, alignment: .trailing)
            Text(l.op == .added ? "+" : l.op == .removed ? "−" : " ").frame(width: 18)
                .foregroundStyle(l.op == .added ? Brand.green : l.op == .removed ? Brand.red : Palette.textTertiary)
            Text(l.text.isEmpty ? " " : l.text).foregroundStyle(Palette.text).fixedSize()
                .textSelection(.enabled)
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(Palette.textTertiary)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(l.op == .added ? Brand.green.opacity(0.12) : l.op == .removed ? Brand.red.opacity(0.12) : Color.clear)
    }
}

extension ResponseView {
    /// Offer "Compare with…" in the response menu.
    func compare(_ action: @escaping () -> Void) -> ResponseView {
        var v = self
        v.onCompare = Feature.compare.isOn ? action : nil
        return v
    }
}
