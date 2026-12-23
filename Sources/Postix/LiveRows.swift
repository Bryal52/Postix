import SwiftUI

/// Rows of a table whose unchanged rows aren't rebuilt (`.equatable()`). Such a row keeps the binding it was built with,
/// and writing through an old one put back the old table: edits of other rows were lost, deleted rows came back.
/// So rows go through this box: it always has the table's newest binding, and a row is found by its id, not its place.
@MainActor final class LiveRows<Row: Identifiable> {
    var rows: Binding<[Row]> = .constant([])

    func binding(_ row: Row) -> Binding<Row> {
        Binding(
            get: { self.rows.wrappedValue.first { $0.id == row.id } ?? row },
            set: { new in
                guard let i = self.rows.wrappedValue.firstIndex(where: { $0.id == row.id }) else { return }
                self.rows.wrappedValue[i] = new
            })
    }
}
