use std::ffi::CString;
use std::os::raw::c_char;

pub type Result<T> = std::result::Result<T, CoreError>;

#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    #[error("{0}")]
    Message(String),
    #[error("core is not initialized")]
    NotInitialized,
    #[error("missing argument: {0}")]
    MissingArg(&'static str),
    #[error("invalid argument: {0}")]
    InvalidArg(String),
    #[error("operation cancelled")]
    Cancelled,
    #[error(transparent)]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Json(#[from] serde_json::Error),
    #[error("{0}")]
    Plume(String),
    #[error("{0}")]
    Idevice(String),
}

impl CoreError {
    pub fn msg(text: impl Into<String>) -> Self {
        Self::Message(text.into())
    }
}

impl From<plume_core::Error> for CoreError {
    fn from(value: plume_core::Error) -> Self {
        Self::Plume(value.to_string())
    }
}

impl From<plume_utils::Error> for CoreError {
    fn from(value: plume_utils::Error) -> Self {
        Self::Plume(value.to_string())
    }
}

impl From<idevice::IdeviceError> for CoreError {
    fn from(value: idevice::IdeviceError) -> Self {
        Self::Idevice(value.to_string())
    }
}

pub fn write_error(err: &CoreError, buf: *mut c_char, len: usize) {
    if buf.is_null() || len == 0 {
        return;
    }
    let text = err.to_string();
    write_cstr(&text, buf, len);
}

pub fn write_cstr(text: &str, buf: *mut c_char, len: usize) {
    if buf.is_null() || len == 0 {
        return;
    }
    let truncated = if text.len() >= len {
        &text[..len.saturating_sub(1)]
    } else {
        text
    };
    let c = CString::new(truncated.replace('\0', " ")).unwrap_or_else(|_| CString::new("error").unwrap());
    unsafe {
        std::ptr::copy_nonoverlapping(c.as_ptr(), buf, c.as_bytes().len() + 1);
    }
}

pub fn cstr_to_str<'a>(ptr: *const c_char, name: &'static str) -> Result<&'a str> {
    if ptr.is_null() {
        return Err(CoreError::MissingArg(name));
    }
    unsafe { std::ffi::CStr::from_ptr(ptr) }
        .to_str()
        .map_err(|_| CoreError::InvalidArg(format!("{name} is not valid UTF-8")))
}

pub fn optional_cstr<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { std::ffi::CStr::from_ptr(ptr) }.to_str().ok().filter(|s| !s.is_empty())
}
