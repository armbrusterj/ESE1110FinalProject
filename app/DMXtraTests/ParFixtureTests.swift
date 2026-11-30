import Testing
@testable import DMXtra

/// The 7-channel RGB par: dimmer, red, green, blue, strobe, mode, speed.
struct ParFixtureTests {
    private static let channels = ["dimmer", "red", "green", "blue", "strobe", "mode", "speed"]

    private func par(_ values: [Int] = [0, 0, 0, 0, 0, 0, 0], name: String = "Par") -> Fixture {
        Fixture(id: 1, name: name, type: "par7", address: 1, channelCount: 7,
                channels: Self.channels, values: values)
    }

    @Test func modeRangesMatchTheManual() {
        func mode(_ v: Int) -> String? { ChannelRanges.range(type: "par7", channel: "mode", value: v)?.label }
        #expect(mode(0) == "RGB")
        #expect(mode(10) == "RGB")
        #expect(mode(11) == "Fixed color")
        #expect(mode(110) == "Gradient")
        #expect(mode(111) == "Pulse")
        #expect(mode(210) == "Jump")
        #expect(mode(211) == nil)  // not in the manual
        #expect(ChannelRanges.range(type: "par7", channel: "strobe", value: 7)?.label == "Off")
        #expect(ChannelRanges.range(type: "par7", channel: "strobe", value: 8)?.label == "Strobe")
    }

    @Test func presetsLandInsideTheirRange() {
        for range in ChannelRanges.ranges(type: "par7", channel: "mode")! {
            #expect(range.values.contains(range.presetValue))
        }
        #expect(ChannelRanges.ranges(type: "par7", channel: "strobe")!.first!.presetValue == 0)
    }

    @Test func otherTypesHaveNoRanges() {
        #expect(ChannelRanges.ranges(type: "rgb", channel: "red") == nil)
        #expect(ChannelRanges.ranges(type: "t", channel: "mode") == nil)
        #expect(par().directColorValues == [5: 0])
    }

    @Test func parIsAColorFixtureWithADimmer() {
        let f = par()
        #expect(f.rgbChannelIndices.map { [$0.red, $0.green, $0.blue] } == [1, 2, 3])
        #expect(f.dimmerChannelIndex == 0)
    }

    @Test func musicKeepsAParOnRGBWhileItDrivesTheColors() {
        var e = SyncEngine(config: SyncConfig(bpmMode: .manual))
        e.step(MusicFrame(bass: 1, mid: 1, high: 1), at: 0)
        let values = e.values(for: par())
        // dimmer follows the bass, colors their defaults, strobe and speed left alone, mode on RGB.
        #expect(values[0] == 255)
        #expect(values[4] == nil)
        #expect(values[5] == 0)
        #expect(values[6] == nil)
    }

    @Test func aParWithItsColorsOffKeepsItsOwnProgram() {
        var config = SyncConfig(bpmMode: .manual)
        for color in ["red", "green", "blue"] { config.setSync(.off, fixture: "Par", channel: color) }
        var e = SyncEngine(config: config)
        e.step(MusicFrame(bass: 1), at: 0)
        let values = e.values(for: par())
        #expect(values[0] == 255)   // dimmer still follows the bass
        #expect(values[5] == nil)   // mode left as set
    }

    @Test func colorShiftPutsTheParOnRGB() {
        var config = SyncConfig()
        config.setMode(.colorShift, forFixture: "Par")
        let e = SyncEngine(config: config)
        #expect(e.values(for: par())[5] == 0)
    }
}
