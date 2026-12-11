import AppKit
import PostixCore
import SwiftUI

/// The round bug button in the window's bottom-right corner. On the first launch it pulses and shows a hint
/// until the person presses "Got it" or opens the report once.
struct BugButton: View {
    @EnvironmentObject var app: AppModel
    @AppStorage(BugButton.hintKey) private var hintSeen = false
    @State private var pulse = false
    @State private var hover = false
    static let hintKey = "bugHintSeen"

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            if !hintSeen { hint.transition(.opacity.combined(with: .move(edge: .bottom))) }
            Button { open() } label: {
                ZStack {
                    if !hintSeen {
                        ForEach(0..<2) { i in
                            Circle().stroke(Brand.accent, lineWidth: 2)
                                .scaleEffect(pulse ? 1.9 : 1)
                                .opacity(pulse ? 0 : 0.7)
                                .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false).delay(Double(i) * 0.8), value: pulse)
                        }
                    }
                    Circle().fill(hintSeen ? (hover ? Palette.hover : Palette.surface) : Brand.accent.opacity(0.14))
                    Circle().strokeBorder(hintSeen ? Palette.border : Brand.accent.opacity(0.5), lineWidth: 1)
                    Image(systemName: "ladybug")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(hintSeen && !hover ? Palette.textSecondary : Brand.accent)
                }
                .frame(width: 30, height: 30)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
            .help("Report a bug")
            .accessibilityLabel("Report a bug")
        }
        .padding(.trailing, 14).padding(.bottom, 12)
        .onAppear { if !hintSeen { DispatchQueue.main.async { pulse = true } } }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Found a bug?").font(.system(size: 13, weight: .semibold))
            Text("Press here to report it. It takes a minute.")
                .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Got it") { withAnimation(.easeOut(duration: 0.2)) { hintSeen = true } }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(.top, 4)
        }
        .padding(12)
        .frame(width: 230)
        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Brand.accent.opacity(0.7), lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            // A small pointer down to the button
            Rectangle().fill(Palette.surface)
                .frame(width: 11, height: 11)
                .overlay(alignment: .bottomTrailing) {
                    Path { p in p.move(to: CGPoint(x: 11, y: 0)); p.addLine(to: CGPoint(x: 11, y: 11)); p.addLine(to: CGPoint(x: 0, y: 11)) }
                        .stroke(Brand.accent.opacity(0.7), lineWidth: 1)
                }
                .rotationEffect(.degrees(45))
                .offset(x: -9, y: 5.5)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }

    private func open() {
        withAnimation(.easeOut(duration: 0.2)) { hintSeen = true }
        app.bugReportOpen = true
    }
}

/// What the report holds, shown before anything leaves the Mac; the issue opens in the browser for the person to submit.
struct BugReportSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var attachLog = true
    @State private var screenshot = false
    @State private var showPreview = false
    @State private var log = ""

    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    var report: BugReport.Report {
        BugReport.build(description: text, version: Self.version, system: BugReport.systemDescription, log: attachLog ? log : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "ladybug").foregroundStyle(Brand.accent)
                Text("Report a bug").font(.system(size: 15, weight: .semibold))
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("What happened?").font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .padding(6)
                    .frame(height: 110)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.border))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("I pressed Send and…").foregroundStyle(Palette.textTertiary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false)
                        }
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Attached").font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                Label("Postix \(Self.version) · \(BugReport.systemDescription)", systemImage: "checkmark")
                    .font(.system(size: 12)).labelStyle(CheckLabel())
                Toggle("Last \(BugReport.logLines) log lines (no tokens, bodies, host names or names)", isOn: $attachLog)
                Toggle("Save a screenshot of the window to Downloads, to drag into the issue", isOn: $screenshot)
            }
            .font(.system(size: 12))
            .toggleStyle(.checkbox)
            DisclosureGroup(isExpanded: $showPreview) {
                ScrollView {
                    Text(report.body).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(height: 150)
                .background(RoundedRectangle(cornerRadius: 6).fill(Palette.surfaceAlt))
            } label: {
                Text("Show what will be sent").font(.system(size: 12))
            }
            Text("The issue on GitHub is public. It opens in your browser so you can read it and press Submit yourself.")
                .font(.system(size: 11)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button { send() } label: { Label("Open on GitHub", systemImage: "arrow.up.right.square") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            Log.file?.flush()
            log = Log.file.map { BugReport.readLog($0.current) } ?? ""
        }
    }

    private func send() {
        let r = report
        if screenshot { saveScreenshot() }
        let url = BugReport.issueURL(r)
        Log.info("app", "Bug report opened on GitHub (\(r.body.count) characters, log: \(attachLog ? "yes" : "no"))")
        if !app.isPreview { NSWorkspace.shared.open(url) }
        app.lastBugReportURL = url
        dismiss()
    }

    private func saveScreenshot() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && !($0 is NSPanel) && $0.sheetParent == nil && $0.attachedSheet != nil })
                ?? NSApp.mainWindow,
              let frame = window.contentView?.superview ?? window.contentView,
              let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let url = dir.appendingPathComponent("Postix screenshot \(f.string(from: Date())).png")
        guard let png = rep.representation(using: .png, properties: [:]), (try? png.write(to: url, options: .withoutOverwriting)) != nil else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

private struct CheckLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(Brand.green).font(.system(size: 10, weight: .bold)).frame(width: 14)
            configuration.title
        }
    }
}
