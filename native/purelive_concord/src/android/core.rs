use std::sync::Arc;

use concord_embed::{EmbedOptions, ThreadHook};
use concord_engine::HostProfile;

use crate::android::platform::{AndroidPlatform, PlatformHost};

const CAPABILITIES: &[&str] = &["tun.inherited", "host.protect", "host.resolveUid"];

/// Everything one `libconcord.so` holds: the embedded core, and the platform through which it
/// asks the `VpnService`.
pub struct Core<C: PlatformHost> {
    embedded: concord_embed::Core,
    platform: Arc<AndroidPlatform<C>>,
}

impl<C: PlatformHost> Core<C> {
    /// `on_thread_start` runs on every runtime thread, so the JVM attachment happens once per thread.
    pub fn new(on_thread_start: Option<ThreadHook>) -> std::io::Result<Self> {
        let options = EmbedOptions {
            host: HostProfile::android(),
            capabilities: CAPABILITIES,
            workers: None,
        };
        let (embedded, platform) = concord_embed::Core::new(
            options,
            on_thread_start,
            AndroidPlatform::<C>::new,
            |platform, engine| {
                let weak = Arc::downgrade(engine);
                platform.bind_sdk_version(move || {
                    weak.upgrade().map_or(0, |engine| engine.sdk_version())
                });
            },
        )?;
        Ok(Core { embedded, platform })
    }

    /// The `VpnService` side that answers `protect` and the owner lookups, or none once it is gone.
    pub fn set_platform_host(&self, host: Option<Arc<C>>) {
        self.platform.set_host(host);
    }
}

impl<C: PlatformHost> AsRef<concord_embed::Core> for Core<C> {
    fn as_ref(&self) -> &concord_embed::Core {
        &self.embedded
    }
}
