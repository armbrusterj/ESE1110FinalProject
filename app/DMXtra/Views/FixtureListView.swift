import SwiftUI

/// The patch: every fixture, with add / edit / delete, and the universe below
/// it in manual mode.
struct FixtureListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let showConnection: () -> Void

    @State private var showingAdd = false
    @State private var editing: Fixture?

    private var canAdd: Bool { model.connection.isConnected && !model.fixtureTypes.isEmpty }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Fixtures")
                .toolbar {
                    ToolbarItem(placement: .automatic) {
                        Button { showingAdd = true } label: { Label("Add Fixture", systemImage: "plus") }
                            .disabled(!canAdd)
                    }
                }
                .controllerChrome()
                .sheet(isPresented: $showingAdd) { AddFixtureView() }
                .sheet(item: $editing) { EditFixtureView(fixture: $0) }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    await model.pollWhileVisible(includeUniverse: true)
                }
        }
    }

    @ViewBuilder private var content: some View {
        if model.fixtures.isEmpty && !model.connection.isConnected {
            NotConnectedView(showConnection: showConnection)
        } else if model.fixtures.isEmpty {
            ContentUnavailableView {
                Label("No Fixtures", systemImage: "lightbulb.2")
            } actions: {
                Button("Add Fixture") { showingAdd = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canAdd)
            }
        } else {
            List {
                Section {
                    ForEach(model.fixtures) { fixture in
                        Button { editing = fixture } label: {
                            FixtureRow(fixture: fixture, typeLabel: model.typeLabel(for: fixture))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) { delete(fixture) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .contextMenu {
                            Button { editing = fixture } label: { Label("Edit", systemImage: "pencil") }
                            Button(role: .destructive) { delete(fixture) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                    }
                }
                // Firmware without light modes is always manual.
                if model.lightMode.map({ $0.mode == .manual }) ?? true {
                    Section("Universe") {
                        UniverseGrid()
                            .padding(.vertical, 4)
                    }
                }
            }
            .refreshable {
                await model.refreshFixtures()
                await model.refreshUniverse()
            }
        }
    }

    private func delete(_ fixture: Fixture) {
        Task {
            do {
                try await model.deleteFixture(id: fixture.id)
            } catch let error as ControllerError {
                model.lastError = error
            } catch {}
        }
    }
}

struct FixtureRow: View {
    let fixture: Fixture
    let typeLabel: String

    var body: some View {
        HStack(spacing: 12) {
            if let color = fixture.previewColor {
                ColorSwatch(color: color)
            } else {
                // Keep names aligned; show intensity for non-color fixtures.
                let level = Double(fixture.values.max() ?? 0) / 255
                ColorSwatch(color: Color(white: level))
                    .opacity(fixture.values.isEmpty ? 0 : 1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(fixture.name)
                    .font(.headline)
                Text("\(typeLabel) · \(fixture.addressLabel)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
