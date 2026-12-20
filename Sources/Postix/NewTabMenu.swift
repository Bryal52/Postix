import PostixCore
import SwiftUI

/// What "+" offers: the kinds of request a new tab can be.
struct NewTabMenu: View {
    @EnvironmentObject var app: AppModel
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("NEW TAB").font(.system(size: 10.5, weight: .semibold)).tracking(0.4)
                .foregroundStyle(Palette.textTertiary)
                .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2)
            NewTabRow(badge: "HTTP", color: Brand.accent, title: "HTTP Request", detail: "REST, GraphQL, SOAP", shortcut: "⌘T") {
                close(); app.addTab()
            }
            if Feature.grpc.isOn {
                NewTabRow(badge: "gRPC", color: Brand.teal, title: "gRPC Request", detail: "Protobuf, streaming", shortcut: "⇧⌘G") {
                    close(); app.newGrpcTab()
                }
            }
        }
        .padding(6)
        .frame(width: 290)
    }
}

private struct NewTabRow: View {
    let badge: String
    let color: Color
    let title: String
    let detail: String
    let shortcut: String
    let action: () -> Void
    @UIState private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(badge)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .frame(width: 42, height: 22)
                    .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.13)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.text)
                    Text(detail).font(.system(size: 11)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                Text(shortcut).font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(hover ? Palette.hover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
