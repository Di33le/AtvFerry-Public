use std::ffi::CString;
use std::os::raw::{c_char, c_void};

use serde::{Deserialize, Serialize};

use crate::error::{write_cstr, CoreError, Result};

pub type LogCb = Option<unsafe extern "C" fn(*const c_char, i32, *const c_char, *mut c_void)>;
pub type TfaCb =
    Option<unsafe extern "C" fn(*const c_char, *mut c_char, usize, *mut c_void) -> i32>;
pub type PinCb = Option<unsafe extern "C" fn(*mut c_char, usize, *mut c_void) -> i32>;
pub type CertCb =
    Option<unsafe extern "C" fn(*const c_char, *mut c_char, usize, *mut c_void) -> i32>;

#[derive(Clone, Copy)]
pub struct CallbackCtx {
    pub log: LogCb,
    pub tfa: TfaCb,
    pub pin: PinCb,
    pub cert: CertCb,
    pub ctx: *mut c_void,
}

unsafe impl Send for CallbackCtx {}
unsafe impl Sync for CallbackCtx {}

impl CallbackCtx {
    pub fn log(&self, stage: &str, progress: i32, message: &str) {
        let Some(cb) = self.log else { return };
        let stage_c = CString::new(stage.replace('\0', " ")).unwrap_or_default();
        let message_c = CString::new(message.replace('\0', " ")).unwrap_or_default();
        unsafe { cb(stage_c.as_ptr(), progress, message_c.as_ptr(), self.ctx) };
        log::info!("[{stage}] {message}");
    }

    pub fn prompt_tfa(&self, request_json: &str) -> Result<TwoFactorActionJson> {
        let Some(cb) = self.tfa else {
            return Err(CoreError::msg("2FA is required but no prompt callback was provided"));
        };
        let req = CString::new(request_json.replace('\0', " "))
            .map_err(|_| CoreError::msg("invalid 2FA request"))?;
        let mut buf = vec![0u8; 1024];
        let rc = unsafe { cb(req.as_ptr(), buf.as_mut_ptr() as *mut c_char, buf.len(), self.ctx) };
        if rc != 0 {
            return Err(CoreError::Cancelled);
        }
        let text = unsafe { std::ffi::CStr::from_ptr(buf.as_ptr() as *const c_char) }
            .to_str()
            .map_err(|_| CoreError::msg("2FA response was not UTF-8"))?;
        serde_json::from_str(text).map_err(|e| CoreError::msg(format!("invalid 2FA action JSON: {e}")))
    }

    pub fn prompt_pin(&self) -> Result<String> {
        let Some(cb) = self.pin else {
            return Err(CoreError::msg("pairing PIN is required but no prompt callback was provided"));
        };
        let mut buf = vec![0u8; 32];
        let rc = unsafe { cb(buf.as_mut_ptr() as *mut c_char, buf.len(), self.ctx) };
        if rc != 0 {
            return Err(CoreError::Cancelled);
        }
        let pin = unsafe { std::ffi::CStr::from_ptr(buf.as_ptr() as *const c_char) }
            .to_str()
            .map_err(|_| CoreError::msg("PIN was not UTF-8"))?
            .trim()
            .to_string();
        if pin.len() != 6 || !pin.chars().all(|c| c.is_ascii_digit()) {
            return Err(CoreError::InvalidArg("PIN must be 6 digits".into()));
        }
        Ok(pin)
    }

    pub fn prompt_cert_revoke(&self, certs_json: &str) -> Result<String> {
        let Some(cb) = self.cert else {
            return Err(CoreError::msg(
                "certificate limit reached; revoke a development certificate and retry",
            ));
        };
        let req = CString::new(certs_json.replace('\0', " "))
            .map_err(|_| CoreError::msg("invalid certificate list"))?;
        let mut buf = vec![0u8; 256];
        let rc = unsafe { cb(req.as_ptr(), buf.as_mut_ptr() as *mut c_char, buf.len(), self.ctx) };
        if rc != 0 {
            return Err(CoreError::Cancelled);
        }
        let serial = unsafe { std::ffi::CStr::from_ptr(buf.as_ptr() as *const c_char) }
            .to_str()
            .map_err(|_| CoreError::msg("certificate serial was not UTF-8"))?
            .trim()
            .to_string();
        if serial.is_empty() {
            return Err(CoreError::Cancelled);
        }
        Ok(serial)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrustedPhoneJson {
    pub id: u32,
    pub last_two_digits: String,
    pub number_with_dial_code: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TwoFactorRequestJson {
    pub method: String,
    pub trusted_phone_numbers: Vec<TrustedPhoneJson>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum TwoFactorActionJson {
    Code { code: String },
    Sms { phone_id: u32 },
}

pub fn copy_out(text: &str, buf: *mut c_char, len: usize) -> Result<()> {
    if buf.is_null() || len == 0 {
        return Err(CoreError::InvalidArg("output buffer".into()));
    }
    if text.len() + 1 > len {
        return Err(CoreError::msg("output buffer too small"));
    }
    write_cstr(text, buf, len);
    Ok(())
}
