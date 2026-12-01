import SwiftUI

enum AppTab: Hashable {
    case connection, fixtures, mode
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: AppTab = .connection

    var body: some View {
        TabView(selection: $tab) {
            ConnectView(onConnected: { tab = .fixtures })
                .tabItem { Label("Connection", systemImage: "antenna.radiowaves.left.and.right") }
                .tag(AppTab.connection)
            FixtureListView(showConnection: { tab = .connection })
                .tabItem { Label("Fixtures", systemImage: "lightbulb.2") }
                .tag(AppTab.fixtures)
            ModeView(showConnection: { tab = .connection })
                .tabItem { Label("Mode", systemImage: "wand.and.stars") }
                .tag(AppTab.mode)
        }
        .controllerErrorAlert(model)
        .task {
            #if DEBUG
            // Debug builds: `-DMXtraTab connection|fixtures|mode` opens on that tab (for screenshots).
            switch UserDefaults.standard.string(forKey: "DMXtraTab") {
            case "connection": tab = .connection
            case "fixtures": tab = .fixtures
            case "mode": tab = .mode
            default: break
            }
            #endif
            guard !model.addressText.isEmpty else { return }
            await model.connectToSavedAddress()
            if model.connection.isConnected, tab == .connection,
               UserDefaults.standard.string(forKey: "DMXtraTab") == nil {
                tab = .fixtures
            }
        }
    }
}

/// Shown in place of a screen's content when there's no controller to talk to.
struct NotConnectedView: View {
    @Environment(AppModel.self) private var model
    let showConnection: () -> Void

    var body: some View {
        ContentUnavailableView {
            switch model.connection {
            case .connecting:
                Label("Connecting…", systemImage: "antenna.radiowaves.left.and.right")
            case .unreachable:
                Label("Can't Reach Controller", systemImage: "wifi.exclamationmark")
            default:
                Label("Not Connected", systemImage: "antenna.radiowaves.left.and.right.slash")
            }
        } actions: {
            if case .unreachable = model.connection {
                Button("Try Again") { Task { await model.reconnect() } }
                    .buttonStyle(.borderedProminent)
            }
            if model.connection != .connecting {
                Button("Go to Connection", action: showConnection)
            }
        }
    }
}
