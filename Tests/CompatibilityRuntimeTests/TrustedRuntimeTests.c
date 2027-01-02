// Isolated fault-injection test of the actual C verifier and launcher sources.
// Compile this translation unit alone with the Core include directory and
// Security/CoreFoundation frameworks. Pass a verified runtime directory and
// an empty, exclusively owned test-home directory. No production test hook is
// introduced; all injected calls exist only in this executable.
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static int reject_permission, reject_allocation, rejected_fd = -1;
static char created_snapshot[PATH_MAX];

static int test_fchmod(int fd, mode_t mode) {
    if (reject_permission) { rejected_fd = fd; errno = EIO; return -1; }
    return fchmod(fd, mode);
}

static void *test_calloc(size_t count, size_t size) {
    if (reject_allocation) { errno = ENOMEM; return NULL; }
    return calloc(count, size);
}

static char *test_mkdtemp(char *path) {
    char *result = mkdtemp(path);
    if (result) snprintf(created_snapshot, sizeof created_snapshot, "%s", result);
    return result;
}

#define NFP_G0_TEST_AUTH_ROOT 1
#define fchmod test_fchmod
#define calloc test_calloc
#define mkdtemp test_mkdtemp
#include "../../Sources/NextFramePlayerCompatibilityCore/TrustedRuntime.c"
#undef mkdtemp
#undef calloc
#undef fchmod

#define main launcher_main
#include "../../CompatibilityRuntime/trusted-launcher.c"
#undef main

static void expect_removed(const char *path) {
    assert(path[0] && access(path, F_OK) == -1 && errno == ENOENT);
}

int main(int argc, char **argv) {
    assert(argc == 3 && nfp_trusted_test_set_auth_root(argv[2]) == 0);
    char error[512];

    reject_permission = 1;
    assert(nfp_trusted_open(argv[1], error, sizeof error) == NULL);
    reject_permission = 0;
    assert(!strcmp(error, "SNAPSHOT_CLOSE"));
    assert(rejected_fd >= 0 && fcntl(rejected_fd, F_GETFD) == -1 && errno == EBADF);
    expect_removed(created_snapshot);
    puts("PASS permission failure closes descriptor and removes owned snapshot");

    reject_allocation = 1;
    assert(nfp_trusted_open(argv[1], error, sizeof error) == NULL);
    reject_allocation = 0;
    assert(!strcmp(error, "ALLOCATION"));
    expect_removed(created_snapshot);
    puts("PASS allocation failure removes fully materialized owned snapshot");

    NFPTrustedRuntime *runtime = nfp_trusted_open(argv[1], error, sizeof error);
    if (!runtime) fprintf(stderr, "Runtime verification failed: %s\n", error);
    assert(runtime);
    char retained[PATH_MAX];
    snprintf(retained, sizeof retained, "%s", nfp_trusted_snapshot(runtime));
    nfp_trusted_retain(runtime);
    nfp_trusted_close(runtime);
    assert(access(retained, F_OK) == 0);
    nfp_trusted_close(runtime);
    expect_removed(retained);
    puts("PASS retained runtime releases snapshot only after last owner closes");

    char output[128];
    char *list[] = { "trusted-runtime-tests", "--list-replacements", NULL };
    assert(nfp_trusted_list_replacements(output, sizeof output) == 0 && output[0] == 0);
    assert(launcher_main(2, list) == 0);

    assert(ensure_auth_dir() == 0);
    char record[PATH_MAX];
    assert(auth_record_path(record, sizeof record) == 0);
    int fd = open(record, O_WRONLY | O_CREAT | O_EXCL, 0600);
    assert(fd >= 0);
    assert(dprintf(fd, "%s\n%s\t%s\t%s\t%s\tdate\t%u\ttest-only\n", AUTH_HEADER,
                   NFP_TRUSTED_MANIFEST_SHA256, "test-component", NFP_TRUSTED_MANIFEST_SHA256,
                   "/private/tmp/test-only-file", (unsigned)getuid()) > 0);
    assert(close(fd) == 0);
    char tooSmall[1];
    assert(nfp_trusted_list_replacements(tooSmall, sizeof tooSmall) == -1 && tooSmall[0] == 0);
    char full[1024];
    assert(nfp_trusted_list_replacements(full, sizeof full) == 0 && strstr(full, "test-component"));
    assert(launcher_main(2, list) == 0);

    fd = open(record, O_WRONLY | O_TRUNC);
    assert(fd >= 0 && dprintf(fd, "malformed test record\n") > 0 && close(fd) == 0);
    assert(nfp_trusted_list_replacements(full, sizeof full) == -1 && full[0] == 0);
    assert(launcher_main(2, list) == 14);
    puts("PASS replacement list distinguishes empty, valid, truncated and malformed records");
    return 0;
}
