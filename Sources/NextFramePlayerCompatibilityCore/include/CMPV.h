#ifndef CMPV_H
#define CMPV_H
#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>

typedef struct NFPTrustedRuntime NFPTrustedRuntime;
typedef struct NFPMPV NFPMPV;
typedef struct NFPUnified NFPUnified;

/* Trusted runtime: verifies the pinned manifest, code signatures and any
 * explicitly user-authorized LGPL library replacement, then materializes a
 * private read-only snapshot. All processes and dylibs for a session load
 * from that snapshot, closing the verify-to-load replacement race. */
NFPTrustedRuntime *nfp_trusted_open(const char *root, char *error, size_t errorCap);
void nfp_trusted_retain(NFPTrustedRuntime *runtime);
void nfp_trusted_close(NFPTrustedRuntime *runtime);
const char *nfp_trusted_snapshot(const NFPTrustedRuntime *runtime);
const char *nfp_trusted_path(const NFPTrustedRuntime *runtime, const char *relative);

/* Explicit, traceable user authorization for replacing one LGPL runtime
 * library. Writes a per-user record (0600) outside the signed app bundle.
 * Returns 0 on success, negative on rejection with reason in error. */
int nfp_trusted_authorize_replacement(const char *root, const char *component,
                                      const char *replacement, const char *reason,
                                      char *error, size_t errorCap);
int nfp_trusted_revoke_replacement(const char *root, const char *component,
                                   char *error, size_t errorCap);
/* Lists active authorization records (manifest id, component, digest, path). */
int nfp_trusted_list_replacements(char *out, size_t cap);

#ifdef NFP_G0_TEST_AUTH_ROOT
/* Test-only build (compiled with -DNFP_G0_TEST_AUTH_ROOT): bind all
 * authorization reads/writes to an explicit per-run home directory. Declared
 * only for test builds; the production runtime exports no such setter. */
int nfp_trusted_test_set_auth_root(const char *homeDirectory);
int nfp_trusted_test_auth_root_configured(void);
#endif

/* libmpv client/render API through a verified snapshot. */
NFPMPV *nfp_mpv_create_trusted(NFPTrustedRuntime *runtime, const char *audio_output,
                               const char *audio_device, const char *hardware,
                               const char *aid, double audio_delay, int width, int height);
/* Direct-path variant used only by the isolated seek-worker executable, which
 * itself is launched from a verified snapshot by the coordinator. */
NFPMPV *nfp_mpv_create(const char *library, const char *audio_output, const char *audio_device,
                       const char *hardware, const char *aid, double audio_delay,
                       int width, int height);
/* Isolated seek worker: keep the native demux timestamps, without rebasing. */
NFPMPV *nfp_mpv_create_absolute_seek(const char *library, int width, int height);
int nfp_mpv_command(NFPMPV *, const char *, const char *, const char *);
int nfp_mpv_resize(NFPMPV *, int width, int height);
int nfp_mpv_pump(NFPMPV *, int *restart, int *ended);
int nfp_mpv_pump_scheduled(NFPMPV *, int *restart, int *ended, uint64_t *target);
int nfp_mpv_number(NFPMPV *, const char *, double *);
int nfp_mpv_string(NFPMPV *, const char *, char *, size_t);
const uint8_t *nfp_mpv_pixels(NFPMPV *);
void nfp_mpv_destroy(NFPMPV *);

NFPUnified *nfp_unified_create_trusted(NFPTrustedRuntime *runtime, void *view,
                                       const char *path, double absoluteStart, int track,
                                       const char *uid, double audioOffset,
                                       double videoOffset, int mute, int requireHardware);
int nfp_unified_poll(NFPUnified *, double *sourceTime, uint64_t *presented,
                     uint64_t *hardware, uint64_t *dropped);
double nfp_unified_destroy(NFPUnified *);
int nfp_unified_seek(NFPUnified *, double target);
int nfp_unified_generation(NFPUnified *);
/* Read-only diagnostics for tests and telemetry; not a fault-injection hook. */
int nfp_unified_worker_pids(NFPUnified *, int *audioPid, int *videoPid);
int nfp_unified_diagnostics(NFPUnified *, char *out, size_t cap);
#endif
