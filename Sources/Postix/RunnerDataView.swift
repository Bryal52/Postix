import AppKit
import PostixCore
import SwiftUI

/// Runner → Data: pick a CSV or JSON file; its rows drive the iterations (pm.iterationData, {{column}}).
struct RunnerDataBar: View {
    @ObservedObject var state: RunnerState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Data").frame(width: 60, alignment: .leading)
                Button(state.dataFile == nil ? "Select File…" : "Change…") { pick() }
                    .disabled(state.running)
                if let f = state.dataFile {
                    Image(systemName: f.lowercased().hasSuffix(".json") ? "curlybraces" : "tablecells")
                        .foregroundStyle(Brand.teal)
                    Text(f).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text("\(state.dataRows.count) row\(state.dataRows.count == 1 ? "" : "s") · \(state.dataRows.first?.keys.count ?? 0) columns")
                        .font(.caption).foregroundStyle(.secondary)
                    if state.iterations > state.dataRows.count {
                        Text("later iterations reuse the last row").font(.caption).foregroundStyle(Brand.amber)
                    }
                    Button { state.clearData() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Palette.textTertiary).help("Run without a data file")
                        .disabled(state.running)
                } else {
                    Text("CSV or JSON: one row per iteration, used as {{column}} and pm.iterationData")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            if let e = state.dataError {
                Text(e).font(.caption).foregroundStyle(Brand.red)
            }
            if !state.dataRows.isEmpty { preview }
        }
    }

    /// The first rows, so it's clear what each iteration gets.
    private var preview: some View {
        let keys = Array((state.dataRows.first?.keys ?? []).prefix(6))
        let rows = Array(state.dataRows.prefix(3).enumerated())
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                cell("#", header: true, width: 34)
                ForEach(keys, id: \.self) { cell($0, header: true) }
            }
            .background(Palette.surfaceAlt)
            ForEach(rows, id: \.offset) { i, row in
                Divider().overlay(Palette.border)
                HStack(spacing: 0) {
                    cell("\(i + 1)", header: false, width: 34)
                    ForEach(keys, id: \.self) { k in cell(row.values[k] ?? "", header: false) }
                }
            }
            if state.dataRows.count > 3 {
                Divider().overlay(Palette.border)
                Text("… \(state.dataRows.count - 3) more").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 3)
            }
        }
        .background(Palette.surface)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border))
        .frame(maxWidth: 720, alignment: .leading)
    }

    private func cell(_ text: String, header: Bool, width: CGFloat? = nil) -> some View {
        Text(text.replacingOccurrences(of: "\n", with: "⏎"))
            .font(.system(size: 11, weight: header ? .semibold : .regular, design: header ? .default : .monospaced))
            .foregroundStyle(header ? Palette.textSecondary : Palette.text)
            .lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : width, alignment: .leading)
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.commaSeparatedText, .json]
        p.allowsMultipleSelection = false
        p.message = "A CSV (first line = column names) or a JSON array of objects"
        if p.runModal() == .OK, let url = p.url { state.loadData(url) }
    }
}
