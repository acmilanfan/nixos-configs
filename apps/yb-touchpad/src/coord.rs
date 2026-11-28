//! evdev absolute range -> logical screen coordinate mapping (pure).

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl Rect {
    pub fn contains(&self, x: f64, y: f64) -> bool {
        x >= self.x as f64
            && x < (self.x + self.width) as f64
            && y >= self.y as f64
            && y < (self.y + self.height) as f64
    }
}

#[derive(Clone, Copy, Debug)]
pub struct DeviceRange {
    pub x_min: i32,
    pub x_max: i32,
    pub y_min: i32,
    pub y_max: i32,
}

/// Map a raw evdev touch position into logical monitor coordinates.
///
/// The raw panel is always in its native orientation; the compositor rotates
/// it with the output transform (wlroots' `apply_output_transform`, values
/// 0-7) and libinput applies the device calibration matrix first. The top
/// panel's udev rule carries a 180-degree matrix, so `invert` mirrors both
/// axes before the output transform. Linear across the device range, result
/// clamped to the monitor rect.
pub fn device_to_screen(
    x: f64,
    y: f64,
    range: DeviceRange,
    monitor: Rect,
    transform: u8,
    invert: bool,
) -> (f64, f64) {
    let xr = (range.x_max - range.x_min).max(1) as f64;
    let yr = (range.y_max - range.y_min).max(1) as f64;
    let mut fx = ((x - range.x_min as f64) / xr).clamp(0.0, 1.0);
    let mut fy = ((y - range.y_min as f64) / yr).clamp(0.0, 1.0);

    // libinput calibration runs before the compositor's output transform.
    if invert {
        fx = 1.0 - fx;
        fy = 1.0 - fy;
    }

    // wlroots apply_output_transform (width = height = 1).
    let (dx, dy) = match transform & 7 {
        1 => (1.0 - fy, fx),
        2 => (1.0 - fx, 1.0 - fy),
        3 => (fy, 1.0 - fx),
        4 => (1.0 - fx, fy),
        5 => (fy, fx),
        6 => (fx, 1.0 - fy),
        7 => (1.0 - fy, 1.0 - fx),
        _ => (fx, fy),
    };

    (
        monitor.x as f64 + dx * monitor.width as f64,
        monitor.y as f64 + dy * monitor.height as f64,
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const RANGE: DeviceRange = DeviceRange { x_min: 0, x_max: 1919, y_min: 0, y_max: 1199 };
    const MON: Rect = Rect { x: 0, y: 0, width: 1920, height: 1200 };

    fn map(x: f64, y: f64, transform: u8, invert: bool) -> (f64, f64) {
        device_to_screen(x, y, RANGE, MON, transform, invert)
    }

    #[test]
    fn corners_map_to_corners() {
        assert_eq!(map(0.0, 0.0, 0, false), (0.0, 0.0));
        assert_eq!(map(1919.0, 1199.0, 0, false), (1920.0, 1200.0));
    }

    #[test]
    fn center_maps_to_center() {
        assert_eq!(map(959.5, 599.5, 0, false), (960.0, 600.0));
    }

    #[test]
    fn nonzero_min_range() {
        // Yoga Book touch ranges may not start at 0
        let r = DeviceRange { x_min: 30, x_max: 949, y_min: 20, y_max: 619 };
        let m = Rect { x: 1920, y: 0, width: 1920, height: 1200 };
        assert_eq!(device_to_screen(30.0, 20.0, r, m, 0, false), (1920.0, 0.0));
        assert_eq!(device_to_screen(949.0, 619.0, r, m, 0, false), (3840.0, 1200.0));
    }

    #[test]
    fn out_of_range_clamps() {
        assert_eq!(map(-100.0, 5000.0, 0, false), (0.0, 1200.0));
        assert_eq!(map(99999.0, 0.0, 0, false), (1920.0, 0.0));
    }

    #[test]
    fn degenerate_range_no_panic() {
        let r = DeviceRange { x_min: 5, x_max: 5, y_min: 5, y_max: 5 };
        assert_eq!(device_to_screen(5.0, 5.0, r, MON, 0, false), (0.0, 0.0));
    }

    #[test]
    fn transform_90_maps_raw_top_left_to_logical_top_right() {
        assert_eq!(map(0.0, 0.0, 1, false), (1920.0, 0.0));
        assert_eq!(map(1919.0, 1199.0, 1, false), (0.0, 1200.0));
    }

    #[test]
    fn transform_180_flips_both_axes() {
        assert_eq!(map(0.0, 0.0, 2, false), (1920.0, 1200.0));
        assert_eq!(map(1919.0, 1199.0, 2, false), (0.0, 0.0));
    }

    #[test]
    fn transform_270_maps_raw_top_left_to_logical_bottom_left() {
        assert_eq!(map(0.0, 0.0, 3, false), (0.0, 1200.0));
        assert_eq!(map(1919.0, 1199.0, 3, false), (1920.0, 0.0));
    }

    #[test]
    fn top_panel_inversion_flips_both_axes() {
        // udev calibration matrix "-1 0 1 0 -1 1": x' = 1 - x, y' = 1 - y
        assert_eq!(map(0.0, 0.0, 0, true), (1920.0, 1200.0));
        assert_eq!(map(959.5, 599.5, 0, true), (960.0, 600.0));
    }

    #[test]
    fn inversion_composes_with_output_transform() {
        // invert first, then the 90-degree output transform
        assert_eq!(map(0.0, 0.0, 1, true), (0.0, 1200.0));
        assert_eq!(map(1919.0, 1199.0, 1, true), (1920.0, 0.0));
    }

    #[test]
    fn flipped_transforms_are_supported() {
        assert_eq!(map(0.0, 0.0, 4, false), (1920.0, 0.0));
        assert_eq!(map(0.0, 0.0, 5, false), (0.0, 0.0));
        assert_eq!(map(0.0, 0.0, 6, false), (0.0, 1200.0));
        assert_eq!(map(0.0, 0.0, 7, false), (1920.0, 1200.0));
    }

    #[test]
    fn transform_center_stays_centered() {
        for transform in 0..=7 {
            assert_eq!(map(959.5, 599.5, transform, false), (960.0, 600.0));
        }
    }

    #[test]
    fn rect_contains() {
        assert!(MON.contains(0.0, 0.0));
        assert!(MON.contains(1919.9, 1199.9));
        assert!(!MON.contains(1920.0, 0.0));
        assert!(!MON.contains(10.0, 1200.0));
    }
}
