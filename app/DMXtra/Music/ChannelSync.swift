import Foundation

/// Where the beat comes from.
enum BPMMode: String, Codable, Sendable {
    /// Beats detected in the microphone's bass.
    case auto
    /// A steady metronome at `SyncConfig.manualBPM`.
    case manual
}

/// How a channel follows its source.
enum SyncStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Not synced: the channel keeps its fader value.
    case off
    /// All or nothing: 255 while the source is "on", 0 otherwise.
    case flash
    /// Analog: the channel follows the source's level, 0–255.
    case fade

    var id: Self { self }

    var label: String {
        switch self {
        case .off: "Off"
        case .flash: "Flash"
        case .fade: "Fade"
        }
    }
}

/// The signal a channel follows.
enum SyncSource: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The beat (auto-detected or manual).
    case bpm
    /// Bass, 40–160 Hz.
    case low
    /// Mids, 160–1200 Hz.
    case mid
    /// Highs, 1.2–6 kHz.
    case high

    var id: Self { self }

    var label: String {
        switch self {
        case .bpm: "BPM"
        case .low: "Low"
        case .mid: "Mid"
        case .high: "High"
        }
    }
}

/// One channel's setting.
struct ChannelSync: Codable, Hashable, Sendable {
    var style: SyncStyle
    var source: SyncSource

    static let off = ChannelSync(style: .off, source: .bpm)

    /// What a channel does until someone sets it, by channel name.
    static func defaultSync(forChannel name: String) -> ChannelSync {
        switch name.lowercased() {
        case "red": ChannelSync(style: .flash, source: .bpm)
        case "green": ChannelSync(style: .fade, source: .mid)
        case "blue": ChannelSync(style: .fade, source: .high)
        case "intensity", "dimmer", "master": ChannelSync(style: .fade, source: .low)
        default: .off
        }
    }
}

/// A fixture's channel, by name rather than id: the controller renumbers
/// fixtures when it reboots, but names stay the same.
struct ChannelKey: Hashable, Codable, Sendable {
    var fixture: String
    var channel: String
}

// MARK: - Color shift

/// How a whole fixture follows the music.
enum FixtureSyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Each channel follows its own `ChannelSync`.
    case channels
    /// The fixture shows the color-shift show: a new color on every peak.
    case colorShift

    var id: Self { self }

    var label: String {
        switch self {
        case .channels: "Channels"
        case .colorShift: "Color shift"
        }
    }
}

/// A color as 0–255 channel values.
struct DMXColor: Codable, Hashable, Sendable {
    var red: Int
    var green: Int
    var blue: Int

    static let red = DMXColor(red: 255, green: 0, blue: 0)
    static let blue = DMXColor(red: 0, green: 0, blue: 255)
    static let magenta = DMXColor(red: 255, green: 0, blue: 255)
    static let amber = DMXColor(red: 255, green: 120, blue: 0)
    static let black = DMXColor(red: 0, green: 0, blue: 0)

    /// A fully saturated color from a hue in degrees (wraps).
    init(hue: Double) {
        var h = hue.truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        let sector = h / 60
        let i = Int(sector)
        let rising = sector - Double(i)
        let falling = 1 - rising
        let (r, g, b): (Double, Double, Double)
        switch i {
        case 0: (r, g, b) = (1, rising, 0)
        case 1: (r, g, b) = (falling, 1, 0)
        case 2: (r, g, b) = (0, 1, rising)
        case 3: (r, g, b) = (0, falling, 1)
        case 4: (r, g, b) = (rising, 0, 1)
        default: (r, g, b) = (1, 0, falling)
        }
        self.init(red: dmxByte(r), green: dmxByte(g), blue: dmxByte(b))
    }

    init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// Where the color shift's next color comes from.
enum ColorOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The palette, one color after another.
    case sequence
    /// A new random color each time.
    case random

    var id: Self { self }

    var label: String {
        switch self {
        case .sequence: "Palette"
        case .random: "Random"
        }
    }
}

/// Settings for the color-shift show.
struct ColorShiftSettings: Codable, Equatable, Sendable {
    static let maxColors = 8
    static let gainRange: ClosedRange<Double> = 0.5...3

    /// Played in order when `order` is `.sequence`.
    var palette: [DMXColor] = [.red, .blue, .magenta, .amber]
    var order: ColorOrder = .sequence
    /// Multiplies the bass level before it's compared with the trigger threshold.
    var gain = 1.0
    /// 0…1. 0: a color stays on until the next peak. 1: it goes dark as soon
    /// as the peak is over. In between it holds, then fades, both shorter as
    /// this rises.
    var smoothness = 0.5
}

// MARK: - Config

/// Everything a Sync Mode saves.
struct SyncConfig: Codable, Equatable, Sendable {
    static let bpmRange: ClosedRange<Double> = 40...240

    var bpmMode: BPMMode = .auto
    var manualBPM: Double = 120
    /// Only channels that differ from `ChannelSync.defaultSync(forChannel:)`.
    var channels: [ChannelKey: ChannelSync] = [:]
    /// By fixture name; only fixtures that aren't on `.channels`.
    var fixtureModes: [String: FixtureSyncMode] = [:]
    /// Each fixture's color-shift settings, by fixture name; only ones that
    /// differ from the defaults.
    var colorShifts: [String: ColorShiftSettings] = [:]

    init(
        bpmMode: BPMMode = .auto,
        manualBPM: Double = 120,
        channels: [ChannelKey: ChannelSync] = [:],
        fixtureModes: [String: FixtureSyncMode] = [:],
        colorShifts: [String: ColorShiftSettings] = [:]
    ) {
        self.bpmMode = bpmMode
        self.manualBPM = manualBPM
        self.channels = channels
        self.fixtureModes = fixtureModes
        self.colorShifts = colorShifts
    }

    // Settings saved before a field existed still load; the field gets its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = SyncConfig()
        bpmMode = try c.decodeIfPresent(BPMMode.self, forKey: .bpmMode) ?? defaults.bpmMode
        manualBPM = try c.decodeIfPresent(Double.self, forKey: .manualBPM) ?? defaults.manualBPM
        channels = try c.decodeIfPresent([ChannelKey: ChannelSync].self, forKey: .channels) ?? [:]
        fixtureModes = try c.decodeIfPresent([String: FixtureSyncMode].self, forKey: .fixtureModes) ?? [:]
        colorShifts = try c.decodeIfPresent([String: ColorShiftSettings].self, forKey: .colorShifts) ?? [:]
    }

    func mode(forFixture name: String) -> FixtureSyncMode {
        fixtureModes[name] ?? .channels
    }

    mutating func setMode(_ mode: FixtureSyncMode, forFixture name: String) {
        fixtureModes[name] = mode == .channels ? nil : mode
    }

    func colorShift(forFixture name: String) -> ColorShiftSettings {
        colorShifts[name] ?? ColorShiftSettings()
    }

    mutating func setColorShift(_ settings: ColorShiftSettings, forFixture name: String) {
        colorShifts[name] = settings == ColorShiftSettings() ? nil : settings
    }

    func sync(fixture: String, channel: String) -> ChannelSync {
        channels[ChannelKey(fixture: fixture, channel: channel)] ?? .defaultSync(forChannel: channel)
    }

    mutating func setSync(_ sync: ChannelSync, fixture: String, channel: String) {
        let key = ChannelKey(fixture: fixture, channel: channel)
        // Store only real changes, so "the same as the default" compares equal.
        channels[key] = sync == .defaultSync(forChannel: channel) ? nil : sync
    }
}

/// A named, saved set of sync settings.
struct SyncMode: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var config: SyncConfig
}
