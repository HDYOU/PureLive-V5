#ifndef PURELIVE_CONCORD_H
#define PURELIVE_CONCORD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The Concord core as one library. Bump only together with a change to any signature here. */
#define PL_CONCORD_ABI_VERSION 1u

/* Messages are whole JSON-RPC 2.0 documents as byte slices, one per call, as Concord's
 * schema/api.json describes (maxMessage 64 MiB). Sessions are 64-bit handles: 0 means "none".
 * Signed results are 0 on failure and non-zero on success unless stated otherwise. */

typedef void (*PlConcordThreadStart)(void* context);
typedef bool (*PlConcordProtect)(void* context, int32_t fd);
typedef int32_t (*PlConcordResolveUid)(void* context, int32_t protocol, const char* source,
    const char* target);
typedef size_t (*PlConcordResolvePackage)(void* context, int32_t uid, uint8_t* buffer,
    size_t capacity);
typedef void (*PlConcordRelease)(void* context);

/* The VpnService side as C callbacks, each called with context from any core thread. A string
 * argument is a NUL-terminated host:port. Pass a NULL host to clear it. */
typedef struct PlConcordPlatformHost {
    void* context;
    PlConcordProtect protect;
    PlConcordResolveUid resolve_uid;
    PlConcordResolvePackage resolve_package;
    PlConcordRelease release;
} PlConcordPlatformHost;

uint32_t pl_concord_abi_version(void);

/* Starts the core once per process; later calls only report whether it runs. on_thread_start, when
 * set, runs with context on every runtime thread before that thread does any work - the JVM host
 * attaches there. Returns 0 when the core runs, -1 when it could not start. */
int32_t pl_concord_start(PlConcordThreadStart on_thread_start, void* context);

/* Makes host the one the core asks for protect() and connection owners; the struct is copied.
 * Returns 0, or -1 when the core is not running. */
int32_t pl_concord_set_platform_host(const PlConcordPlatformHost* host);

/* Dart_InitializeApiDL: call once with NativeApi.initializeApiDLData before pl_concord_open.
 * Returns 0 on success, -1 when the Dart API is not the one this library was built for. */
int32_t pl_concord_init_dart_api(const void* data);

/* Opens a session whose messages are posted to the Dart port `port`. Returns the session, or 0
 * when the core is not up or the Dart API was not initialised. */
uint64_t pl_concord_open(int64_t port);

/* Copies one message onto a session: 1 when queued, 0 when the session does not exist. A message
 * above the core's limit is answered with a payload_too_large error and the session goes on. */
int32_t pl_concord_send(uint64_t session, const uint8_t* data, size_t len);

/* Ends a session. The release callback runs once the core lets go of it. */
void pl_concord_close(uint64_t session);

/* Hands a descriptor to the core, which closes it. The returned handle is what tun.start names as
 * {"kind":"inherited","handle":...}; 0 means the core is not up, and the descriptor is closed. */
uint64_t pl_concord_adopt_fd(int32_t fd);

#ifdef __cplusplus
}
#endif
#endif
