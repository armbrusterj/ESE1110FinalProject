//! Light modes: a port of the mode settings and renderEffect() in
//! embedded/src/main.cpp. The universe holds the manual values; in beat and
//! gradient mode the effect is drawn over a copy of it on the way out.
//!
//! The board hears beats through its microphone. The simulator has no
//! microphone: beats come from the window (a Beat button or a metronome), and
//! the level meter from a slider.

use crate::state::{Fixture, UNIVERSE_SIZE};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LightMode {
    Manual,
    Beat,
    Gradient,
}

impl LightMode {
    pub const ALL: [LightMode; 3] = [LightMode::Manual, LightMode::Beat, LightMode::Gradient];

    /// The name used in the API.
    pub fn key(self) -> &'static str {
        match self {
            LightMode::Manual => "manual",
            LightMode::Beat => "beat",
            LightMode::Gradient => "gradient",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            LightMode::Manual => "Manual",
            LightMode::Beat => "Beat sync",
            LightMode::Gradient => "Gradient",
        }
    }

    pub fn from_key(key: &str) -> Option<LightMode> {
        LightMode::ALL.into_iter().find(|m| m.key() == key)
    }
}

pub const MAX_COLORS: usize = 8;
pub const FADE_MS: (i64, i64) = (100, 60000);
pub const SENSITIVITY: (i64, i64) = (0, 100);
pub const DECAY_MS: (i64, i64) = (50, 2000);

#[derive(Debug, Clone, PartialEq)]
pub struct ModeSettings {
    pub mode: LightMode,
    /// The palette for beat and gradient: 1 to MAX_COLORS colors.
    pub colors: Vec<[u8; 3]>,
    /// Space fixtures evenly around the palette, in address order.
    pub spread: bool,
    /// Gradient: milliseconds to fade from one color to the next.
    pub fade_ms: u32,
    /// Beat: 0-100, higher hears more beats (the board's microphone only).
    pub sensitivity: u8,
    /// Beat: milliseconds each flash takes to fade to dark.
    pub decay_ms: u32,
}

impl Default for ModeSettings {
    /// What the board boots with.
    fn default() -> Self {
        ModeSettings {
            mode: LightMode::Manual,
            colors: vec![[255, 0, 0], [0, 255, 0], [0, 0, 255]],
            spread: false,
            fade_ms: 2000,
            sensitivity: 50,
            decay_ms: 300,
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Audio {
    /// 0-100: the simulated microphone level (the board measures it).
    pub level: u8,
    /// Beats since start; keeps counting across mode changes.
    pub beats: u32,
    /// Palette position, +1 per beat.
    pub step: u32,
    /// When the last beat was, in ms since start. None until the first beat
    /// after entering beat mode.
    pub last_beat_ms: Option<u64>,
}

impl Audio {
    /// What the board does on entering beat mode: start over, keep the count.
    pub fn reset(&mut self) {
        self.step = 0;
        self.last_beat_ms = None;
    }

    pub fn beat(&mut self, now_ms: u64) {
        self.beats = self.beats.wrapping_add(1);
        self.step = self.step.wrapping_add(1);
        self.last_beat_ms = Some(now_ms);
    }
}

/// The color at `pos` (in palette colors) along a looping palette, fading
/// between neighbors.
pub fn palette_color(colors: &[[u8; 3]], pos: f64) -> [u8; 3] {
    let n = colors.len();
    if n == 0 {
        return [0, 0, 0];
    }
    let pos = pos.rem_euclid(n as f64);
    let i = (pos as usize).min(n - 1);
    let t = pos - i as f64;
    let (a, b) = (colors[i], colors[(i + 1) % n]);
    std::array::from_fn(|k| (a[k] as f64 + (b[k] as f64 - a[k] as f64) * t + 0.5) as u8)
}

/// Writes color `rgb` at brightness `level` (0-255) to a fixture's channels in
/// `out`, by channel name, the same way as the firmware's drawFixture().
fn draw_fixture(out: &mut [u8; UNIVERSE_SIZE], f: &Fixture, rgb: [u8; 3], level: u8) {
    let channels = f.ty().channels;
    let has_dimmer = channels.contains(&"dimmer");
    let brightest = rgb.into_iter().max().unwrap_or(0) as u32;
    let scale = |v: u32| (v * level as u32 / 255) as u8;
    for (i, ch) in channels.iter().enumerate() {
        let slot = &mut out[f.address - 1 + i];
        match *ch {
            "red" | "green" | "blue" => {
                let c = rgb[["red", "green", "blue"].iter().position(|n| n == ch).unwrap()];
                *slot = if has_dimmer { c } else { scale(c as u32) };
            }
            "dimmer" => *slot = level,
            "intensity" => *slot = scale(brightest),
            "white" | "strobe" | "mode" => *slot = 0, // a par's mode 0 is RGB
            _ => {}                                  // e.g. a par's speed: manual value
        }
    }
}

/// What goes out on the DMX line at `now_ms`: the manual values, with the
/// mode's effect drawn over the fixtures.
pub fn render(
    universe: &[u8; UNIVERSE_SIZE],
    fixtures: &[Fixture],
    settings: &ModeSettings,
    audio: &Audio,
    now_ms: u64,
) -> [u8; UNIVERSE_SIZE] {
    let mut out = *universe;
    let n = settings.colors.len();
    let (base, level) = match settings.mode {
        LightMode::Manual => return out,
        LightMode::Gradient => {
            let cycle = settings.fade_ms as u64 * n as u64;
            ((now_ms % cycle.max(1)) as f64 / settings.fade_ms as f64, 255)
        }
        LightMode::Beat => {
            let level = match audio.last_beat_ms {
                Some(t) if now_ms.saturating_sub(t) < settings.decay_ms as u64 => {
                    (255 - now_ms.saturating_sub(t) * 255 / settings.decay_ms as u64) as u8
                }
                _ => 0,
            };
            (audio.step as f64, level)
        }
    };

    let mut sorted: Vec<&Fixture> = fixtures.iter().collect();
    sorted.sort_by_key(|f| (f.address, f.id));
    let count = sorted.len();
    for (rank, f) in sorted.into_iter().enumerate() {
        let offset = if settings.spread && count > 1 { rank as f64 * n as f64 / count as f64 } else { 0.0 };
        let mut pos = base + offset;
        if settings.mode == LightMode::Beat {
            pos = pos.floor(); // whole colors, no fades
        }
        draw_fixture(&mut out, f, palette_color(&settings.colors, pos), level);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::state::find_type;

    fn fixture(id: u16, ty: &str, address: usize) -> Fixture {
        Fixture { id, name: format!("F{id}"), type_idx: find_type(ty).unwrap(), address }
    }

    fn settings(mode: LightMode) -> ModeSettings {
        ModeSettings { mode, colors: vec![[255, 0, 0], [0, 0, 255]], ..Default::default() }
    }

    #[test]
    fn palette_fades_between_neighbors_and_loops() {
        let colors = [[255, 0, 0], [0, 0, 255]];
        assert_eq!(palette_color(&colors, 0.0), [255, 0, 0]);
        assert_eq!(palette_color(&colors, 0.5), [128, 0, 128]);
        assert_eq!(palette_color(&colors, 1.0), [0, 0, 255]);
        assert_eq!(palette_color(&colors, 1.5), [128, 0, 128], "fades back to the first");
        assert_eq!(palette_color(&colors, 2.0), [255, 0, 0]);
        assert_eq!(palette_color(&[[9, 9, 9]], 0.7), [9, 9, 9]);
    }

    #[test]
    fn manual_mode_sends_the_universe_unchanged() {
        let mut u = [0u8; UNIVERSE_SIZE];
        u[0] = 42;
        let out = render(&u, &[fixture(1, "rgb", 1)], &settings(LightMode::Manual), &Audio::default(), 999);
        assert_eq!(out, u);
    }

    #[test]
    fn gradient_drives_color_channels_and_keeps_the_rest() {
        let mut u = [0u8; UNIVERSE_SIZE];
        u[6..13].copy_from_slice(&[0, 1, 2, 3, 200, 180, 77]); // a par in jump mode with strobe
        u[100] = 55; // unpatched
        let fixtures = [fixture(1, "rgb", 1), fixture(2, "par7", 7)];
        let s = settings(LightMode::Gradient);
        let out = render(&u, &fixtures, &s, &Audio::default(), 1000); // halfway red -> blue
        assert_eq!(out[0..3], [128, 0, 128]);
        assert_eq!(out[6..13], [255, 128, 0, 128, 0, 0, 77], "dimmer full, RGB mode, no strobe, speed kept");
        assert_eq!(out[100], 55);
        assert_eq!(u[0], 0, "manual values untouched");
    }

    #[test]
    fn spread_spaces_fixtures_around_the_palette() {
        let u = [0u8; UNIVERSE_SIZE];
        let fixtures = [fixture(2, "rgb", 4), fixture(1, "rgb", 1)];
        let s = ModeSettings { spread: true, ..settings(LightMode::Gradient) };
        let out = render(&u, &fixtures, &s, &Audio::default(), 0);
        assert_eq!(out[0..3], [255, 0, 0], "first by address");
        assert_eq!(out[3..6], [0, 0, 255]);
    }

    #[test]
    fn beat_flashes_the_next_color_and_fades_out() {
        let u = [0u8; UNIVERSE_SIZE];
        let fixtures = [fixture(1, "rgb", 1), fixture(2, "dimmer", 4)];
        let s = settings(LightMode::Beat); // decay 300 ms
        let mut audio = Audio::default();
        assert_eq!(render(&u, &fixtures, &s, &audio, 0)[0..4], [0, 0, 0, 0], "dark before the first beat");
        audio.beat(1000);
        assert_eq!(render(&u, &fixtures, &s, &audio, 1000)[0..4], [0, 0, 255, 255], "beat 1: second color");
        let mid = render(&u, &fixtures, &s, &audio, 1150);
        assert!(mid[2] > 100 && mid[2] < 155, "fading: {}", mid[2]);
        assert_eq!(render(&u, &fixtures, &s, &audio, 1300)[0..4], [0, 0, 0, 0]);
        audio.beat(1500);
        assert_eq!(render(&u, &fixtures, &s, &audio, 1500)[0..3], [255, 0, 0], "beat 2 loops back");
    }
}
