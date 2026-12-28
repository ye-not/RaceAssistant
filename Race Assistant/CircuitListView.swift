import SwiftUI
import SwiftData

struct CircuitListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Circuit.name) private var circuits: [Circuit]
    @Query private var stages: [Stage]
    @Query private var events: [ScheduleEvent]
    var management = false
    @State private var errorMessage: String?
    @State private var adding = false
    @State private var selected: Circuit?
    @State private var pending: Circuit?

    static func matches(_ circuit: Circuit, query: String) -> Bool {
        ExplorerSearch.matches(ExplorerSearch.fields(circuit), term: ExplorerSearch.key(query))
    }

    var body: some View {
        TimelineView(.everyMinute) { clock in
            ExplorerList(series: false, items: ExplorerItem.tracks(circuits, stages: stages, now: clock.date),
                         remove: management ? { pending = $0 } : nil) { object in
                if case .track(let circuit) = object, selected == nil { selected = circuit }
            }
        }
        .navigationTitle("Автодромы")
        .navigationDestination(item: $selected) { CircuitDetailView(circuit: $0) }
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .sheet(isPresented: $adding) { AddCircuitView() }
        .alert("Удалить автодром со всеми конфигурациями?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { circuit in
            Button("Отмена", role: .cancel) {}
            Button("Удалить", role: .destructive) { delete(circuit) }
        } message: { Text($0.name) }
        .alert("Не удалось удалить автодром", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK") {} } message: { Text(errorMessage ?? "") }
    }

    private func delete(_ circuit: Circuit) {
        guard !stages.contains(where: { $0.circuit === circuit || $0.circuitConfiguration?.circuit === circuit }),
              !events.contains(where: { $0.circuitConfiguration?.circuit === circuit }) else {
            errorMessage = "Автодром или его конфигурация используются в расписании."
            return
        }
        do {
            try context.save()
            context.delete(circuit)
            do { try context.save() } catch { context.rollback(); throw error }
        } catch { errorMessage = error.localizedDescription }
    }
}
