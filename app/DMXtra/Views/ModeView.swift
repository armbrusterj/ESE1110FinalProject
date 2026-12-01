import SwiftUI

/// The controller's light mode. Manual shows each fixture's color and
/// channels; the effects show their settings.
struct ModeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let showConnection: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if !model.connection.isConnected {
                    NotConnectedView(showConnection: showConnection)
                } else if let state = model.lightMode {
                    ModeContent(state: state)
                } else {
                    // Firmware without light modes is always manual.
                    ManualControls()
                }
            }
            .navigationTitle("Mode")
            .controllerChrome()
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.pollModeWhileVisible()
            }
        }
    }
}

/// Every fixture's color picker and faders.
private struct ManualControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.fixtures.isEmpty {
            ContentUnavailableView("No Fixtures", systemImage: "lightbulb.2")
        } else {
            Form {
                ForEach(model.fixtures) { FixtureControlSection(fixture: $0) }
            }
            .formStyle(.grouped)
        }
    }
}

private struct ModeContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.self) private var environment
    let state: ModeState

    var body: some View {
        VStack(spacing: 0) {
            Picker("Mode", selection: Binding(
                get: { state.mode },
                set: { model.updateMode(ModeUpdate(mode: $0)) }
            )) {
                ForEach(LightMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.vertical, 8)

            switch state.mode {
            case .manual:
                ManualControls()
            case .beat:
                Form {
                    MicrophoneSection(audio: state.audio)
                    beatSection
                    paletteSection
                }
                .formStyle(.grouped)
            case .gradient:
                Form {
                    gradientSection
                    paletteSection
                }
                .formStyle(.grouped)
            }
        }
    }

    // MARK: Sections

    private var beatSection: some View {
        Section("Beat") {
            LabeledSlider(
                title: "Sensitivity",
                value: Double(state.sensitivity),
                range: Double(ModeState.sensitivityRange.lowerBound)...Double(ModeState.sensitivityRange.upperBound),
                valueText: "\(state.sensitivity)"
            ) { model.updateMode(ModeUpdate(sensitivity: Int($0.rounded()))) }
            LabeledSlider(
                title: "Flash length",
                value: Double(state.decayMs),
                range: Double(ModeState.decayMsRange.lowerBound)...Double(ModeState.decayMsRange.upperBound),
                valueText: "\(state.decayMs) ms"
            ) { model.updateMode(ModeUpdate(decayMs: Int(($0 / 10).rounded()) * 10)) }
        }
    }

    private var gradientSection: some View {
        Section("Gradient") {
            LabeledSlider(
                title: "Fade time",
                value: FadeScale.position(ms: state.fadeMs),
                range: 0...1,
                valueText: FadeScale.label(ms: state.fadeMs)
            ) { model.updateMode(ModeUpdate(fadeMs: FadeScale.ms(position: $0))) }
        }
    }

    private var paletteSection: some View {
        Section {
            PaletteStrip(colors: state.colors, smooth: state.mode == .gradient)
                .frame(height: 28)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            ForEach(Array(state.colors.enumerated()), id: \.offset) { index, color in
                HStack {
                    ColorPicker("Color \(index + 1)", selection: colorBinding(index), supportsOpacity: false)
                    if state.colors.count > 1 {
                        Button(role: .destructive) {
                            var colors = state.colors
                            colors.remove(at: index)
                            model.updateMode(ModeUpdate(colors: colors))
                        } label: {
                            Label("Remove", systemImage: "minus.circle.fill")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove color \(index + 1)")
                    }
                }
            }
            Button {
                model.updateMode(ModeUpdate(colors: state.colors + [Self.nextColor(after: state.colors)]))
            } label: {
                Label("Add Color", systemImage: "plus.circle.fill")
            }
            .disabled(state.colors.count >= ModeState.maxColors)
            Toggle("Spread across lights", isOn: Binding(
                get: { state.spread },
                set: { model.updateMode(ModeUpdate(spread: $0)) }
            ))
        } header: {
            Text("Colors")
        }
    }

    private func colorBinding(_ index: Int) -> Binding<Color> {
        Binding(
            get: { model.lightMode?.colors[safe: index]?.color ?? .black },
            set: { color in
                guard var colors = model.lightMode?.colors, colors.indices.contains(index) else { return }
                colors[index] = RGBColor(color, in: environment)
                model.updateMode(ModeUpdate(colors: colors))
            }
        )
    }

    /// A color for a new palette entry: the first of a few bright ones not in use yet.
    static func nextColor(after colors: [RGBColor]) -> RGBColor {
        let choices = [
            RGBColor(red: 255, green: 0, blue: 0), RGBColor(red: 0, green: 0, blue: 255),
            RGBColor(red: 0, green: 255, blue: 0), RGBColor(red: 255, green: 0, blue: 255),
            RGBColor(red: 255, green: 160, blue: 0), RGBColor(red: 0, green: 255, blue: 255),
            RGBColor(red: 255, green: 255, blue: 0), RGBColor(red: 255, green: 255, blue: 255),
        ]
        return choices.first { !colors.contains($0) } ?? RGBColor(red: 255, green: 255, blue: 255)
    }
}

/// The controller's microphone: its level and whether beats are coming in.
private struct MicrophoneSection: View {
    let audio: ModeState.AudioStatus
    @State private var lastBeats: Int?
    @State private var flash = false

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(.secondary)
                ProgressView(value: Double(min(max(audio.level, 0), 100)), total: 100)
                    .tint(audio.level > 80 ? .orange : .accentColor)
                Text("\(audio.level)%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 40, alignment: .trailing)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Microphone level")
            .accessibilityValue("\(audio.level) percent")
            HStack {
                Circle()
                    .fill(flash ? Color.accentColor : Color.secondary.opacity(0.3))
                    .frame(width: 12, height: 12)
                    .animation(.easeOut(duration: 0.3), value: flash)
                Text(flash ? "Beat" : "Listening")
            }
            .accessibilityElement(children: .combine)
        } header: {
            Text("Microphone")
        }
        .onChange(of: audio.beats, initial: true) { _, beats in
            defer { lastBeats = beats }
            guard let lastBeats, beats > lastBeats else { return }
            flash = true
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                flash = false
            }
        }
    }
}

/// A slider with its title and current value.
private struct LabeledSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let valueText: String
    let onChange: @MainActor @Sendable (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: Binding(get: { value }, set: onChange), in: range) {
                Text(title)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(valueText)
    }
}

/// The palette as a bar: blended for a gradient, in blocks for beat sync.
struct PaletteStrip: View {
    let colors: [RGBColor]
    let smooth: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Group {
            if smooth {
                // Loop back to the first color, as the gradient does.
                shape.fill(LinearGradient(colors: (colors + colors.prefix(1)).map(\.color),
                                          startPoint: .leading, endPoint: .trailing))
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(colors.enumerated()), id: \.offset) { _, c in c.color }
                }
                .clipShape(shape)
            }
        }
        .overlay(shape.strokeBorder(.secondary.opacity(0.4), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

/// The fade-time slider is logarithmic: 0.1 s to 60 s over its length, so
/// short fades get as much room as long ones.
enum FadeScale {
    private static let lo = Double(ModeState.fadeMsRange.lowerBound)
    private static let hi = Double(ModeState.fadeMsRange.upperBound)

    static func position(ms: Int) -> Double {
        log(Double(ms) / lo) / log(hi / lo)
    }

    static func ms(position: Double) -> Int {
        let raw = lo * pow(hi / lo, min(max(position, 0), 1))
        // Round to steps that read well: 0.1 s under 10 s, whole seconds above.
        let step = raw < 10_000 ? 100.0 : 1_000.0
        return min(max(Int((raw / step).rounded() * step), ModeState.fadeMsRange.lowerBound),
                   ModeState.fadeMsRange.upperBound)
    }

    static func label(ms: Int) -> String {
        ms < 10_000 ? String(format: "%.1f s", Double(ms) / 1000) : "\(ms / 1000) s"
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
