# XREAL 1S / One Pro control: technical assessment

Date: 2026-12-03

Scope: onboard hardware settings on XREAL 1S and XREAL One Pro (M), controlled from macOS and
Linux. Host display settings (BetterDisplay/Crisp, HiDPI, compositor modes) are explicitly
separate from the glasses' hardware settings.

## Executive summary

The XREAL One series exposes a useful, mostly read/write control channel over USB networking at
`169.254.2.1:52999`. Firmware 2.1.0 requires a heartbeat handshake before it answers. On a One
Pro (firmware `2.1.0.20261111160643`, DSP `15.A.01.103_20260710`) we verified device identity,
firmware, wear, spatial mode, stabilizer, screen distance, screen-size/FOV factor, aspect ratio,
UltraWide, Side View, translation, size range, display-config and simulated-diagonal readback.
We also verified reversible writes for distance, FOV/size, spatial mode and stabilizer, each with
readback.

The important exclusions:

- **IPD is OSD-only.** No open implementation or firmware map documents a host command. Do not
  guess. The CLI records IPD as profile metadata and tells the user to set it on the glasses.
- **Brightness and electrochromic dimmer are write-only.** No getter is documented; the CLI can
  send them but cannot verify the result.
- **Color temperature is not implemented.** The firmware capability notes say nine levels
  (4000–10000 K), and the closed-source Andromeda app claims control, but no open command ID was
  found. It must not be treated as verified.
- **Volume is host-side USB audio.** No hardware TCP volume command was found.
- **Refresh rate is a host display mode.** The raw EDID setter (`0x275F`) is experimental and is
  sometimes rejected; the CLI leaves refresh to the OS/BetterDisplay/Crisp.
- **1S verified on hardware** (PID `0x043E`, firmware `2.1.0.20261111160643`): device identity,
  wear, spatial mode, stabilizer, distance, size/FOV, aspect, size range and simulated diagonal
  read back; distance, size/FOV, spatial mode and stabilizer writes verified with readback.
  Its **simulated screen size differs from the One Pro at the same FOV factor**: at 4 m the 1S
  range is 113.1–183.8 in, the One Pro is 125.6–204.2 in.

## Existing implementations

| Project | State / language | Transport | Verified hardware | Useful settings | Reuse assessment |
|---|---|---|---|---|---|
| [GarfDev/xreal-one-control-panel](https://github.com/GarfDev/xreal-one-control-panel) | Node/Electron, commit `d11d9d0` (2026-08-04) | TCP 52999 | XREAL One, firmware 1.9.0 | brightness, dimmer, spatial modes, size/distance, stabilizer, wear, UltraWide, aspect, recenter, display input | Best open protocol reference. Not a CLI; does not send the 2.1.0 heartbeat. |
| [0xcaff/xr-tools](https://github.com/0xcaff/xr-tools) | Rust, commit `0b387d6` (2026-11-13), Nix flake | USB HID + TCP | XREAL One / One Pro | brightness, dimmer, display/input mode, firmware, config, IMU, proximity/EIS | Most mature reusable crate, but no heartbeat, no spatial/IPD, and no 1S model entry. |
| [pocket-xr/pocket-xr-mac](https://github.com/pocket-xr/pocket-xr-mac) | Swift, commit `bcd6301` (2026-12-02) | TCP + virtual displays | Aura, One, 1S user report | heartbeat, spatial size/distance, anchor/follow, recenter, UltraWide, stereo | Best 1S/heartbeat reference. Full app, not a CLI; no IPD/color/volume. |
| [raydeoliveira/xrctl](https://github.com/raydeoliveira/xrctl) | Closed-source C17/commercial, commit `1a3f976` (2026-12-01) | HID + TCP | XREAL One listed, all unverified | mode, tint, refresh, brightness, IMU, wear | Not reusable: no source and no 1S/One Pro verification. Good safety/UX model. |
| [andrewjlavoie/xreal-eye-io](https://github.com/andrewjlavoie/xreal-eye-io) | Rust, Linux daemon, commit `92603df` (2026-04-12) | TCP + V4L2 | One / One Pro | brightness, dimmer, display mode, input mode, cameras, IMU | Reusable protocol code, but Linux camera/V4L2 focus; no spatial/IPD. |
| [afive.dev/andromeda](https://www.afive.dev/andromeda) | Paid closed-source macOS menu-bar app | Unknown | One Pro | brightness, lens tint, color temperature, flat UltraWide, profiles | No source/protocol docs; not reusable. Confirms color temperature exists. |
| [georgehorrell/xreal-one-cli](https://github.com/georgehorrell/xreal-one-cli) | Python, commit `6e871ed` (2026-08-29) | TCP | One/One Pro, firmware 1.8.1 | brightness, dimmer, SBS, buttons, firmware, IMU | Minimal independent reference; no heartbeat/spatial/IPD. |
| [Skarian/one-xr](https://github.com/Skarian/one-xr) | Kotlin/Android, commit `c7b0004` (2026-02-22) | TCP/HID | XREAL One | brightness, dimmer, display/input mode, config | Protocol reference; no spatial/IPD. |
| [pocket-xr/pocket-xr](https://github.com/pocket-xr/pocket-xr) | Kotlin/Android, commit `ac6c463` (2026-12-03) | TCP | Aura, One, One Pro, 1S | heartbeat, spatial size/distance, modes | Good cross-check for spatial semantics and 1S. |

No open implementation exposes hardware IPD, color temperature or volume. The `xreal-one-cli`
and `xr-tools` code both lack the heartbeat required by 2.1.0; this is a real firmware
compatibility difference, not a cosmetic one.

## Protocol

### USB and network

- Vendor: XREAL `0x3318` (13080).
- Known PIDs: `0x043D`/`0x043E` = 1S (our unit reports `0x043E`), `0x0436` = One Pro,
  `0x0438` = One, `0x0432` = Air 2 Pro, `0x0444` = One Pro+.
- The glasses expose a link-local USB network interface. Host address is typically
  `169.254.2.10`; glasses are `169.254.2.1`.
- Ports: `52999` control, `52998` IMU/report stream, `52997` camera/video metadata.
- macOS Local Network permission can block an unsigned CLI from reaching the link-local
  service even though `nc` succeeds. Grant Local Network access to the terminal/binary.

### Heartbeat

Firmware 2.1.0 requires this before ordinary requests:

```
magic 0x2710 | length 33 | body(33)
body[0] = 1
body[1..9] = host time in ns, u64 little-endian
remaining bytes zero
```

Heartbeat has **no transaction id**. The response is another 0x2710 frame. Requests without the
heartbeat receive no answer on 2.1.0 (confirmed on One Pro).

### RPC frames

```
magic u16 BE | length u32 BE | payload
payload = txid u32 BE | body
```

- `length` = body length + 4 for ordinary RPCs.
- Request txid has the top bit set; response clears it.
- GET body: `18 00` (field 3, varint zero).
- Numeric SET: `1a 02 08 <varint>` (field 3 containing field 1 varint).
- Float SET: `1a 05 0d <f32 little-endian>`.
- Response root: field 4, wire type 2 (`0x22`). Nested field 1 = status (0 okay), field 2 =
  primary value, field 3 = optional second value. Empty nested value means proto3 zero/false.
- Strings are nested field 2 wire type 2; numeric are wire type 0; floats are wire type 5.
- Button events use magic `0x272E`; they are unsolicited and must be skipped by request/response
  clients.

### Commands verified or documented

Reads verified on One Pro 2.1.0:

| Command | Magic | Meaning |
|---|---:|---|
| device id | `0x2729` | factory serial (e.g. `J612X60651`) |
| firmware | `0x271D` | `2.1.0.…` |
| DSP | `0x272D` | `15.A.01.103_…` |
| config | `0x271F` | ~190 KB factory calibration JSON; no user settings/IPD |
| spatial mode | `0x28B5` | 0 anchor, 1 follow, 2 sideview, 3 ultrawide |
| wear | `0x2718` | 0/1 |
| stabilizer/EIS | `0x28A6` | 0/1 |
| distance | `0x28A0` | metres, float |
| size/FOV | `0x289D` | factor, float |
| size range | `0x289C` | factor min + max |
| UltraWide | `0x2825` | 0/1 |
| aspect ratio/count | `0x286A` / `0x2868` | slot / count |
| Side View | `0x28A2` | numeric |
| translation | `0x28A4` | float |
| display config | `0x275E` | raw EDID mode; `9` observed, semantics incomplete |
| simulated diagonal | `0x28B9` / `0x28B8` | current inches + range |

Writes verified by us on One Pro 2.1.0:

| Command | Magic | Values |
|---|---:|---|
| set distance | `0x28A1` | 1.0–10.0 m |
| set FOV/size | `0x289E` | actual range 0.800–1.300 |
| set spatial mode | `0x282C` | 0 anchor, 1 follow, 2 sideview, 3 ultrawide |
| set stabilizer | `0x28A7` | 0/1 |

Documented by other projects (not yet re-verified by this CLI on 2.1.0):

| Command | Magic | Values |
|---|---:|---|
| set brightness | `0x271C` | 0–9; no getter |
| set dimmer | `0x2727` | 0 clear, 1 shade, 2 theatre; no getter |
| set UltraWide | `0x2826` | 0/1 |
| recenter | `0x2827` | empty request |
| set wear | `0x2719` | 0/1 |
| set input mode | `0x2822` | 0 regular, 1 SBS |
| set scene/buttons | `0x2829` | 0 buttons on, 1 off |
| set aspect | `0x286B` | slot |
| set display config | `0x275F` | experimental, sometimes rejected |

## Capability matrix

| Feature | 1S | One Pro | Status |
|---|---|---|---|
| device id / firmware / DSP | verified 2.1.0 | verified 2.1.0 | read |
| wear detection | verified | verified | read/write |
| screen distance | verified | verified | read/write |
| screen size/FOV | verified 0.800–1.300 factor | verified 0.800–1.300 factor | read/write |
| Follow/Anchor/Side View/UltraWide | verified mode read/write | verified mode read/write | read/write |
| stabilizer/EIS | verified read/write | verified read/write | read/write |
| recenter | documented | documented | write, visual confirmation |
| brightness | documented | documented | write-only |
| lens dimmer | documented | documented | write-only |
| IPD | OSD only | OSD only | unsupported on host |
| color temperature | OSD/firmware | OSD/firmware; Andromeda claims host control | experimental |
| volume | host USB audio | host USB audio | host-side |
| refresh rate | host display | host display | host-side |
| follow sensitivity | not found | not found | unsupported |

The 1S (PID `0x043E`, device id `H616Z01670`) was verified on the same firmware as the One Pro:
readback for identity, wear, spatial mode, stabilizer, distance, FOV/size, aspect, size range and
simulated diagonal; read/write verification for distance, FOV/size, spatial mode and stabilizer.

## IPD, size and distance limitations

- **IPD is not host-controllable in any open implementation.** The OSD adjusts 13 levels; the
  1S centre is 64 mm, One Pro M centre 63 mm, One Pro L centre 69 mm. The published One Pro M
  range is **57–66 mm**, so the user's measured upper bound of 67.5 mm exceeds the M variant;
  the 1S range is 59.5–70.5 mm and covers 65.7–67.5 mm. The One Pro M's `+4` level may be at or
  beyond its supported edge. If the M's edges are blurry, the variant (not just the software
  level) is a likely cause; the 1S or One Pro L is the better fit. Set IPD manually and store it
  as profile metadata.
- **Screen size is a FOV factor, and inches are model-specific.** The CLI no longer uses a
  universal `factor × distance × 39.37` conversion; it reads each display's simulated-diagonal
  range. At 4 m the actual ranges are:
  - 1S: factor **0.800–1.300** → **113.1–183.8 in**
  - One Pro: factor **0.800–1.300** → **125.6–204.2 in**
  A 126 in screen at 4 m is factor **0.891** on the 1S and **0.802** on the One Pro. The same
  factor does **not** produce the same inches.
- A 120 in screen at 4 m is supported on the 1S (above its 113.1 in minimum) but **not** on the
  One Pro (below its 125.6 in minimum). For an identical nominal size use 126 in at 4 m, or
  120 in at about 3.8 m after checking both ranges.
- Same nominal inches and distance give the same angular size, but the 1S has a 52° FOV and the
  One Pro 57°, so the screen occupies a different fraction of the view. Matching numbers is not
  the same as matching perceived image; calibrate each model.
- There are two different “same size” targets: the **same FOV factor** fills the same fraction
  of each model's view (0.8 → 113.1 in on 1S, 125.6 in on One Pro), while the **same nominal
  inches** gives the same angular size in degrees (126 in → factor 0.891 vs 0.802). The saved
  productivity profiles use the same nominal 126 in; use a factor-only profile if you want the
  same FOV fraction instead.
- **The accepted factor range is larger than the optical FOV.** From the published diagonal FOV,
  the largest fully visible virtual screen at 4 m is 153.6 in on the 1S (52°, factor 1.086) and
  171.0 in on the One Pro (57°, factor 1.089). The glasses accept factors up to 1.3, but beyond
  roughly 1.09 the corners leave the view. Confirm the practical limit visually because optical
  distortion can reduce it slightly.

## Recommended implementation

A standalone Rust CLI (this repository) using:

- raw `std::net::TcpStream` plus the heartbeat/RPC protocol above;
- `serde`/`toml` profiles;
- `clap` CLI and `clap_complete` completions;
- USB model detection through macOS `ioreg` or Linux USB sysfs (no HID writes);
- readback verification for every setting that has a getter;
- explicit `write-only`, `unsupported` and `experimental` labels elsewhere.

This was chosen over extending `xr-tools` because its control client has no heartbeat or spatial
commands, and its model table lacks the 1S. It was chosen over `xrctl`/Andromeda because they are
closed source or unverified. The protocol module is deliberately small and can be upstreamed into
`xr-tools` later.

Host display configuration stays outside the CLI. Profiles can carry a `host.macos` or
`host.linux` hint, but the core never changes BetterDisplay/Crisp/compositor state.

## Verification status

- One Pro firmware 2.1.0: readback of all listed fields, and reversible writes for distance,
  FOV/size, spatial mode and stabilizer, verified on hardware.
- 1S firmware 2.1.0: same readback and reversible writes verified on hardware; PID `0x043E`,
  device id `H616Z01670`, screen range 113.1–183.8 in at 4 m.
- IPD/color/volume: not implemented; no speculative writes.
- No firmware flashing, calibration writes or persistent low-level changes.

## References

- GarfDev protocol and firmware notes: `docs/REVERSE_ENGINEERING.md`,
  `docs/FIRMWARE_CAPABILITIES.md`.
- `xr-tools` Rust driver: `packages/xreal_one_driver`.
- Pocket XR macOS control wire and heartbeat: `Sources/PocketXRCore/ControlWire.swift`.
- XREAL One Series firmware 2.1.0 notes (Reading mode, Movie mode).
- XREAL OSD IPD documentation.
