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

| Fixtures | Fixture control | Universe | Controller |
|:---:|:---:|:---:|:---:|
| <img src="docs/images/ios-fixtures.png" width="200" alt="Fixture list"> | <img src="docs/images/ios-fixture-control.png" width="200" alt="Fixture control with color picker and faders"> | <img src="docs/images/ios-universe.png" width="200" alt="Universe grid"> | <img src="docs/images/ios-controller.png" width="200" alt="Controller connection screen"> |

### Mac

| Fixtures | Universe |
|:---:|:---:|
| <img src="docs/images/mac-fixtures.png" width="420" alt="Mac fixture list"> | <img src="docs/images/mac-universe.png" width="420" alt="Mac universe grid"> |

### Simulator

![The DMXtra simulator window, with one card per light](docs/images/simulator.png)

All screenshots are of the app connected to the simulator, with five fixtures patched.

## Features

### Controller (firmware)

- Runs on an **Arduino UNO R4 WiFi** and joins your WiFi network. It prints its IP address on the
  serial monitor at startup.
- Holds a **512-channel DMX universe** (values 0–255). The universe is the only place values are
  stored. Fixtures are named views onto it.
- Keeps a **patch of up to 32 fixtures**, each with a name, a type and a start address. Fixtures
  can't overlap.
- **Fixture types** come from the controller (`GET /fixture-types`): Dimmer (1 channel), RGB (3),
  RGBW (4) and **RGB Par (7 ch)**. The par's channels are dimmer, red, green, blue, strobe, mode
  (RGB, fixed color, gradient, pulse, jump) and speed. Clients don't hard-code the list.
- **JSON HTTP API** on port 80: read and patch fixtures (`/fixtures`), read and write raw channels
  (`/dmx`), and `/blackout`. Errors come back as `{"error": "..."}` with clear status codes (400,
  404, 405, 409 overlap, 413 body too large, 507 patch full). Full reference:
  [`embedded/API.md`](embedded/API.md).
- **DMX output** through a Conceptinetics DMX RDM Shield (CTC-DRA-10-1): the universe goes out
  on the shield's XLR about 40 times a second, so every change made through the API reaches real
  fixtures. Shield jumpers: TX and RX on **uart**, the third on **DE**, and **EN**. The
  firmware drives D1 (data) and D2 (transmit enable). Each frame is only as long as the highest
  channel used so far, which keeps it quick. Without the shield, the firmware still runs.
- **Two RGB test LEDs** on PWM pins act as DMX receivers with fixed addresses (channels 1–3 and
  4–6), like DIP switches on real fixtures.
- Boots with a default patch: "Wash 1" at address 1 and "Wash 2" at address 4. The patch resets on
  reboot.

### App (iOS, iPadOS and macOS)

- **Fixtures**: the patch at a glance, with each fixture's current color, type and channels.
  Add a fixture (with a "next free address" suggestion), or swipe to delete one.
- **Fixture control**: a color picker for color fixtures, plus a fader for every channel.
  Fixture types the app has never seen still work: they get one labelled fader per channel.
  - On an RGB Par, the strobe and mode faders also get a menu of their ranges (Off/Strobe; RGB,
    Fixed color, Gradient, Pulse, Jump).
  - Picking a color puts the par back in RGB mode, and raises its dimmer if it was at 0.
  - In music mode, a par whose colors follow the music is held in RGB mode. Turn its colors Off
    and it keeps running its own program, so its dimmer can still pulse to the bass.
- **Edit fixtures**: rename, re-address or delete a fixture. Overlaps and other errors show the
  controller's own message.
- **Universe**: all 512 channels in a grid, colored by fixture, with a legend. Tap a channel to set
  its value directly.
- **Music**: listens to the device's microphone (the Mac's built-in mic, or the iPhone's) and makes
  fixture channels follow the music. An FFT splits each ~43 ms of audio into low, mid and high
  bands.
  - **Tempo:** comes from bass hits (auto), or from a manual BPM you set with a stepper or tap
    tempo.
  - **Each light** follows either its own **Channels** or a **Color shift**, set up on that
    light's page.
  - **Color shift:** every peak past the trigger line switches the light to the next color of
    its palette, or to a random one. Each light has its own **Gain** (which peaks count) and
    **Smoothness** (how long each color holds and fades).
  - **Channels:** each one is **Off**, **Flash** (on/off) or **Fade** (analog), following the
    **BPM**, **Low**, **Mid** or **High** source.
  - **Sync Modes:** save these settings under a name and switch between them.
  - **Privacy:** audio is analyzed on the device and never recorded.
  - **Controller:** it sends at most 20 updates a second as `POST /dmx`, so it works with the
    board or the simulator and needs no firmware changes.
- **Blackout** button on every screen. It also turns music mode off.
- **Controller**: enter the board's address (IP or hostname, optional port). It's saved and
  reconnected on launch. Shows the controller's name, firmware version, universe size and fixture
  count.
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
- **Add light** form, the **controller patch** as clients see it, a **universe** grid of all 512
  channels, a **request log** and a **Blackout** button.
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
**Controller** tab, enter `127.0.0.1:8080` and tap **Connect**. To run on a real iPhone, choose your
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

3. Note the IP address it prints, and enter it in the app's **Controller** tab. Port 80 is the
   default, so no port is needed. Your phone or Mac must be on the same network as the board.

#### DMX shield and fixtures

1. Unplug the board from power first. Then set the shield's jumpers:
   - TX → **TX-uart**
   - RX → **RX-uart**
   - the third jumper → **DE**
   - the enable jumper → **EN**
2. Stack the shield on the R4. The test LEDs now plug into the shield's header sockets, on the
   same pins as before.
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

App unit tests (model decoding, rate limiting, next-free-address maths):

```bash
cd app && xcodebuild -project DMXtra.xcodeproj -scheme DMXtra -destination 'platform=macOS' test
```

Add the integration tests by running them against a live simulator (or board). They change its
state and end with a blackout:

```bash
cd app && TEST_RUNNER_DMXTRA_MOCK_URL=127.0.0.1:8080 xcodebuild -project DMXtra.xcodeproj -scheme DMXtra -destination 'platform=macOS' test
```

Simulator tests (how the light cards and the API stay in step):

```bash
cd simulator && cargo test
```
