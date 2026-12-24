use std::ffi::CString;
use std::net::{IpAddr, Ipv6Addr, SocketAddr, SocketAddrV6};
use std::str::FromStr;

use idevice::remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket};
use idevice::IdeviceError;
use serde::{Deserialize, Serialize};
use tokio::net::TcpStream;

use crate::callbacks::CallbackCtx;
use crate::error::{CoreError, Result};
use crate::state::{pairing_dir, pairing_json, pairing_plist, sanitize_udid, HOST_NAME};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingRecord {
    pub udid: String,
    pub name: String,
    pub model: String,
    pub ip: String,
    /// Port used during PIN pairing (`_remotepairing-manual-pairing._tcp`).
    pub port: u16,
    /// Cached CoreDevice tunnel port (`_remotepairing._tcp`), if known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tunnel_port: Option<u16>,
    pub manual: bool,
    pub account_id: String,
}

pub async fn pair_device(
    ip: &str,
    port: u16,
    host_name: &str,
    manual: bool,
    callbacks: CallbackCtx,
) -> Result<PairingRecord> {
    let addr = parse_addr(ip, port)?;
    let host = if host_name.trim().is_empty() {
        HOST_NAME
    } else {
        host_name.trim()
    };

    callbacks.log(
        "pair",
        5,
        &format!("Connecting to {addr} for Remote Pairing"),
    );

    let mut pairing_file = RpPairingFile::generate(host);
    let stream = TcpStream::connect(addr).await.map_err(|e| {
        CoreError::msg(format!(
            "Could not reach {addr}. Confirm the Apple TV is on the same network and Remote Pairing is enabled: {e}"
        ))
    })?;
    let socket = RpPairingSocket::new(stream);
    let mut client = RemotePairingClient::new(socket, host, &mut pairing_file);

    callbacks.log("pair", 20, "Waiting for the 6-digit PIN shown on the Apple TV");
    client
        .connect(
            {
                let callbacks = callbacks;
                move |_| {
                    let callbacks = callbacks;
                    async move { callbacks.prompt_pin().unwrap_or_default() }
                }
            },
            (),
        )
        .await
        .map_err(map_pair_error)?;

    let peer = client.paired_peer_device().map_err(|e| {
        CoreError::msg(format!("pairing finished without peer device info: {e}"))
    })?;

    let record = PairingRecord {
        udid: peer.remotepairing_udid.clone(),
        name: peer.name.clone(),
        model: peer.model.clone(),
        ip: ip.to_string(),
        port,
        tunnel_port: None,
        manual,
        account_id: peer.account_id.clone(),
    };

    std::fs::create_dir_all(pairing_dir()?)?;
    pairing_file
        .write_to_file(pairing_plist(&record.udid)?)
        .await?;
    std::fs::write(
        pairing_json(&record.udid)?,
        serde_json::to_string_pretty(&record)?,
    )?;

    callbacks.log(
        "pair",
        100,
        &format!("Paired with {} ({})", record.name, record.udid),
    );
    Ok(record)
}

pub fn list_pairings() -> Result<Vec<PairingRecord>> {
    let dir = pairing_dir()?;
    if !dir.exists() {
        return Ok(Vec::new());
    }
    let mut records = Vec::new();
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let path = entry.path();
        if path.extension().and_then(|e| e.to_str()) != Some("json") {
            continue;
        }
        let text = std::fs::read_to_string(&path)?;
        if let Ok(record) = serde_json::from_str::<PairingRecord>(&text) {
            records.push(record);
        }
    }
    records.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(records)
}

pub fn forget_pairing(udid: &str) -> Result<()> {
    let udid = sanitize_udid(udid)?;
    let plist = pairing_plist(&udid)?;
    let json = pairing_json(&udid)?;
    if plist.exists() {
        std::fs::remove_file(plist)?;
    }
    if json.exists() {
        std::fs::remove_file(json)?;
    }
    Ok(())
}

pub fn load_pairing_record(udid: &str) -> Result<PairingRecord> {
    let udid = sanitize_udid(udid)?;
    let path = pairing_json(&udid)?;
    if !path.exists() {
        return Err(CoreError::msg(format!(
            "No pairing record for {udid}. Pair with the Apple TV first."
        )));
    }
    let text = std::fs::read_to_string(path)?;
    Ok(serde_json::from_str(&text)?)
}

pub fn save_tunnel_port(udid: &str, tunnel_port: u16) -> Result<()> {
    let mut record = load_pairing_record(udid)?;
    record.tunnel_port = Some(tunnel_port);
    std::fs::write(
        pairing_json(&record.udid)?,
        serde_json::to_string_pretty(&record)?,
    )?;
    Ok(())
}

pub async fn load_pairing_file(udid: &str) -> Result<RpPairingFile> {
    let udid = sanitize_udid(udid)?;
    let path = pairing_plist(&udid)?;
    if !path.exists() {
        return Err(CoreError::msg(format!(
            "No pairing record for {udid}. Pair with the Apple TV first."
        )));
    }
    Ok(RpPairingFile::read_from_file(path).await?)
}

pub fn parse_addr(ip: &str, port: u16) -> Result<SocketAddr> {
    if port == 0 {
        return Err(CoreError::InvalidArg("port must be non-zero".into()));
    }
    let trimmed = ip.trim().trim_start_matches('[').trim_end_matches(']');
    if let Some((addr, scope)) = trimmed.split_once('%') {
        let v6 = Ipv6Addr::from_str(addr)
            .map_err(|_| CoreError::InvalidArg(format!("invalid IP address '{ip}'")))?;
        let scope_id = parse_scope_id(scope)?;
        return Ok(SocketAddr::V6(SocketAddrV6::new(v6, port, 0, scope_id)));
    }
    let parsed = IpAddr::from_str(trimmed)
        .map_err(|_| CoreError::InvalidArg(format!("invalid IP address '{ip}'")))?;
    Ok(SocketAddr::new(parsed, port))
}

fn parse_scope_id(scope: &str) -> Result<u32> {
    let scope = scope.trim();
    if scope.is_empty() {
        return Err(CoreError::InvalidArg("empty IPv6 scope id".into()));
    }
    if let Ok(index) = scope.parse::<u32>() {
        if index == 0 {
            return Err(CoreError::InvalidArg("IPv6 scope id must be non-zero".into()));
        }
        return Ok(index);
    }
    let name = CString::new(scope)
        .map_err(|_| CoreError::InvalidArg(format!("invalid IPv6 scope '{scope}'")))?;
    let index = unsafe { libc::if_nametoindex(name.as_ptr()) };
    if index == 0 {
        return Err(CoreError::InvalidArg(format!(
            "unknown network interface '{scope}'"
        )));
    }
    Ok(index)
}

fn map_pair_error(err: IdeviceError) -> CoreError {
    let text = err.to_string();
    if text.to_lowercase().contains("srp") || text.to_lowercase().contains("pin") {
        CoreError::msg("Wrong PIN. Check the 6-digit code on the Apple TV and try again.")
    } else if text.to_lowercase().contains("rejected") {
        CoreError::msg("The Apple TV rejected pairing. Wait a moment and try again.")
    } else {
        CoreError::Idevice(text)
    }
}
