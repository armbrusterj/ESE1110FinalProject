# DMXtra

<img src="docs/images/icon.png" alt="DMXtra app icon" width="96" align="right">

DMXtra is a WiFi DMX lighting controller built for ESE 1110. An Arduino UNO R4 WiFi holds a
512-channel DMX universe and a patch of fixtures, and serves them over a small JSON HTTP API. A
SwiftUI app for iPhone, iPad and Mac controls it, and a Rust desktop simulator stands in for the
board so you can work on the app without any hardware.

| Part | Folder | What it is |
|---|---|---|
| Controller firmware | [`embedded/`](embedded) | PlatformIO project for the UNO R4 WiFi. API reference: [`embedded/API.md`](embedded/API.md) |
| DMXtra app | [`app/`](app) | SwiftUI app for iOS 17+ and macOS 14+ ([README](app/README.md)) |
| Simulator | [`simulator/`](simulator) | Rust desktop stand-in for the board, with a view of every light ([README](simulator/README.md)) |

## Screenshots

### iPhone

| Connection | Fixtures | Mode: Manual | Mode: Beat Sync | Mode: Gradient |
|:---:|:---:|:---:|:---:|:---:|
| <img src="docs/images/ios-connection.png" width="160" alt="Connection tab, connected to the controller"> | <img src="docs/images/ios-fixtures.png" width="160" alt="Fixture list with the universe grid below"> | <img src="docs/images/ios-mode.png" width="160" alt="Manual mode, a color picker per fixture"> | <img src="docs/images/ios-mode-beat.png" width="160" alt="Beat Sync mode with the microphone meter, sensitivity and flash length"> | <img src="docs/images/ios-mode-gradient.png" width="160" alt="Gradient mode with fade time and palette"> |

### Mac

| Fixtures | Mode |
|:---:|:---:|
| <img src="docs/images/mac-fixtures.png" width="420" alt="Mac fixture list and universe grid"> | <img src="docs/images/mac-mode.png" width="420" alt="Mac Mode tab in manual mode"> |

### Simulator

![The DMXtra simulator window in gradient mode, with one card per light](docs/images/simulator.png)

All screenshots are of the app connected to the simulator, with five fixtures patched (RGB, RGB Par,
RGBW and Dimmer).

## Features

### Controller (firmware)

- Runs on an **Arduino UNO R4 WiFi** and joins your WiFi network. It prints its IP address on the
  serial monitor at startup, and also answers to **`dmxtra.local`** (mDNS) on networks that allow
  it.
- Holds a **512-channel DMX universe** (values 0–255): the manual values. Fixtures are named
  views onto it.
- Keeps a **patch of up to 32 fixtures**, each with a name, a type and a start address. Fixtures
  can't overlap.
- **Fixture types** come from the controller (`GET /fixture-types`): Dimmer (1 channel), RGB (3),
  RGBW (4) and **RGB Par** (7). The par's channels are dimmer, red, green, blue, strobe, mode
  (RGB, fixed color, gradient, pulse, jump) and speed. Clients don't hard-code the list.
- **JSON HTTP API** on port 80: read and patch fixtures (`/fixtures`), read and write raw channels
  (`/dmx`), the light mode (`/mode`), and `/blackout`. Errors come back as `{"error": "..."}` with clear status codes (400,
  404, 405, 409 overlap, 413 body too large, 507 patch full). Full reference:
  [`embedded/API.md`](embedded/API.md).
- **DMX output** through a Conceptinetics DMX RDM Shield (CTC-DRA-10-1): the universe goes out
  on the shield's XLR about 40 times a second, so every change made through the API reaches real
  fixtures. Shield jumpers: TX and RX on **uart**, the third on **DE**, and **EN**. The
  firmware drives D1 (data) and D2 (transmit enable), and sends the full 512-channel universe
  at 250 kbaud, plus right away after any change. Without the shield, the firmware still runs.
- **Light modes** (`GET`/`PATCH /mode`): **manual** (fixtures show their channel values),
  **beat** (fixtures flash through a color palette on each beat heard by a microphone on **A0**)
  and **gradient** (fixtures fade smoothly through the palette). The effects are drawn over the
  universe on the way out, so the manual values are kept and come back in manual mode. They
  drive each fixture's color, dimmer, strobe and mode channels by name, so a par is put in RGB
  mode automatically.
- **Microphone**: any analog mic module with its output on A0 (powered from 5 V or 3.3 V, output
  centered between 0 V and its supply). In beat mode the board samples it 4000 times a second on
  a timer, runs an FFT ([arduinoFFT](https://github.com/kosme/arduinoFFT)) every 32 ms, and counts
  a beat when the bass (about 45–160 Hz) jumps above its average over the last second. Build with
  `-DMIC_DEBUG=1` to plot the bass level and beat threshold in the serial plotter for tuning.
- Boots with a default patch: "Wash 1" at address 1 and "Wash 2" at address 4, in manual mode.
  The patch and mode reset on reboot.

### App (iOS, iPadOS and macOS)

Three tabs, in the order you use them: **Connection**, **Fixtures**, **Mode**.

- **Connection**: the controller's address (IP or hostname, optional port). It's saved and
  reconnected on launch, and connecting moves on to Fixtures.
- **Fixtures**: the patch at a glance, with each fixture's current color, type and channels.
  Add a fixture (with a "next free address" suggestion), tap one to rename, re-address or delete
  it, or swipe to delete (no confirmation). In manual mode, all 512 channels are shown below in a
  grid, colored by fixture; tap a channel to set it directly.
- **Mode**: switches the controller between three light modes, which run on the board itself.
  - **Manual:** every fixture's controls: a color picker for color fixtures and a fader per
    channel (folded under the picker). Fixture types the app has never seen get one fader per
    channel. On an RGB Par the strobe and mode faders also get a menu of their ranges, and picking
    a color puts it back in RGB mode and raises its dimmer if it was at 0.
  - **Beat Sync:** the board listens with a microphone on analog pin A0. Every beat flashes the
    lights in the next color of a palette, and the flash fades out. Sensitivity and flash length
    are adjustable, and a meter shows the microphone's level and the beats it hears.
  - **Gradient:** the lights fade smoothly through the palette and loop, at a fade time from 0.1
    to 60 seconds per color.
  - The palette has 1 to 8 colors. **Spread across lights** starts each light at a different
    point in it, so the colors chase across the rig.
  - While an effect runs, fixture values are kept and come back when you switch to Manual.
- **Blackout** button on every screen. It also switches the controller back to Manual.
- **Live updates**: the app polls the controller every 2 seconds, so changes from other phones or
  the simulator show up, without overwriting a control you're still dragging.
- **Smooth faders**: changes are rate-limited to about 20 updates a second per fixture, and the
  final value is always sent when you let go. Requests go one at a time, because the board handles
  one connection at a time.
- One SwiftUI target for iPhone, iPad and Mac, with its own app icon.

### Simulator

- Serves the **same HTTP API as the firmware**, with the same status codes, error messages and
  validation rules, so the app can't tell it apart from the board.
- Shows **one card per light**: its output color, start address and channel values. An RGB Par
  card plays the fixture's dimmer, strobe and color programs (fixed color, gradient, pulse, jump)
  live. Every patched
  fixture has a card, whether it was added from the simulator or by the app over HTTP, and all
  cards work the same way: change the address to re-patch, or **Remove** to unpatch.
- Runs the **light modes** like the board. It has no microphone, so beat mode is fed from the
  window: a **Beat** button, a **metronome** at a BPM you pick, and a slider for the level the
  API reports.
- **Add light** form, the **controller patch** as clients see it, a grid of the **DMX output** on
  all 512 channels, a **request log** and a **Blackout** button.
- Options for the interface (`--host 0.0.0.0` to reach it from a phone), the port, and extra
  latency per request (`--latency`) to feel more like the board.

## Getting started

### 1. Run the simulator (no hardware needed)

Needs a Rust toolchain ([rustup.rs](https://rustup.rs)).

```bash
cd simulator && cargo run --release
```

The API is now at `http://127.0.0.1:8080`. To reach it from a phone on the same WiFi, bind every
interface instead and use your Mac's IP address in the app:

```bash
cd simulator && cargo run --release -- --host 0.0.0.0 --port 8080
```

```bash
ipconfig getifaddr en0
```

### 2. Run the app

Needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). The
Xcode project is generated from `app/project.yml` and isn't committed.

```bash
cd app && xcodegen generate && open DMXtra.xcodeproj
```

Pick the **DMXtra** scheme and **My Mac** or an iPhone simulator, then press ⌘R. In the app's
**Connection** tab, enter `127.0.0.1:8080` and tap **Connect**. To run on a real iPhone, choose your
team under *Signing & Capabilities* and allow the Local Network prompt on first launch. See
[`app/README.md`](app/README.md) for command-line builds and more detail.

### 3. Run the board

Needs [PlatformIO](https://platformio.org) (the VS Code extension or the CLI).

1. Copy `embedded/include/secrets.example.h` to `embedded/include/secrets.h` and fill in your WiFi
   name and password. `secrets.h` is gitignored.
2. Build, upload and open the serial monitor:

   ```bash
   cd embedded && pio run -t upload && pio device monitor
   ```

3. In the app's **Connection** tab, enter `dmxtra.local`, or the IP address the board prints.
   Port 80 is the default, so no port is needed. Your phone or Mac must be on the same network as
   the board.

   `dmxtra.local` works on most home routers and phone hotspots. Many campus and office networks
   block the multicast traffic mDNS needs, so if the name doesn't connect, use the IP address. To
   use another name (say, for a second board), build with
   `PLATFORMIO_BUILD_FLAGS='-DHOSTNAME=\"dmxtra-2\"' pio run -t upload`.

#### DMX shield and fixtures

1. Unplug the board from power first. Then set the shield's jumpers:
   - TX → **TX-uart**
   - RX → **RX-uart**
   - the third jumper → **DE**
   - the enable jumper → **EN**
2. Stack the shield on the R4.
3. Run a DMX cable from the shield's XLR to the first fixture's DMX in. On a controller the
   output is normally the female socket. If the shield has both, they're usually the same line. Daisy-chain the
   other fixtures, and put a 120 Ω terminator on the last fixture's DMX out.
4. On each fixture, set its DMX start address and its channel mode so they match its patch in the
   app. For example, an RGB fixture patched at address 1 needs its 3-channel (RGB) mode at
   address 001. Fixtures whose modes start with a master dimmer channel can be patched as a
   Dimmer followed by an RGB fixture at the next address.

On the UNO R4, D0/D1 (`Serial1`) are separate from USB, so you can upload with the shield on
EN. If an upload ever fails with the shield fitted, move the jumper to NOT EN, upload, then
move it back.

## Tests

App unit tests (model decoding, mode updates, rate limiting, next-free-address math):

```bash
cd app && xcodebuild -project DMXtra.xcodeproj -scheme DMXtra -destination 'platform=macOS' test
```

Add the integration tests by running them against a live simulator (or board). They change its
state and end with a blackout:

```bash
cd app && TEST_RUNNER_DMXTRA_MOCK_URL=127.0.0.1:8080 xcodebuild -project DMXtra.xcodeproj -scheme DMXtra -destination 'platform=macOS' test
```

Simulator tests (light modes, the mode API, and how the light cards and the API stay in step):

```bash
cd simulator && cargo test
```
