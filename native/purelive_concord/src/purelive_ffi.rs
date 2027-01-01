//! Pointer validity, buffer sizes and session lifetimes follow `include/purelive_concord.h`.
#![allow(unsafe_code)]

use std::ffi::{CString, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Arc;

use concord_embed::{Log, Process, ThreadHook};

use crate::android::core::Core;
use crate::android::logcat;
use crate::android::platform::PlatformHost;

/// Bumped only when a signature or a contract in `purelive_concord.h` changes.
const PL_CONCORD_ABI_VERSION: u32 = 1;

const PACKAGE_CAPACITY: usize = 223;

/// The `VpnService` side as C callbacks, each called with `context` from any core thread. A string
/// argument is a NUL-terminated `host:port`. Kept binary-compatible with `PlConcordPlatformHost` in
/// `include/purelive_concord.h`.
#[repr(C)]
pub struct PlConcordPlatformHost {
    pub context: *mut c_void,
    /// Keeps `fd` out of the VPN, as `VpnService.protect`, and returns its answer: `false` while
    /// no VPN is established. The core protects a refused socket again on the next TUN start.
    pub protect: unsafe extern "C" fn(context: *mut c_void, fd: i32) -> bool,
    /// The uid that owns the connection, or -1.
    pub resolve_uid: unsafe extern "C" fn(
        context: *mut c_void,
        protocol: i32,
        source: *const c_char,
        target: *const c_char,
    ) -> i32,
    /// Writes the package of `uid` as UTF-8 into `buffer` and returns its length, 0 when unknown. A
    /// length above `capacity` asks for one more call with a buffer that holds it.
    pub resolve_package: unsafe extern "C" fn(
        context: *mut c_void,
        uid: i32,
        buffer: *mut u8,
        capacity: usize,
    ) -> usize,
    /// Runs with `context` once the core no longer holds this host.
    pub release: Option<unsafe extern "C" fn(context: *mut c_void)>,
}

struct CHost(PlConcordPlatformHost);

// SAFETY: `pl_concord_set_platform_host` requires callbacks that may run on any thread.
unsafe impl Send for CHost {}
// SAFETY: as above; the struct is only read.
unsafe impl Sync for CHost {}

impl Drop for CHost {
    fn drop(&mut self) {
        if let Some(release) = self.0.release {
            // SAFETY: the host handed `context` over with the callbacks; this is its last use.
            unsafe { release(self.0.context) }
        }
    }
}

impl PlatformHost for CHost {
    fn protect(&self, fd: i32) -> bool {
        // SAFETY: a callback of the registered host, called with its own context.
        unsafe { (self.0.protect)(self.0.context, fd) }
    }

    fn resolve_uid(&self, protocol: i32, source: &str, target: &str) -> i32 {
        let (Ok(source), Ok(target)) = (CString::new(source), CString::new(target)) else {
            return -1;
        };
        // SAFETY: as in `protect`; both strings outlive the call.
        unsafe { (self.0.resolve_uid)(self.0.context, protocol, source.as_ptr(), target.as_ptr()) }
    }

    fn resolve_package(&self, uid: i32) -> String {
        let mut buffer = vec![0u8; PACKAGE_CAPACITY];
        for _ in 0..2 {
            // SAFETY: as in `protect`; `buffer` holds `capacity` writable bytes.
            let length = unsafe {
                (self.0.resolve_package)(self.0.context, uid, buffer.as_mut_ptr(), buffer.len())
            };
            if length <= buffer.len() {
                buffer.truncate(length);
                return String::from_utf8(buffer).unwrap_or_default();
            }
            buffer.resize(length, 0);
        }
        String::new()
    }
}

struct Context(*mut c_void);

// SAFETY: `pl_concord_start` requires a hook that may run on any thread with its context.
unsafe impl Send for Context {}
// SAFETY: as above; the pointer is only passed back.
unsafe impl Sync for Context {}

impl Context {
    fn get(&self) -> *mut c_void {
        self.0
    }
}

static CORE: Process<Core<CHost>> = Process::new();

/// Returns the ABI this library was built against: `PL_CONCORD_ABI_VERSION` in the header.
#[unsafe(no_mangle)]
pub extern "C" fn pl_concord_abi_version() -> u32 {
    PL_CONCORD_ABI_VERSION
}

/// Starts the core, once per process; later calls only report whether it runs. `on_thread_start`,
/// when set, runs with `context` on every runtime thread before that thread does any work, which is
/// where a JVM host attaches it. Returns 0 when the core runs, -1 when it could not start.
///
/// # Safety
/// `on_thread_start` must be safe to call from any thread with `context` for the life of the process.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pl_concord_start(
    on_thread_start: Option<unsafe extern "C" fn(context: *mut c_void)>,
    context: *mut c_void,
) -> i32 {
    let hook = on_thread_start.map(|hook| {
        let context = Context(context);
        // SAFETY: forwarded from this function's contract.
        Arc::new(move || unsafe { hook(context.get()) }) as ThreadHook
    });
    let log = Log {
        info: logcat::info,
        error: logcat::error,
    };
    if CORE.start(log, || Core::new(hook)) { 0 } else { -1 }
}

/// Makes `host` the one the core asks for `protect` and connection owners. The struct is copied;
/// null clears the host. Returns 0, or -1 when the core is not running.
///
/// # Safety
/// `host` is null or points to a valid `PlConcordPlatformHost` whose callbacks are safe to call
/// from any thread with its context until `release` has run.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pl_concord_set_platform_host(host: *const PlConcordPlatformHost) -> i32 {
    // SAFETY: forwarded from this function's contract.
    let host = unsafe { host.as_ref() }.map(|host| {
        Arc::new(CHost(PlConcordPlatformHost {
            context: host.context,
            protect: host.protect,
            resolve_uid: host.resolve_uid,
            resolve_package: host.resolve_package,
            release: host.release,
        }))
    });
    let set = catch_unwind(AssertUnwindSafe(move || match CORE.get() {
        Some(core) => {
            core.set_platform_host(host);
            true
        }
        None => false,
    }));
    if set.unwrap_or(false) { 0 } else { -1 }
}

/// `Dart_InitializeApiDL`. Returns 0 on success; call it once with `NativeApi.initializeApiDLData`
/// before `pl_concord_open`.
///
/// # Safety
/// `data` must be the pointer the Dart VM provides.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pl_concord_init_dart_api(data: *const c_void) -> i32 {
    // SAFETY: forwarded from this function's contract.
    unsafe { concord_ffi::concord_init_dart_api(data) }
}

/// Opens a session whose messages are posted to the Dart port `port`. Returns the session, or 0
/// when the core is not up or the Dart API was not initialised.
#[unsafe(no_mangle)]
pub extern "C" fn pl_concord_open(port: i64) -> u64 {
    concord_ffi::concord_open(port)
}

/// Copies one message onto a session. Returns 0 when the session does not exist, 1 when the
/// message was queued. A message longer than the core's limit (64 MB) is answered with a
/// `payload_too_large` error and the session goes on.
///
/// # Safety
/// `data` must point to `len` readable bytes; both are ignored when `len` is 0.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn pl_concord_send(session: u64, data: *const u8, len: usize) -> i32 {
    // SAFETY: forwarded from this function's contract.
    unsafe { concord_ffi::concord_send(session, data, len) }
}

/// Ends a session; the release callback of the session runs once the core lets go of it.
#[unsafe(no_mangle)]
pub extern "C" fn pl_concord_close(session: u64) {
    concord_ffi::concord_close(session);
}

/// Hands a descriptor to the core, which closes it. The returned handle is what `tun.start` names as
/// `{"kind":"inherited","handle":…}`; 0 means the core is not up, and the descriptor is closed.
#[cfg(unix)]
#[unsafe(no_mangle)]
pub extern "C" fn pl_concord_adopt_fd(fd: i32) -> u64 {
    concord_ffi::concord_adopt_fd(fd)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn abi_version_matches_the_header() {
        assert_eq!(pl_concord_abi_version(), 1);
        let header = include_str!("../include/purelive_concord.h");
        assert!(header.contains("#define PL_CONCORD_ABI_VERSION 1u"));
    }

    #[test]
    fn every_exported_symbol_is_named_in_the_header() {
        let header = include_str!("../include/purelive_concord.h");
        for name in [
            "pl_concord_abi_version",
            "pl_concord_start",
            "pl_concord_set_platform_host",
            "pl_concord_init_dart_api",
            "pl_concord_open",
            "pl_concord_send",
            "pl_concord_close",
            "pl_concord_adopt_fd",
        ] {
            assert!(header.contains(name), "{name} is exported but not documented in the header");
        }
    }

    #[test]
    fn open_without_a_core_returns_zero() {
        assert_eq!(pl_concord_open(7), 0);
    }

    #[test]
    fn send_and_close_tolerate_unknown_sessions() {
        assert_eq!(unsafe { pl_concord_send(12345, std::ptr::null(), 0) }, 0);
        pl_concord_close(12345);
    }
}
