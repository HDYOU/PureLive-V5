//! Pointer validity, buffer sizes and session lifetimes follow `include/purelive_concord.h`.
#![allow(unsafe_code)]

use std::ffi::c_void;

/// Bumped only when a signature or a contract in `purelive_concord.h` changes.
const PL_CONCORD_ABI_VERSION: u32 = 1;

/// The `VpnService` side as C callbacks, each called with `context` from any core thread. A field
/// left as it is in `ConcordPlatformHost` is what `pl_concord_set_platform_host` expects.
pub type PlConcordPlatformHost = concord::ConcordPlatformHost;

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
    // SAFETY: forwarded from this function's contract.
    unsafe { concord::concord_start(on_thread_start, context) }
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
    unsafe { concord::concord_set_platform_host(host) }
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
