import SwiftUI

/// One fixture's controls on the Mode tab in manual mode: a color picker for
/// color fixtures, and a fader for every channel. A color fixture's faders are
/// folded away under the picker.
struct FixtureControlSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.self) private var environment
    let fixture: Fixture

    @State private var showingChannels = false

    var body: some View {
        Section {
            if fixture.isColorFixture {
                HStack {
                    ColorPicker("Color", selection: colorBinding, supportsOpacity: false)
                    if let preview = fixture.previewColor {
                        ColorSwatch(color: preview, size: 32)
                    }
                }
                DisclosureGroup("Channels", isExpanded: $showingChannels) {
                    faders
                }
            } else {
                faders
            }
        } header: {
            Text(fixture.name)
        }
    }

    private var faders: some View {
        ForEach(Array(fixture.channels.enumerated()), id: \.offset) { index, name in
            ChannelFader(
                name: name,
                channel: fixture.address + index,
                value: valueBinding(index: index),
                ranges: ChannelRanges.ranges(type: fixture.type, channel: name),
                onEditingChanged: { model.setEditing($0, fixtureID: fixture.id) }
            )
        }
    }

    private func valueBinding(index: Int) -> Binding<Double> {
        Binding(
            get: {
                let f = model.fixture(id: fixture.id) ?? fixture
                return Double(f.values.indices.contains(index) ? f.values[index] : 0)
            },
            set: { model.setValue(Int($0.rounded()), channel: index, fixtureID: fixture.id) }
        )
    }

    /// Two-way bridge between the color picker and the red/green/blue faders.
    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                guard let f = model.fixture(id: fixture.id), let rgb = f.rgbChannelIndices else { return .black }
                return Color(dmxRed: f.values[rgb.red], green: f.values[rgb.green], blue: f.values[rgb.blue])
            },
            set: { color in
                let c = color.dmxComponents(in: environment)
                model.setColor(red: c.red, green: c.green, blue: c.blue, fixtureID: fixture.id)
            }
        )
    }
}

struct ChannelFader: View {
    let name: String
    let channel: Int
    @Binding var value: Double
    /// Named value ranges (e.g. a mode channel's modes), shown as a menu.
    var ranges: [ChannelRange]? = nil
    let onEditingChanged: (Bool) -> Void

    private var currentRange: ChannelRange? {
        ranges?.first { $0.values.contains(Int(value)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name.capitalized)
                    .font(.body.weight(.medium))
                Text("ch \(channel)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let ranges {
                    Menu(currentRange?.label ?? "Other") {
                        ForEach(ranges, id: \.self) { range in
                            Button("\(range.label) (\(range.values.lowerBound)–\(range.values.upperBound))") {
                                value = Double(range.presetValue)
                            }
                        }
                    }
                    .fixedSize()
                }
                Text("\(Int(value))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: 0...255) {
                Text(name.capitalized)
            } onEditingChanged: { onEditingChanged($0) }
            .tint(Color.channelTint(name))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name.capitalized), channel \(channel)")
        .accessibilityValue(currentRange.map { "\(Int(value)), \($0.label)" } ?? "\(Int(value))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(255, value + 5)
            case .decrement: value = max(0, value - 5)
            @unknown default: break
            }
        }
    }
}
