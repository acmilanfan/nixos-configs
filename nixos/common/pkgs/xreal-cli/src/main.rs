mod device;
mod model;
mod profile;
mod protocol;

use anyhow::{bail, Context, Result};
use clap::{CommandFactory, Parser, Subcommand};
use model::{Model, UsbDevice};
use protocol::{cmd, Client};
use serde::Serialize;

#[derive(Debug, Parser)]
#[command(
    name = "xreal",
    version,
    about = "Unofficial XREAL One-series control CLI"
)]
struct Cli {
    /// Emit JSON where the command supports it.
    #[arg(long, global = true)]
    json: bool,

    #[command(subcommand)]
    command: Commands,
}

#[derive(Debug, Subcommand)]
enum Commands {
    /// List XREAL USB devices.
    Devices,
    /// Show model, serial, firmware and DSP versions.
    Info,
    /// Show the verified/experimental capability matrix.
    Capabilities,
    /// Read all currently readable hardware settings.
    Status,
    /// Read one field.
    Get {
        /// id, firmware, dsp, model, wear, stabilizer, mode, ultrawide, aspect,
        /// distance, size, size-inches, display-config, sim-diag.
        field: String,
    },
    /// Change one ordinary, reversible user-facing setting.
    Set { field: String, value: String },
    /// Ask the glasses to recenter the spatial canvas.
    Recenter,
    /// Save, apply or compare a TOML profile.
    Profile {
        #[command(subcommand)]
        command: ProfileCommands,
    },
    /// Print shell completions.
    Completions {
        #[arg(value_enum)]
        shell: clap_complete::Shell,
    },
}

#[derive(Debug, Subcommand)]
enum ProfileCommands {
    /// Save the connected glasses' current readable settings.
    Save {
        name: String,
        #[arg(long)]
        force: bool,
    },
    /// Apply a profile to the connected glasses.
    Apply {
        name: String,
        #[arg(long)]
        dry_run: bool,
    },
    /// Compare a profile with the connected glasses.
    Diff { name: String },
    /// Store the measured IPD in a profile as OSD-only metadata.
    SetIpd { name: String, mm: f32 },
    /// List stored profiles.
    List,
}

fn main() {
    let cli = Cli::parse();
    if let Err(error) = run(cli) {
        eprintln!("xreal: {error:#}");
        std::process::exit(1);
    }
}

fn run(cli: Cli) -> Result<()> {
    match cli.command {
        Commands::Devices => devices(),
        Commands::Info => info(cli.json),
        Commands::Capabilities => capabilities(cli.json),
        Commands::Status => status(cli.json),
        Commands::Get { field } => get(&field, cli.json),
        Commands::Set { field, value } => set(&field, &value),
        Commands::Recenter => recenter(),
        Commands::Profile { command } => profile_command(command),
        Commands::Completions { shell } => {
            let mut command = Cli::command();
            clap_complete::generate(shell, &mut command, "xreal", &mut std::io::stdout());
            Ok(())
        }
    }
}

fn usb_device() -> Result<Option<UsbDevice>> {
    Ok(model::list_usb_devices()?.into_iter().next())
}

fn model_from_usb(usb: &Option<UsbDevice>) -> Option<Model> {
    usb.as_ref().map(|d| d.model)
}

fn devices() -> Result<()> {
    let devices = model::list_usb_devices()?;
    if devices.is_empty() {
        println!("no XREAL USB device found");
        println!(
            "hint: connect the glasses and check `system_profiler SPUSBDataType`/`lsusb` for 3318:"
        );
        if let Ok(client) = Client::connect() {
            drop(client);
            println!("the XREAL control channel at 169.254.2.1:52999 is reachable");
        }
        return Ok(());
    }
    for device in devices {
        println!(
            "{}  VID:PID {:04x}:{:04x}  product {:?}",
            device.model.name(),
            device.vendor_id,
            device.product_id,
            device.product
        );
    }
    Ok(())
}

fn status(json: bool) -> Result<()> {
    let usb = usb_device()?;
    let model = model_from_usb(&usb);
    let mut client = Client::connect()?;
    let status = device::Status::from_client(
        &mut client,
        model,
        usb.as_ref().map(|d| d.product.clone()),
        usb.as_ref().map(|d| d.product_id),
    )?;
    if json {
        println!("{}", serde_json::to_string_pretty(&status)?);
    } else {
        print_status(&status);
    }
    Ok(())
}

fn print_status(status: &device::Status) {
    println!(
        "model:       {}",
        status
            .model
            .map(|m| m.name())
            .unwrap_or("unknown (TCP reachable)")
    );
    if let Some(product) = &status.usb_product {
        println!(
            "usb:         {} ({:04x}:{:04x})",
            product,
            status.usb_vendor_id.unwrap_or(0),
            status.usb_product_id.unwrap_or(0)
        );
    }
    if let Some(id) = &status.device_id {
        println!("device id:   {id}");
    }
    if let Some(firmware) = &status.firmware {
        println!("firmware:    {firmware}");
    }
    if let Some(dsp) = &status.dsp {
        println!("dsp:         {dsp}");
    }
    if let Some(mode) = &status.space_mode {
        println!("spatial:     {mode}");
    }
    if let Some(value) = status.ultrawide {
        println!("ultrawide:   {value}");
    }
    if let Some(value) = status.stabilizer {
        println!("stabilizer:  {value}");
    }
    if let Some(value) = status.wear_detected {
        println!("worn:        {value}");
    }
    if let Some(depth) = status.depth_m {
        println!("distance:    {depth:.2} m");
    }
    if let Some(factor) = status.fov_factor {
        println!("size factor: {factor:.3}");
    }
    if let Some(inches) = status.size_inches_est {
        println!("size est.:   {inches:.1} in");
    }
    if let (Some(min), Some(max)) = (status.size_inches_min, status.size_inches_max) {
        println!("size range:  {min:.1}..{max:.1} in at the current distance");
    }
    if let Some(aspect) = status.aspect_ratio {
        println!(
            "aspect:      {aspect}{}",
            status
                .aspect_count
                .map(|count| format!(" of {count}"))
                .unwrap_or_default()
        );
    }
    if let Some(value) = status.display_config {
        println!("display cfg: {value} (raw EDID mode; semantics vary by firmware)");
    }
    if let Some(value) = status.sim_diag_current_inches {
        println!("sim diagonal:{value:.1} in");
    }
}

fn info(json: bool) -> Result<()> {
    let usb = usb_device()?;
    let model = model_from_usb(&usb);
    let mut client = Client::connect()?;
    let status = device::Status::from_client(
        &mut client,
        model,
        usb.as_ref().map(|d| d.product.clone()),
        usb.as_ref().map(|d| d.product_id),
    )?;
    #[derive(Serialize)]
    struct Info<'a> {
        model: Option<&'static str>,
        model_name: Option<&'static str>,
        usb_product: Option<&'a str>,
        vendor_id: u16,
        product_id: Option<u16>,
        device_id: Option<&'a str>,
        firmware: Option<&'a str>,
        dsp: Option<&'a str>,
        tcp_endpoint: &'static str,
    }
    let info = Info {
        model: status.model.map(|m| m.id()),
        model_name: status.model.map(|m| m.name()),
        usb_product: status.usb_product.as_deref(),
        vendor_id: model::XREAL_VID,
        product_id: status.usb_product_id,
        device_id: status.device_id.as_deref(),
        firmware: status.firmware.as_deref(),
        dsp: status.dsp.as_deref(),
        tcp_endpoint: "169.254.2.1:52999",
    };
    if json {
        println!("{}", serde_json::to_string_pretty(&info)?);
    } else {
        println!(
            "model:       {}",
            info.model_name.unwrap_or("unknown (TCP reachable)")
        );
        if let Some(product) = info.usb_product {
            println!(
                "usb:         {product} ({:04x}:{:04x})",
                info.vendor_id,
                info.product_id.unwrap_or(0)
            );
        }
        println!("device id:   {}", info.device_id.unwrap_or("unavailable"));
        println!("firmware:    {}", info.firmware.unwrap_or("unavailable"));
        println!("dsp:         {}", info.dsp.unwrap_or("unavailable"));
        println!("control:     {}", info.tcp_endpoint);
    }
    Ok(())
}

fn capabilities(json: bool) -> Result<()> {
    let usb = usb_device()?;
    let model = model_from_usb(&usb);
    let rows = device::capability_rows(model);
    if json {
        println!("{}", serde_json::to_string_pretty(&rows)?);
    } else {
        if let Some(model) = model {
            println!("connected: {} ({})", model.name(), model.id());
        } else {
            println!(
                "connected: unknown (TCP-only; model-specific capability filtering is limited)"
            );
        }
        device::print_capabilities(model);
    }
    Ok(())
}

fn get(field: &str, json: bool) -> Result<()> {
    let usb = usb_device()?;
    let model = model_from_usb(&usb);
    let mut client = Client::connect()?;
    let status = device::Status::from_client(
        &mut client,
        model,
        usb.as_ref().map(|d| d.product.clone()),
        usb.as_ref().map(|d| d.product_id),
    )?;

    match field {
        "id" | "serial" => print_value(json, field, status.device_id.as_deref())?,
        "firmware" => print_value(json, field, status.firmware.as_deref())?,
        "dsp" => print_value(json, field, status.dsp.as_deref())?,
        "model" => print_value(json, field, status.model.map(|m| m.id()))?,
        "wear" => print_value(json, field, status.wear_detected)?,
        "stabilizer" => print_value(json, field, status.stabilizer)?,
        "mode" => print_value(json, field, status.space_mode.as_deref())?,
        "ultrawide" => print_value(json, field, status.ultrawide)?,
        "aspect" => print_value(json, field, status.aspect_ratio)?,
        "distance" | "depth" => print_value(json, field, status.depth_m)?,
        "size" | "fov" => print_value(json, field, status.fov_factor)?,
        "size-inches" => print_value(json, field, status.size_inches_est)?,
        "size-range" => {
            if json {
                println!(
                    "{}",
                    serde_json::json!({
                        "factor_min": status.size_factor_min,
                        "factor_max": status.size_factor_max,
                        "inches_min": status.size_inches_min,
                        "inches_max": status.size_inches_max,
                        "distance_m": status.depth_m
                    })
                );
            } else {
                println!(
                    "factor: {}..{}, inches at current distance: {}..{}",
                    status.size_factor_min.map(|v| format!("{v:.3}")).unwrap_or_else(|| "?".into()),
                    status.size_factor_max.map(|v| format!("{v:.3}")).unwrap_or_else(|| "?".into()),
                    status.size_inches_min.map(|v| format!("{v:.1}")).unwrap_or_else(|| "?".into()),
                    status.size_inches_max.map(|v| format!("{v:.1}")).unwrap_or_else(|| "?".into())
                );
            }
        }
        "display-config" => print_value(json, field, status.display_config)?,
        "sim-diag" => {
            if json {
                println!(
                    "{}",
                    serde_json::json!({
                        "current_inches": status.sim_diag_current_inches,
                        "range_min_inches": status.sim_diag_range_min_inches,
                        "range_max_inches": status.sim_diag_range_max_inches
                    })
                );
            } else {
                println!(
                    "current: {} in, range: {}..{} in",
                    status
                        .sim_diag_current_inches
                        .map(|v| format!("{v:.1}"))
                        .unwrap_or_else(|| "?".into()),
                    status
                        .sim_diag_range_min_inches
                        .map(|v| format!("{v:.1}"))
                        .unwrap_or_else(|| "?".into()),
                    status
                        .sim_diag_range_max_inches
                        .map(|v| format!("{v:.1}"))
                        .unwrap_or_else(|| "?".into())
                );
            }
        }
        "brightness" => bail!("brightness is write-only; no getter is documented"),
        "dimmer" => bail!("electrochromic dimmer is write-only; no getter is documented"),
        "ipd" => bail!("IPD is OSD-only; no documented host command (use OSD > Spatial Screen > IPD Adjustment)"),
        "color-temperature" => bail!("color temperature has no verified host command in any open implementation"),
        "volume" => bail!("volume is host-side (USB audio); no hardware TCP command was found"),
        "refresh-rate" => bail!("refresh rate is a host display setting; use the OS/BetterDisplay/Crisp"),
        other => bail!("unknown field {other:?}; try `xreal status`"),
    }
    Ok(())
}

fn print_value<T: Serialize + std::fmt::Display>(
    json: bool,
    field: &str,
    value: Option<T>,
) -> Result<()> {
    match value {
        Some(value) if json => {
            let mut map = serde_json::Map::new();
            map.insert(field.to_string(), serde_json::to_value(&value)?);
            println!("{}", serde_json::Value::Object(map));
        }
        Some(value) => println!("{value}"),
        None if json => {
            let mut map = serde_json::Map::new();
            map.insert(field.to_string(), serde_json::Value::Null);
            println!("{}", serde_json::Value::Object(map));
        }
        None => println!("unavailable"),
    }
    Ok(())
}

fn parse_bool(value: &str) -> Result<bool> {
    match value.to_ascii_lowercase().as_str() {
        "on" | "true" | "1" | "yes" => Ok(true),
        "off" | "false" | "0" | "no" => Ok(false),
        other => bail!("expected on/off, got {other:?}"),
    }
}

fn set(field: &str, value: &str) -> Result<()> {
    let mut client = Client::connect()?;
    match field {
        "distance" | "depth" => {
            let meters: f32 = value
                .trim_end_matches('m')
                .parse()
                .context("distance must be a number in metres, e.g. 4.0")?;
            let actual = device::set_distance(&mut client, meters)?;
            println!("distance: {actual:.2} m (readback)");
        }
        "size" | "fov" => {
            if let Some(factor) = value.strip_prefix("factor=") {
                let factor: f32 = factor.parse().context("factor must be a number")?;
                let actual = device::set_fov(&mut client, factor)?;
                println!("size factor: {actual:.3} (readback)");
            } else {
                let inches: f32 = value
                    .trim_end_matches("in")
                    .trim()
                    .parse()
                    .context("size must be inches, e.g. 120 or 120in")?;
                let distance = device::get_float(&mut client, cmd::GET_DEPTH)? as f32;
                let (fmin, fmax, imin, imax) = device::size_ranges(&mut client)?;
                let factor =
                    device::size_inches_to_factor(inches, fmin, fmax, imin, imax)?;
                let actual = device::set_fov(&mut client, factor)?;
                println!(
                    "size: {inches:.1} in at {distance:.2} m -> FOV factor {actual:.3} (estimated)"
                );
            }
        }
        "mode" => {
            let change = device::set_mode(&mut client, value)?;
            println!(
                "mode: {} (readback {})",
                change.requested,
                change.actual.as_deref().unwrap_or("unavailable")
            );
        }
        "ultrawide" => {
            let enabled = parse_bool(value)?;
            let actual = device::set_ultrawide(&mut client, enabled)?;
            println!("ultrawide: {actual:?} (readback)");
        }
        "stabilizer" => {
            let enabled = parse_bool(value)?;
            let actual = device::set_stabilizer(&mut client, enabled)?;
            println!("stabilizer: {actual:?} (readback)");
        }
        "wear" | "wear-detection" => {
            let enabled = parse_bool(value)?;
            let actual = device::set_wear(&mut client, enabled)?;
            println!("wear detection: {actual:?} (readback)");
        }
        "brightness" => {
            let level: u8 = value.parse().context("brightness must be 0..9")?;
            device::set_brightness(&mut client, level)?;
            println!("brightness: sent {level}; no getter, so the result is unverified");
        }
        "dimmer" => {
            let level = match value.to_ascii_lowercase().as_str() {
                "clear" | "0" => 0,
                "shade" | "1" => 1,
                "theatre" | "theater" | "dark" | "2" => 2,
                other => bail!("dimmer must be clear, shade or theatre, got {other:?}"),
            };
            device::set_dimmer(&mut client, level)?;
            println!("dimmer: sent {value}; no getter, so the result is unverified");
        }
        "ipd" => bail!(
            "IPD is OSD-only on the 1S/One Pro: no documented host command. \
             Set OSD > Spatial Screen > IPD Adjustment. Store the value in a profile as ipd_mm metadata."
        ),
        "color-temperature" => bail!(
            "color temperature is not implemented: firmware exposes levels, but no verified command ID is documented"
        ),
        "refresh-rate" => bail!(
            "refresh rate is host-side; use `displayplacer`/BetterDisplay on macOS or your compositor on Linux. The raw EDID setter is experimental and sometimes rejected."
        ),
        "volume" => bail!("volume is host-side USB audio; no hardware TCP command was found"),
        "side-view" => bail!("Side View setter is not verified on 1S/One Pro; use the OSD"),
        other => bail!("unknown field {other:?}; try `xreal capabilities`"),
    }
    Ok(())
}

fn recenter() -> Result<()> {
    let mut client = Client::connect()?;
    device::recenter(&mut client)?;
    println!("recenter: command sent; no host readback (confirm visually)");
    Ok(())
}

fn profile_command(command: ProfileCommands) -> Result<()> {
    match command {
        ProfileCommands::Save { name, force } => {
            let usb = usb_device()?;
            let model = model_from_usb(&usb);
            let mut client = Client::connect()?;
            let status = device::Status::from_client(
                &mut client,
                model,
                usb.as_ref().map(|d| d.product.clone()),
                usb.as_ref().map(|d| d.product_id),
            )?;
            if profile::load()?.profiles.contains_key(&name) && !force {
                bail!("profile {name:?} exists; pass --force to overwrite");
            }
            let mut local = profile::load_local()?;
            local.profiles.insert(name.clone(), profile::capture(&status));
            let path = profile::save_local(&local)?;
            println!("saved profile {name:?} to {}", path.display());
            println!("note: IPD, brightness, dimmer, color temperature and refresh are not captured (write-only, OSD-only or host-side); edit the local TOML to add metadata.");
        }
        ProfileCommands::Apply { name, dry_run } => {
            let profiles = profile::load()?;
            let stored = profiles
                .profiles
                .get(&name)
                .with_context(|| format!("profile {name:?} not found"))?;
            let usb = usb_device()?;
            let model = model_from_usb(&usb);
            let mut client = Client::connect()?;
            let report = profile::apply(&name, stored, &mut client, model, dry_run)?;
            if dry_run {
                println!("dry run for profile {name:?}:");
            }
            for line in &report.applied {
                println!("apply: {line}");
            }
            for line in &report.manual {
                println!("manual: {line}");
            }
            for line in &report.skipped {
                println!("skipped: {line}");
            }
            if report.applied.is_empty() && report.manual.is_empty() && report.skipped.is_empty() {
                println!("nothing to apply");
            }
        }
        ProfileCommands::Diff { name } => {
            let profiles = profile::load()?;
            let stored = profiles
                .profiles
                .get(&name)
                .with_context(|| format!("profile {name:?} not found"))?;
            let usb = usb_device()?;
            let model = model_from_usb(&usb);
            let mut client = Client::connect()?;
            let status = device::Status::from_client(
                &mut client,
                model,
                usb.as_ref().map(|d| d.product.clone()),
                usb.as_ref().map(|d| d.product_id),
            )?;
            for line in profile::diff(stored, &status) {
                println!("{line}");
            }
        }
        ProfileCommands::SetIpd { name, mm } => {
            if !(50.0..=80.0).contains(&mm) {
                bail!("IPD must be between 50 and 80 mm");
            }
            if !profile::load()?.profiles.contains_key(&name) {
                bail!("profile {name:?} not found");
            }
            let mut local = profile::load_local()?;
            local.profiles.entry(name.clone()).or_default().ipd_mm = Some(mm);
            let path = profile::save_local(&local)?;
            println!(
                "stored IPD {mm:.1} mm in profile {name:?} at {}",
                path.display()
            );
            println!("note: this is metadata only; set the glasses' OSD IPD manually.");
        }
        ProfileCommands::List => {
            let profiles = profile::load()?;
            if profiles.profiles.is_empty() {
                println!(
                    "no profiles at {} or {}",
                    profile::profiles_path().display(),
                    profile::local_profiles_path().display()
                );
            } else {
                for (name, stored) in &profiles.profiles {
                    println!(
                        "{name:<24} {:<16} ipd={:?} distance={:?} size={:?}",
                        stored.model.as_deref().unwrap_or("any"),
                        stored.ipd_mm,
                        stored.distance_m,
                        stored.size_inches
                    );
                }
            }
        }
    }
    Ok(())
}
