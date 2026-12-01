import SwiftUI

/// Controller address and status.
struct ConnectView: View {
    @Environment(AppModel.self) private var model
    /// Called after a connect started here succeeds.
    let onConnected: () -> Void

    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private var draftIsValid: Bool { ControllerAddress.baseURL(from: draft) != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section("Controller address") {
                    TextField("Address", text: $draft, prompt: Text("192.168.1.50"))
                        .focused($fieldFocused)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .onSubmit(connect)
                        .submitLabel(.go)
                        .labelsHidden()
                    Button(model.connection == .connecting ? "Connecting…" : "Connect", action: connect)
                        .disabled(!draftIsValid || model.connection == .connecting)
                }

                Section {
                    statusRow
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Connection")
            .controllerChrome()
            .onAppear { draft = model.addressText }
            .onChange(of: model.addressText) { _, new in
                if !fieldFocused { draft = new }
            }
        }
    }

    @ViewBuilder private var statusRow: some View {
        switch model.connection {
        case .notConfigured:
            Label("Not connected", systemImage: "circle.dashed")
                .foregroundStyle(.secondary)
        case .connecting:
            HStack {
                ProgressView().controlSize(.small)
                Text("Connecting…")
            }
        case .connected(let info):
            Label("Connected to \(info.name)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .unreachable(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label("Can't reach controller", systemImage: "xmark.octagon.fill")
                    .foregroundStyle(.red)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button("Try Again") { Task { await model.reconnect() } }
        }
    }

    private func connect() {
        guard draftIsValid else { return }
        fieldFocused = false
        let address = draft
        Task {
            await model.connect(to: address)
            if model.connection.isConnected { onConnected() }
        }
    }
}
