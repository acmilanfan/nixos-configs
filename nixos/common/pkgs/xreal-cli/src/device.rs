use crate::model::Model;
use crate::protocol::{cmd, Client};
use anyhow::{bail, Context, Result};
use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
pub struct Status {
    pub model: Option<Model>,
    pub usb_product: Option<String>,
    pub usb_vendor_id: Option<u16>,
    pub usb_product_id: Option<u16>,
    pub device_id: Option<String>,
    pub firmware: Option<String>,
    pub dsp: Option<String>,
    pub space_mode: Option<String>,
    pub ultrawide: Option<bool>,
    pub stabilizer: Option<bool>,
    pub wear_detected: Option<bool>,
    pub depth_m: Option<f32>,
    pub fov_factor: Option<f32>,
    pub size_inches_est: Option<f32>,
    pub size_factor_min: Option<f32>,
    pub size_factor_max: Option<f32>,
    pub size_inches_min: Option<f32>,
    pub size_inches_max: Option<f32>,
    pub aspect_ratio: Option<i64>,
    pub aspect_count: Option<i64>,
    pub side_view: Option<i64>,
    pub translation: Option<f32>,
    pub display_config: Option<i64>,
    pub sim_diag_current_inches: Option<f32>,
    pub sim_diag_range_min_inches: Option<f32>,
    pub sim_diag_range_max_inches: Option<f32>,
}

impl Status {
    pub fn from_client(
        client: &mut Client,
        model: Option<Model>,
        usb_product: Option<String>,
        usb_pid: Option<u16>,
    ) -> Result<Self> {
        let device_id = get_text(client, cmd::GET_ID).ok();
        let firmware = get_text(client, cmd::GET_SOFTWARE).ok();
        let dsp = get_text(client, cmd::GET_DSP).ok();

        let space_mode_raw = get_int(client, cmd::GET_SPACE_MODE).ok();
        let ultrawide = get_int(client, cmd::GET_ULTRAWIDE).ok().map(|v| v != 0);
        let stabilizer = get_int(client, cmd::GET_STABILIZER).ok().map(|v| v != 0);
        let wear_detected = get_int(client, cmd::GET_WEAR).ok().map(|v| v != 0);
        let depth_m = get_float(client, cmd::GET_DEPTH).ok().map(|v| v as f32);
        let fov_factor = get_float(client, cmd::GET_FOV).ok().map(|v| v as f32);
        let aspect_ratio = get_int(client, cmd::GET_ASPECT).ok();
        let aspect_count = get_int(client, cmd::GET_ASPECT_COUNT).ok();
        let side_view = get_int(client, cmd::GET_SIDE_VIEW).ok();
        let translation = get_float(client, cmd::GET_TRANSLATION)
            .ok()
            .map(|v| v as f32);
        let display_config = get_int(client, cmd::GET_DISPLAY_CONFIG).ok();
        let sim_diag_current_inches = get_float(client, cmd::GET_SIM_DIAG_CURRENT)
            .ok()
            .map(|v| v as f32);
        let sim_diag_range = client
            .get(cmd::GET_SIM_DIAG_RANGE)
            .ok()
            .map(|p| p.floats())
            .unwrap_or_default();
        let sim_diag_range_min_inches = sim_diag_range.first().copied();
        let sim_diag_range_max_inches = sim_diag_range.get(1).copied();
        let size_range = client
            .get(cmd::GET_SIZE_RANGE)
            .ok()
            .map(|p| p.floats())
            .unwrap_or_default();
        let size_factor_min = size_range.first().copied();
        let size_factor_max = size_range.get(1).copied();

        let size_inches_est = sim_diag_current_inches;
        let size_inches_min = sim_diag_range_min_inches;
        let size_inches_max = sim_diag_range_max_inches;

        Ok(Self {
            model,
            usb_product,
            usb_vendor_id: Some(crate::model::XREAL_VID),
            usb_product_id: usb_pid,
            device_id,
            firmware,
            dsp,
            space_mode: space_mode_raw.map(space_mode_name),
            ultrawide,
            stabilizer,
            wear_detected,
            depth_m,
            fov_factor,
            size_inches_est,
            size_factor_min,
            size_factor_max,
            size_inches_min,
            size_inches_max,
            aspect_ratio,
            aspect_count,
            side_view,
            translation,
            display_config,
            sim_diag_current_inches,
            sim_diag_range_min_inches,
            sim_diag_range_max_inches,
        })
    }
}

pub fn read_status(
    model: Option<Model>,
    product: Option<String>,
    pid: Option<u16>,
) -> Result<Status> {
    let mut client = Client::connect()?;
    Status::from_client(&mut client, model, product, pid)
}

pub fn get_text(client: &mut Client, magic: u16) -> Result<String> {
    let property = client.get(magic)?;
    property
        .text()
        .map(str::to_string)
        .with_context(|| format!("command 0x{magic:04x} did not return text"))
}

pub fn get_int(client: &mut Client, magic: u16) -> Result<i64> {
    let property = client.get(magic)?;
    Ok(property.int_or_zero())
}

pub fn get_float(client: &mut Client, magic: u16) -> Result<f64> {
    let property = client.get(magic)?;
    property
        .float()
        .with_context(|| format!("command 0x{magic:04x} did not return a number"))
}

pub fn space_mode_name(value: i64) -> String {
    match value {
        0 => "anchor",
        1 => "follow",
        2 => "sideview",
        3 => "ultrawide",
        other => return format!("unknown({other})"),
    }
    .to_string()
}

pub fn space_mode_value(name: &str) -> Result<u8> {
    match name.to_ascii_lowercase().as_str() {
        "anchor" | "hover" => Ok(0),
        "follow" => Ok(1),
        "sideview" | "side-view" => Ok(2),
        "ultrawide" | "ultra-wide" => Ok(3),
        other => bail!("unknown spatial mode {other:?}; use anchor, follow, sideview or ultrawide"),
    }
}

pub struct ModeChange {
    pub requested: String,
    pub actual: Option<String>,
}

pub fn set_mode(client: &mut Client, mode: &str) -> Result<ModeChange> {
    let value = space_mode_value(mode)?;
    if value == 3 {
        client.set_numeric(cmd::SET_ULTRAWIDE, 1)?;
    } else {
        let ultrawide = get_int(client, cmd::GET_ULTRAWIDE).unwrap_or(0) != 0;
        if ultrawide {
            client.set_numeric(cmd::SET_ULTRAWIDE, 0)?;
        }
        client.set_numeric(cmd::SET_SPACE_MODE, value)?;
    }
    let actual_raw = get_int(client, cmd::GET_SPACE_MODE).ok();
    let actual = actual_raw.map(space_mode_name);
    if let (Some(actual), Some(requested)) = (&actual, Some(space_mode_name(value as i64))) {
        if actual != &requested {
            bail!("mode readback mismatch: requested {requested}, got {actual}");
        }
    }
    Ok(ModeChange {
        requested: space_mode_name(value as i64),
        actual,
    })
}

pub fn set_ultrawide(client: &mut Client, enabled: bool) -> Result<Option<bool>> {
    client.set_numeric(cmd::SET_ULTRAWIDE, u8::from(enabled))?;
    Ok(get_int(client, cmd::GET_ULTRAWIDE).ok().map(|v| v != 0))
}

pub fn set_distance(client: &mut Client, meters: f32) -> Result<f32> {
    if !(1.0..=10.0).contains(&meters) {
        bail!("distance must be between 1.0 and 10.0 metres");
    }
    client.set_float(cmd::SET_DEPTH, meters)?;
    let actual = get_float(client, cmd::GET_DEPTH)? as f32;
    if (actual - meters).abs() > 0.05 {
        bail!("distance readback mismatch: requested {meters:.2} m, got {actual:.2} m");
    }
    Ok(actual)
}

pub fn factor_range(client: &mut Client) -> Result<(f32, f32)> {
    let values = client.get(cmd::GET_SIZE_RANGE)?.floats();
    match (values.first(), values.get(1)) {
        (Some(min), Some(max)) if *min > 0.0 && *max >= *min => Ok((*min, *max)),
        _ => Ok((0.8, 1.3)),
    }
}

pub fn set_fov(client: &mut Client, factor: f32) -> Result<f32> {
    let (min, max) = factor_range(client)?;
    if !(min..=max).contains(&factor) {
        bail!(
            "screen-size factor must be between {min:.3} and {max:.3} on this display; \
             at the current distance use `xreal get size-range` for the supported inches"
        );
    }
    client.set_float(cmd::SET_FOV, factor)?;
    let actual = get_float(client, cmd::GET_FOV)? as f32;
    if (actual - factor).abs() > 0.01 {
        bail!("screen-size readback mismatch: requested {factor:.3}, got {actual:.3}");
    }
    Ok(actual)
}

pub fn size_ranges(client: &mut Client) -> Result<(f32, f32, f32, f32)> {
    let factors = client.get(cmd::GET_SIZE_RANGE)?.floats();
    let inches = client.get(cmd::GET_SIM_DIAG_RANGE)?.floats();
    match (
        factors.first(),
        factors.get(1),
        inches.first(),
        inches.get(1),
    ) {
        (Some(fmin), Some(fmax), Some(imin), Some(imax)) if *fmax > *fmin && *imax > *imin => {
            Ok((*fmin, *fmax, *imin, *imax))
        }
        _ => bail!("could not read the display's screen-size range"),
    }
}

pub fn size_inches_to_factor(
    inches: f32,
    factor_min: f32,
    factor_max: f32,
    inches_min: f32,
    inches_max: f32,
) -> Result<f32> {
    if inches < inches_min || inches > inches_max {
        bail!(
            "{inches:.1} in at the current distance is outside the supported {inches_min:.1}..{inches_max:.1} in range"
        );
    }
    Ok(factor_min + (inches - inches_min) / (inches_max - inches_min) * (factor_max - factor_min))
}

pub fn set_stabilizer(client: &mut Client, enabled: bool) -> Result<Option<bool>> {
    client.set_numeric(cmd::SET_STABILIZER, u8::from(enabled))?;
    Ok(get_int(client, cmd::GET_STABILIZER).ok().map(|v| v != 0))
}

pub fn set_wear(client: &mut Client, enabled: bool) -> Result<Option<bool>> {
    client.set_numeric(cmd::SET_WEAR, u8::from(enabled))?;
    Ok(get_int(client, cmd::GET_WEAR).ok().map(|v| v != 0))
}

/// Brightness has no documented getter on any current implementation. The
/// command is accepted by the glasses but cannot be verified from the host.
pub fn set_brightness(client: &mut Client, level: u8) -> Result<()> {
    if level > 9 {
        bail!("brightness must be between 0 and 9");
    }
    client.set_numeric(cmd::SET_BRIGHTNESS, level)?;
    Ok(())
}

/// Electrochromic lens tint has no documented getter either.
pub fn set_dimmer(client: &mut Client, level: u8) -> Result<()> {
    if level > 2 {
        bail!("dimmer must be 0 (clear), 1 (shade) or 2 (theatre)");
    }
    client.set_numeric(cmd::SET_DIMMER, level)?;
    Ok(())
}

pub fn recenter(client: &mut Client) -> Result<()> {
    client.recenter()?;
    Ok(())
}

pub fn capability_rows(model: Option<Model>) -> Vec<Capability> {
    let spatial = model.map(|m| m.supports_spatial()).unwrap_or(true);
    vec![
        Capability::new(
            "device info",
            "verified",
            "device id, firmware and DSP read back over TCP",
        )
        .models(model),
        Capability::new("wear detection", "verified", "get/set; readback available")
            .models(model)
            .available(spatial),
        Capability::new(
            "screen distance",
            "verified",
            "1.0-10.0 m; float get/set with readback",
        )
        .models(model)
        .available(spatial),
        Capability::new(
            "screen size / FOV factor",
            "verified",
            "0.35-1.30 factor; derived inches are estimated",
        )
        .models(model)
        .available(spatial),
        Capability::new(
            "follow / anchor / sideview / ultrawide",
            "verified",
            "spatial mode get/set; ultrawide toggles EDID",
        )
        .models(model)
        .available(spatial),
        Capability::new(
            "stabilizer / EIS",
            "verified",
            "get/set; readback available",
        )
        .models(model)
        .available(spatial),
        Capability::new(
            "recenter",
            "verified by existing projects",
            "no host readback; confirm visually",
        )
        .models(model)
        .available(spatial),
        Capability::new(
            "brightness",
            "write-only",
            "0-9; no getter, so the CLI cannot verify the result",
        )
        .models(model),
        Capability::new(
            "electrochromic dimmer",
            "write-only",
            "0 clear, 1 shade, 2 theatre; no getter",
        )
        .models(model),
        Capability::new(
            "IPD",
            "unsupported",
            "software IPD is an OSD setting; no documented host command",
        )
        .models(model),
        Capability::new(
            "color temperature",
            "experimental",
            "firmware exposes 9 levels, but no command ID is documented",
        )
        .models(model),
        Capability::new(
            "volume",
            "host-side",
            "no hardware TCP command found; use the USB audio device",
        )
        .models(model),
        Capability::new(
            "refresh rate",
            "host-side / experimental",
            "set the host display mode; the EDID setter is experimental",
        )
        .models(model),
        Capability::new(
            "follow sensitivity",
            "unsupported",
            "no documented command found in open implementations",
        )
        .models(model),
    ]
}

#[derive(Debug, Clone, Serialize)]
pub struct Capability {
    pub feature: &'static str,
    pub status: &'static str,
    pub notes: &'static str,
    #[serde(skip)]
    pub model: Option<Model>,
    #[serde(skip)]
    pub available: bool,
}

impl Capability {
    fn new(feature: &'static str, status: &'static str, notes: &'static str) -> Self {
        Self {
            feature,
            status,
            notes,
            model: None,
            available: true,
        }
    }

    fn models(mut self, model: Option<Model>) -> Self {
        self.model = model;
        self
    }

    fn available(mut self, available: bool) -> Self {
        self.available = available;
        self
    }
}

pub fn print_capabilities(model: Option<Model>) {
    for row in capability_rows(model) {
        if !row.available {
            continue;
        }
        println!("{:<32} {:<26} {}", row.feature, row.status, row.notes);
    }
}
