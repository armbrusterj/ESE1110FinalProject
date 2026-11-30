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

/// Everything a Sync Mode saves.
struct SyncConfig: Codable, Equatable, Sendable {
    static let bpmRange: ClosedRange<Double> = 40...240

    var bpmMode: BPMMode = .auto
    var manualBPM: Double = 120
    /// Only channels that differ from `ChannelSync.defaultSync(forChannel:)`.
    var channels: [ChannelKey: ChannelSync] = [:]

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
