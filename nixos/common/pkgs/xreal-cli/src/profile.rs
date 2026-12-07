use crate::device::{self, Status};
use crate::model::Model;
use crate::protocol::Client;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct HostProfile {
    /// Optional macOS command/profile name for the existing display automation.
    pub macos: Option<String>,
    /// Optional Linux compositor command or profile.
    pub linux: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct Profile {
    pub model: Option<String>,
    /// OSD-only metadata: the hardware IPD adjustment has no documented host command.
    pub ipd_mm: Option<f32>,
    pub distance_m: Option<f32>,
    pub size_inches: Option<f32>,
    pub fov_factor: Option<f32>,
    pub spatial_mode: Option<String>,
    pub stabilizer: Option<bool>,
    pub wear_detection: Option<bool>,
    pub brightness: Option<u8>,
    pub dimmer: Option<String>,
    pub color_temperature_k: Option<u32>,
    pub refresh_hz: Option<u32>,
    pub host: Option<HostProfile>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct ProfilesFile {
    #[serde(default)]
    pub profiles: BTreeMap<String, Profile>,
}

/// The base profiles. Home Manager links this file into the read-only Nix
/// store, so the CLI never writes it.
pub fn profiles_path() -> PathBuf {
    if let Some(path) = std::env::var_os("XREAL_CONFIG") {
        return PathBuf::from(path);
    }
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".config")))
        .unwrap_or_else(|| PathBuf::from("."));
    base.join("xreal").join("profiles.toml")
}

/// Writable overrides next to the base file: `profile save` and `set-ipd`
/// write here, and its fields win over the base profile of the same name.
pub fn local_profiles_path() -> PathBuf {
    if let Some(path) = std::env::var_os("XREAL_LOCAL_CONFIG") {
        return PathBuf::from(path);
    }
    profiles_path().with_file_name("profiles.local.toml")
}

fn read_file(path: &Path) -> Result<ProfilesFile> {
    if !path.is_file() {
        return Ok(ProfilesFile::default());
    }
    let text = fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))?;
    toml::from_str(&text).with_context(|| format!("parsing {}", path.display()))
}

impl Profile {
    /// Fields set in `over` replace this profile's; unset ones are kept.
    fn overlay(&mut self, over: &Profile) {
        macro_rules! take {
            ($($field:ident),*) => {
                $(if over.$field.is_some() { self.$field = over.$field.clone(); })*
            };
        }
        take!(
            model, ipd_mm, distance_m, size_inches, fov_factor, spatial_mode, stabilizer,
            wear_detection, brightness, dimmer, color_temperature_k, refresh_hz, host
        );
    }
}

fn merge(mut base: ProfilesFile, local: ProfilesFile) -> ProfilesFile {
    for (name, over) in local.profiles {
        base.profiles.entry(name).or_default().overlay(&over);
    }
    base
}

fn load_from(base: &Path, local: &Path) -> Result<ProfilesFile> {
    Ok(merge(read_file(base)?, read_file(local)?))
}

/// Base profiles with the local overrides applied.
pub fn load() -> Result<ProfilesFile> {
    load_from(&profiles_path(), &local_profiles_path())
}

/// Only the local overrides, for editing and writing back.
pub fn load_local() -> Result<ProfilesFile> {
    read_file(&local_profiles_path())
}

fn save_to(path: &Path, file: &ProfilesFile) -> Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).with_context(|| format!("creating {}", parent.display()))?;
    }
    let text = toml::to_string_pretty(file).context("serializing profiles")?;
    let tmp = path.with_extension(format!("toml.tmp.{}", std::process::id()));
    fs::write(&tmp, text).with_context(|| format!("writing {}", tmp.display()))?;
    fs::rename(&tmp, path).with_context(|| format!("replacing {}", path.display()))
}

/// Write the local overrides (never the base file).
pub fn save_local(file: &ProfilesFile) -> Result<PathBuf> {
    let path = local_profiles_path();
    save_to(&path, file)?;
    Ok(path)
}

pub fn capture(status: &Status) -> Profile {
    Profile {
        model: status.model.map(|m| m.id().to_string()),
        ipd_mm: None,
        distance_m: status.depth_m,
        size_inches: status.size_inches_est,
        fov_factor: status.fov_factor,
        spatial_mode: status.space_mode.clone(),
        stabilizer: status.stabilizer,
        wear_detection: status.wear_detected,
        brightness: None,
        dimmer: None,
        color_temperature_k: None,
        refresh_hz: None,
        host: None,
    }
}

pub fn diff(profile: &Profile, status: &Status) -> Vec<String> {
    let mut out = Vec::new();
    if let Some(model) = &profile.model {
        let actual = status.model.map(|m| m.id());
        if actual != Some(model.as_str()) {
            out.push(format!(
                "model: profile {model}, connected {}",
                actual.unwrap_or("unknown")
            ));
        }
    }
    compare_f32(
        "distance_m",
        profile.distance_m,
        status.depth_m,
        0.01,
        &mut out,
    );
    compare_f32(
        "fov_factor",
        profile.fov_factor,
        status.fov_factor,
        0.005,
        &mut out,
    );
    compare_f32(
        "size_inches",
        profile.size_inches,
        status.size_inches_est,
        0.2,
        &mut out,
    );
    compare(
        "spatial_mode",
        profile.spatial_mode.as_deref(),
        status.space_mode.as_deref(),
        &mut out,
    );
    compare(
        "stabilizer",
        profile.stabilizer,
        status.stabilizer,
        &mut out,
    );
    compare(
        "wear_detection",
        profile.wear_detection,
        status.wear_detected,
        &mut out,
    );
    if let Some(ipd) = profile.ipd_mm {
        out.push(format!(
            "ipd: profile records {ipd:.1} mm (OSD-only; not applied by the CLI)"
        ));
    }
    if let Some(k) = profile.color_temperature_k {
        out.push(format!(
            "color_temperature: profile records {k} K (no verified host command)"
        ));
    }
    if let Some(hz) = profile.refresh_hz {
        out.push(format!(
            "refresh: profile records {hz} Hz (host-side display setting)"
        ));
    }
    if out.is_empty() {
        out.push("no differences in host-controllable fields".to_string());
    }
    out
}

fn compare_f32(
    name: &str,
    want: Option<f32>,
    actual: Option<f32>,
    tolerance: f32,
    out: &mut Vec<String>,
) {
    if let Some(want) = want {
        match actual {
            Some(actual) if (actual - want).abs() <= tolerance => {}
            Some(actual) => out.push(format!("{name}: profile {want:.3}, connected {actual:.3}")),
            None => out.push(format!("{name}: profile {want:.3}, connected unavailable")),
        }
    }
}

fn compare<T: PartialEq + std::fmt::Debug>(
    name: &str,
    want: Option<T>,
    actual: Option<T>,
    out: &mut Vec<String>,
) {
    if let Some(want) = want {
        if actual.as_ref() != Some(&want) {
            out.push(format!("{name}: profile {want:?}, connected {actual:?}"));
        }
    }
}

pub struct ApplyReport {
    pub applied: Vec<String>,
    pub manual: Vec<String>,
    pub skipped: Vec<String>,
}

pub fn apply(
    profile_name: &str,
    profile: &Profile,
    client: &mut Client,
    model: Option<Model>,
    dry_run: bool,
) -> Result<ApplyReport> {
    let mut report = ApplyReport {
        applied: Vec::new(),
        manual: Vec::new(),
        skipped: Vec::new(),
    };

    if let Some(want) = &profile.model {
        let actual = model.map(|m| m.id());
        if actual != Some(want.as_str()) {
            bail!(
                "profile {profile_name} is for {want}, connected model is {}; refusing to apply",
                actual.unwrap_or("unknown")
            );
        }
    }

    if let Some(ipd) = profile.ipd_mm {
        report.manual.push(format!(
            "IPD {ipd:.1} mm: set OSD > Spatial Screen > IPD Adjustment manually (no host command)"
        ));
    }
    if let Some(k) = profile.color_temperature_k {
        report
            .skipped
            .push(format!("color temperature {k} K: no verified command ID"));
    }
    if let Some(hz) = profile.refresh_hz {
        report.skipped.push(format!(
            "refresh {hz} Hz: host-side display setting; use the OS/BetterDisplay/Crisp"
        ));
    }
    if let Some(host) = &profile.host {
        #[cfg(target_os = "macos")]
        if let Some(cmd) = &host.macos {
            report.manual.push(format!(
                "macOS host profile: {cmd} (run from your display automation)"
            ));
        }
        #[cfg(target_os = "linux")]
        if let Some(cmd) = &host.linux {
            report.manual.push(format!(
                "Linux host profile: {cmd} (run from your compositor config)"
            ));
        }
    }

    if dry_run {
        if profile.distance_m.is_some() {
            report.applied.push("would set screen distance".into());
        }
        if profile.size_inches.is_some() || profile.fov_factor.is_some() {
            report.applied.push("would set screen size/FOV".into());
        }
        if profile.spatial_mode.is_some() {
            report.applied.push("would set spatial mode".into());
        }
        if profile.stabilizer.is_some() {
            report.applied.push("would set stabilizer".into());
        }
        if profile.wear_detection.is_some() {
            report.applied.push("would set wear detection".into());
        }
        if profile.brightness.is_some() {
            report
                .applied
                .push("would set brightness (write-only)".into());
        }
        if profile.dimmer.is_some() {
            report
                .applied
                .push("would set lens dimmer (write-only)".into());
        }
        return Ok(report);
    }

    if let Some(distance) = profile.distance_m {
        let actual = device::set_distance(client, distance)?;
        report.applied.push(format!("distance: {actual:.2} m"));
    }

    if let Some(inches) = profile.size_inches {
        let distance = profile
            .distance_m
            .or_else(|| {
                device::get_float(client, crate::protocol::cmd::GET_DEPTH)
                    .ok()
                    .map(|v| v as f32)
            })
            .context("screen size in inches needs a known distance")?;
        let (fmin, fmax, imin, imax) = device::size_ranges(client)?;
        let factor = device::size_inches_to_factor(inches, fmin, fmax, imin, imax)?;
        let actual = device::set_fov(client, factor)?;
        report.applied.push(format!(
            "size: {inches:.1} in at {distance:.2} m -> FOV factor {actual:.3} (estimated)"
        ));
    } else if let Some(factor) = profile.fov_factor {
        let actual = device::set_fov(client, factor)?;
        report.applied.push(format!("size: FOV factor {actual:.3}"));
    }

    if let Some(mode) = &profile.spatial_mode {
        let change = device::set_mode(client, mode)?;
        report.applied.push(format!(
            "mode: {} (readback {})",
            change.requested,
            change.actual.as_deref().unwrap_or("unavailable")
        ));
    }

    if let Some(enabled) = profile.stabilizer {
        let actual = device::set_stabilizer(client, enabled)?;
        report.applied.push(format!("stabilizer: {actual:?}"));
    }

    if let Some(enabled) = profile.wear_detection {
        let actual = device::set_wear(client, enabled)?;
        report.applied.push(format!("wear detection: {actual:?}"));
    }

    if let Some(level) = profile.brightness {
        device::set_brightness(client, level)?;
        report.applied.push(format!(
            "brightness: sent {level} (write-only; no readback)"
        ));
    }

    if let Some(level) = &profile.dimmer {
        let value = match level.to_ascii_lowercase().as_str() {
            "clear" | "0" => 0,
            "shade" | "1" => 1,
            "theatre" | "theater" | "dark" | "2" => 2,
            other => bail!("unknown dimmer level {other:?}; use clear, shade or theatre"),
        };
        device::set_dimmer(client, value)?;
        report
            .applied
            .push(format!("dimmer: sent {level} (write-only; no readback)"));
    }

    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("xreal-profile-{}-{name}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    const BASE: &str = r#"
[profiles.work]
model = "onepro"
distance_m = 3.0
ipd_mm = 64.0

[profiles.work.host]
linux = "base-linux"
"#;

    #[test]
    fn local_fields_override_base_and_keep_the_rest() {
        let dir = scratch("overlay");
        let base = dir.join("profiles.toml");
        let local = dir.join("profiles.local.toml");
        fs::write(&base, BASE).unwrap();
        fs::write(&local, "[profiles.work]\nipd_mm = 66.0\n\n[profiles.mine]\ndistance_m = 2.0\n").unwrap();

        let merged = load_from(&base, &local).unwrap();
        let work = &merged.profiles["work"];
        assert_eq!(work.ipd_mm, Some(66.0));
        assert_eq!(work.distance_m, Some(3.0));
        assert_eq!(work.model.as_deref(), Some("onepro"));
        assert_eq!(work.host.as_ref().and_then(|h| h.linux.as_deref()), Some("base-linux"));
        assert_eq!(merged.profiles["mine"].distance_m, Some(2.0));
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn missing_files_load_as_empty() {
        let dir = scratch("missing");
        let merged = load_from(&dir.join("a.toml"), &dir.join("b.toml")).unwrap();
        assert!(merged.profiles.is_empty());
        fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn saving_writes_only_the_local_file() {
        let dir = scratch("save");
        let base = dir.join("profiles.toml");
        let local = dir.join("sub").join("profiles.local.toml");
        fs::write(&base, BASE).unwrap();

        let mut overrides = ProfilesFile::default();
        overrides.profiles.insert(
            "work".into(),
            Profile { ipd_mm: Some(67.5), ..Profile::default() },
        );
        save_to(&local, &overrides).unwrap();

        assert_eq!(fs::read_to_string(&base).unwrap(), BASE);
        let written = read_file(&local).unwrap();
        assert_eq!(written.profiles.len(), 1);
        assert_eq!(written.profiles["work"].distance_m, None);
        assert_eq!(load_from(&base, &local).unwrap().profiles["work"].ipd_mm, Some(67.5));
        let leftovers: Vec<_> = fs::read_dir(local.parent().unwrap())
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| e.file_name().to_string_lossy().contains(".tmp."))
            .collect();
        assert!(leftovers.is_empty());
        fs::remove_dir_all(&dir).unwrap();
    }
}
