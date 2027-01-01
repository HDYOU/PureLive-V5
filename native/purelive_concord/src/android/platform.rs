use std::net::SocketAddr;
use std::sync::{Arc, OnceLock};

use arc_swap::ArcSwapOption;
use async_trait::async_trait;
use concord_common::{FlowKey, Network, ProcessInfo, RawSocket};
use concord_platform::owner::procnet;
use concord_platform::{FdPressure, InterfaceInfo, Platform, Protection};

const PROCFS_FROM_SDK: i32 = 29;
const IPPROTO_TCP: i32 = 6;
const IPPROTO_UDP: i32 = 17;

/// What the `VpnService` answers. Every call may block, so none of them is made while a lock of the core is held.
pub trait PlatformHost: Send + Sync + 'static {
    /// `false` when the service refused, as while its VPN is not established.
    fn protect(&self, fd: i32) -> bool;
    fn resolve_uid(&self, protocol: i32, source: &str, target: &str) -> i32;
    fn resolve_package(&self, uid: i32) -> String;
}

type SdkSource = Box<dyn Fn() -> i32 + Send + Sync>;
type ProcfsLookup = fn(Network, SocketAddr) -> Option<u32>;

pub struct AndroidPlatform<C> {
    host: ArcSwapOption<C>,
    sdk_version: OnceLock<SdkSource>,
    pressure: FdPressure,
    procfs: ProcfsLookup,
}

impl<C: PlatformHost> Default for AndroidPlatform<C> {
    fn default() -> Self {
        Self::new()
    }
}

impl<C: PlatformHost> AndroidPlatform<C> {
    pub fn new() -> Self {
        Self::with_procfs(procfs_uid)
    }

    fn with_procfs(procfs: ProcfsLookup) -> Self {
        AndroidPlatform {
            host: ArcSwapOption::empty(),
            sdk_version: OnceLock::new(),
            pressure: FdPressure::new(),
            procfs,
        }
    }

    /// The engine owns the SDK level `core.init` reports, and is built after the platform.
    pub fn bind_sdk_version(&self, source: impl Fn() -> i32 + Send + Sync + 'static) {
        let _ = self.sdk_version.set(Box::new(source));
    }

    pub fn set_host(&self, host: Option<Arc<C>>) {
        self.host.store(host);
    }

    /// Upstream's own tests ask this; nothing in the exported ABI does.
    #[allow(dead_code, reason = "kept so this file stays a drop-in of `bins/android/src/platform.rs`")]
    pub fn has_host(&self) -> bool {
        self.host.load().is_some()
    }

    fn sdk_version(&self) -> i32 {
        self.sdk_version.get().map_or(0, |source| source())
    }
}

#[async_trait]
impl<C: PlatformHost> Platform for AndroidPlatform<C> {
    fn protect(&self, socket: RawSocket) -> Protection {
        let protected = self
            .host
            .load_full()
            .is_some_and(|host| i32::try_from(socket.0).is_ok_and(|fd| host.protect(fd)));
        if protected {
            Protection::Protected
        } else {
            Protection::Deferred
        }
    }

    async fn find_owner(&self, flow: &FlowKey) -> Option<ProcessInfo> {
        let host = self.host.load_full()?;
        let flow = *flow;
        let procfs = (self.sdk_version() < PROCFS_FROM_SDK).then_some(self.procfs);
        let lookup = tokio::task::spawn_blocking(move || resolve_owner(&*host, procfs, &flow));
        match lookup.await {
            Ok(owner) => owner,
            Err(err) => {
                tracing::warn!("process lookup task failed: {err}");
                None
            }
        }
    }

    fn default_interface(&self) -> Option<InterfaceInfo> {
        None
    }

    fn system_dns(&self) -> Option<Vec<SocketAddr>> {
        Some(Vec::new())
    }

    fn fd_pressure(&self) -> bool {
        self.pressure.should_block()
    }
}

fn resolve_owner<C: PlatformHost>(
    host: &C,
    procfs: Option<ProcfsLookup>,
    flow: &FlowKey,
) -> Option<ProcessInfo> {
    let uid = match procfs {
        Some(lookup) => lookup(flow.network, flow.src).map_or(-1, |uid| uid as i32),
        None => host.resolve_uid(
            protocol_of(flow.network),
            &flow.src.to_string(),
            &flow.dst.to_string(),
        ),
    };
    let unsigned = u32::try_from(uid).ok()?;
    Some(ProcessInfo {
        uid: Some(unsigned),
        name: host.resolve_package(uid),
        path: String::new(),
    })
}

fn protocol_of(network: Network) -> i32 {
    match network {
        Network::Tcp => IPPROTO_TCP,
        Network::Udp => IPPROTO_UDP,
    }
}

fn procfs_uid(network: Network, src: SocketAddr) -> Option<u32> {
    procnet::lookup(network, src).map(|entry| entry.uid)
}
