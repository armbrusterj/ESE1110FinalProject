# DMXtra simulator

A desktop stand-in for the DMXtra board. It serves the same HTTP API as the firmware in
[`../embedded`](../embedded) (documented in [`../embedded/API.md`](../embedded/API.md)), with the
same status codes, error messages and validation rules, and opens an egui window showing what each
light is putting out.

## Run it

Needs a Rust toolchain ([rustup.rs](https://rustup.rs)).

```bash
cd simulator && cargo run --release
```

The API is then at `http://127.0.0.1:8080`. In the DMXtra app, enter `127.0.0.1:8080` on the
**Connection** tab.

To reach it from a phone on the same WiFi, bind every interface and use your computer's IP address
(or its own `.local` name, shown under System Settings > General > Sharing):

```bash
cd simulator && cargo run --release -- --host 0.0.0.0 --port 8080
```

Options:

| Flag | Default | Meaning |
|---|---|---|
| `--host` | `127.0.0.1` | Interface to bind |
| `--port` | `8080` | TCP port |
| `--latency` | `0` | Extra delay per request, in ms, to feel more like the board |

## Lights and fixtures

The simulator keeps two ideas, like the firmware:

- **Fixtures** are the controller's patch: what `GET /fixtures` returns and what clients edit.
- **Lights** are the simulated hardware on the DMX line. Each one reads its channels from the
  universe at its start address and shows what it would put out.

Every fixture has its own light, however it was added: at startup, from the window, or by a client
over HTTP. A fixture's light follows it when its address changes and goes away when it is deleted,
so each card in the window behaves the same whichever way it was created. Lights added in the
window with **Also patch it on the controller** unticked are the exception: they have no fixture,
keep the address you give them, and don't appear in `GET /fixtures`.

This differs from real DMX fixtures on the board's output, which have their start address set on
the fixture itself and stay there even if their patched fixture moves.

It starts in the same state as the board: fixtures "Wash 1" (address 1) and "Wash 2" (address 4),
each with an RGB light, in manual mode.

## Light modes

The simulator runs the board's light modes (`GET`/`PATCH /mode`): manual, beat and gradient, with
the same palette, spread and timing settings and the same validation. As on the board, the
universe holds the manual values that `/fixtures` and `/dmx` report, and the effect is drawn over
them on the way out, so the light cards and the output grid show the effect.

The board hears beats through a microphone on A0. The simulator has none, so the **Mode** panel
stands in for it: **Beat** sends one beat, **Metronome** sends them steadily at the BPM you set,
and **Level** sets the `audio.level` the API reports. Like the board, beats only count in beat
mode. The panel can also switch the mode, the same as `PATCH /mode`.

## The window

![The simulator window in gradient mode](../docs/images/simulator.png)

- **Lights**: one card per light, showing its output color, channel values and start address.
  Change the address (drag or type) to re-patch the fixture, the same as `PATCH /fixtures/{id}`
  with a new address; an address that would overlap another fixture is refused. **Remove** takes
  the light away and unpatches its fixture, the same as `DELETE /fixtures/{id}`.
- **Add light**: name, type and address. Leave **Also patch it on the controller** ticked to patch
  it as a fixture too, the same as `POST /fixtures`, so clients see it.
- **Controller patch**: the fixtures as the API reports them.
- **Mode**: the light mode and palette, and the simulated microphone (see above).
- **DMX output**: all 512 channels as they go out on the line, effect included; patched channels
  are outlined in blue. Hover a cell for its value (and its manual value, if the effect changed it).
- **Requests**: a log of recent API calls and their status codes.
- **Blackout** sets every channel to 0 and switches to manual mode, same as `POST /blackout`.

State is held in memory and resets when you quit, just as the board resets on reboot.

## Code

- `src/state.rs`: universe, patch and lights, and the link between each fixture and its light.
- `src/effect.rs`: the light modes, ported from the firmware's `renderEffect()`.
- `src/api.rs`: the HTTP server and a port of the firmware's router and handlers. Requests are
  handled one at a time, like the board.
- `src/ui.rs`: the egui window.

`cargo test` runs tests of the effects, the mode API, and how cards and the API stay in step.
