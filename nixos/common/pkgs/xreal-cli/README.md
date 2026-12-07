# xreal-cli

Unofficial cross-platform CLI for **XREAL 1S / One Pro / One** glasses. It controls ordinary
onboard user settings over the glasses' USB-network control channel and leaves host display
configuration to the OS.

This project grew out of a hardware A/B comparison. It is deliberately conservative: readback is
verified where the firmware exposes it, and IPD/color/volume are **not** guessed.

## Verified status

On **XREAL One Pro and 1S, firmware 2.1.0** (`2.1.0.20261111160643`, DSP `15.A.01.103_20260710`):

- readback: model, serial, firmware, DSP, wear, spatial mode, stabilizer, distance, FOV/size,
  size range, aspect ratio, UltraWide, Side View, translation, display-config, simulated diagonal;
- reversible writes with readback: distance, FOV/size, spatial mode, stabilizer.

The 1S reports PID `3318:043E`; its simulated screen range at 4 m is
113.1–183.8 in (One Pro: 125.6–204.2 in). Brightness and lens dimmer are write-only. IPD is
OSD-only. Color temperature and volume are not implemented because no verified host command is
documented. Refresh rate is a host display setting.

Read [docs/TECHNICAL_ASSESSMENT.md](docs/TECHNICAL_ASSESSMENT.md) for the project comparison,
protocol, capability matrix and limitations.

## Build

```sh
cargo build --release
./target/release/xreal --help
```

Nix (from the `nixos-configs` repository root; the source is vendored under
`nixos/common/pkgs/xreal-cli` and Home Manager installs it on the configured Macs):

```sh
nix build .#xreal-cli
./result/bin/xreal status
```

## Usage

With two glasses connected, each exposes its control channel on a
link-local address. The default is `169.254.2.1`; select another with
`XREAL_HOST`:

```sh
XREAL_HOST=169.254.1.1 xreal status
```

Both glasses can reuse the same link-local addresses on different USB
interfaces, so a specific route/interface may also be needed.

```sh
xreal devices
xreal info
xreal info --json
xreal capabilities
xreal status
xreal status --json

xreal get distance
xreal get size
xreal get size-range
xreal get mode
xreal get stabilizer

xreal set distance 4.0
xreal set size 126          # inches, converted using the current distance
xreal set size factor=0.8
xreal set mode follow       # anchor | follow | sideview | ultrawide
xreal set stabilizer on
xreal set wear off
xreal recenter
```

Write-only settings are accepted but explicitly unverified:

```sh
xreal set brightness 7
xreal set dimmer theatre    # clear | shade | theatre
```

Unsupported fields return an explanation instead of a speculative write:

```sh
xreal set ipd 2             # OSD-only
xreal set color-temperature 6500
xreal set refresh-rate 120
xreal set volume 50
```

## Profiles

Profiles live in `~/.config/xreal/profiles.toml` (override with `XREAL_CONFIG`). In nixos-configs
that file is a read-only Nix store link, so `profile save` and `profile set-ipd` write
`profiles.local.toml` next to it (override with `XREAL_LOCAL_CONFIG`). Fields set there replace the
same fields of the base profile; the rest still come from the base file. `profile save`
captures readable settings; add OSD-only metadata manually or with `profile set-ipd`.

```sh
xreal profile save productivity-onepro
xreal profile set-ipd productivity-onepro 66.0
xreal profile diff productivity-onepro
xreal profile apply productivity-onepro --dry-run
xreal profile apply productivity-onepro
```

Changing IPD or screen size in the glasses' OSD can reset other spatial settings. Re-run
`xreal profile apply <name>` after an OSD session to restore the saved size/mode/stabilizer.

Example:

```toml
[profiles.productivity-onepro]
model = "xreal-one-pro"
ipd_mm = 66.0          # One Pro M max; metadata only
distance_m = 4.0
size_inches = 126.0
spatial_mode = "follow"
stabilizer = false
wear_detection = true
brightness = 7         # write-only
dimmer = "theatre"     # write-only
color_temperature_k = 6500  # metadata, not applied
refresh_hz = 120            # host-side, not applied
host = { macos = "glasses-profile compare" }
```

Screen size is a FOV factor, and inches are model-specific. The CLI reads each display's
simulated-diagonal range instead of applying one universal conversion. At 4 m:

- 1S: factor 0.800–1.300 → **113.1–183.8 in** (126 in → factor 0.891)
- One Pro: factor 0.800–1.300 → **125.6–204.2 in** (126 in → factor 0.802)

A 120 in screen at 4 m works on the 1S but is below the One Pro's minimum. For an identical
nominal size use 126 in at 4 m on both, or 120 in at about 3.8 m after checking both ranges.

There are two “same size” targets: the same **FOV factor** fills the same fraction of each view
(0.8 → 113.1 in on 1S, 125.6 in on One Pro), while the same **nominal inches** gives the same
angular size in degrees (126 in → factor 0.891 vs 0.802). The productivity profiles use 126 in;
use a factor-only profile for the same FOV fraction.

### Maximum fully visible canvas

The hardware accepts factors up to 1.3, but that is larger than the optical field of view.
Using each model's published diagonal FOV, the largest fully visible virtual screen at 4 m is:

- 1S (52°): **153.6 in**, factor **1.086**
- One Pro (57°): **171.0 in**, factor **1.089**

Beyond roughly factor 1.09 the corners leave the view even though the glasses accept the
command. These are calculated from the published FOV, so confirm the corners visually; optical
distortion can make the practical limit slightly smaller.

IPD is OSD-only. The 1S supports 59.5–70.5 mm; the One Pro M is published as 57–66 mm and the L as
66–75 mm. An IPD above 66 mm is outside the M variant's range, so the M's software `+4` level is
not a substitute for the correct physical variant.

## Shell completions

```sh
xreal completions zsh > "${fpath[1]}/_xreal"
xreal completions bash > /usr/local/etc/bash_completion.d/xreal
xreal completions fish > ~/.config/fish/completions/xreal.fish
```

## Safety

- No firmware flashing, calibration writes or persistent low-level changes.
- No guessed command IDs.
- Every getter-backed write is read back and compared.
- Brightness/dimmer are reported as unverified because no getter exists.
- macOS may require **Local Network** permission for the terminal/binary to reach
  `169.254.2.1:52999`.

## License

MIT. Protocol knowledge credits the open-source projects listed in the assessment.
