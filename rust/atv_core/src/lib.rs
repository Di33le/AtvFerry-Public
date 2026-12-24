//! AtvFerry native core.
//!
//! Apple ID login, 2FA, development signing, Remote Pairing, and wireless
//! install are implemented by the MIT/MPL crates from PlumeImpactor and
//! idevice. The userspace tunnel uses idevice's jktcp Adapter — no Network
//! Extension, Packet Tunnel, or App Group is required.

mod auth;
mod callbacks;
mod device;
mod error;
mod install;
mod pairing;
mod scan;
mod state;

use std::ffi::c_void;
use std::os::raw::c_char;
use std::sync::OnceLock;

use tokio::runtime::Runtime;

use crate::callbacks::{copy_out, CallbackCtx, CertCb, LogCb, PinCb, TfaCb};
use crate::error::{cstr_to_str, optional_cstr, write_error, CoreError, Result};

static RUNTIME: OnceLock<Runtime> = OnceLock::new();

fn runtime() -> &'static Runtime {
    RUNTIME.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
        // rustls 0.23 marks the ring provider deprecated in favor of aws-lc;
        // PlumeImpactor and idevice are built with the ring feature on purpose.
        Runtime::new().expect("tokio runtime")
    })
}

fn finish(result: Result<()>, err: *mut c_char, err_len: usize) -> i32 {
    match result {
        Ok(()) => 0,
        Err(e) => {
            write_error(&e, err, err_len);
            1
        }
    }
}

fn callbacks(log: LogCb, tfa: TfaCb, pin: PinCb, cert: CertCb, ctx: *mut c_void) -> CallbackCtx {
    CallbackCtx {
        log,
        tfa,
        pin,
        cert,
        ctx,
    }
}

#[no_mangle]
pub extern "C" fn atv_core_init(data_dir: *const c_char, err: *mut c_char, err_len: usize) -> i32 {
    let result = (|| {
        let path = cstr_to_str(data_dir, "data_dir")?;
        let _ = runtime();
        state::init_data_dir(path.into())
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_default_anisette_url(out: *mut c_char, out_len: usize) -> i32 {
    match copy_out(state::DEFAULT_ANISETTE_URL, out, out_len) {
        Ok(()) => 0,
        Err(_) => 1,
    }
}

#[no_mangle]
pub extern "C" fn atv_core_fallback_anisette_url(out: *mut c_char, out_len: usize) -> i32 {
    match copy_out(state::FALLBACK_ANISETTE_URL, out, out_len) {
        Ok(()) => 0,
        Err(_) => 1,
    }
}

#[no_mangle]
pub extern "C" fn atv_core_login(
    email: *const c_char,
    password: *const c_char,
    anisette_url: *const c_char,
    tfa_cb: TfaCb,
    log_cb: LogCb,
    ctx: *mut c_void,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let email = cstr_to_str(email, "email")?.to_string();
        let password = cstr_to_str(password, "password")?.to_string();
        let anisette = optional_cstr(anisette_url).unwrap_or("").to_string();
        let cbs = callbacks(log_cb, tfa_cb, None, None, ctx);
        runtime().block_on(auth::login(&email, &password, &anisette, cbs))?;
        Ok(())
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_session_status(
    out_json: *mut c_char,
    out_len: usize,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let status = runtime().block_on(auth::session_status())?;
        let json = serde_json::to_string(&status)?;
        copy_out(&json, out_json, out_len)
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_logout(err: *mut c_char, err_len: usize) -> i32 {
    finish(runtime().block_on(auth::logout()), err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_pair(
    ip: *const c_char,
    port: u16,
    host_name: *const c_char,
    manual: i32,
    pin_cb: PinCb,
    log_cb: LogCb,
    ctx: *mut c_void,
    out_json: *mut c_char,
    out_len: usize,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let ip = cstr_to_str(ip, "ip")?.to_string();
        let host = optional_cstr(host_name).unwrap_or(state::HOST_NAME).to_string();
        let cbs = callbacks(log_cb, None, pin_cb, None, ctx);
        let record = runtime().block_on(pairing::pair_device(&ip, port, &host, manual != 0, cbs))?;
        let json = serde_json::to_string(&record)?;
        copy_out(&json, out_json, out_len)
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_list_pairings(
    out_json: *mut c_char,
    out_len: usize,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let records = pairing::list_pairings()?;
        let json = serde_json::to_string(&records)?;
        copy_out(&json, out_json, out_len)
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_forget_pairing(
    udid: *const c_char,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let udid = cstr_to_str(udid, "udid")?;
        pairing::forget_pairing(udid)
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_probe_device(
    ip: *const c_char,
    port: u16,
    tunnel_port: u16,
    udid: *const c_char,
    log_cb: LogCb,
    ctx: *mut c_void,
    out_json: *mut c_char,
    out_len: usize,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let ip = cstr_to_str(ip, "ip")?.to_string();
        let udid = cstr_to_str(udid, "udid")?.to_string();
        let cbs = callbacks(log_cb, None, None, None, ctx);
        let identity = runtime().block_on(device::probe_device(&ip, port, tunnel_port, &udid, cbs))?;
        let json = serde_json::to_string(&identity)?;
        copy_out(&json, out_json, out_len)
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_scan_pairing_ports(
    ip: *const c_char,
    log_cb: LogCb,
    ctx: *mut c_void,
    out_json: *mut c_char,
    out_len: usize,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let ip = cstr_to_str(ip, "ip")?.to_string();
        let cbs = callbacks(log_cb, None, None, None, ctx);
        let ports = runtime().block_on(scan::scan_pairing_ports(&ip, cbs))?;
        let json = serde_json::to_string(&ports)?;
        copy_out(&json, out_json, out_len)
    })();
    finish(result, err, err_len)
}

#[no_mangle]
pub extern "C" fn atv_core_sign_and_install(
    ipa_path: *const c_char,
    ip: *const c_char,
    port: u16,
    tunnel_port: u16,
    udid: *const c_char,
    cert_cb: CertCb,
    log_cb: LogCb,
    ctx: *mut c_void,
    err: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = (|| {
        let ipa = cstr_to_str(ipa_path, "ipa_path")?.to_string();
        let ip = cstr_to_str(ip, "ip")?.to_string();
        let udid = cstr_to_str(udid, "udid")?.to_string();
        let cbs = callbacks(log_cb, None, None, cert_cb, ctx);
        runtime().block_on(install::sign_and_install(
            &ipa,
            &ip,
            port,
            tunnel_port,
            &udid,
            cbs,
        ))
    })();
    finish(result, err, err_len)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::callbacks::{TwoFactorActionJson, TwoFactorRequestJson};
    use crate::pairing::parse_addr;
    use crate::state::{DEFAULT_ANISETTE_URL, FALLBACK_ANISETTE_URL};
    use std::ffi::CString;

    #[test]
    fn default_anisette_urls_match_plume() {
        assert_eq!(DEFAULT_ANISETTE_URL, plume_core::DEFAULT_ANISETTE_URL_V3);
        assert_eq!(FALLBACK_ANISETTE_URL, plume_core::LEGACY_ANISETTE_URL_V3);
        assert_eq!(DEFAULT_ANISETTE_URL, "https://mac-ani.jkcoxson.com");
        assert_eq!(FALLBACK_ANISETTE_URL, "https://ani.sidestore.io");
    }

    #[test]
    fn pairing_record_loads_without_cached_tunnel_port() {
        let legacy = r#"{
            "udid":"00008110-001A2B3C00000000",
            "name":"Living Room",
            "model":"AppleTV14,1",
            "ip":"192.168.0.138",
            "port":50192,
            "manual":true,
            "account_id":"abc"
        }"#;
        let record: crate::pairing::PairingRecord = serde_json::from_str(legacy).unwrap();
        assert_eq!(record.port, 50192);
        assert_eq!(record.tunnel_port, None);

        let mut cached = record;
        cached.tunnel_port = Some(49152);
        let encoded = serde_json::to_string(&cached).unwrap();
        assert!(encoded.contains("\"tunnel_port\":49152"));
    }

    #[test]
    fn parses_ipv4_and_ipv6_pairing_addresses() {
        let v4 = parse_addr("192.168.1.20", 49152).unwrap();
        assert_eq!(v4.port(), 49152);
        let v6 = parse_addr("fd00::1", 51234).unwrap();
        assert_eq!(v6.port(), 51234);
        let scoped = parse_addr("fe80::14cb:b2d7:874e:697b%1", 50187).unwrap();
        match scoped {
            std::net::SocketAddr::V6(addr) => {
                assert_eq!(addr.port(), 50187);
                assert_eq!(addr.scope_id(), 1);
            }
            other => panic!("expected scoped IPv6 address, got {other}"),
        }
        assert!(parse_addr("not-an-ip", 1).is_err());
        assert!(parse_addr("192.168.1.20", 0).is_err());
        assert!(parse_addr("fe80::1%", 9).is_err());
    }

    #[test]
    fn two_factor_json_round_trip() {
        let request = TwoFactorRequestJson {
            method: "device".into(),
            trusted_phone_numbers: vec![],
        };
        let encoded = serde_json::to_string(&request).unwrap();
        assert!(encoded.contains("device"));

        let action: TwoFactorActionJson =
            serde_json::from_str(r#"{"type":"code","code":"123456"}"#).unwrap();
        match action {
            TwoFactorActionJson::Code { code } => assert_eq!(code, "123456"),
            _ => panic!("expected code action"),
        }

        let sms: TwoFactorActionJson =
            serde_json::from_str(r#"{"type":"sms","phone_id":2}"#).unwrap();
        match sms {
            TwoFactorActionJson::Sms { phone_id } => assert_eq!(phone_id, 2),
            _ => panic!("expected sms action"),
        }
    }

    #[test]
    fn ffi_init_and_session_status() {
        let dir = tempfile::tempdir().unwrap();
        let path = CString::new(dir.path().to_str().unwrap()).unwrap();
        let mut err = vec![0i8; 256];
        let rc = atv_core_init(path.as_ptr(), err.as_mut_ptr(), err.len());
        assert_eq!(rc, 0, "init failed: {}", unsafe {
            std::ffi::CStr::from_ptr(err.as_ptr()).to_string_lossy()
        });

        let mut json = vec![0i8; 1024];
        let rc = atv_core_session_status(json.as_mut_ptr(), json.len(), err.as_mut_ptr(), err.len());
        assert_eq!(rc, 0);
        let text = unsafe { std::ffi::CStr::from_ptr(json.as_ptr()) }
            .to_str()
            .unwrap();
        assert!(text.contains("\"signed_in\":false"));

        let mut url = vec![0i8; 128];
        assert_eq!(atv_core_default_anisette_url(url.as_mut_ptr(), url.len()), 0);
        let text = unsafe { std::ffi::CStr::from_ptr(url.as_ptr()) }
            .to_str()
            .unwrap();
        assert_eq!(text, DEFAULT_ANISETTE_URL);
    }

    #[test]
    fn header_exports_match_symbols() {
        let header = include_str!("../include/atv_core.h");
        for symbol in [
            "atv_core_init",
            "atv_core_default_anisette_url",
            "atv_core_fallback_anisette_url",
            "atv_core_login",
            "atv_core_session_status",
            "atv_core_logout",
            "atv_core_pair",
            "atv_core_list_pairings",
            "atv_core_forget_pairing",
            "atv_core_probe_device",
            "atv_core_scan_pairing_ports",
            "atv_core_sign_and_install",
        ] {
            assert!(header.contains(symbol), "header missing {symbol}");
        }
    }
}

// Silence unused import warning if CoreError is only used through finish paths.
#[allow(dead_code)]
fn _core_error_used(_: CoreError) {}
