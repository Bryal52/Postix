import AppKit
import PostixCore
import SwiftUI

/// "Generate Code…": the request in another language, ready to copy (Postman's code snippets).
struct CodeSnippetSheet: View {
    let tab: RequestTab
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("codeSnippet.language") private var languageId = SnippetLanguage.javaOkHttp.rawValue
    @AppStorage("codeSnippet.fill") private var fillVariables = true
    @State private var copied = false

    static var languageForCheck: SnippetLanguage?

    private var language: SnippetLanguage { Self.languageForCheck ?? SnippetLanguage(rawValue: languageId) ?? .javaOkHttp }

    var code: String {
        let store = app.variableStore(for: tab)
        let fill: (String) -> String = fillVariables ? { store.replaceIn($0) } : { $0 }
        let token = tab.spec.auth.type == .oauth2 ? app.oauthToken(tab.spec.auth)?.accessToken : nil
        return CodeGen.code(CodeRequest(tab.spec, fill: fill, oauthToken: fillVariables ? token : nil), language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Code").font(.headline)
                Spacer()
                Toggle("Fill in variables", isOn: $fillVariables)
                    .toggleStyle(.checkbox).font(.system(size: 12))
                    .help("Put the current values of {{variables}} into the code (secrets too), or keep {{names}}")
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SnippetLanguage.allCases) { l in
                        Button { languageId = l.rawValue; copied = false } label: {
                            Text(l.title).font(.system(size: 12, weight: l == language ? .semibold : .regular))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8).padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(l == language ? Brand.accent.opacity(0.14) : .clear))
                                .foregroundStyle(l == language ? Brand.accent : Palette.text)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 170)
                CodeEditor(text: .constant(code), editable: false, language: language.highlight, lineNumbers: true)
                    .frame(minWidth: 560, minHeight: 360)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Palette.border))
            }
            HStack {
                Text(language == .jsFetch ? "Runs in a browser or Node 18+." : language == .javaHttpClient ? "java.net.http, Java 11+." : "")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Log.info("code", "Copied a \(language.rawValue) snippet")
                } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 780, height: 500)
    }
}
