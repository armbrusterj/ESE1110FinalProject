import Foundation

// Codable models that mirror embedded/API.md exactly. Field names match the
// JSON keys, so no CodingKeys are needed.

/// `GET /`
struct ControllerInfo: Codable, Equatable, Sendable {
    var name: String
    var firmware: String
    var universeSize: Int
    var maxFixtures: Int
    var fixtureCount: Int
    /// The light mode. Missing from firmware older than 0.3.0.
    var mode: LightMode? = nil
}

/// One entry of `GET /fixture-types`.
struct FixtureType: Codable, Hashable, Identifiable, Sendable {
    var type: String
    var label: String
    var channelCount: Int
    var channels: [String]

    var id: String { type }

    /// The label without a trailing channel count such as " (7 ch)", which
    /// older firmware put in the label itself.
    var displayLabel: String {
        guard let range = label.range(of: #"\s*\(\d+\s*ch\)$"#, options: .regularExpression) else { return label }
        return String(label[..<range.lowerBound])
    }

    /// "RGB Par · 7 ch", for pickers.
    var pickerLabel: String { "\(displayLabel) · \(channelCount) ch" }
}

/// One entry of `GET /fixtures`, and the body returned by the fixture endpoints.
struct Fixture: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var name: String
    var type: String
    var address: Int
    var channelCount: Int
    var channels: [String]
    var values: [Int]

    /// The DMX channels this fixture occupies, e.g. `1...3`.
    var channelRange: ClosedRange<Int> {
        address...(address + max(channelCount, 1) - 1)
    }

    /// The last DMX channel this fixture occupies.
    var endAddress: Int { channelRange.upperBound }
}

/// `GET /dmx` response and `POST /dmx` request body.
struct DmxRange: Codable, Equatable, Sendable {
    var start: Int
    var values: [Int]
}

// MARK: - Request / response bodies

/// `POST /fixtures` body.
struct NewFixture: Codable, Equatable, Sendable {
    var name: String
    var type: String
    var address: Int
}

/// `PATCH /fixtures/{id}` body. Nil properties are left out of the JSON;
/// nil entries inside `values` are sent as `null` ("leave unchanged").
struct FixtureUpdate: Codable, Equatable, Sendable {
    var name: String?
    var address: Int?
    var values: [Int?]?

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(address, forKey: .address)
        if let values {
            // Encode explicitly so nil entries become JSON null.
            var arr = c.nestedUnkeyedContainer(forKey: .values)
            for v in values {
                if let v { try arr.encode(v) } else { try arr.encodeNil() }
            }
        }
    }
}

// MARK: - Light modes

/// The controller's light mode: one for the whole controller.
enum LightMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Fixtures show their channel values.
    case manual
    /// Fixtures flash on each beat the controller's microphone hears.
    case beat
    /// Fixtures fade smoothly through the palette.
    case gradient

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: "Manual"
        case .beat: "Beat Sync"
        case .gradient: "Gradient"
        }
    }
}

/// A palette color. On the wire it's `[red, green, blue]`, each 0–255.
struct RGBColor: Codable, Hashable, Sendable {
    var red: Int
    var green: Int
    var blue: Int

    init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        red = try c.decode(Int.self)
        green = try c.decode(Int.self)
        blue = try c.decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(red)
        try c.encode(green)
        try c.encode(blue)
    }
}

/// `GET /mode`, and the `PATCH /mode` response.
struct ModeState: Codable, Equatable, Sendable {
    var mode: LightMode
    /// The palette for beat and gradient.
    var colors: [RGBColor]
    /// Space fixtures evenly around the palette instead of all showing the same color.
    var spread: Bool
    /// Gradient: milliseconds to fade from one color to the next.
    var fadeMs: Int
    /// Beat: 0–100, higher hears more beats.
    var sensitivity: Int
    /// Beat: milliseconds each flash takes to fade to dark.
    var decayMs: Int
    /// Read-only: the controller's microphone.
    var audio: AudioStatus

    struct AudioStatus: Codable, Equatable, Sendable {
        /// 0–100, 0 unless the mode is beat.
        var level: Int
        /// Beats heard since the controller started.
        var beats: Int
    }

    static let maxColors = 8
    static let fadeMsRange = 100...60_000
    static let sensitivityRange = 0...100
    static let decayMsRange = 50...2_000

    /// This state with `update`'s fields applied, as the controller would apply them.
    func applying(_ update: ModeUpdate) -> ModeState {
        var next = self
        if let v = update.mode { next.mode = v }
        if let v = update.colors { next.colors = v }
        if let v = update.spread { next.spread = v }
        if let v = update.fadeMs { next.fadeMs = v }
        if let v = update.sensitivity { next.sensitivity = v }
        if let v = update.decayMs { next.decayMs = v }
        return next
    }
}

/// `PATCH /mode` body. Nil properties are left out of the JSON.
struct ModeUpdate: Codable, Equatable, Sendable {
    var mode: LightMode?
    var colors: [RGBColor]?
    var spread: Bool?
    var fadeMs: Int?
    var sensitivity: Int?
    var decayMs: Int?

    /// This update with `newer`'s fields on top, so two quick changes go out as one.
    func merged(with newer: ModeUpdate) -> ModeUpdate {
        ModeUpdate(
            mode: newer.mode ?? mode,
            colors: newer.colors ?? colors,
            spread: newer.spread ?? spread,
            fadeMs: newer.fadeMs ?? fadeMs,
            sensitivity: newer.sensitivity ?? sensitivity,
            decayMs: newer.decayMs ?? decayMs
        )
    }
}

/// `POST /dmx` response: `{"start":1,"count":3}`.
struct DmxWriteResult: Codable, Equatable, Sendable {
    var start: Int
    var count: Int
}

/// Every 4xx/5xx body: `{"error":"..."}`.
struct ServerErrorBody: Codable, Equatable, Sendable {
    var error: String
}
