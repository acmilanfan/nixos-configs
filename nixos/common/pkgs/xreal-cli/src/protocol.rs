//! XREAL One-series control channel (TCP `XREAL_HOST`, default 169.254.2.1:52999).
//!
//! Frame: u16 command, u32 body length (body + 4-byte transaction id), body.
//! Requests have the transaction-id MSB set; responses clear it. The body is a
//! protobuf-like property message: GET `18 00`; SET is field 3 containing a
//! field-1 value; responses carry the value in field 4.
//!
//! Firmware 2.1.0 (1S/One Pro) requires a heartbeat frame before it answers
//! ordinary requests. Older One firmware accepted requests without one.

use anyhow::{anyhow, bail, Context, Result};
use std::io::{Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub const DEFAULT_HOST: &str = "169.254.2.1";
pub const PORT: u16 = 52999;

/// The glasses each expose the same control protocol on different link-local
/// networks when two are connected. Allow selecting one by address.
pub fn host() -> String {
    std::env::var("XREAL_HOST").unwrap_or_else(|_| DEFAULT_HOST.to_string())
}
pub const HEARTBEAT: u16 = 0x2710;
pub const KEY_EVENT: u16 = 0x272E;

pub mod cmd {
    pub const GET_ID: u16 = 0x2729;
    pub const GET_SOFTWARE: u16 = 0x271D;
    pub const GET_DSP: u16 = 0x272D;
    pub const GET_CONFIG: u16 = 0x271F;

    pub const GET_SPACE_MODE: u16 = 0x28B5;
    pub const SET_SPACE_MODE: u16 = 0x282C;
    pub const GET_ULTRAWIDE: u16 = 0x2825;
    pub const SET_ULTRAWIDE: u16 = 0x2826;
    pub const RECENTER: u16 = 0x2827;
    pub const GET_DEPTH: u16 = 0x28A0;
    pub const SET_DEPTH: u16 = 0x28A1;
    pub const GET_FOV: u16 = 0x289D;
    pub const SET_FOV: u16 = 0x289E;
    pub const GET_STABILIZER: u16 = 0x28A6;
    pub const SET_STABILIZER: u16 = 0x28A7;
    pub const GET_WEAR: u16 = 0x2718;
    pub const SET_WEAR: u16 = 0x2719;
    pub const GET_ASPECT: u16 = 0x286A;
    pub const SET_ASPECT: u16 = 0x286B;
    pub const GET_ASPECT_COUNT: u16 = 0x2868;
    pub const GET_SIDE_VIEW: u16 = 0x28A2;
    pub const SET_SIDE_VIEW: u16 = 0x28A3;
    pub const GET_TRANSLATION: u16 = 0x28A4;
    pub const SET_TRANSLATION: u16 = 0x28A5;
    pub const GET_SIZE_RANGE: u16 = 0x289C;
    pub const GET_DISPLAY_CONFIG: u16 = 0x275E;
    pub const SET_DISPLAY_CONFIG: u16 = 0x275F;
    pub const GET_SIM_DIAG_RANGE: u16 = 0x28B8;
    pub const GET_SIM_DIAG_CURRENT: u16 = 0x28B9;

    pub const SET_BRIGHTNESS: u16 = 0x271C;
    pub const SET_DIMMER: u16 = 0x2727;
    pub const SET_INPUT_MODE: u16 = 0x2822;
    pub const SET_SCENE_MODE: u16 = 0x2829;
}

#[derive(Debug, Clone, PartialEq)]
pub enum Value {
    Int(i64),
    Float(f32),
    Double(f64),
    Text(String),
    Bytes(Vec<u8>),
}

#[derive(Debug, Clone, Default)]
pub struct Property {
    pub status: i64,
    pub values: Vec<Value>,
}

impl Property {
    pub fn int(&self) -> Option<i64> {
        self.values.iter().find_map(|v| match v {
            Value::Int(i) => Some(*i),
            _ => None,
        })
    }

    pub fn int_or_zero(&self) -> i64 {
        self.int().unwrap_or(0)
    }

    pub fn float(&self) -> Option<f64> {
        self.values.iter().find_map(|v| match v {
            Value::Float(f) => Some(*f as f64),
            Value::Double(f) => Some(*f),
            Value::Int(i) => Some(*i as f64),
            _ => None,
        })
    }

    pub fn floats(&self) -> Vec<f32> {
        self.values
            .iter()
            .filter_map(|v| match v {
                Value::Float(f) => Some(*f),
                Value::Double(f) => Some(*f as f32),
                Value::Int(i) => Some(*i as f32),
                _ => None,
            })
            .collect()
    }

    pub fn text(&self) -> Option<&str> {
        self.values.iter().find_map(|v| match v {
            Value::Text(s) => Some(s.as_str()),
            _ => None,
        })
    }

    pub fn bool(&self) -> bool {
        self.int_or_zero() != 0
    }

    pub fn check_ok(&self) -> Result<()> {
        if self.status == 0 {
            Ok(())
        } else {
            bail!("glasses rejected command (status {})", self.status)
        }
    }
}

pub struct Client {
    stream: TcpStream,
    tx: u32,
}

impl Client {
    pub fn connect() -> Result<Self> {
        let mut last_error = None;
        let host = host();
        let addrs = (host.as_str(), PORT)
            .to_socket_addrs()
            .with_context(|| format!("resolving {host}:{PORT}"))?;
        for addr in addrs {
            match TcpStream::connect_timeout(&addr, Duration::from_secs(3)) {
                Ok(stream) => {
                    stream
                        .set_read_timeout(Some(Duration::from_secs(3)))
                        .context("setting read timeout")?;
                    stream
                        .set_write_timeout(Some(Duration::from_secs(3)))
                        .context("setting write timeout")?;
                    let mut client = Self { stream, tx: 0 };
                    client
                        .heartbeat()
                        .with_context(|| "control channel did not answer the heartbeat")?;
                    return Ok(client);
                }
                Err(error) => last_error = Some(error),
            }
        }
        Err(anyhow!(
            "cannot reach XREAL control channel {host}:{PORT}: {}",
            last_error
                .map(|e| e.to_string())
                .unwrap_or_else(|| "no address".into())
        ))
        .with_context(|| {
            "connect the glasses, check the 169.254.2.x interface, and allow Local Network access on macOS"
        })
    }

    fn heartbeat(&mut self) -> Result<()> {
        let mut body = vec![0u8; 33];
        body[0] = 1;
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos() as u64;
        body[1..9].copy_from_slice(&now.to_le_bytes());
        // Heartbeat frames are special: the length is the body length (33)
        // and there is no transaction id.
        let mut frame = Vec::with_capacity(6 + body.len());
        frame.extend_from_slice(&HEARTBEAT.to_be_bytes());
        frame.extend_from_slice(&(body.len() as u32).to_be_bytes());
        frame.extend_from_slice(&body);
        self.stream
            .write_all(&frame)
            .context("writing heartbeat frame")?;
        for _ in 0..4 {
            let (magic, body) = self.read_frame()?;
            if magic == HEARTBEAT {
                return Ok(());
            }
            let _ = body;
        }
        bail!("no heartbeat response")
    }

    fn write_frame(&mut self, magic: u16, body: &[u8]) -> Result<()> {
        let mut frame = Vec::with_capacity(10 + body.len());
        frame.extend_from_slice(&magic.to_be_bytes());
        frame.extend_from_slice(&((body.len() as u32 + 4).to_be_bytes()));
        self.tx = self.tx.wrapping_add(1) & 0x7FFF_FFFF;
        let txid = self.tx | 0x8000_0000;
        frame.extend_from_slice(&txid.to_be_bytes());
        frame.extend_from_slice(body);
        self.stream
            .write_all(&frame)
            .context("writing control frame")?;
        Ok(())
    }

    fn read_frame(&mut self) -> Result<(u16, Vec<u8>)> {
        let mut header = [0u8; 6];
        self.stream
            .read_exact(&mut header)
            .context("reading control frame header")?;
        let magic = u16::from_be_bytes([header[0], header[1]]);
        let length = u32::from_be_bytes([header[2], header[3], header[4], header[5]]);
        if length < 4 || length > 4 * 1024 * 1024 {
            bail!("invalid control frame length {length} for 0x{magic:04x}");
        }
        let mut body = vec![0u8; length as usize];
        self.stream
            .read_exact(&mut body)
            .context("reading control frame body")?;
        Ok((magic, body))
    }

    pub fn request(&mut self, magic: u16, body: &[u8]) -> Result<Property> {
        self.write_frame(magic, body)?;
        loop {
            let (response_magic, response_body) = self.read_frame()?;
            if response_magic == HEARTBEAT || response_magic == KEY_EVENT || response_body.len() < 4
            {
                continue;
            }
            if response_magic != magic {
                continue;
            }
            let txid = u32::from_be_bytes([
                response_body[0],
                response_body[1],
                response_body[2],
                response_body[3],
            ]) & 0x7FFF_FFFF;
            if txid != self.tx {
                continue;
            }
            return parse_property(&response_body[4..]);
        }
    }

    pub fn get(&mut self, magic: u16) -> Result<Property> {
        self.request(magic, &[0x18, 0x00])
    }

    pub fn set_numeric(&mut self, magic: u16, value: u8) -> Result<Property> {
        let body = [0x1A, 0x02, 0x08, value];
        let response = self.request(magic, &body)?;
        response.check_ok()?;
        Ok(response)
    }

    pub fn set_float(&mut self, magic: u16, value: f32) -> Result<Property> {
        let mut body = vec![0x1A, 0x05, 0x0D];
        body.extend_from_slice(&value.to_le_bytes());
        let response = self.request(magic, &body)?;
        response.check_ok()?;
        Ok(response)
    }

    pub fn recenter(&mut self) -> Result<Property> {
        let response = self.request(cmd::RECENTER, &[0x1A, 0x00])?;
        response.check_ok()?;
        Ok(response)
    }
}

fn read_varint(data: &[u8], mut offset: usize) -> Result<(u64, usize)> {
    let mut value = 0u64;
    let mut shift = 0;
    while offset < data.len() {
        let byte = data[offset];
        offset += 1;
        value |= ((byte & 0x7F) as u64) << shift;
        if byte & 0x80 == 0 {
            return Ok((value, offset));
        }
        shift += 7;
        if shift >= 64 {
            break;
        }
    }
    bail!("truncated protobuf varint")
}

fn write_varint(mut value: u64, out: &mut Vec<u8>) {
    while value >= 0x80 {
        out.push(((value as u8) & 0x7F) | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
}

fn parse_property(data: &[u8]) -> Result<Property> {
    let (root_tag, mut offset) = read_varint(data, 0)?;
    if root_tag != ((4 << 3) | 2) {
        bail!("unexpected response root tag 0x{root_tag:x}");
    }
    let (root_len, next) = read_varint(data, offset)?;
    offset = next;
    let root = data
        .get(offset..offset + root_len as usize)
        .ok_or_else(|| anyhow!("truncated response property"))?;

    let mut property = Property::default();
    let mut i = 0;
    while i < root.len() {
        let (tag, next) = read_varint(root, i)?;
        i = next;
        let field = tag >> 3;
        let wire = tag & 7;
        match (field, wire) {
            (1, 0) => {
                let (status, next) = read_varint(root, i)?;
                i = next;
                property.status = status as i64;
            }
            (2 | 3, 0) => {
                let (value, next) = read_varint(root, i)?;
                i = next;
                property.values.push(Value::Int(value as i64));
            }
            (2 | 3, 1) => {
                let bytes = root
                    .get(i..i + 8)
                    .ok_or_else(|| anyhow!("truncated double property"))?;
                property
                    .values
                    .push(Value::Double(f64::from_le_bytes(bytes.try_into()?)));
                i += 8;
            }
            (2 | 3, 2) => {
                let (len, next) = read_varint(root, i)?;
                i = next;
                let bytes = root
                    .get(i..i + len as usize)
                    .ok_or_else(|| anyhow!("truncated string property"))?;
                i += len as usize;
                match String::from_utf8(bytes.to_vec()) {
                    Ok(text) => property.values.push(Value::Text(text)),
                    Err(_) => property.values.push(Value::Bytes(bytes.to_vec())),
                }
            }
            (2 | 3, 5) => {
                let bytes = root
                    .get(i..i + 4)
                    .ok_or_else(|| anyhow!("truncated float property"))?;
                property
                    .values
                    .push(Value::Float(f32::from_le_bytes(bytes.try_into()?)));
                i += 4;
            }
            _ => {
                // Skip fields this small client does not use.
                match wire {
                    0 => {
                        let (_, next) = read_varint(root, i)?;
                        i = next;
                    }
                    1 => i += 8,
                    2 => {
                        let (len, next) = read_varint(root, i)?;
                        i = next + len as usize;
                    }
                    5 => i += 4,
                    _ => bail!("unsupported protobuf wire type {wire} in response"),
                }
            }
        }
    }
    Ok(property)
}

pub fn encode_numeric_body(value: u8) -> Vec<u8> {
    let mut body = vec![0x1A, 0x02, 0x08];
    write_varint(value as u64, &mut body);
    body
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    static ENV_LOCK: Mutex<()> = Mutex::new(());

    #[test]
    fn host_override_reads_environment() {
        let _guard = ENV_LOCK.lock().unwrap();
        let old = std::env::var_os("XREAL_HOST");
        std::env::set_var("XREAL_HOST", "169.254.1.1");
        assert_eq!(host(), "169.254.1.1");
        std::env::remove_var("XREAL_HOST");
        assert_eq!(host(), DEFAULT_HOST);
        if let Some(value) = old {
            std::env::set_var("XREAL_HOST", value);
        }
    }

    #[test]
    fn parses_device_id_response() {
        let payload = [
            0x22, 0x0C, 0x12, 0x0A, b'J', b'6', b'1', b'2', b'X', b'6', b'0', b'6', b'5', b'1',
        ];
        let property = parse_property(&payload).unwrap();
        assert_eq!(property.text(), Some("J612X60651"));
    }

    #[test]
    fn parses_empty_numeric_as_zero() {
        let payload = [0x22, 0x00];
        let property = parse_property(&payload).unwrap();
        assert_eq!(property.int_or_zero(), 0);
        assert!(!property.bool());
    }

    #[test]
    fn parses_float_response() {
        let mut payload = vec![0x22, 0x05, 0x15];
        payload.extend_from_slice(&4.0f32.to_le_bytes());
        let property = parse_property(&payload).unwrap();
        assert_eq!(property.float(), Some(4.0));
    }

    #[test]
    fn parses_second_float_value() {
        let mut payload = vec![0x22, 0x0A, 0x15];
        payload.extend_from_slice(&0.8f32.to_le_bytes());
        payload.push(0x1D);
        payload.extend_from_slice(&1.3f32.to_le_bytes());
        let property = parse_property(&payload).unwrap();
        assert_eq!(property.floats(), vec![0.8, 1.3]);
    }

    #[test]
    fn parses_status_response() {
        let payload = [0x22, 0x02, 0x08, 0x00];
        let property = parse_property(&payload).unwrap();
        assert_eq!(property.status, 0);
        assert!(property.check_ok().is_ok());
    }
}
