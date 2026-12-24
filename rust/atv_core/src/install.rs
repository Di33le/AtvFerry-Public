use std::path::{Path, PathBuf};

use plume_core::{CertificateIdentity, CertificateReset};
use plume_utils::{Bundle, Device, Package, PlistInfoTrait, Signer, SignerMode, SignerOptions};
use serde::Serialize;

use crate::auth::developer_session;
use crate::callbacks::CallbackCtx;
use crate::device::open_tunnel;
use crate::error::{CoreError, Result};

#[derive(Serialize)]
struct CertChoice {
    serial: String,
    name: String,
    machine: String,
}

pub async fn sign_and_install(
    ipa_path: &str,
    ip: &str,
    pairing_port: u16,
    tunnel_hint: u16,
    udid: &str,
    callbacks: CallbackCtx,
) -> Result<()> {
    let ipa = PathBuf::from(ipa_path);
    if !ipa.exists() {
        return Err(CoreError::msg(format!("IPA not found: {ipa_path}")));
    }

    callbacks.log("install", 2, "Opening Apple TV tunnel");
    let mut tunnel = open_tunnel(ip, pairing_port, tunnel_hint, udid, callbacks).await?;

    callbacks.log("sign", 8, "Restoring Apple ID developer session");
    let (session, team_id, _) = developer_session().await?;

    callbacks.log(
        "sign",
        12,
        &format!(
            "Registering {} ({}) as a tvOS device",
            tunnel.device.name, tunnel.device.udid
        ),
    );
    session
        .qh_ensure_device(
            &team_id,
            &tunnel.device.name,
            &tunnel.device.udid,
            Some(tunnel.device_type),
        )
        .await?;

    callbacks.log("sign", 20, "Extracting IPA");
    let package = Package::new(ipa)?;
    let bundle = package.get_package_bundle()?;

    if !bundle.is_platform_compatible_with_device_type(tunnel.device_type) {
        let platform = bundle
            .get_platform_name()
            .unwrap_or_else(|| "unknown".to_string());
        package.remove_package_stage();
        return Err(CoreError::msg(format!(
            "{platform} bundle cannot be installed on this Apple TV"
        )));
    }

    let mut options = SignerOptions::default();
    options.mode = SignerMode::Pem;
    if let Ok(app) = bundle.detect_app() {
        options.app = app;
    }

    callbacks.log("sign", 30, "Creating or loading the development certificate");
    let identity = create_identity(&session, &team_id, callbacks).await?;
    let mut signer = Signer::new(Some(identity), options);

    callbacks.log("sign", 45, "Updating bundle identifier and entitlements");
    signer
        .modify_bundle(&bundle, &Some(team_id.clone()))
        .await?;

    callbacks.log("sign", 55, "Requesting tvOS provisioning profiles");
    signer
        .register_bundle(&bundle, &session, &team_id, false)
        .await?;

    callbacks.log("sign", 70, "Signing main binary, frameworks, and dylibs");
    signer.sign_bundle(&bundle).await?;

    callbacks.log("install", 78, "Archiving signed app for upload");
    let archived = Package::archive_bundle_dir(bundle.bundle_dir())?;

    callbacks.log("install", 82, "Uploading over AFC and installing");
    let upload_cb = callbacks;
    let install_cb = callbacks;
    tunnel
        .device
        .install_app_rsd(
            &mut tunnel.handle,
            &mut tunnel.handshake,
            &archived,
            move |progress| {
                let callbacks = upload_cb;
                async move {
                    callbacks.log(
                        "upload",
                        progress.clamp(0, 100),
                        &format!("AFC upload {progress}%"),
                    );
                }
            },
            move |progress| {
                let callbacks = install_cb;
                async move {
                    callbacks.log(
                        "install",
                        progress.clamp(0, 100),
                        &format!("installation_proxy {progress}%"),
                    );
                }
            },
        )
        .await?;

    let _ = std::fs::remove_dir_all(&archived);
    package.remove_package_stage();
    callbacks.log("install", 100, "Installation complete");
    Ok(())
}

async fn create_identity(
    session: &plume_core::developer::DeveloperSession,
    team_id: &String,
    callbacks: CallbackCtx,
) -> Result<CertificateIdentity> {
    let data_dir = crate::state::data_dir()?;
    let mut reset = {
        let callbacks = callbacks;
        move |certs: &[plume_core::developer::qh::certs::Cert]| {
            let payload: Vec<CertChoice> = certs
                .iter()
                .map(|cert| CertChoice {
                    serial: cert.serial_number.clone(),
                    name: cert.name.clone(),
                    machine: cert.machine_name.clone().unwrap_or_default(),
                })
                .collect();
            let json = serde_json::to_string(&payload).unwrap_or_else(|_| "[]".into());
            match callbacks.prompt_cert_revoke(&json) {
                Ok(serial) => CertificateReset::Revoke(serial),
                Err(_) => CertificateReset::Cancelled,
            }
        }
    };

    CertificateIdentity::new_with_session(
        session,
        data_dir,
        Some("AtvFerry".into()),
        team_id,
        false,
        Some(&mut reset),
    )
    .await
    .map_err(Into::into)
}

#[allow(dead_code)]
fn _keep_types(_: &Bundle, _: &Device, _: &Path) {}
