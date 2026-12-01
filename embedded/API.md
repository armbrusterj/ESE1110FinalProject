# DMXtra HTTP API

Firmware `0.3.0`. The controller runs on port 80 over plain HTTP. All bodies are JSON.

The controller is at the IP address it prints on the serial monitor at startup. On networks that pass mDNS it also answers to `http://dmxtra.local` and advertises itself as an `_http._tcp` service named `DMXtra`. The name can be changed at build time with `-DHOSTNAME`.

## Model

- **Universe**: 512 DMX channels, numbered 1–512, each holding a value from 0 to 255. These are the **manual values**: what `/dmx` and the fixtures' `values` read and write. In manual mode the controller sends them out of its DMX port continuously, so a change goes out to the fixtures within a frame (about 25 ms).
- **Mode**: `manual`, `beat` or `gradient`, for the whole controller (see `/mode`). In `beat` and `gradient` mode the controller draws an effect over the manual values on the way out: each fixture's color channels follow the effect, and the manual values are left as they were. Writes to the manual values still work in those modes, and show once the mode is back to `manual`. Channels an effect doesn't drive (unpatched channels, a par's `speed`) go out as their manual values in every mode.
- **Fixture**: a patched device with an `id`, a `name`, a `type`, and a start `address`. A fixture uses `channelCount` consecutive channels starting at `address`. A fixture's `values` are a view of those channels in the universe, so writing to the universe through `/dmx` changes fixture values too, and the reverse.
- **Fixture type**: decides how many channels a fixture uses and what each one is called. The list of types comes from the server (`GET /fixture-types`). Clients should not hard-code it.
- The patch and the mode settings are held in RAM. On reboot they go back to the defaults: two RGB fixtures, "Wash 1" at address 1 and "Wash 2" at address 4, all channels at 0, and `manual` mode.
- Fixtures cannot overlap. Patching a fixture onto channels another fixture already uses returns `409`.
- At most `maxFixtures` fixtures can be patched (currently 32).

## Errors

Any 4xx or 5xx response has the body `{"error": "human-readable message"}`.

| Code | Meaning |
|---|---|
| 400 | Invalid body or parameters |
| 404 | Unknown path or fixture id |
| 405 | Method not allowed on this path |
| 409 | Address overlaps another fixture |
| 413 | Body larger than 4096 bytes |
| 507 | Patch is full |

## Endpoints

### `GET /`
Returns information about the controller.
```json
{"name":"DMXtra","firmware":"0.3.0","universeSize":512,"maxFixtures":32,"fixtureCount":2,"mode":"manual"}
```

### `GET /fixture-types`
```json
[
  {"type":"dimmer","label":"Dimmer","channelCount":1,"channels":["intensity"]},
  {"type":"rgb","label":"RGB","channelCount":3,"channels":["red","green","blue"]},
  {"type":"rgbw","label":"RGBW","channelCount":4,"channels":["red","green","blue","white"]},
  {"type":"par7","label":"RGB Par","channelCount":7,"channels":["dimmer","red","green","blue","strobe","mode","speed"]}
]
```

The `par7` channels:

| Channel | Name | Values |
|---|---|---|
| 1 | `dimmer` | 0–255: overall brightness |
| 2–4 | `red`, `green`, `blue` | 0–255: each color's level |
| 5 | `strobe` | 0–7: no strobe. 8–255: strobe, faster as the value rises |
| 6 | `mode` | 0–10: RGB (channels 1–5 control the light). 11–60: fixed color. 61–110: gradient. 111–160: pulse. 161–210: jump |
| 7 | `speed` | In fixed-color mode, picks one of 7 colors. In gradient, pulse and jump modes, sets the speed |

### `GET /fixtures`
Returns all fixtures, sorted by address.
```json
[
  {"id":1,"name":"Wash 1","type":"rgb","address":1,"channelCount":3,
   "channels":["red","green","blue"],"values":[255,0,128]},
  {"id":2,"name":"Wash 2","type":"rgb","address":4,"channelCount":3,
   "channels":["red","green","blue"],"values":[0,0,0]}
]
```

### `POST /fixtures`
Patches a new fixture.

Request body:
```json
{"name":"Wash 3","type":"rgb","address":7}
```
Rules:
- `name` must be 1–31 characters.
- `type` must be a `type` key from `/fixture-types`.
- `address` must be a whole number, and the fixture must fit inside channels 1–512.

Returns `201` with the new fixture object. A fixture's id never changes and is never reused while the board is running.

### `GET /fixtures/{id}`
Returns one fixture object.

### `PATCH /fixtures/{id}`
Send any combination of the fields below. All of them are checked before any change is applied.
```json
{"name":"Stage Left","address":10,"values":[255,null,0]}
```
- `values`: one entry per channel. Each entry is 0–255, or `null` to leave that channel unchanged.
- `address`: moves the fixture. Its current values move with it, and the channels it leaves are set to 0.
- `type` cannot be changed. To change it, delete the fixture and create a new one.

Returns `200` with the updated fixture.

### `DELETE /fixtures/{id}`
Unpatches the fixture and sets its channels to 0. Returns `204`.

### `GET /dmx?start=1&count=512`
Returns raw channel values. Both parameters are optional. By default it returns every channel from `start` to 512.
```json
{"start":1,"values":[255,0,128,0,0,0, ...]}
```

### `POST /dmx`
Writes raw channel values, starting at channel `start` (default 1).
```json
{"start":1,"values":[255,0,0]}
```
Returns `{"start":1,"count":3}`.

### `POST /blackout`
Sets every channel to 0 and switches to `manual` mode. Returns `204`.

### `GET /mode`
Returns the mode and its settings.
```json
{"mode":"gradient","colors":[[255,0,0],[0,255,0],[0,0,255]],"spread":false,
 "fadeMs":2000,"sensitivity":50,"decayMs":300,"audio":{"level":0,"beats":0}}
```

| Field | Values | Meaning |
|---|---|---|
| `mode` | `manual`, `beat`, `gradient` | `manual`: fixtures show their channel values. `beat`: fixtures flash on each beat the microphone hears, moving to the next color of `colors` each beat. `gradient`: fixtures fade smoothly through `colors`, looping back to the first |
| `colors` | 1–8 colors, each `[red, green, blue]` 0–255 | The palette for `beat` and `gradient` |
| `spread` | `true`, `false` | `false`: every fixture shows the same color. `true`: fixtures are spaced evenly around the palette, in address order |
| `fadeMs` | 100–60000 | `gradient`: milliseconds to fade from one color to the next |
| `sensitivity` | 0–100 | `beat`: higher hears more beats in quieter music |
| `decayMs` | 50–2000 | `beat`: milliseconds each flash takes to fade to dark |
| `audio.level` | 0–100 | Read-only. How loud the microphone is right now, as a percentage of its full range. 0 unless the mode is `beat` |
| `audio.beats` | count | Read-only. Beats heard since the board started. Compare two reads to see whether new beats came in |

How the effects drive each fixture, by channel name: `red`, `green` and `blue` get the effect's color. A fixture with a `dimmer` channel (the par) gets the full color with the brightness on its dimmer, and its `strobe` and `mode` channels are set to 0 (no strobe, RGB mode). A fixture without one has its color scaled by the brightness. `intensity` (a Dimmer fixture) gets the brightness of the color's strongest component. `white` is set to 0. In `gradient` the brightness is always full. In `beat` it jumps to full on each beat and fades to dark over `decayMs`, so the lights are dark until the first beat.

Beats come from the microphone on analog pin A0. The board listens only while the mode is `beat`. A beat is a jump in the bass (about 45–160 Hz) above its average over the last second; `sensitivity` sets how big a jump counts (from 2× the average at 0 to 1.15× at 100). At most 4 beats a second are counted.

### `PATCH /mode`
Send any combination of `mode`, `colors`, `spread`, `fadeMs`, `sensitivity` and `decayMs`. All of them are checked before any change is applied. `audio` is ignored.
```json
{"mode":"gradient","colors":[[255,0,128],[0,64,255]],"fadeMs":4000}
```
Returns `200` with the full mode object, as `GET /mode`.

## Client guidance

- The board handles **one connection at a time** and closes it after every response. Send requests one after another, not in parallel.
- Don't flood the board while a slider is being dragged. Send updates at most about 20 times a second, and always send the newest value instead of queuing every intermediate one.
- Other clients, including `curl`, can change the state too. Re-fetch `GET /fixtures` and `GET /mode` every few seconds to stay in sync.
- Use timeouts of about 3 seconds. Each request blocks the board for a few milliseconds.
