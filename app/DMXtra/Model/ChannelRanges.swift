import Foundation

/// A named span of a channel's values, e.g. a mode channel's "Gradient" (61–110).
struct ChannelRange: Hashable, Sendable {
    let label: String
    let values: ClosedRange<Int>

    /// The value to send to pick this range: 0 for a range starting at 0,
    /// otherwise the middle, which every fixture reads the same way.
    var presetValue: Int {
        values.lowerBound == 0 ? 0 : (values.lowerBound + values.upperBound) / 2
    }
}

/// What the values of some channels mean on fixture types the app knows,
/// for menus and labels. Types it doesn't know get plain faders.
enum ChannelRanges {
    /// The named ranges of `channel` on `type`, or nil if it's just a 0–255 level.
    static func ranges(type: String, channel: String) -> [ChannelRange]? {
        switch (type, channel.lowercased()) {
        case ("par7", "strobe"):
            [ChannelRange(label: "Off", values: 0...7),
             ChannelRange(label: "Strobe", values: 8...255)]
        case ("par7", "mode"):
            [ChannelRange(label: "RGB", values: 0...10),
             ChannelRange(label: "Fixed color", values: 11...60),
             ChannelRange(label: "Gradient", values: 61...110),
             ChannelRange(label: "Pulse", values: 111...160),
             ChannelRange(label: "Jump", values: 161...210)]
        default:
            nil
        }
    }

    /// The range `value` falls in, if the channel has named ranges.
    static func range(type: String, channel: String, value: Int) -> ChannelRange? {
        ranges(type: type, channel: channel)?.first { $0.values.contains(value) }
    }

    /// The value that hands a channel's fixture over to its red, green and blue
    /// channels (e.g. a par's mode channel to RGB), if it has one.
    static func directColorValue(type: String, channel: String) -> Int? {
        switch (type, channel.lowercased()) {
        case ("par7", "mode"): 0
        default: nil
        }
    }
}

extension Fixture {
    /// Index of the master dimmer channel, if the fixture has one.
    var dimmerChannelIndex: Int? {
        channels.firstIndex { ["intensity", "dimmer", "master"].contains($0.lowercased()) }
    }

    /// Channel values that put the fixture under direct red/green/blue control,
    /// by channel index (e.g. a par's mode channel set to RGB).
    var directColorValues: [Int: Int] {
        var result: [Int: Int] = [:]
        for (i, name) in channels.enumerated() {
            if let v = ChannelRanges.directColorValue(type: type, channel: name) { result[i] = v }
        }
        return result
    }
}
