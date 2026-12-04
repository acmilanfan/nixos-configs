use anyhow::{Context, Result};
use serde::Serialize;
use std::fs;
use std::process::Command;

pub const XREAL_VID: u16 = 0x3318;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum Model {
    #[serde(rename = "xreal-1s")]
    Xreal1s,
    #[serde(rename = "xreal-one-pro")]
    XrealOnePro,
    #[serde(rename = "xreal-one")]
    XrealOne,
    #[serde(rename = "xreal-air-2-pro")]
    XrealAir2Pro,
    #[serde(rename = "xreal-one-pro-plus")]
    XrealOneProPlus,
    #[serde(rename = "xreal-unknown")]
    XrealUnknown,
}

impl Model {
    pub fn id(self) -> &'static str {
        match self {
            Self::Xreal1s => "xreal-1s",
            Self::XrealOnePro => "xreal-one-pro",
            Self::XrealOne => "xreal-one",
            Self::XrealAir2Pro => "xreal-air-2-pro",
            Self::XrealOneProPlus => "xreal-one-pro-plus",
            Self::XrealUnknown => "xreal-unknown",
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Xreal1s => "XREAL 1S",
            Self::XrealOnePro => "XREAL One Pro",
            Self::XrealOne => "XREAL One",
            Self::XrealAir2Pro => "XREAL Air 2 Pro",
            Self::XrealOneProPlus => "XREAL One Pro+",
            Self::XrealUnknown => "XREAL (unknown model)",
        }
    }

    pub fn from_pid(pid: u16) -> Self {
        match pid {
            0x043D | 0x043E => Self::Xreal1s,
            0x0436 => Self::XrealOnePro,
            0x0438 => Self::XrealOne,
            0x0432 => Self::XrealAir2Pro,
            0x0444 => Self::XrealOneProPlus,
            _ => Self::XrealUnknown,
        }
    }

    pub fn supports_spatial(self) -> bool {
        !matches!(self, Self::XrealAir2Pro | Self::XrealUnknown)
    }

    pub fn panel_resolution(self) -> (u32, u32) {
        match self {
            Self::Xreal1s => (1920, 1200),
            Self::XrealOnePro | Self::XrealOne | Self::XrealAir2Pro | Self::XrealOneProPlus => {
                (1920, 1080)
            }
            Self::XrealUnknown => (0, 0),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct UsbDevice {
    pub vendor_id: u16,
    pub product_id: u16,
    pub product: String,
    pub model: Model,
}

pub fn list_usb_devices() -> Result<Vec<UsbDevice>> {
    #[cfg(target_os = "macos")]
    {
        list_macos()
    }
    #[cfg(target_os = "linux")]
    {
        list_linux()
    }
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    {
        Ok(Vec::new())
    }
}

pub fn detect_model() -> Result<Option<Model>> {
    Ok(list_usb_devices()?.into_iter().next().map(|d| d.model))
}

#[cfg(target_os = "macos")]
fn list_macos() -> Result<Vec<UsbDevice>> {
    let output = Command::new("/usr/sbin/ioreg")
        .args(["-p", "IOUSB", "-l", "-w0"])
        .output()
        .context("running ioreg")?;
    let text = String::from_utf8_lossy(&output.stdout);
    let mut devices = Vec::new();
    for block in text.split("+-o ") {
        if !block.contains("\"idVendor\" = 13080") {
            continue;
        }
        let pid = extract_number(block, "\"idProduct\" = ")
            .and_then(|n| u16::try_from(n).ok())
            .unwrap_or(0);
        let product = extract_string(block, "\"USB Product Name\" = ")
            .or_else(|| extract_string(block, "\"kUSBProductString\" = "))
            .unwrap_or_else(|| "XREAL".to_string());
        devices.push(UsbDevice {
            vendor_id: XREAL_VID,
            product_id: pid,
            product,
            model: Model::from_pid(pid),
        });
    }
    Ok(devices)
}

#[cfg(target_os = "linux")]
fn list_linux() -> Result<Vec<UsbDevice>> {
    let mut devices = Vec::new();
    let entries = fs::read_dir("/sys/bus/usb/devices").context("reading usb sysfs")?;
    for entry in entries.flatten() {
        let path = entry.path();
        let vendor = fs::read_to_string(path.join("idVendor"))
            .ok()
            .and_then(|s| u16::from_str_radix(s.trim(), 16).ok());
        if vendor != Some(XREAL_VID) {
            continue;
        }
        let pid = fs::read_to_string(path.join("idProduct"))
            .ok()
            .and_then(|s| u16::from_str_radix(s.trim(), 16).ok())
            .unwrap_or(0);
        let product = fs::read_to_string(path.join("product"))
            .map(|s| s.trim().to_string())
            .unwrap_or_else(|_| "XREAL".to_string());
        devices.push(UsbDevice {
            vendor_id: XREAL_VID,
            product_id: pid,
            product,
            model: Model::from_pid(pid),
        });
    }
    Ok(devices)
}

#[cfg(target_os = "macos")]
fn extract_number(block: &str, prefix: &str) -> Option<u64> {
    block
        .lines()
        .find_map(|line| {
            line.trim()
                .trim_start_matches('|')
                .trim()
                .strip_prefix(prefix)
        })
        .and_then(|s| s.trim().parse().ok())
}

#[cfg(target_os = "macos")]
fn extract_string(block: &str, prefix: &str) -> Option<String> {
    block
        .lines()
        .find_map(|line| {
            line.trim()
                .trim_start_matches('|')
                .trim()
                .strip_prefix(prefix)
        })
        .map(|s| s.trim().trim_matches('"').to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_known_pids() {
        assert_eq!(Model::from_pid(0x043D), Model::Xreal1s);
        assert_eq!(Model::from_pid(0x043E), Model::Xreal1s);
        assert_eq!(Model::from_pid(0x0436), Model::XrealOnePro);
        assert_eq!(Model::from_pid(0x0438), Model::XrealOne);
        assert_eq!(Model::from_pid(0x9999), Model::XrealUnknown);
    }
}
