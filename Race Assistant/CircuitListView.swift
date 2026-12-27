import SwiftUI
import SwiftData

struct CircuitListView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Circuit.name)
    private var circuits: [Circuit]

    @Query private var stages: [Stage]
    @State private var errorMessage: String?
    @State private var showingAddCircuit = false

    @State private var search = ""
    @State private var onlyWithStages = false
    private var visible: [Circuit] {
        circuits.filter { circuit in
            (!onlyWithStages || stages.contains(where: { $0.circuit?.persistentModelID == circuit.persistentModelID })) &&
            Self.matches(circuit, query: search)
        }
    }

    static func matches(_ circuit: Circuit, query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return true }
        let fields = [circuit.name, circuit.shortName, circuit.city, circuit.country]
        return fields.contains { $0.localizedCaseInsensitiveContains(term) } ||
            circuit.configurations.contains { !$0.isArchived && $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        List {
            Toggle("Показать только автодромы с соревнованиями", isOn: $onlyWithStages)
            if circuits.isEmpty {
                ContentUnavailableView(
                    "Нет автодромов",
                    systemImage: "road.lanes",
                    description: Text("Добавь первый автодром")
                )
            } else if visible.isEmpty {
                ContentUnavailableView("Автодромы не найдены", systemImage: "magnifyingglass",
                                       description: Text("Измените запрос или отключите фильтр соревнований."))
            } else {
                ForEach(visible) { circuit in
                    NavigationLink {
                        CircuitDetailView(circuit: circuit)
                    } label: {
                    HStack(spacing: 12) {
                    CatalogLogo(data: circuit.logoData, symbol: "road.lanes").frame(width: 58, height: 42)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(circuit.name)
                            .font(.headline)
                        let upcoming = stages.filter { $0.circuit?.persistentModelID == circuit.persistentModelID && $0.endDate >= Date() }
                        if !upcoming.isEmpty {
                            Text("Ближайший этап: \(upcoming.sorted { $0.startDate < $1.startDate }.first!.name) · \(upcoming.sorted { $0.startDate < $1.startDate }.first!.startDate.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        }

                        if !circuit.city.isEmpty || !circuit.country.isEmpty {
                            Text(locationText(for: circuit))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    }
                    }
                }
                .onDelete(perform: deleteCircuits)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Трасса, конфигурация, город или страна")
        .navigationTitle("Автодромы")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddCircuit = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddCircuit) {
            AddCircuitView()
        }
        .alert("Автодром используется", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private func deleteCircuits(offsets: IndexSet) {
        for index in offsets {
            let circuit = visible[index]
            guard !stages.contains(where: { $0.circuit === circuit }) else {
                errorMessage = "Автодром привязан к этапу. Сначала измените автодром этого этапа."
                continue
            }
            modelContext.delete(circuit)
        }
    }

    private func locationText(for circuit: Circuit) -> String {
        [circuit.city, circuit.country]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}
