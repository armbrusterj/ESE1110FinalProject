import SwiftUI

/// Music mode: fixtures follow the beat or the frequency bands from the microphone.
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
            .navigationDestination(for: Fixture.ID.self) { FixtureMusicView(fixtureID: $0) }
            .controllerChrome()
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.pollWhileVisible()
            }
        }
    }
}

// MARK: - Main screen

private struct MusicForm: View {
    @Environment(AppModel.self) private var model

    private enum Naming: Equatable {
        case new
        case rename(UUID)
    }

    @State private var naming: Naming?
    @State private var nameDraft = ""
    @State private var confirmingDelete = false

    private var music: MusicMode { model.music }

    var body: some View {
        Form {
            listenSection
            syncModeSection
            tempoSection
            lightsSection
            tuningSection
        }
        .formStyle(.grouped)
        .alert(naming == .new ? "Save Sync Mode" : "Rename Sync Mode",
               isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $nameDraft)
            Button("Save") { commitName() }
                .disabled(nameDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the tempo and every light's settings: its mode, channels and color shift.")
        }
        .confirmationDialog("Delete “\(music.selectedMode?.name ?? "")”?",
                            isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Sync Mode", role: .destructive) {
                if let id = music.selectedModeID { music.deleteMode(id: id) }
            }
        } message: {
            Text("The current settings stay as they are.")
        }
    }

    // MARK: Listen

    private var listenSection: some View {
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
            if music.status != .off {
                HStack(spacing: 10) {
                    statusLabel
                    Spacer()
                    BeatDot(level: music.levels.beatFade)
                    Text(music.bpm > 0 ? "\(Int(music.bpm.rounded())) BPM" : "— BPM")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: min(max(music.inputMeter, 0), 1))
                    .tint(music.isSilent ? .orange : .green)
                    .accessibilityLabel("Input level")
            }
        } footer: {
            Text("Synced lights override their faders while this is on.")
        }
    }

    @ViewBuilder private var statusLabel: some View {
        switch music.status {
        case .off:
            EmptyView()
        case .starting:
            Label("Starting…", systemImage: "hourglass").foregroundStyle(.secondary)
        case .listening:
            if music.isSilent && !music.isManualBPM {
                Label("Too quiet", systemImage: "speaker.slash").foregroundStyle(.orange)
            } else {
                Label("Listening", systemImage: "music.note").foregroundStyle(.green)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }

    // MARK: Sync Mode

    private var syncModeSection: some View {
        Section {
            LabeledContent("Sync Mode") {
                Menu {
                    Picker("Sync Mode", selection: Binding<UUID?>(
                        get: { music.selectedModeID },
                        set: { id in
                            if let id { music.applyMode(id: id) } else { music.deselectMode() }
                        }
                    )) {
                        Text("None").tag(UUID?.none)
                        ForEach(music.syncModes) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    if music.hasUnsavedChanges {
                        Button("Save Changes", systemImage: "square.and.arrow.down") {
                            music.saveChangesToSelectedMode()
                        }
                    }
                    Button("Save as New…", systemImage: "plus") {
                        nameDraft = ""
                        naming = .new
                    }
                    if let selected = music.selectedMode {
                        Button("Rename…", systemImage: "pencil") {
                            nameDraft = selected.name
                            naming = .rename(selected.id)
                        }
                        Button("Delete…", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(music.selectedMode?.name ?? "None")
                        if music.hasUnsavedChanges { Text("· edited").foregroundStyle(.orange) }
                    }
                }
                .fixedSize()
            }
        }
    }

    // MARK: Tempo

    private var tempoSection: some View {
        Section("Tempo") {
            Toggle("Manual BPM", isOn: Binding(
                get: { music.isManualBPM },
                set: { music.config.bpmMode = $0 ? .manual : .auto }
            ))
            if music.isManualBPM {
                let bpm = Binding(get: { music.config.manualBPM }, set: { music.setManualBPM($0) })
                HStack {
                    Stepper("\(Int(music.config.manualBPM)) BPM", value: bpm, in: SyncConfig.bpmRange, step: 1)
                        .monospacedDigit()
                    Button("Tap") { music.tap() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    // MARK: Lights

    private var lightsSection: some View {
        Section {
            if model.fixtures.isEmpty {
                Text("No fixtures patched.").foregroundStyle(.secondary)
            }
            ForEach(model.fixtures) { fixture in
                NavigationLink(value: fixture.id) {
                    HStack {
                        ColorSwatch(color: swatchColor(fixture), size: 22)
                        Text(fixture.name)
                        Spacer()
                        Text(music.mode(for: fixture).label)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Lights")
        } footer: {
            Text("Choose a light to set it up: Color shift (its own colors, gain and smoothness) or Channels.")
        }
    }

    // MARK: Tuning

    private var tuningSection: some View {
        Section {
            DisclosureGroup("Tuning") {
                if !music.isManualBPM {
                    Slider(value: Binding(get: { music.sensitivity }, set: { music.sensitivity = $0 }),
                           in: OnsetDetector.sensitivityRange) {
                        Text("Beat sensitivity")
                    } minimumValueLabel: {
                        Text("Fewer beats")
                    } maximumValueLabel: {
                        Text("More")
                    }
                }
                Slider(value: Binding(get: { music.spikeFilter }, set: { music.spikeFilter = $0 }), in: 0...1) {
                    Text("Spike filter")
                } minimumValueLabel: {
                    Text("Spike filter: off")
                } maximumValueLabel: {
                    Text("Strong")
                }
                Slider(value: Binding(get: { music.gate }, set: { music.gate = $0 }), in: 0...0.7) {
                    Text("Noise gate")
                } minimumValueLabel: {
                    Text("Gate: quiet")
                } maximumValueLabel: {
                    Text("Loud")
                }
                LevelRow(title: "Low", value: music.levels.low, tint: .red)
                LevelRow(title: "Mid", value: music.levels.mid, tint: .yellow)
                LevelRow(title: "High", value: music.levels.high, tint: .cyan)
            }
        } footer: {
            Text("Spike filter: raise it if short clicks or bumps still trigger lights; lower it if real hits feel late. Noise gate: with the music off, raise it until the input bar turns orange, so room noise doesn't count.")
        }
    }

    // MARK: Helpers

    private func swatchColor(_ fixture: Fixture) -> Color {
        if let color = fixture.previewColor { return color }
        return Color(white: Double(fixture.values.first ?? 0) / 255)
    }

    private func commitName() {
        switch naming {
        case .new: music.saveNewMode(named: nameDraft)
        case .rename(let id): music.renameMode(id: id, to: nameDraft)
        case nil: break
        }
        naming = nil
    }
}

// MARK: - One fixture

/// Whether a fixture follows the color shift or its own channel settings, and those settings.
private struct FixtureMusicView: View {
    @Environment(AppModel.self) private var model
    let fixtureID: Int

    var body: some View {
        let music = model.music
        if let fixture = model.fixture(id: fixtureID) {
            Form {
                Section {
                    Picker("Follows", selection: Binding(
                        get: { music.mode(for: fixture) },
                        set: { music.setMode($0, for: fixture) }
                    )) {
                        ForEach(FixtureSyncMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text(music.mode(for: fixture) == .colorShift
                         ? "This light jumps to a new color on every peak, with its own colors, gain and smoothness."
                         : "Each channel follows its own source. Flash turns it fully on for a moment on each beat, or while its band is loud; Fade follows the level.")
                }

                if music.mode(for: fixture) == .colorShift {
                    ColorShiftPanel(fixture: fixture)
                }

                if music.mode(for: fixture) == .channels {
                    Section("Channels") {
                        ForEach(fixture.channels.indices, id: \.self) { index in
                            ChannelSyncRow(fixture: fixture, index: index)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(fixture.name)
        } else {
            ContentUnavailableView("Fixture removed", systemImage: "lightbulb.slash")
        }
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
            .pickerStyle(.menu)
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

/// One light's color-shift settings: colors, gain (with its trigger meter) and smoothness.
private struct ColorShiftPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.self) private var environment
    let fixture: Fixture

    var body: some View {
        let music = model.music
        let settings = music.colorShift(for: fixture)
        let live = music.colorShifts[fixture.name]

        Section {
            Picker("Colors", selection: binding(\.order)) {
                ForEach(ColorOrder.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)

            if settings.order == .sequence {
                paletteRow(settings.palette)
            }

            if !music.isManualBPM {
                VStack(alignment: .leading, spacing: 6) {
                    Slider(value: binding(\.gain), in: ColorShiftSettings.gainRange) {
                        Text("Gain")
                    } minimumValueLabel: {
                        Text("Gain").frame(minWidth: 70, alignment: .leading)
                    } maximumValueLabel: {
                        Text(String(format: "%.1f×", settings.gain)).monospacedDigit()
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                    TriggerMeter(drive: live?.drive ?? 0)
                }
            }

            Slider(value: binding(\.smoothness), in: 0...1) {
                Text("Smoothness")
            } minimumValueLabel: {
                Text("Smoothness").frame(minWidth: 70, alignment: .leading)
            } maximumValueLabel: {
                Text("\(Int((settings.smoothness * 100).rounded()))%").monospacedDigit()
                    .frame(minWidth: 44, alignment: .trailing)
            }
        } header: {
            HStack {
                Text("Color shift")
                Spacer()
                ColorSwatch(color: preview(live), size: 16)
            }
        } footer: {
            Text(music.isManualBPM
                 ? "Each beat switches to the next color. Smoothness 0% keeps a color on until the next beat; 100% turns it off right after the beat."
                 : "When the bass, times the gain, passes the line, the light switches to the next color. Smoothness 0% keeps a color on until the next peak; 100% turns it off as soon as the peak is over.")
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ColorShiftSettings, T>) -> Binding<T> {
        let music = model.music
        let fixture = fixture
        return Binding(
            get: { music.colorShift(for: fixture)[keyPath: keyPath] },
            set: { value in music.updateColorShift(for: fixture) { $0[keyPath: keyPath] = value } }
        )
    }

    private func paletteRow(_ palette: [DMXColor]) -> some View {
        let music = model.music
        return HStack(spacing: 10) {
            ForEach(Array(palette.enumerated()), id: \.offset) { index, color in
                ColorPicker("Color \(index + 1)", selection: Binding(
                    get: { Color(dmxRed: color.red, green: color.green, blue: color.blue) },
                    set: { new in
                        let c = new.dmxComponents(in: environment)
                        music.setPaletteColor(DMXColor(red: c.red, green: c.green, blue: c.blue), at: index, for: fixture)
                    }
                ), supportsOpacity: false)
                .labelsHidden()
                .contextMenu {
                    Button("Remove", systemImage: "minus.circle", role: .destructive) {
                        music.removePaletteColor(at: index, for: fixture)
                    }
                    .disabled(palette.count <= 1)
                }
            }
            Spacer()
            Button { music.removePaletteColor(at: palette.count - 1, for: fixture) } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(palette.count <= 1)
            .accessibilityLabel("Remove the last color")
            Button { music.addPaletteColor(for: fixture) } label: {
                Image(systemName: "plus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(palette.count >= ColorShiftSettings.maxColors)
            .accessibilityLabel("Add a color")
        }
    }

    private func preview(_ shift: ColorShift?) -> Color {
        guard let shift, let c = shift.color else { return .black }
        let b = shift.brightness
        return Color(dmxRed: Int(Double(c.red) * b), green: Int(Double(c.green) * b), blue: Int(Double(c.blue) * b))
    }
}

// MARK: - Small pieces

/// Pulses with the beat.
private struct BeatDot: View {
    let level: Double

    var body: some View {
        Circle()
            .fill(.white.opacity(level))
            .overlay(Circle().strokeBorder(.secondary.opacity(0.5)))
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
    }
}

/// The color shift's scaled bass level, with a mark at the trigger threshold.
private struct TriggerMeter: View {
    let drive: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2))
                Capsule()
                    .fill(drive >= ColorShift.threshold ? Color.accentColor : .secondary)
                    .frame(width: geo.size.width * min(max(drive, 0), 1))
                Rectangle()
                    .fill(.primary)
                    .frame(width: 2)
                    .offset(x: geo.size.width * ColorShift.threshold - 1)
            }
        }
        .frame(height: 6)
        .animation(.linear(duration: 0.05), value: drive)
        .accessibilityLabel("Bass level against the trigger line")
        .accessibilityValue("\(Int((drive * 100).rounded())) percent")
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
