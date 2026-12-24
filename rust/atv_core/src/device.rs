use idevice::lockdown::LockdownClient;
use idevice::mobile_image_mounter::ImageMounter;
use idevice::remote_pairing::{RemotePairingClient, RpPairingSocket};
use idevice::rsd::RsdHandshake;
use idevice::tcp::handle::AdapterHandle;
use idevice::RsdService;
use plume_core::developer::qh::devices::DeviceType;
use plume_utils::Device;
use serde::Serialize;
use tokio::net::TcpStream;

use crate::callbacks::CallbackCtx;
use crate::error::{CoreError, Result};
use crate::pairing::{load_pairing_file, parse_addr};
use crate::state::HOST_NAME;

#[derive(Debug, Serialize)]
pub struct DeviceIdentity {
    pub name: String,
    pub udid: String,
    pub product_type: String,
    pub product_version: String,
    pub device_class: String,
    pub developer_mode: bool,
    pub personalized_image_mounted: bool,
}

pub struct TunnelSession {
    pub handle: AdapterHandle,
    pub handshake: RsdHandshake,
    pub identity: DeviceIdentity,
    pub device: Device,
    pub device_type: DeviceType,
}

pub async fn open_tunnel(
    ip: &str,
    port: u16,
    udid: &str,
    callbacks: CallbackCtx,
) -> Result<TunnelSession> {
    let addr = parse_addr(ip, port)?;
    callbacks.log("tunnel", 5, &format!("Opening userspace tunnel to {addr}"));

    let mut pairing_file = load_pairing_file(udid).await?;
    let stream = TcpStream::connect(addr).await.map_err(|e| {
        CoreError::msg(format!(
            "Could not connect to the Remote Pairing tunnel port {addr}: {e}"
        ))
    })?;
    let socket = RpPairingSocket::new(stream);
    let mut client = RemotePairingClient::new(socket, HOST_NAME, &mut pairing_file);

    // start_tunnel uses idevice's in-process jktcp Adapter. No OS TUN device
    // and no Network Extension are involved.
    let (mut handle, mut handshake) = client.start_tunnel(ip).await.map_err(|e| {
        CoreError::msg(format!(
            "Failed to start the CoreDevice tunnel. Use the _remotepairing._tcp port after pairing. ({e})"
        ))
    })?;

    callbacks.log("tunnel", 40, "Tunnel up; reading lockdown identity");
    let identity = read_identity(&mut handle, &mut handshake).await?;
    if !identity.developer_mode {
        callbacks.log(
            "tunnel",
            50,
            "Developer Mode is off. Enable it in Apple TV Settings > Privacy & Security.",
        );
    }

    let device_type = device_type_from_identity(&identity);
    if !identity.product_type.starts_with("AppleTV") && device_type != DeviceType::Tvos {
        callbacks.log(
            "tunnel",
            55,
            &format!(
                "Device reports {} / {}; continuing because the IPA will still be checked for tvOS.",
                identity.product_type, identity.device_class
            ),
        );
    }

    let device = Device {
        name: identity.name.clone(),
        udid: identity.udid.clone(),
        device_id: 0,
        usbmuxd_device: None,
        is_mac: false,
    };

    callbacks.log(
        "tunnel",
        60,
        &format!(
            "{} {} ({}) on tvOS {}",
            identity.name, identity.product_type, identity.udid, identity.product_version
        ),
    );

    Ok(TunnelSession {
        handle,
        handshake,
        identity,
        device,
        device_type,
    })
}

pub async fn probe_device(
    ip: &str,
    port: u16,
    udid: &str,
    callbacks: CallbackCtx,
) -> Result<DeviceIdentity> {
    let session = open_tunnel(ip, port, udid, callbacks).await?;
    Ok(session.identity)
}

async fn read_identity(
    handle: &mut AdapterHandle,
    handshake: &mut RsdHandshake,
) -> Result<DeviceIdentity> {
    let mut lockdown = LockdownClient::connect_rsd(handle, handshake).await?;
    let mut value = lockdown.get_value(None, None).await?;
    let devstatus = lockdown
        .get_value(
            Some("DeveloperModeStatus"),
            Some("com.apple.security.mac.amfi"),
        )
        .await
        .unwrap_or(plist::Value::Boolean(false));
    if let Some(dict) = value.as_dictionary_mut() {
        dict.insert("DeveloperModeStatus".to_string(), devstatus);
    }

    let mounted = match ImageMounter::connect_rsd(handle, handshake).await {
        Ok(mut mounter) => mounter.lookup_image("Personalized").await.is_ok(),
        Err(_) => false,
    };

    let dict = value.as_dictionary();
    let udid = handshake
        .properties
        .get("UniqueDeviceID")
        .and_then(|v| v.as_string())
        .or_else(|| dict.and_then(|d| d.get("UniqueDeviceID")).and_then(|v| v.as_string()))
        .unwrap_or_default()
        .to_string();

    Ok(DeviceIdentity {
        name: dict_string(dict, "DeviceName"),
        udid,
        product_type: dict_string(dict, "ProductType"),
        product_version: dict_string(dict, "ProductVersion"),
        device_class: dict_string(dict, "DeviceClass"),
        developer_mode: dict
            .and_then(|d| d.get("DeveloperModeStatus"))
            .map(plist_bool)
            .unwrap_or(false),
        personalized_image_mounted: mounted,
    })
}

pub fn device_type_from_identity(identity: &DeviceIdentity) -> DeviceType {
    match DeviceType::from_string(&identity.device_class) {
        DeviceType::Any => {
            if identity.product_type.starts_with("AppleTV") {
                DeviceType::Tvos
            } else {
                DeviceType::Any
            }
        }
        other => other,
    }
}

fn dict_string(dict: Option<&plist::Dictionary>, key: &str) -> String {
    dict.and_then(|d| d.get(key))
        .and_then(|v| v.as_string())
        .unwrap_or_default()
        .to_string()
}

fn plist_bool(value: &plist::Value) -> bool {
    match value {
        plist::Value::Boolean(v) => *v,
        plist::Value::Integer(n) => n
            .as_signed()
            .map(|v| v != 0)
            .or_else(|| n.as_unsigned().map(|v| v != 0))
            .unwrap_or(false),
        plist::Value::String(s) => s.eq_ignore_ascii_case("true") || s == "1",
        _ => false,
    }
}
