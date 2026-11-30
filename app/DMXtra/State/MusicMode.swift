import Foundation
import Observation

/// Music mode: listens to the microphone and drives each fixture channel by
/// its sync setting. Owned by `AppModel`, which sends the values to the controller.
///
/// The settings in use (`config`) are saved as they change and restored on
/// launch. Named copies of them are Sync Modes.
@Observable
@MainActor
final class MusicMode {
    enum Status: Equatable {
        case off
        case starting
        case listening
        case failed(String)
    }

    /// Inputs quieter than this (on the 0…1 meter scale; 0.2 = -48 dBFS) count as silence.
    nonisolated static let defaultGate = 0.2

    static let configKey = "music.config"
    static let syncModesKey = "music.syncModes"
    static let selectedModeKey = "music.selectedSyncMode"

    // MARK: Settings

    /// BPM mode, manual tempo and every channel's sync setting.
    var config: SyncConfig {
        didSet {
            engine.config = config
            save(config, forKey: Self.configKey)
        }
    }
    /// Saved Sync Modes, in the order they were made.
    private(set) var syncModes: [SyncMode] {
        didSet { save(syncModes, forKey: Self.syncModesKey) }
    }
    /// The Sync Mode last applied or saved, if any.
    private(set) var selectedModeID: UUID? {
        didSet { defaults.set(selectedModeID?.uuidString, forKey: Self.selectedModeKey) }
    }
    /// Higher = more beats in auto BPM. See `OnsetDetector.sensitivityRange`.
    var sensitivity = OnsetDetector.defaultSensitivity {
        didSet { microphone?.update(settings: pipelineSettings) }
    }
    /// Noise gate on the meter scale, 0…1: quieter input counts as silence.
    var gate = MusicMode.defaultGate {
        didSet { microphone?.update(settings: pipelineSettings) }
    }

    /// 0…1: how strongly short spikes are smoothed out of the band levels.
    var spikeFilter = AudioPipeline.Settings().spikeFilter {
        didSet { microphone?.update(settings: pipelineSettings) }
    }

    private var pipelineSettings: AudioPipeline.Settings {
        AudioPipeline.Settings(sensitivity: sensitivity, silenceDB: Meter.decibels(fromValue: gate),
                               spikeFilter: spikeFilter)
    }

    // MARK: Live state

    private(set) var status: Status = .off
    private(set) var frame = MusicFrame()
    /// Each source's state on the latest frame.
    private(set) var levels = SourceLevels()
    /// The tempo in use: detected (0 if unknown) or manual.
    private(set) var bpm = 0.0
    /// How loud the microphone is, on the meter scale (0 = -60 dB, 1 = full scale).
    private(set) var inputMeter = 0.0
    private(set) var beatCount = 0
    /// Each color-shift fixture's show right now (color, brightness, trigger level), by fixture name.
    private(set) var colorShifts: [String: ColorShift] = [:]

    var isOn: Bool { status == .starting || status == .listening }
    var isSilent: Bool { inputMeter < gate }
    var isManualBPM: Bool { config.bpmMode == .manual }

    var selectedMode: SyncMode? { syncModes.first { $0.id == selectedModeID } }
    /// The settings differ from the selected Sync Mode.
    var hasUnsavedChanges: Bool { selectedMode.map { $0.config != config } ?? false }

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var engine: SyncEngine
    @ObservationIgnored private var tapTempo = TapTempo()
    @ObservationIgnored private var microphone: MicrophoneInput?
    /// Bumped on every start/stop, so late audio from an old run is dropped.
    @ObservationIgnored private var run = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let config = Self.load(SyncConfig.self, forKey: Self.configKey, from: defaults) ?? SyncConfig()
        let modes = Self.load([SyncMode].self, forKey: Self.syncModesKey, from: defaults) ?? []
        let selected = defaults.string(forKey: Self.selectedModeKey).flatMap(UUID.init(uuidString:))
        self.config = config
        self.syncModes = modes
        self.selectedModeID = modes.contains { $0.id == selected } ? selected : nil
        engine = SyncEngine(config: config)
    }

    // MARK: - Channel settings

    func sync(for fixture: Fixture, channel: String) -> ChannelSync {
        config.sync(fixture: fixture.name, channel: channel)
    }

    func setSync(_ sync: ChannelSync, for fixture: Fixture, channel: String) {
        config.setSync(sync, fixture: fixture.name, channel: channel)
    }

    func mode(for fixture: Fixture) -> FixtureSyncMode {
        config.mode(forFixture: fixture.name)
    }

    func setMode(_ mode: FixtureSyncMode, for fixture: Fixture) {
        config.setMode(mode, forFixture: fixture.name)
    }

    // MARK: - Color shift, per fixture

    func colorShift(for fixture: Fixture) -> ColorShiftSettings {
        config.colorShift(forFixture: fixture.name)
    }

    /// Edits one fixture's color-shift settings.
    func updateColorShift(for fixture: Fixture, _ change: (inout ColorShiftSettings) -> Void) {
        var settings = colorShift(for: fixture)
        change(&settings)
        config.setColorShift(settings, forFixture: fixture.name)
    }

    func addPaletteColor(for fixture: Fixture) {
        updateColorShift(for: fixture) { s in
            guard s.palette.count < ColorShiftSettings.maxColors else { return }
            // Start the new swatch well away from the others' hues.
            s.palette.append(DMXColor(hue: Double(s.palette.count) * 137.5))
        }
    }

    func removePaletteColor(at index: Int, for fixture: Fixture) {
        updateColorShift(for: fixture) { s in
            guard s.palette.indices.contains(index), s.palette.count > 1 else { return }
            s.palette.remove(at: index)
        }
    }

    func setPaletteColor(_ color: DMXColor, at index: Int, for fixture: Fixture) {
        updateColorShift(for: fixture) { s in
            guard s.palette.indices.contains(index) else { return }
            s.palette[index] = color
        }
    }

    func setManualBPM(_ bpm: Double) {
        config.manualBPM = min(max(bpm.rounded(), SyncConfig.bpmRange.lowerBound), SyncConfig.bpmRange.upperBound)
    }

    /// Tap tempo: sets the manual BPM from the last few taps (and switches to manual).
    func tap() {
        guard let bpm = tapTempo.tap(at: ProcessInfo.processInfo.systemUptime) else { return }
        config.bpmMode = .manual
        setManualBPM(bpm)
    }

    // MARK: - Sync Modes

    /// Saves the current settings as a new Sync Mode and selects it.
    @discardableResult
    func saveNewMode(named name: String) -> SyncMode? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let mode = SyncMode(name: name, config: config)
        syncModes.append(mode)
        selectedModeID = mode.id
        return mode
    }

    /// Overwrites the selected Sync Mode with the current settings.
    func saveChangesToSelectedMode() {
        guard let i = syncModes.firstIndex(where: { $0.id == selectedModeID }) else { return }
        syncModes[i].config = config
    }

    /// Loads a Sync Mode's settings.
    func applyMode(id: UUID) {
        guard let mode = syncModes.first(where: { $0.id == id }) else { return }
        config = mode.config
        selectedModeID = id
    }

    /// Keeps the current settings but stops tracking them against a Sync Mode.
    func deselectMode() {
        selectedModeID = nil
    }

    func renameMode(id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = syncModes.firstIndex(where: { $0.id == id }) else { return }
        syncModes[i].name = name
    }

    func deleteMode(id: UUID) {
        syncModes.removeAll { $0.id == id }
        if selectedModeID == id { selectedModeID = nil }
    }

    // MARK: - Start / stop

    func start() async {
        guard !isOn else { return }
        run += 1
        let thisRun = run
        status = .starting

        guard await MicrophoneInput.requestPermission() else {
            if thisRun == run { status = .failed(Self.permissionMessage) }
            return
        }
        guard thisRun == run else { return }  // stopped while the prompt was up

        engine.reset()
        frame = MusicFrame()
        levels = SourceLevels()
        beatCount = 0

        let microphone = MicrophoneInput()
        do {
            try microphone.start(settings: pipelineSettings) { [weak self] frame in
                Task { @MainActor in self?.receive(frame, run: thisRun) }
            }
            self.microphone = microphone
            status = .listening
        } catch {
            status = .failed("Couldn't start the microphone: \(error.localizedDescription)")
        }
    }

    func stop() {
        run += 1
        microphone?.stop()
        microphone = nil
        if isOn { status = .off }
        frame = MusicFrame()
        levels = SourceLevels()
        inputMeter = 0
        colorShifts = [:]
    }

    /// Stops and shows `message`, e.g. when the controller stops answering.
    func fail(_ message: String) {
        stop()
        status = .failed(message)
    }

    // MARK: - Audio in, values out

    private func receive(_ frame: MusicFrame, run thisRun: Int) {
        guard thisRun == run, status == .listening else { return }
        process(frame, at: ProcessInfo.processInfo.systemUptime)
    }

    /// One frame from the microphone: update the meters, step the sync engine,
    /// work out every channel's value and hand them to the model.
    func process(_ next: MusicFrame, at time: TimeInterval) {
        inputMeter = next.level
        let beat = engine.step(next, at: time)
        frame = next
        levels = engine.levels
        bpm = engine.bpm
        colorShifts = engine.colorShifts
        if beat { beatCount += 1 }
        let engine = self.engine
        model?.applyMusicLook { engine.values(for: $0) }
    }

    // MARK: - Persistence

    private func save(_ value: some Encodable, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String, from defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static var permissionMessage: String {
        #if os(macOS)
        "Microphone access is off. Allow DMXtra in System Settings › Privacy & Security › Microphone, then try again."
        #else
        "Microphone access is off. Allow it in Settings › DMXtra › Microphone, then try again."
        #endif
    }
}
