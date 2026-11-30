//! How the 7-channel RGB par ("par7") lights up for its channel values.
//!
//! CH1 dimmer, CH2-4 red/green/blue, CH5 strobe (0-7 off, 8-255 slow to fast),
//! CH6 mode, CH7 speed (or, in fixed-color mode, which color).

/// The par's built-in colors, used by the fixed-color, pulse and jump modes.
pub const BUILT_IN_COLORS: [(f32, f32, f32); 7] = [
    (255.0, 0.0, 0.0),     // red
    (0.0, 255.0, 0.0),     // green
    (0.0, 0.0, 255.0),     // blue
    (255.0, 255.0, 0.0),   // yellow
    (0.0, 255.0, 255.0),   // cyan
    (255.0, 0.0, 255.0),   // magenta
    (255.0, 255.0, 255.0), // white
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    /// 0-10: channels 1-5 control the light.
    Rgb,
    /// 11-60: one of the built-in colors, picked by CH7.
    Fixed,
    /// 61-110: hue fades round the color wheel, CH7 sets the speed.
    Gradient,
    /// 111-160: the built-in colors in turn, each fading in and out.
    Pulse,
    /// 161-210: the built-in colors in turn, switching instantly.
    Jump,
    /// 211-255: not in the manual. Shown like RGB mode.
    Unlisted,
}

impl Mode {
    pub fn from_value(v: u8) -> Mode {
        match v {
            0..=10 => Mode::Rgb,
            11..=60 => Mode::Fixed,
            61..=110 => Mode::Gradient,
            111..=160 => Mode::Pulse,
            161..=210 => Mode::Jump,
            _ => Mode::Unlisted,
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Mode::Rgb => "RGB",
            Mode::Fixed => "fixed color",
            Mode::Gradient => "gradient",
            Mode::Pulse => "pulse",
            Mode::Jump => "jump",
            Mode::Unlisted => "211-255 (not in manual)",
        }
    }

    /// Whether the light changes over time in this mode.
    pub fn is_animated(self) -> bool {
        matches!(self, Mode::Gradient | Mode::Pulse | Mode::Jump)
    }
}

/// Which built-in color CH7 picks in fixed-color mode: 0-255 split into 7 equal bands.
pub fn fixed_color_index(speed: u8) -> usize {
    (speed as usize * BUILT_IN_COLORS.len() / 256).min(BUILT_IN_COLORS.len() - 1)
}

/// Strobe flashes per second for CH5, or `None` when it isn't strobing (0-7).
pub fn strobe_rate(strobe: u8) -> Option<f64> {
    (strobe >= 8).then(|| 1.0 + (strobe - 8) as f64 / 247.0 * 19.0) // 1 Hz to 20 Hz
}

/// Linear from `slow` at speed 0 to `fast` at speed 255.
fn by_speed(speed: u8, slow: f64, fast: f64) -> f64 {
    slow + (fast - slow) * speed as f64 / 255.0
}

/// The light's output (0-255 per color) at `t` seconds, and whether it's
/// changing over time (so the window should keep redrawing).
pub fn output(v: &[u8], t: f64) -> ((f32, f32, f32), bool) {
    let ch = |i: usize| v.get(i).copied().unwrap_or(0);
    let mode = Mode::from_value(ch(5));
    let speed = ch(6);

    let (r, g, b) = match mode {
        Mode::Rgb | Mode::Unlisted => (ch(1) as f32, ch(2) as f32, ch(3) as f32),
        Mode::Fixed => BUILT_IN_COLORS[fixed_color_index(speed)],
        Mode::Gradient => {
            let period = by_speed(speed, 12.0, 0.5); // seconds round the wheel
            hue_to_rgb(((t / period).fract() * 360.0) as f32)
        }
        Mode::Pulse => {
            let period = by_speed(speed, 3.0, 0.2); // seconds per color
            let step = t / period;
            let (r, g, b) = BUILT_IN_COLORS[step as usize % BUILT_IN_COLORS.len()];
            let level = (std::f64::consts::PI * step.fract()).sin().powi(2) as f32;
            (r * level, g * level, b * level)
        }
        Mode::Jump => {
            let period = by_speed(speed, 2.0, 0.1);
            BUILT_IN_COLORS[(t / period) as usize % BUILT_IN_COLORS.len()]
        }
    };

    let mut level = ch(0) as f32 / 255.0;
    let rate = strobe_rate(ch(4));
    if let Some(rate) = rate {
        // A short flash at the start of each cycle.
        if (t * rate).fract() >= 0.25 {
            level = 0.0;
        }
    }
    ((r * level, g * level, b * level), mode.is_animated() || rate.is_some())
}

fn hue_to_rgb(hue: f32) -> (f32, f32, f32) {
    let h = hue / 60.0;
    let x = 1.0 - (h % 2.0 - 1.0).abs();
    let (r, g, b) = match h as u32 {
        0 => (1.0, x, 0.0),
        1 => (x, 1.0, 0.0),
        2 => (0.0, 1.0, x),
        3 => (0.0, x, 1.0),
        4 => (x, 0.0, 1.0),
        _ => (1.0, 0.0, x),
    };
    (r * 255.0, g * 255.0, b * 255.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    // dimmer, red, green, blue, strobe, mode, speed
    fn par(values: [u8; 7]) -> Vec<u8> {
        values.to_vec()
    }

    #[test]
    fn rgb_mode_follows_the_color_channels_scaled_by_the_dimmer() {
        let ((r, g, b), animated) = output(&par([255, 200, 100, 0, 0, 0, 0]), 1.0);
        assert_eq!((r, g, b), (200.0, 100.0, 0.0));
        assert!(!animated);
        let ((r, _, _), _) = output(&par([0, 200, 100, 0, 0, 0, 0]), 1.0);
        assert_eq!(r, 0.0, "dimmer at 0 is dark");
        let ((r, _, _), _) = output(&par([128, 255, 0, 0, 0, 10, 0]), 1.0);
        assert!((r - 128.0).abs() < 0.5, "10 is still RGB mode");
    }

    #[test]
    fn mode_ranges_match_the_manual() {
        assert_eq!([0, 10, 11, 60, 61, 110, 111, 160, 161, 210, 211].map(Mode::from_value), [
            Mode::Rgb, Mode::Rgb, Mode::Fixed, Mode::Fixed, Mode::Gradient, Mode::Gradient,
            Mode::Pulse, Mode::Pulse, Mode::Jump, Mode::Jump, Mode::Unlisted,
        ]);
    }

    #[test]
    fn fixed_color_mode_picks_one_of_seven_colors_by_channel_7() {
        assert_eq!(fixed_color_index(0), 0);
        assert_eq!(fixed_color_index(255), 6);
        let ((r, g, b), animated) = output(&par([255, 0, 0, 0, 0, 30, 255]), 3.0);
        assert_eq!((r, g, b), (255.0, 255.0, 255.0), "the last color is white");
        assert!(!animated);
    }

    #[test]
    fn strobe_is_off_below_8_and_faster_as_the_value_rises() {
        assert_eq!(strobe_rate(7), None);
        assert!(strobe_rate(8).unwrap() < strobe_rate(255).unwrap());
        let on = output(&par([255, 255, 0, 0, 8, 0, 0]), 0.1).0;
        let off = output(&par([255, 255, 0, 0, 8, 0, 0]), 0.5).0;
        assert_eq!((on.0, off.0), (255.0, 0.0));
    }

    #[test]
    fn jump_mode_changes_color_faster_at_higher_speed() {
        let color_at = |speed, t| output(&par([255, 0, 0, 0, 0, 180, speed]), t).0;
        assert_eq!(color_at(0, 0.0), color_at(0, 1.0), "slow: still the first color after 1 s");
        assert_ne!(color_at(255, 0.0), color_at(255, 0.15), "fast: already moved on");
    }
}
