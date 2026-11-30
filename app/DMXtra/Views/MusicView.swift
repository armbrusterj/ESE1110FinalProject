import SwiftUI

/// Music mode: each channel follows the beat or a frequency band from the microphone.
struct MusicView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let showController: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if model.connection.isConnected {
                    MusicForm()
                } else {
                    NotConnectedView(showController: showController)
                }
            }
            .navigationTitle("Music")
            .controllerChrome()
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.pollWhileVisible()
            }
        }
    }
}

private struct MusicForm: View {
    @Environment(AppModel.self) private var model

    private enum Naming: Equatable {
        case new
        case rename(UUID)
    }

    @State private var naming: Naming?
    @State private var nameDraft = ""
    @State private var confirmingDelete = false

    var body: some View {
        @Bindable var music = model.music

        Form {
            listenSection(music)
            syncModeSection(music)
            tempoSection(music)
            hearsSection(music)

            if model.fixtures.isEmpty {
                Section("Channels") {
                    Text("No fixtures patched.").foregroundStyle(.secondary)
                }
            }
            ForEach(model.fixtures) { fixture in
                Section {
                    ForEach(fixture.channels.indices, id: \.self) { index in
                        ChannelSyncRow(fixture: fixture, index: index)
                    }
                } header: {
                    HStack {
                        Text(fixture.name)
                        Spacer()
                        Text(fixture.channelsDescription)
                    }
                }
            }

            Section {
                Slider(value: $music.gate, in: 0...0.7) {
                    Text("Ignore sounds below")
                } minimumValueLabel: {
                    Text("Quiet")
                } maximumValueLabel: {
                    Text("Loud")
                }
            } header: {
                Text("Noise gate")
            } footer: {
                Text("With the music off, set this just above where the Input bar sits so room noise doesn't count.")
            }
        }
        .formStyle(.grouped)
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("Save") { commitName() }
                .disabled(nameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A Sync Mode saves the BPM mode, the manual BPM and every channel's setting.")
        }
        .confirmationDialog(
            "Delete “\(music.selectedMode?.name ?? "")”?",
            isPresented: $confirmingDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Sync Mode", role: .destructive) {
                if let id = music.selectedModeID { music.deleteMode(id: id) }
            }
        } message: {
            Text("The current settings stay as they are.")
        }
    }

    // MARK: - Sections

    private func listenSection(_ music: MusicMode) -> some View {
        Section {
            Toggle(isOn: Binding(
                get: { music.isOn },
                set: { on in
                    if on {
                        Task { await music.start() }
                    } else {
                        music.stop()
                    }
                }
            )) {
                Label("Listen to the microphone", systemImage: "waveform")
            }
            statusRow(music)
        } footer: {
            Text("While this is on, synced channels follow the music and override their faders. Channels set to Off keep their fader values.")
        }
    }

    private func syncModeSection(_ music: MusicMode) -> some View {
        Section {
            Picker("Sync Mode", selection: Binding<UUID?>(
                get: { music.selectedModeID },
                set: { id in
                    if let id {
                        music.applyMode(id: id)
                    } else {
                        music.deselectMode()
                    }
                }
            )) {
                Text("None").tag(UUID?.none)
                ForEach(music.syncModes) { mode in
                    Text(mode.name).tag(Optional(mode.id))
                }
            }

            if let selected = music.selectedMode, music.hasUnsavedChanges {
                Button("Save Changes to “\(selected.name)”") { music.saveChangesToSelectedMode() }
            }
            Button("Save as New Sync Mode…") {
                nameDraft = ""
                naming = .new
            }
            if let selected = music.selectedMode {
                Button("Rename “\(selected.name)”…") {
                    nameDraft = selected.name
                    naming = .rename(selected.id)
                }
                Button("Delete “\(selected.name)”…", role: .destructive) { confirmingDelete = true }
            }
        } header: {
            Text("Sync Mode")
        } footer: {
            if music.hasUnsavedChanges {
                Text("Edited since it was loaded. Save the changes to keep them in this Sync Mode.")
            } else if music.syncModes.isEmpty {
                Text("Set up the tempo and channels below, then save them as a Sync Mode to switch back to later.")
            } else {
                Text("Choosing a Sync Mode loads its tempo and channel settings.")
            }
        }
    }

    private func tempoSection(_ music: MusicMode) -> some View {
        Section {
            Toggle("Manual BPM", isOn: Binding(
                get: { music.isManualBPM },
                set: { music.config.bpmMode = $0 ? .manual : .auto }
            ))

            if music.isManualBPM {
                let bpm = Binding(get: { music.config.manualBPM }, set: { music.setManualBPM($0) })
                LabeledContent("BPM") {
                    HStack {
                        Slider(value: bpm, in: SyncConfig.bpmRange, step: 1)
                            .frame(maxWidth: 200)
                        Text("\(Int(music.config.manualBPM))")
                            .monospacedDigit()
                            .frame(minWidth: 32, alignment: .trailing)
                        Stepper("BPM", value: bpm, in: SyncConfig.bpmRange, step: 1)
                            .labelsHidden()
                    }
                }
                HStack {
                    Text("Tap along to set the tempo")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Tap") { music.tap() }
                        .buttonStyle(.bordered)
                }
            } else {
                Slider(value: Binding(get: { music.sensitivity }, set: { music.sensitivity = $0 }),
                       in: OnsetDetector.sensitivityRange) {
                    Text("Beat sensitivity")
                } minimumValueLabel: {
                    Text("Fewer")
                } maximumValueLabel: {
                    Text("More")
                }
            }

            LabeledContent(music.isManualBPM ? "Beat" : "Detected") {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.white.opacity(music.levels.beatFade))
                        .overlay(Circle().strokeBorder(.secondary.opacity(0.5)))
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                    Text(music.bpm > 0 ? "\(Int(music.bpm.rounded())) BPM" : "—")
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Tempo")
        } footer: {
            Text(music.isManualBPM
                 ? "Manual: the BPM source beats steadily at this tempo, whatever the microphone hears."
                 : "Auto: beats are bass hits picked out of the microphone. Raise the sensitivity if hits are missed, lower it if every sound counts.")
        }
    }

    private func hearsSection(_ music: MusicMode) -> some View {
        Section {
            LevelRow(title: "Input", value: music.inputMeter, tint: music.isSilent ? .orange : .green)
            LevelRow(title: "Low", value: music.levels.low, tint: .red)
            LevelRow(title: "Mid", value: music.levels.mid, tint: .yellow)
            LevelRow(title: "High", value: music.levels.high, tint: .cyan)
        } header: {
            Text("What it hears")
        } footer: {
            Text("Flash turns a channel fully on for a moment on each beat, or while its band is loud. Fade follows the band's level, or ramps down from each beat to the next.")
        }
    }

    @ViewBuilder
    private func statusRow(_ music: MusicMode) -> some View {
        switch music.status {
        case .off:
            Text("Off").foregroundStyle(.secondary)
        case .starting:
            HStack {
                ProgressView().controlSize(.small)
                Text("Starting the microphone…")
            }
        case .listening:
            if music.isSilent && !music.isManualBPM {
                Label("Listening, but it's too quiet to follow", systemImage: "speaker.slash")
                    .foregroundStyle(.orange)
            } else {
                Label("Listening", systemImage: "music.note")
                    .foregroundStyle(.green)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }

    // MARK: - Naming

    private var namingTitle: String {
        naming == .new ? "Save Sync Mode" : "Rename Sync Mode"
    }

    private func commitName() {
        let music = model.music
        switch naming {
        case .new: music.saveNewMode(named: nameDraft)
        case .rename(let id): music.renameMode(id: id, to: nameDraft)
        case nil: break
        }
        naming = nil
    }
}

/// One channel: its sync style and source, and the value it's putting out.
private struct ChannelSyncRow: View {
    @Environment(AppModel.self) private var model
    let fixture: Fixture
    let index: Int

    var body: some View {
        let music = model.music
        let channel = fixture.channels[index]
        let sync = music.sync(for: fixture, channel: channel)
        let value = fixture.values.indices.contains(index) ? fixture.values[index] : 0

        HStack(spacing: 10) {
            Circle()
                .fill(Color.channelTint(channel))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Text(channel.capitalized)
            Spacer(minLength: 8)
            Picker("Sync", selection: Binding(
                get: { sync.style },
                set: { music.setSync(ChannelSync(style: $0, source: sync.source), for: fixture, channel: channel) }
            )) {
                ForEach(SyncStyle.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Picker("Source", selection: Binding(
                get: { sync.source },
                set: { music.setSync(ChannelSync(style: sync.style, source: $0), for: fixture, channel: channel) }
            )) {
                ForEach(SyncSource.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .disabled(sync.style == .off)
            .opacity(sync.style == .off ? 0.4 : 1)
            Text("\(value)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 30, alignment: .trailing)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(fixture.name) \(channel)")
    }
}

/// A labelled 0…1 bar.
private struct LevelRow: View {
    let title: String
    let value: Double
    let tint: Color

    var body: some View {
        LabeledContent(title) {
            ProgressView(value: min(max(value, 0), 1))
                .tint(tint)
                .frame(maxWidth: 220)
                .animation(.linear(duration: 0.05), value: value)
        }
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
    }
}
