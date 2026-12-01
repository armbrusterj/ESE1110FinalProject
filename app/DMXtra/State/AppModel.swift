// xcode: set sdk=iOS

import Foundation
import Observation

enum ConnectionState: Equatable {
    case notConfigured
    case connecting
    case connected(ControllerInfo)
    case unreachable(String)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

/// All app state, shared by every screen.
@Observable
@MainActor
final class AppModel {
    static let addressDefaultsKey = "controllerAddress"
    /// How long poll results are ignored for a fixture after its last local edit.
    static let pollHoldAfterEdit: TimeInterval = 1.5
    static let pollInterval: Duration = .seconds(2)

    // MARK: Published state

    private(set) var addressText: String
    private(set) var connection: ConnectionState = .notConfigured
    private(set) var fixtureTypes: [FixtureType] = []
    private(set) var fixtures: [Fixture] = []
    /// Universe values, index 0 = DMX channel 1.
    private(set) var universe: [Int] = Array(repeating: 0, count: PatchMath.defaultUniverseSize)
    /// The last error from a fixture/channel update, for the UI to show.
    var lastError: ControllerError?
    /// The controller's light mode and its settings. Nil until read, or if the
    /// controller's firmware predates modes.
    private(set) var lightMode: ModeState?

    var info: ControllerInfo? {
        if case .connected(let info) = connection { return info }
        return nil
    }

    var universeSize: Int { info?.universeSize ?? PatchMath.defaultUniverseSize }

    // MARK: Private state

    @ObservationIgnored private var client: ControllerClient?
    @ObservationIgnored private var lastInfo: ControllerInfo?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private lazy var throttle = FixtureUpdateThrottle { [weak self] id, values in
        await self?.sendValues(fixtureID: id, values: values)
    }
    /// Fixtures with a control currently held down.
    @ObservationIgnored private var activeEdits: Set<Int> = []
    /// Last local edit time per fixture (system uptime).
    @ObservationIgnored private var lastEdit: [Int: TimeInterval] = [:]
    /// Bumped on every connect, so stale responses from an old address are dropped.
    @ObservationIgnored private var generation = 0
    /// Mode changes waiting to be sent, merged so the newest value of each field wins.
    @ObservationIgnored private var pendingModeUpdate: ModeUpdate?
    /// Sends `pendingModeUpdate` one request at a time; nil when idle.
    @ObservationIgnored private var modeSender: Task<Void, Never>?
    @ObservationIgnored private var lastModeEdit: TimeInterval?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.addressText = defaults.string(forKey: Self.addressDefaultsKey) ?? ""
    }

    // MARK: - Connection

    /// Connect to the saved address, if there is one.
    func connectToSavedAddress() async {
        guard !addressText.isEmpty, client == nil else { return }
        await connect(to: addressText)
    }

    /// Save `text` as the controller address and connect to it.
    func connect(to text: String) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        addressText = text
        defaults.set(text, forKey: Self.addressDefaultsKey)
        generation += 1
        let gen = generation

        guard let url = ControllerAddress.baseURL(from: text) else {
            client = nil
            connection = text.isEmpty ? .notConfigured : .unreachable(ControllerError.invalidAddress(text).localizedDescription)
            return
        }

        let client = ControllerClient(baseURL: url)
        self.client = client
        fixtures = []
        fixtureTypes = []
        lightMode = nil
        pendingModeUpdate = nil
        modeSender = nil  // a send to the old address stops by itself (generation)
        universe = Array(repeating: 0, count: PatchMath.defaultUniverseSize)
        connection = .connecting

        do {
            let info = try await client.info()
            let types = try await client.fixtureTypes()
            let fixtures = try await client.fixtures()
            // Firmware before 0.3.0 has no /mode: connect anyway, without modes.
            let mode = try? await client.mode()
            guard gen == generation else { return }
            lightMode = mode
            lastInfo = info
            fixtureTypes = types
            universe = Array(repeating: 0, count: info.universeSize)
            applyPolled(fixtures)
            connection = .connected(info)
            await refreshUniverse()
        } catch {
            guard gen == generation else { return }
            connection = .unreachable(ControllerError.from(error).localizedDescription)
        }
    }

    /// Retry the current address.
    func reconnect() async {
        await connect(to: addressText)
    }

    // MARK: - Refreshing

    /// `GET /fixtures`. Also keeps the connection status honest.
    func refreshFixtures() async {
        // connect() is already fetching everything.
        guard let client, connection != .connecting else { return }
        let gen = generation
        do {
            let list = try await client.fixtures()
            guard gen == generation else { return }
            // Pick up fixture types and info if the first connect failed.
            if fixtureTypes.isEmpty || !connection.isConnected {
                let info = try await client.info()
                let types = try await client.fixtureTypes()
                guard gen == generation else { return }
                lastInfo = info
                fixtureTypes = types
            }
            applyPolled(list)
            if let lastInfo {
                var info = lastInfo
                info.fixtureCount = list.count
                connection = .connected(info)
            }
        } catch {
            guard gen == generation else { return }
            connection = .unreachable(ControllerError.from(error).localizedDescription)
        }
    }

    /// `GET /dmx` for the whole universe.
    func refreshUniverse() async {
        guard let client else { return }
        let gen = generation
        do {
            let range = try await client.dmx()
            guard gen == generation else { return }
            var next = universe
            if next.count < range.start - 1 + range.values.count {
                next += Array(repeating: 0, count: range.start - 1 + range.values.count - next.count)
            }
            for (i, v) in range.values.enumerated() {
                let channel = range.start + i
                // Keep local values for fixtures the user is editing.
                if let owner = fixtures.first(where: { $0.channelRange.contains(channel) }), isHeld(owner.id) {
                    continue
                }
                next[channel - 1] = v
            }
            universe = next
        } catch {
            guard gen == generation else { return }
            connection = .unreachable(ControllerError.from(error).localizedDescription)
        }
    }

    /// `GET /mode`. While a mode change is being sent (or was just made) only
    /// the read-only microphone status is taken, so a poll can't undo a change.
    func refreshMode() async {
        guard let client, connection.isConnected else { return }
        let gen = generation
        guard let state = try? await client.mode(), gen == generation else { return }
        if modeIsHeld, lightMode != nil {
            lightMode?.audio = state.audio
        } else {
            lightMode = state
        }
    }

    /// Polls `GET /fixtures` and `GET /mode` (and optionally `GET /dmx`) every
    /// 2 s until the calling task is cancelled, i.e. while the screen that
    /// started it is visible.
    func pollWhileVisible(includeUniverse: Bool = false) async {
        while !Task.isCancelled {
            await refreshFixtures()
            await refreshMode()
            if includeUniverse { await refreshUniverse() }
            try? await Task.sleep(for: Self.pollInterval)
        }
    }

    /// For the Mode screen: like `pollWhileVisible`, but reads `GET /mode`
    /// every half second in beat mode, for the microphone meter.
    func pollModeWhileVisible() async {
        var lastFixtures: TimeInterval = -.infinity
        while !Task.isCancelled {
            if uptime - lastFixtures >= Double(Self.pollInterval.components.seconds) {
                lastFixtures = uptime
                await refreshFixtures()
            }
            await refreshMode()
            try? await Task.sleep(for: lightMode?.mode == .beat ? Self.meterPollInterval : Self.pollInterval)
        }
    }

    static let meterPollInterval: Duration = .milliseconds(500)

    /// Replace the fixture list with a fresh one from the server, keeping the
    /// local values of fixtures the user is editing so a poll can't yank a fader.
    private func applyPolled(_ list: [Fixture]) {
        let local = Dictionary(uniqueKeysWithValues: fixtures.map { ($0.id, $0) })
        fixtures = list.map { incoming in
            guard isHeld(incoming.id), let mine = local[incoming.id],
                  mine.channelCount == incoming.channelCount
            else { return incoming }
            var merged = incoming
            merged.values = mine.values
            return merged
        }
        for f in fixtures {
            for (i, v) in f.values.enumerated() where f.address - 1 + i < universe.count {
                universe[f.address - 1 + i] = v
            }
        }
    }

    // MARK: - Hold-back while editing

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func isHeld(_ fixtureID: Int) -> Bool {
        if activeEdits.contains(fixtureID) { return true }
        if throttle.isBusy(fixtureID: fixtureID) { return true }
        if let t = lastEdit[fixtureID], uptime - t < Self.pollHoldAfterEdit { return true }
        return false
    }

    /// Call when a fader is grabbed (`true`) or released (`false`).
    func setEditing(_ editing: Bool, fixtureID: Int) {
        if editing {
            activeEdits.insert(fixtureID)
        } else {
            activeEdits.remove(fixtureID)
        }
        lastEdit[fixtureID] = uptime
    }

    // MARK: - Fixture values

    func fixture(id: Int) -> Fixture? {
        fixtures.first { $0.id == id }
    }

    func fixtureType(for fixture: Fixture) -> FixtureType? {
        fixtureTypes.first { $0.type == fixture.type }
    }

    func typeLabel(for fixture: Fixture) -> String {
        fixtureType(for: fixture)?.displayLabel ?? fixture.type
    }

    /// Set one channel of a fixture from a fader.
    func setValue(_ value: Int, channel index: Int, fixtureID: Int) {
        var changes = [Int?](repeating: nil, count: fixture(id: fixtureID)?.channelCount ?? 0)
        guard changes.indices.contains(index) else { return }
        changes[index] = value
        apply(changes, fixtureID: fixtureID)
    }

    /// Set the red/green/blue channels of a color fixture together.
    func setColor(red: Int, green: Int, blue: Int, fixtureID: Int) {
        guard let f = fixture(id: fixtureID), let rgb = f.rgbChannelIndices else { return }
        var changes = [Int?](repeating: nil, count: f.channelCount)
        changes[rgb.red] = red
        changes[rgb.green] = green
        changes[rgb.blue] = blue
        // Picking a color should show it: switch a par out of its built-in
        // programs, and bring a closed dimmer up.
        for (i, v) in f.directColorValues { changes[i] = v }
        if let d = f.dimmerChannelIndex, f.values.indices.contains(d), f.values[d] == 0,
           red + green + blue > 0 {
            changes[d] = 255
        }
        apply(changes, fixtureID: fixtureID)
    }

    /// Apply changes locally right away, then hand them to the throttle.
    /// Only channels whose value actually changed are sent; the rest are null.
    private func apply(_ changes: [Int?], fixtureID: Int) {
        guard let i = fixtures.firstIndex(where: { $0.id == fixtureID }) else { return }
        var f = fixtures[i]
        guard changes.count == f.channelCount else { return }
        var outgoing = [Int?](repeating: nil, count: f.channelCount)
        for (ch, value) in changes.enumerated() {
            guard let value else { continue }
            let clamped = min(max(value, 0), 255)
            guard f.values.indices.contains(ch), f.values[ch] != clamped else { continue }
            f.values[ch] = clamped
            outgoing[ch] = clamped
            let u = f.address - 1 + ch
            if universe.indices.contains(u) { universe[u] = clamped }
        }
        guard outgoing.contains(where: { $0 != nil }) else { return }
        fixtures[i] = f
        lastEdit[fixtureID] = uptime
        throttle.submit(fixtureID: fixtureID, values: outgoing)
    }

    private func sendValues(fixtureID: Int, values: [Int?]) async {
        guard let client else { return }
        do {
            // The response's values are ignored: the local copy is newer while editing.
            _ = try await client.updateFixture(id: fixtureID, FixtureUpdate(values: values))
        } catch {
            let e = ControllerError.from(error)
            lastError = e
            if case .server = e {
                lastEdit[fixtureID] = nil
                await refreshFixtures()
            }
        }
    }

    // MARK: - Patch editing

    /// `POST /fixtures`. Throws `ControllerError` so the form can show the server's message.
    @discardableResult
    func addFixture(name: String, type: String, address: Int) async throws -> Fixture {
        let client = try requireClient()
        do {
            let created = try await client.createFixture(NewFixture(name: name, type: type, address: address))
            await refreshFixtures()
            return created
        } catch {
            throw ControllerError.from(error)
        }
    }

    /// `PATCH /fixtures/{id}` with only the fields that changed.
    func updateFixture(id: Int, name: String?, address: Int?) async throws {
        let client = try requireClient()
        guard name != nil || address != nil else { return }
        do {
            _ = try await client.updateFixture(id: id, FixtureUpdate(name: name, address: address))
            lastEdit[id] = nil
            await refreshFixtures()
            await refreshUniverse()
        } catch {
            throw ControllerError.from(error)
        }
    }

    /// `DELETE /fixtures/{id}`.
    func deleteFixture(id: Int) async throws {
        let client = try requireClient()
        do {
            try await client.deleteFixture(id: id)
            fixtures.removeAll { $0.id == id }
            await refreshFixtures()
            await refreshUniverse()
        } catch {
            throw ControllerError.from(error)
        }
    }

    /// The suggested start address for a new fixture with this many channels.
    func suggestedAddress(channelCount: Int, excluding id: Int? = nil) -> Int? {
        PatchMath.nextFreeAddress(channelCount: channelCount, fixtures: fixtures, excluding: id, universeSize: universeSize)
    }

    // MARK: - Universe

    /// `POST /dmx` for a single channel.
    func setChannel(_ channel: Int, to value: Int) async throws {
        let client = try requireClient()
        do {
            try await client.setDmx(DmxRange(start: channel, values: [min(max(value, 0), 255)]))
            if let owner = fixtures.first(where: { $0.channelRange.contains(channel) }) {
                lastEdit[owner.id] = nil
            }
            await refreshUniverse()
            await refreshFixtures()
        } catch {
            throw ControllerError.from(error)
        }
    }

    // MARK: - Blackout

    /// `POST /blackout`, then re-read everything.
    func blackout() async {
        guard let client else { return }
        throttle.discardAllPending()
        pendingModeUpdate = nil
        activeEdits.removeAll()
        lastEdit.removeAll()
        do {
            try await client.blackout()
            await refreshFixtures()
            await refreshUniverse()
            lastModeEdit = nil
            await refreshMode()  // blackout also switches the controller to manual
        } catch {
            lastError = ControllerError.from(error)
        }
    }

    // MARK: - Light mode

    /// True while a mode change is on its way, or was made in the last moment.
    var modeIsHeld: Bool {
        if modeSender != nil { return true }
        if let t = lastModeEdit, uptime - t < Self.pollHoldAfterEdit { return true }
        return false
    }

    /// Change the light mode or its settings. Shows the change right away, then
    /// sends it as `PATCH /mode`: one request at a time, at most 20 a second,
    /// with changes made in between merged into the next request.
    func updateMode(_ update: ModeUpdate) {
        guard let current = lightMode else { return }
        lightMode = current.applying(update)
        lastModeEdit = uptime
        pendingModeUpdate = pendingModeUpdate?.merged(with: update) ?? update
        if modeSender == nil {
            modeSender = Task { [weak self] in await self?.sendModeUpdates() }
        }
    }

    private func sendModeUpdates() async {
        let gen = generation
        while let update = pendingModeUpdate, let client, gen == generation {
            pendingModeUpdate = nil
            do {
                let state = try await client.updateMode(update)
                // Newer local changes are still to come; otherwise take the controller's word.
                if gen == generation, pendingModeUpdate == nil { lightMode = state }
            } catch {
                guard gen == generation else { break }
                lastError = ControllerError.from(error)
                pendingModeUpdate = nil
                lastModeEdit = nil
                modeSender = nil
                await refreshMode()
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if gen == generation { modeSender = nil }
    }

    private func requireClient() throws -> ControllerClient {
        guard let client else { throw ControllerError.unreachable("Set the controller address first.") }
        return client
    }
}
