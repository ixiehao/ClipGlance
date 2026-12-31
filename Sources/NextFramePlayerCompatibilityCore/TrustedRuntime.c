// Trusted runtime verification, signature policy, user-authorized LGPL
// replacement records, and private read-only snapshot materialization.
// Engineering control, not a legal conclusion.
#include "CMPV.h"
#include <CommonCrypto/CommonDigest.h>
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach-o/loader.h>
#include <mach-o/fat.h>
#include <mach-o/fat.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/dirent.h>
#include <sys/file.h>
#include <sys/xattr.h>
#include <limits.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <pwd.h>
#include <time.h>
#include <ctype.h>
#include "TrustedManifestID.h"

#define NFP_TEAM_ID "CJ9HJASUCB"
#define MAX_MANIFEST_ENTRIES 128
#define AUTH_HEADER "NFP-G0-REPLACEMENT-RECORD-v1"

typedef struct { char path[256]; char hash[65]; int code; } ManifestFile;
typedef struct { char path[256]; char target[256]; } ManifestLink;
typedef struct {
    ManifestFile files[MAX_MANIFEST_ENTRIES];
    ManifestLink links[MAX_MANIFEST_ENTRIES];
    int fileCount, linkCount;
} Manifest;

struct NFPTrustedRuntime {
    char root[PATH_MAX];
    char snapshot[PATH_MAX];
    Manifest manifest;
};

static void set_error(char *error, size_t cap, const char *message) {
    if (error && cap) snprintf(error, cap, "%s", message);
}

static int hex_equal(const char *a, const char *b) {
    return a && b && strlen(a) == 64 && strcasecmp(a, b) == 0;
}

static int hash_fd(int fd, char hex[65]) {
    if (lseek(fd, 0, SEEK_SET) < 0) return -1;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    unsigned char data[65536], digest[CC_SHA256_DIGEST_LENGTH];
    ssize_t n;
    off_t total = 0;
    while ((n = read(fd, data, sizeof data)) > 0) {
        CC_SHA256_Update(&ctx, data, (CC_LONG)n);
        total += n;
    }
    if (n < 0) return -1;
    CC_SHA256_Final(digest, &ctx);
    for (size_t i = 0; i < sizeof digest; i++) snprintf(hex + i * 2, 3, "%02x", digest[i]);
    hex[64] = 0;
    (void)total;
    return 0;
}

static int hash_path_at(int parent, const char *leaf, char hex[65]) {
    int fd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return -1;
    int rc = hash_fd(fd, hex);
    close(fd);
    return rc;
}

/* Opens the parent directory of a relative path without following symlinks,
 * rejecting ".", "..", empty components and group/other-writable dirs. */
static int open_parent(int rootfd, const char *relative, char leaf[NAME_MAX + 1]) {
    if (!relative || relative[0] == '/' || relative[0] == 0) return -1;
    char copy[PATH_MAX];
    if (strlen(relative) >= sizeof copy) return -1;
    strcpy(copy, relative);
    int dir = dup(rootfd);
    if (dir < 0) return -1;
    char *save = NULL;
    char *part = strtok_r(copy, "/", &save);
    if (!part) { close(dir); return -1; }
    for (;;) {
        char *next = strtok_r(NULL, "/", &save);
        if (!strcmp(part, ".") || !strcmp(part, "..") || strlen(part) > NAME_MAX) { close(dir); return -1; }
        if (!next) { strcpy(leaf, part); return dir; }
        int child = openat(dir, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        close(dir);
        if (child < 0) return -1;
        struct stat st;
        if (fstat(child, &st) || !S_ISDIR(st.st_mode) || (st.st_mode & 0022) || (st.st_uid != 0 && st.st_uid != getuid())) {
            close(child); return -1;
        }
        dir = child; part = next;
    }
}

static int verify_code_signature(const char *path, int require_team) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
    if (!url) return -1;
    SecStaticCodeRef code = NULL;
    OSStatus status = SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code);
    CFRelease(url);
    if (status != errSecSuccess || !code) return -1;
    SecRequirementRef requirement = NULL;
    if (require_team) {
        status = SecRequirementCreateWithString(
            CFSTR("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"CJ9HJASUCB\""),
            kSecCSDefaultFlags, &requirement);
        if (status != errSecSuccess || !requirement) { CFRelease(code); return -1; }
    }
    status = SecStaticCodeCheckValidity(code, kSecCSDefaultFlags, requirement);
    if (requirement) CFRelease(requirement);
    CFRelease(code);
    return status == errSecSuccess ? 0 : -1;
}

static int is_macho_dylib_path(const char *path) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return 0;
    uint32_t magic = 0;
    struct mach_header_64 header;
    ssize_t got = pread(fd, &magic, sizeof magic, 0);
    int ok = 0;
    if (got == sizeof magic) {
        if (magic == MH_MAGIC_64) {
            if (pread(fd, &header, sizeof header, 0) == (ssize_t)sizeof header)
                ok = header.filetype == MH_DYLIB;
        } else if (magic == MH_MAGIC) {
            struct mach_header h32;
            if (pread(fd, &h32, sizeof h32, 0) == (ssize_t)sizeof h32)
                ok = h32.filetype == MH_DYLIB;
        } else if (magic == FAT_MAGIC || magic == FAT_CIGAM) {
            ok = 1;
        }
    }
    close(fd);
    return ok;
}

static int read_manifest_file(int rootfd, char **bufferOut, size_t *sizeOut) {
    char leaf[NAME_MAX + 1];
    int parent = open_parent(rootfd, "bin/trusted-manifest.txt", leaf);
    if (parent < 0) return -1;
    int fd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW);
    close(parent);
    if (fd < 0) return -1;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || (st.st_mode & 0022) || st.st_size > 1024 * 1024) { close(fd); return -1; }
    char *buffer = malloc((size_t)st.st_size + 1);
    if (!buffer) { close(fd); return -1; }
    ssize_t n = read(fd, buffer, (size_t)st.st_size);
    close(fd);
    if (n != (ssize_t)st.st_size) { free(buffer); return -1; }
    buffer[n] = 0;
    *bufferOut = buffer; *sizeOut = (size_t)n;
    return 0;
}

static int parse_manifest(int rootfd, Manifest *manifest, char *error, size_t errorCap) {
    memset(manifest, 0, sizeof *manifest);
    char *text = NULL; size_t length = 0;
    if (read_manifest_file(rootfd, &text, &length)) { set_error(error, errorCap, "REJECT_MANIFEST:unreadable"); return -1; }
    char *save = NULL;
    char *line = strtok_r(text, "\n", &save);
    while (line) {
        char *fields[4] = {0};
        int count = 0;
        char *p = line;
        while (count < 4) {
            fields[count++] = p;
            char *tab = strchr(p, '\t');
            if (!tab) break;
            *tab = 0; p = tab + 1;
        }
        if (count == 4 && !strcmp(fields[0], "FILE")) {
            if (manifest->fileCount >= MAX_MANIFEST_ENTRIES) { free(text); set_error(error, errorCap, "REJECT_MANIFEST:too_many"); return -1; }
            ManifestFile *f = &manifest->files[manifest->fileCount];
            snprintf(f->path, sizeof f->path, "%s", fields[1]);
            snprintf(f->hash, sizeof f->hash, "%s", fields[2]);
            int isCode = !strcmp(fields[3], "code");
            int isData = !strcmp(fields[3], "data");
            if ((!isCode && !isData) || strlen(f->hash) != 64 || f->path[0] == '/') {
                free(text); set_error(error, errorCap, "REJECT_MANIFEST:malformed"); return -1;
            }
            f->code = isCode;
            manifest->fileCount++;
        } else if (count == 3 && !strcmp(fields[0], "LINK")) {
            if (manifest->linkCount >= MAX_MANIFEST_ENTRIES) { free(text); set_error(error, errorCap, "REJECT_MANIFEST:too_many"); return -1; }
            ManifestLink *l = &manifest->links[manifest->linkCount];
            snprintf(l->path, sizeof l->path, "%s", fields[1]);
            snprintf(l->target, sizeof l->target, "%s", fields[2]);
            if (l->path[0] == '/' || strchr(l->target, '/') || !strcmp(l->target, ".") || !strcmp(l->target, "..")) {
                free(text); set_error(error, errorCap, "REJECT_MANIFEST:malformed_link"); return -1;
            }
            manifest->linkCount++;
        } else {
            free(text); set_error(error, errorCap, "REJECT_MANIFEST:malformed"); return -1;
        }
        line = strtok_r(NULL, "\n", &save);
    }
    free(text);
    if (!manifest->fileCount) { set_error(error, errorCap, "REJECT_MANIFEST:empty"); return -1; }
    for (int i = 0; i < manifest->fileCount; i++)
        for (int j = i + 1; j < manifest->fileCount; j++)
            if (!strcmp(manifest->files[i].path, manifest->files[j].path)) {
                set_error(error, errorCap, "REJECT_MANIFEST:duplicate"); return -1;
            }
    return 0;
}

static int find_file(const Manifest *manifest, const char *path) {
    for (int i = 0; i < manifest->fileCount; i++)
        if (!strcmp(manifest->files[i].path, path)) return i;
    return -1;
}

/* Authorization record: one tab-separated line per replaced component in
 * ~/Library/Application Support/NextFramePlayer/G0Runtime/authorization.txt
 * (resolved from the passwd database, not from environment HOME). */
#ifdef NFP_G0_TEST_AUTH_ROOT
/* Test-only build: the authorization root is an explicit per-run directory
 * set through nfp_trusted_test_set_auth_root(). Without it, every auth
 * operation fails closed. The production build (macro undefined) never
 * compiles this branch and always resolves the root from the passwd database. */
static char g_test_auth_home[PATH_MAX];
static int g_test_auth_home_set = 0;
int nfp_trusted_test_set_auth_root(const char *home) {
    if (!home || home[0] != '/' || strlen(home) >= PATH_MAX) return -1;
    char canon[PATH_MAX];
    if (!realpath(home, canon)) return -1;
    struct stat st;
    if (stat(canon, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0022)) return -1;
    if (strlen(canon) >= sizeof g_test_auth_home) return -1;
    strcpy(g_test_auth_home, canon);
    g_test_auth_home_set = 1;
    return 0;
}
int nfp_trusted_test_auth_root_configured(void) { return g_test_auth_home_set; }
static int auth_home(char *out, size_t cap) {
    if (!g_test_auth_home_set) return -1;
    int n = snprintf(out, cap, "%s", g_test_auth_home);
    return (n < 0 || (size_t)n >= cap) ? -1 : 0;
}
#else
static int auth_home(char *out, size_t cap) {
    struct passwd *pw = getpwuid(getuid());
    if (!pw || !pw->pw_dir || !pw->pw_dir[0]) return -1;
    int n = snprintf(out, cap, "%s", pw->pw_dir);
    return (n < 0 || (size_t)n >= cap) ? -1 : 0;
}
#endif

/* Interruption-test phase synchronization (TEST BUILD ONLY).
 *
 * Compiled only when BOTH macros are defined: -DNFP_G0_TEST_AUTH_ROOT and
 * -DNFP_G0_TEST_AUTH_STAGE. The production build defines neither, so none of
 * this code reaches the candidate. When NFP_G0_TEST_STAGE_SYNC_DIR names an
 * existing directory, the call writes <dir>/stage.<pid>.<phase> once and then
 * blocks reading from the FIFO <dir>/stage-gate until the test parent either
 * kills this process (SIGKILL) or releases it with a byte. The synchronization
 * point is inside write_auth_records(); the production and test builds share
 * every line of the authorization/staging logic around it. When the variable
 * is unset the call is a no-op, so a test binary without the environment
 * behaves exactly like the production code path. */
#if defined(NFP_G0_TEST_AUTH_STAGE) && defined(NFP_G0_TEST_AUTH_ROOT)
static void nfp_test_stage_sync(const char *phase) {
    const char *dir = getenv("NFP_G0_TEST_STAGE_SYNC_DIR");
    if (!dir || dir[0] != '/') return;
    char path[PATH_MAX];
    int n = snprintf(path, sizeof path, "%s/stage.%ld.%s", dir, (long)getpid(), phase);
    if (n <= 0 || (size_t)n >= sizeof path) return;
    int fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) return;
    ssize_t ignored = write(fd, phase, strlen(phase));
    (void)ignored;
    close(fd);
    n = snprintf(path, sizeof path, "%s/stage-gate", dir);
    if (n <= 0 || (size_t)n >= sizeof path) return;
    int gate = open(path, O_RDONLY);
    if (gate < 0) return;
    char c;
    while (read(gate, &c, 1) < 0 && errno == EINTR) {}
    close(gate);
}
#endif

/* Authorization record: one tab-separated line per replaced component in
 * <auth home>/Library/Application Support/NextFramePlayer/G0Runtime/authorization.txt
 * (production: resolved from the passwd database, not environment HOME). */
static int auth_record_path(char *out, size_t cap) {
    char home[PATH_MAX];
    if (auth_home(home, sizeof home)) return -1;
    int n = snprintf(out, cap, "%s/Library/Application Support/NextFramePlayer/G0Runtime/authorization.txt", home);
    return (n < 0 || (size_t)n >= cap) ? -1 : 0;
}

static int auth_dir_path(char *out, size_t cap) {
    char home[PATH_MAX];
    if (auth_home(home, sizeof home)) return -1;
    int n = snprintf(out, cap, "%s/Library/Application Support/NextFramePlayer/G0Runtime", home);
    return (n < 0 || (size_t)n >= cap) ? -1 : 0;
}

static int ensure_auth_dir(void) {
    char path[PATH_MAX];
    if (auth_dir_path(path, sizeof path)) return -1;
    /* Create <home>/Library/Application Support/NextFramePlayer/G0Runtime with
     * O_NOFOLLOW checks on each final component. */
    char components[4][64] = {"Library", "Application Support", "NextFramePlayer", "G0Runtime"};
    char base[PATH_MAX];
    if (auth_home(base, sizeof base)) return -1;
    int dirfd = open(base, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (dirfd < 0) return -1;
    for (int i = 0; i < 4; i++) {
        int next = openat(dirfd, components[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (next < 0 && errno == ENOENT) {
            if (mkdirat(dirfd, components[i], 0700) && errno != EEXIST) { close(dirfd); return -1; }
            next = openat(dirfd, components[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        }
        close(dirfd);
        if (next < 0) return -1;
        struct stat st;
        if (fstat(next, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0022)) { close(next); return -1; }
        dirfd = next;
    }
    close(dirfd);
    return 0;
}

typedef struct {
    char manifest[65], component[256], hash[65], path[PATH_MAX], when[64], reason[256];
    uid_t uid;
    int valid;
} AuthLine;

static int parse_auth_line(const char *line, AuthLine *out) {
    memset(out, 0, sizeof *out);
    if (!strcmp(line, AUTH_HEADER)) return -1;
    char copy[2048];
    snprintf(copy, sizeof copy, "%s", line);
    char *fields[7] = {0};
    int count = 0; char *p = copy;
    while (count < 7) {
        fields[count++] = p;
        char *tab = strchr(p, '\t');
        if (!tab) { count = (count == 7) ? 7 : 0; break; }
        *tab = 0; p = tab + 1;
    }
    if (count != 7) return -1;
    snprintf(out->manifest, sizeof out->manifest, "%s", fields[0]);
    snprintf(out->component, sizeof out->component, "%s", fields[1]);
    snprintf(out->hash, sizeof out->hash, "%s", fields[2]);
    snprintf(out->path, sizeof out->path, "%s", fields[3]);
    snprintf(out->when, sizeof out->when, "%s", fields[4]);
    out->uid = (uid_t)strtoul(fields[5], NULL, 10);
    snprintf(out->reason, sizeof out->reason, "%s", fields[6]);
    out->valid = strlen(out->manifest) == 64 && strlen(out->hash) == 64 && out->path[0] == '/';
    return out->valid ? 0 : -1;
}

static int load_auth_records(AuthLine *lines, int max, int *countOut, int *fileFound) {
    *countOut = 0; *fileFound = 0;
    char path[PATH_MAX];
    if (auth_record_path(path, sizeof path)) return -1;
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return errno == ENOENT ? 0 : -1;
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0077)) { close(fd); return -1; }
    *fileFound = 1;
    FILE *f = fdopen(fd, "r");
    if (!f) { close(fd); return -1; }
    char line[3072];
    while (fgets(line, sizeof line, f)) {
        size_t n = strlen(line);
        while (n && (line[n-1] == '\n' || line[n-1] == '\r')) line[--n] = 0;
        if (!n) continue;
        if (!strcmp(line, AUTH_HEADER)) continue;
        AuthLine parsed;
        if (parse_auth_line(line, &parsed)) { fclose(f); return -1; }
        if (*countOut < max) lines[(*countOut)++] = parsed;
    }
    fclose(f);
    return 0;
}

static int find_authorization(const char *component, AuthLine *out) {
    AuthLine lines[32]; int count = 0, found = 0;
    if (load_auth_records(lines, 32, &count, &found)) return -2;
    for (int i = 0; i < count; i++) {
        if (!lines[i].valid) continue;
        if (!strcmp(lines[i].manifest, NFP_TRUSTED_MANIFEST_SHA256) && !strcmp(lines[i].component, component)) {
            *out = lines[i];
            return 0;
        }
    }
    return 1; /* absent */
}

/* Authorization staging: temporary record files are created only inside a
 * private per-program staging directory <auth dir>/.nfp-auth-staging
 * (mode 0700, owner-checked, never followed through symlinks). The auth
 * directory itself is never enumerated or swept: unrelated files, other
 * tasks' temporary objects and near-name sentinels placed in it are left
 * untouched by every auth operation.
 *
 * Ownership rule (R-I01-N1): a staging entry may be unlinked ONLY while the
 * current operation still holds an open descriptor to the exact inode it
 * created with openat(O_CREAT|O_EXCL) and the directory entry still resolves
 * to that inode (same dev/ino, single-link regular 0600 file). The held
 * descriptor pins the inode, so the comparison cannot be satisfied by a
 * recycled inode. Nothing else in staging is ever unlinked or modified by
 * authorization code. A name, same uid, permissions, link count, size,
 * location, content or the creation-marker extended attribute are NOT
 * ownership proof: cp -p / ditto / mv of authorization.txt reproduces all of
 * them. Residue from an interrupted or failed earlier operation cannot be
 * proven ours from filesystem metadata alone, so it is preserved and
 * reported as pending (NFP_AUTH_STAGING_PRESERVED / NFP_AUTH_STAGING_PENDING).
 * The marker attribute is kept only to help screening/diagnostics. Staging is
 * never a read path (authorization.txt alone is read), so preserved residue
 * is inert. */
#define AUTH_STAGING_DIRNAME ".nfp-auth-staging"
#define AUTH_STAGING_XATTR "com.ixiehao.nextframeplayer.auth-staging"
#define AUTH_STAGING_MARKER "NFP-G0-AUTH-STAGING-v1\n" NFP_TRUSTED_MANIFEST_SHA256

static void auth_staging_preserve(const char *name, const char *reason) {
    fprintf(stderr, "NFP_AUTH_STAGING_PRESERVED name=%s reason=%s\n", name, reason);
}

/* Opens the private staging directory beneath an already opened, verified
 * auth directory fd. Returns fd >= 0, -2 when absent and create == 0, or -1
 * for an unsafe/non-directory/foreign entry (never followed). */
static int open_auth_staging(int authDirFd, int create) {
    int fd = openat(authDirFd, AUTH_STAGING_DIRNAME, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0 && errno == ENOENT && create) {
        if (mkdirat(authDirFd, AUTH_STAGING_DIRNAME, 0700) && errno != EEXIST) return -1;
        fd = openat(authDirFd, AUTH_STAGING_DIRNAME, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    }
    if (fd < 0) {
        /* Only a truly absent directory is "no staging"; a non-directory or
         * symlink occupying the name is unsafe and reported/preserved. */
        if (!create && errno == ENOENT) return -2;
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0077)) {
        close(fd); return -1;
    }
    return fd;
}

/* Read-only inspection of the private staging directory. It never unlinks,
 * renames, truncates, chmods or writes any entry: entries cannot be proven to
 * belong to the current operation from directory metadata, so every one of
 * them is preserved and logged for the operator. Called with the auth
 * directory lock held. */
static int inspect_auth_staging(int authDirFd) {
    int stageFd = open_auth_staging(authDirFd, 0);
    if (stageFd == -2) return 0; /* no staging directory: nothing to report */
    if (stageFd < 0) {
        auth_staging_preserve(AUTH_STAGING_DIRNAME, "unsafe_staging_entry");
        return 0;
    }
    DIR *d = fdopendir(dup(stageFd));
    if (!d) { close(stageFd); return 0; }
    unsigned entries = 0, markedResidue = 0;
    struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        entries++;
        char name[NAME_MAX + 1];
        snprintf(name, sizeof name, "%s", e->d_name);
        struct stat st;
        if (fstatat(stageFd, name, &st, AT_SYMLINK_NOFOLLOW)) { auth_staging_preserve(name, "fstat_failed"); continue; }
        if (!S_ISREG(st.st_mode)) { auth_staging_preserve(name, "not_regular"); continue; }
        if (st.st_uid != getuid()) { auth_staging_preserve(name, "wrong_owner"); continue; }
        if ((st.st_mode & 0777) != 0600) { auth_staging_preserve(name, "wrong_mode"); continue; }
        if (st.st_nlink != 1) { auth_staging_preserve(name, "hardlinked"); continue; }
        if (st.st_size > 256 * 1024) { auth_staging_preserve(name, "oversize"); continue; }
        /* O_NONBLOCK: a raced FIFO/device can never stall the inspection. */
        int fd = openat(stageFd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0) { auth_staging_preserve(name, "open_failed"); continue; }
        struct stat fst;
        if (fstat(fd, &fst) || fst.st_dev != st.st_dev || fst.st_ino != st.st_ino || !S_ISREG(fst.st_mode)) {
            close(fd); auth_staging_preserve(name, "identity_changed"); continue;
        }
        char marker[256];
        ssize_t mlen = fgetxattr(fd, AUTH_STAGING_XATTR, marker, sizeof marker, 0, 0);
        close(fd);
        if (mlen != (ssize_t)strlen(AUTH_STAGING_MARKER) || memcmp(marker, AUTH_STAGING_MARKER, (size_t)mlen)) {
            auth_staging_preserve(name, "no_creation_marker"); continue;
        }
        markedResidue++;
        auth_staging_preserve(name, "unprovable_origin");
    }
    closedir(d);
    close(stageFd);
    if (entries) fprintf(stderr, "NFP_AUTH_STAGING_PENDING entries=%u marked_residue=%u\n", entries, markedResidue);
    return 0;
}

/* True only when directory entry `name` still resolves to the exact inode
 * held open by holdFd and created by this call: regular, owned by this uid,
 * 0600, single link, and same dev/ino as both the held descriptor and the
 * fstat recorded right after openat(O_CREAT|O_EXCL). */
static int own_temp_still_intact(int stageFd, const char *name, int holdFd, const struct stat *created) {
    if (holdFd < 0 || !created) return 0;
    struct stat held, cur;
    if (fstat(holdFd, &held) || !S_ISREG(held.st_mode)) return 0;
    if (held.st_dev != created->st_dev || held.st_ino != created->st_ino) return 0;
    if (fstatat(stageFd, name, &cur, AT_SYMLINK_NOFOLLOW)) return 0;
    return S_ISREG(cur.st_mode) && cur.st_uid == getuid() && (cur.st_mode & 0777) == 0600 &&
           cur.st_nlink == 1 && cur.st_dev == held.st_dev && cur.st_ino == held.st_ino;
}

/* Removes exactly the staged temp file created by the current call after a
 * failed write or rename. holdFd must be an open descriptor to the inode
 * created by this call; anything that does not resolve to that same pinned
 * inode is preserved and reported. */
static void discard_own_temp(int stageFd, const char *name, int holdFd, const struct stat *created, int haveCreated) {
    if (!haveCreated) return;
    if (!own_temp_still_intact(stageFd, name, holdFd, created)) {
        auth_staging_preserve(name, "discard_identity_mismatch");
        return;
    }
    if (unlinkat(stageFd, name, 0) == 0) fprintf(stderr, "NFP_AUTH_STAGING_DISCARDED name=%s\n", name);
    else auth_staging_preserve(name, "discard_unlink_failed");
}

/* Serializes read-modify-write of the authorization record across processes
 * sharing one authorization root. Returns 0 with *fdOut locked, 1 when the
 * auth directory does not exist yet (no records possible), -1 on error.
 * While the lock is held, the private staging directory is only inspected
 * read-only and unprovable entries are preserved/reported; nothing in
 * staging is unlinked by lock acquisition. Entries of the auth directory
 * itself are never enumerated or removed. */
static int lock_auth_dir(int *fdOut) {
    char dir[PATH_MAX];
    if (auth_dir_path(dir, sizeof dir)) return -1;
    int fd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0) return errno == ENOENT ? 1 : -1;
    struct stat st;
    if (fstat(fd, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0022)) {
        close(fd); return -1;
    }
    if (flock(fd, LOCK_EX)) { close(fd); return -1; }
    inspect_auth_staging(fd);
    *fdOut = fd;
    return 0;
}

static int write_auth_records(const AuthLine *lines, int count, char *error, size_t errorCap) {
    if (ensure_auth_dir()) { set_error(error, errorCap, "AUTH_DIRECTORY"); return -1; }
    char dir[PATH_MAX], path[PATH_MAX];
    if (auth_dir_path(dir, sizeof dir) || auth_record_path(path, sizeof path)) { set_error(error, errorCap, "AUTH_PATH"); return -1; }
    int authFd = open(dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (authFd < 0) { set_error(error, errorCap, "AUTH_DIRECTORY"); return -1; }
    struct stat dst;
    if (fstat(authFd, &dst) || !S_ISDIR(dst.st_mode) || dst.st_uid != getuid() || (dst.st_mode & 0022)) {
        close(authFd); set_error(error, errorCap, "AUTH_DIRECTORY"); return -1;
    }
    int stageFd = open_auth_staging(authFd, 1);
    if (stageFd < 0) { close(authFd); set_error(error, errorCap, "AUTH_STAGING_UNSAFE"); return -1; }
    /* Random nonce is used for unique staging names only; ownership proof is
     * the open descriptor to the O_EXCL-created inode held for the duration
     * of this operation (see own_temp_still_intact()). The xattr marker is
     * diagnostic screening metadata only and proves nothing. */
    unsigned char rnd[16];
    arc4random_buf(rnd, sizeof rnd);
    char nonce[33];
    for (size_t i = 0; i < sizeof rnd; i++) snprintf(nonce + i * 2, 3, "%02x", rnd[i]);
    char tempName[80];
    snprintf(tempName, sizeof tempName, ".authorization-write.%s.tmp", nonce);
    int fd = openat(stageFd, tempName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0600);
    if (fd < 0) { close(stageFd); close(authFd); set_error(error, errorCap, "AUTH_WRITE_OPEN"); return -1; }
    struct stat created; memset(&created, 0, sizeof created);
    int haveCreated = (fstat(fd, &created) == 0);
#if defined(NFP_G0_TEST_AUTH_ROOT) && defined(NFP_G0_TEST_AUTH_STAGE)
    nfp_test_stage_sync("p1_created_premark");
#endif
    if (!haveCreated || fchmod(fd, 0600) ||
        fsetxattr(fd, AUTH_STAGING_XATTR, AUTH_STAGING_MARKER, strlen(AUTH_STAGING_MARKER), 0, 0)) {
        discard_own_temp(stageFd, tempName, fd, &created, haveCreated);
        close(fd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_OPEN"); return -1;
    }
#if defined(NFP_G0_TEST_AUTH_ROOT) && defined(NFP_G0_TEST_AUTH_STAGE)
    nfp_test_stage_sync("p2_marked_precontent");
#endif
    /* Pin the created inode with a second descriptor: it then cannot be
     * recycled, so later dev/ino comparison is a strict identity proof. */
    int guardFd = dup(fd);
    if (guardFd < 0) {
        discard_own_temp(stageFd, tempName, fd, &created, haveCreated);
        close(fd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_OPEN"); return -1;
    }
    FILE *f = fdopen(fd, "w");
    if (!f) {
        discard_own_temp(stageFd, tempName, guardFd, &created, haveCreated);
        close(guardFd); close(fd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_FD"); return -1;
    }
    fprintf(f, "%s\n", AUTH_HEADER);
    for (int i = 0; i < count; i++)
        fprintf(f, "%s\t%s\t%s\t%s\t%s\t%u\t%s\n", lines[i].manifest, lines[i].component, lines[i].hash,
                lines[i].path, lines[i].when, (unsigned)lines[i].uid, lines[i].reason);
#if defined(NFP_G0_TEST_AUTH_ROOT) && defined(NFP_G0_TEST_AUTH_STAGE)
    nfp_test_stage_sync("p3_content_preflush");
#endif
    if (fflush(f) || fsync(fileno(f))) {
        fclose(f);
        discard_own_temp(stageFd, tempName, guardFd, &created, haveCreated);
        close(guardFd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_SYNC"); return -1;
    }
    if (fclose(f)) {
        discard_own_temp(stageFd, tempName, guardFd, &created, haveCreated);
        close(guardFd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_SYNC"); return -1;
    }
    /* Refuse to publish if the staged name no longer resolves to the inode
     * this operation created (e.g. it was moved away or replaced). */
    if (!own_temp_still_intact(stageFd, tempName, guardFd, &created)) {
        discard_own_temp(stageFd, tempName, guardFd, &created, haveCreated);
        close(guardFd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_RENAME"); return -1;
    }
#if defined(NFP_G0_TEST_AUTH_ROOT) && defined(NFP_G0_TEST_AUTH_STAGE)
    nfp_test_stage_sync("p4_synced_prerename");
#endif
    if (renameat(stageFd, tempName, authFd, "authorization.txt")) {
        discard_own_temp(stageFd, tempName, guardFd, &created, haveCreated);
        close(guardFd); close(stageFd); close(authFd);
        set_error(error, errorCap, "AUTH_WRITE_RENAME"); return -1;
    }
#if defined(NFP_G0_TEST_AUTH_ROOT) && defined(NFP_G0_TEST_AUTH_STAGE)
    nfp_test_stage_sync("p5_postrename");
#endif
    close(guardFd);
    (void)fsync(authFd);
    close(stageFd); close(authFd);
    return 0;
}

static int replacement_allowed(const char *component) {
    return !strncmp(component, "runtime/lib/", 12) && !strchr(component + 12, '/');
}

int nfp_trusted_authorize_replacement(const char *root, const char *component, const char *replacement,
                                      const char *reason, char *error, size_t errorCap) {
    if (!root || !component || !replacement || !reason) { set_error(error, errorCap, "AUTH_ARGUMENT"); return -1; }
    if (!replacement_allowed(component)) { set_error(error, errorCap, "AUTH_COMPONENT_NOT_REPLACEABLE"); return -1; }
    if (strlen(reason) < 3 || strlen(reason) > 200) { set_error(error, errorCap, "AUTH_REASON_REQUIRED"); return -1; }
    for (const char *p = reason; *p; p++)
        if (*p == '\t' || *p == '\n' || *p == '\r' || !isprint((unsigned char)*p)) { set_error(error, errorCap, "AUTH_REASON_INVALID"); return -1; }
    char canonRoot[PATH_MAX];
    if (!realpath(root, canonRoot)) { set_error(error, errorCap, "AUTH_ROOT_INVALID"); return -1; }
    int rootfd = open(canonRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (rootfd < 0) { set_error(error, errorCap, "AUTH_ROOT_OPEN"); return -1; }
    Manifest manifest;
    if (parse_manifest(rootfd, &manifest, error, errorCap)) { close(rootfd); return -1; }
    int index = find_file(&manifest, component);
    if (index < 0 || !manifest.files[index].code) { close(rootfd); set_error(error, errorCap, "AUTH_COMPONENT_UNKNOWN"); return -1; }
    close(rootfd);
    char canonReplacement[PATH_MAX];
    if (!realpath(replacement, canonReplacement)) { set_error(error, errorCap, "AUTH_REPLACEMENT_MISSING"); return -1; }
    int slashfd = open("/", O_RDONLY | O_DIRECTORY);
    char leaf[NAME_MAX + 1];
    if (slashfd < 0) { set_error(error, errorCap, "AUTH_REPLACEMENT_OPEN"); return -1; }
    int parent = open_parent(slashfd, canonReplacement + 1, leaf);
    close(slashfd);
    if (parent < 0) { set_error(error, errorCap, "AUTH_REPLACEMENT_PATH"); return -1; }
    int fd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW);
    close(parent);
    if (fd < 0) { set_error(error, errorCap, "AUTH_REPLACEMENT_OPEN"); return -1; }
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0022)) {
        close(fd); set_error(error, errorCap, "AUTH_REPLACEMENT_PERMISSIONS"); return -1;
    }
    char hash[65];
    if (hash_fd(fd, hash)) { close(fd); set_error(error, errorCap, "AUTH_REPLACEMENT_HASH"); return -1; }
    close(fd);
    if (!is_macho_dylib_path(canonReplacement)) { set_error(error, errorCap, "AUTH_REPLACEMENT_NOT_DYLIB"); return -1; }
    if (verify_code_signature(canonReplacement, 0)) { set_error(error, errorCap, "AUTH_REPLACEMENT_UNSIGNED"); return -1; }
    if (ensure_auth_dir()) { set_error(error, errorCap, "AUTH_DIRECTORY"); return -1; }
    int lockfd = -1;
    if (lock_auth_dir(&lockfd) != 0) { set_error(error, errorCap, "AUTH_DIRECTORY"); return -1; }
    AuthLine lines[32]; int count = 0, found = 0;
    if (load_auth_records(lines, 32, &count, &found)) { close(lockfd); set_error(error, errorCap, "AUTH_RECORD_UNREADABLE"); return -1; }
    int out = 0;
    for (int i = 0; i < count; i++)
        if (!(!strcmp(lines[i].manifest, NFP_TRUSTED_MANIFEST_SHA256) && !strcmp(lines[i].component, component))) lines[out++] = lines[i];
    AuthLine record; memset(&record, 0, sizeof record);
    snprintf(record.manifest, sizeof record.manifest, "%s", NFP_TRUSTED_MANIFEST_SHA256);
    snprintf(record.component, sizeof record.component, "%s", component);
    snprintf(record.hash, sizeof record.hash, "%s", hash);
    snprintf(record.path, sizeof record.path, "%s", canonReplacement);
    time_t now = time(NULL);
    struct tm tmv; gmtime_r(&now, &tmv);
    strftime(record.when, sizeof record.when, "%Y-%m-%dT%H:%M:%SZ", &tmv);
    record.uid = getuid();
    snprintf(record.reason, sizeof record.reason, "%s", reason);
    record.valid = 1;
    if (out >= 32) { close(lockfd); set_error(error, errorCap, "AUTH_RECORD_FULL"); return -1; }
    lines[out++] = record;
    int wrc = write_auth_records(lines, out, error, errorCap);
    close(lockfd);
    return wrc;
}

int nfp_trusted_revoke_replacement(const char *root, const char *component, char *error, size_t errorCap) {
    (void)root;
    if (!component) { set_error(error, errorCap, "AUTH_ARGUMENT"); return -1; }
    int lockfd = -1;
    int lr = lock_auth_dir(&lockfd);
    if (lr < 0) { set_error(error, errorCap, "AUTH_DIRECTORY"); return -1; }
    if (lr == 1) { set_error(error, errorCap, "AUTH_NOT_FOUND"); return -1; }
    AuthLine lines[32]; int count = 0, found = 0;
    if (load_auth_records(lines, 32, &count, &found)) { close(lockfd); set_error(error, errorCap, "AUTH_RECORD_UNREADABLE"); return -1; }
    int out = 0, removed = 0;
    for (int i = 0; i < count; i++) {
        if (!strcmp(lines[i].manifest, NFP_TRUSTED_MANIFEST_SHA256) && !strcmp(lines[i].component, component)) removed++;
        else lines[out++] = lines[i];
    }
    if (!removed) { close(lockfd); set_error(error, errorCap, "AUTH_NOT_FOUND"); return -1; }
    int wrc = write_auth_records(lines, out, error, errorCap);
    close(lockfd);
    return wrc;
}

int nfp_trusted_list_replacements(char *out, size_t cap) {
    if (!out || !cap) return -1;
    out[0] = 0;
    AuthLine lines[32]; int count = 0, found = 0;
    if (load_auth_records(lines, 32, &count, &found)) return -1;
    size_t used = 0;
    for (int i = 0; i < count; i++) {
        if (strcmp(lines[i].manifest, NFP_TRUSTED_MANIFEST_SHA256)) continue;
        int n = snprintf(out + used, cap - used, "%s\t%s\t%s\t%s\t%s\t%u\n", lines[i].component, lines[i].hash,
                         lines[i].path, lines[i].when, lines[i].reason, (unsigned)lines[i].uid);
        if (n < 0 || (size_t)n >= cap - used) break;
        used += (size_t)n;
    }
    return 0;
}

static int open_or_create_parent(const char *snapshotRoot, const char *relative, char leaf[NAME_MAX + 1]) {
    if (!relative || relative[0] == '/' || relative[0] == 0) return -1;
    char relCopy[PATH_MAX];
    if (strlen(relative) >= sizeof relCopy) return -1;
    strcpy(relCopy, relative);
    int dirfd = open(snapshotRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (dirfd < 0) return -1;
    char *save = NULL;
    char *part = strtok_r(relCopy, "/", &save);
    if (!part) { close(dirfd); return -1; }
    for (;;) {
        char *next = strtok_r(NULL, "/", &save);
        if (!strcmp(part, ".") || !strcmp(part, "..") || strlen(part) > NAME_MAX) { close(dirfd); return -1; }
        if (!next) { snprintf(leaf, NAME_MAX + 1, "%s", part); return dirfd; }
        int child = openat(dirfd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (child < 0 && errno == ENOENT) {
            if (mkdirat(dirfd, part, 0700)) { close(dirfd); return -1; }
            child = openat(dirfd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        }
        close(dirfd);
        if (child < 0) return -1;
        dirfd = child; part = next;
    }
}

static int copy_fd_to_snapshot(const char *snapshotRoot, const char *relative, int sourceFd, const char *expectedHash,
                               int executable, char hexOut[65], char *error, size_t errorCap) {
    char leaf[NAME_MAX + 1];
    int parent = open_or_create_parent(snapshotRoot, relative, leaf);
    if (parent < 0) { set_error(error, errorCap, "SNAPSHOT_PARENT"); return -1; }
    int outfd = openat(parent, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, executable ? 0500 : 0400);
    close(parent);
    if (outfd < 0) { set_error(error, errorCap, "SNAPSHOT_CREATE"); return -1; }
    if (lseek(sourceFd, 0, SEEK_SET) < 0) { close(outfd); set_error(error, errorCap, "SNAPSHOT_SEEK"); return -1; }
    CC_SHA256_CTX ctx; CC_SHA256_Init(&ctx);
    unsigned char data[65536], digest[CC_SHA256_DIGEST_LENGTH];
    ssize_t n;
    while ((n = read(sourceFd, data, sizeof data)) > 0) {
        CC_SHA256_Update(&ctx, data, (CC_LONG)n);
        ssize_t written = 0;
        while (written < n) {
            ssize_t w = write(outfd, data + written, (size_t)(n - written));
            if (w <= 0) { close(outfd); set_error(error, errorCap, "SNAPSHOT_WRITE"); return -1; }
            written += w;
        }
    }
    if (n < 0) { close(outfd); set_error(error, errorCap, "SNAPSHOT_READ"); return -1; }
    CC_SHA256_Final(digest, &ctx);
    for (size_t i = 0; i < sizeof digest; i++) snprintf(hexOut + i * 2, 3, "%02x", digest[i]);
    hexOut[64] = 0;
    if (fchmod(outfd, executable ? 0500 : 0400) || close(outfd)) { set_error(error, errorCap, "SNAPSHOT_CLOSE"); return -1; }
    if (!hex_equal(hexOut, expectedHash)) { set_error(error, errorCap, "SNAPSHOT_MISMATCH"); return -1; }
    return 0;
}

static int materialize_entry(const char *snapshotRoot, const char *rootPath, const char *relative, int code,
                             const char *expectedHash, Manifest *manifest, int snapshotFd,
                             char *error, size_t errorCap) {
    (void)snapshotFd;
    char canonRoot[PATH_MAX];
    if (!realpath(rootPath, canonRoot)) { set_error(error, errorCap, "ROOT_RESOLVE"); return -1; }
    int rootfd = open(canonRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (rootfd < 0) { set_error(error, errorCap, "ROOT_OPEN"); return -1; }
    char leaf[NAME_MAX + 1];
    int parent = open_parent(rootfd, relative, leaf);
    close(rootfd);
    if (parent < 0) { set_error(error, errorCap, "PARENT_UNSAFE"); return -1; }
    int sourceFd = openat(parent, leaf, O_RDONLY | O_NOFOLLOW);
    close(parent);
    if (sourceFd < 0) { char msg[320]; snprintf(msg, sizeof msg, "REJECT_FILE:%s:open", relative); set_error(error, errorCap, msg); return -1; }
    struct stat st;
    if (fstat(sourceFd, &st) || !S_ISREG(st.st_mode)) { close(sourceFd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_FILE:%s:not_regular", relative); set_error(error, errorCap, msg); return -1; }
    if ((st.st_mode & 0022) || (st.st_uid != 0 && st.st_uid != getuid())) {
        close(sourceFd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_PERMISSIONS:%s", relative); set_error(error, errorCap, msg); return -1;
    }
    if (code && !(st.st_mode & 0100)) {
        close(sourceFd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_PERMISSIONS:%s:not_executable", relative); set_error(error, errorCap, msg); return -1;
    }
    if (code && !(st.st_mode & 0100)) {
        close(sourceFd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_PERMISSIONS:%s:not_executable", relative); set_error(error, errorCap, msg); return -1;
    }
    char hash[65];
    if (hash_fd(sourceFd, hash)) { close(sourceFd); set_error(error, errorCap, "HASH_FAILED"); return -1; }

    AuthLine authorization; memset(&authorization, 0, sizeof authorization);
    int replaced = 0;
    int authState = 1;
    if (code && replacement_allowed(relative)) authState = find_authorization(relative, &authorization);

    if (authState == -2) { close(sourceFd); set_error(error, errorCap, "AUTH_RECORD_INVALID"); return -1; }
    if (authState == 0) {
        /* Validate the authorized replacement before substituting it. */
        if (authorization.uid != getuid()) { close(sourceFd); set_error(error, errorCap, "REPLACEMENT_OWNER"); return -1; }
        int slashfd = open("/", O_RDONLY | O_DIRECTORY);
        char rleaf[NAME_MAX + 1];
        int rparent = slashfd >= 0 ? open_parent(slashfd, authorization.path + 1, rleaf) : -1;
        if (slashfd >= 0) close(slashfd);
        if (rparent < 0) { close(sourceFd); set_error(error, errorCap, "REPLACEMENT_PATH_UNSAFE"); return -1; }
        int rfd = openat(rparent, rleaf, O_RDONLY | O_NOFOLLOW);
        close(rparent);
        if (rfd < 0) { close(sourceFd); set_error(error, errorCap, "REPLACEMENT_MISSING"); return -1; }
        struct stat rst;
        if (fstat(rfd, &rst) || !S_ISREG(rst.st_mode) || rst.st_uid != getuid() || (rst.st_mode & 0022)) {
            close(rfd); close(sourceFd); set_error(error, errorCap, "REPLACEMENT_PERMISSIONS"); return -1;
        }
        char rhash[65];
        if (hash_fd(rfd, rhash) || !hex_equal(rhash, authorization.hash)) {
            close(rfd); close(sourceFd); set_error(error, errorCap, "REPLACEMENT_HASH_MISMATCH"); return -1;
        }
        // snapshot copy from the same verified replacement fd
        char copied[65];
        if (copy_fd_to_snapshot(snapshotRoot, relative, rfd, authorization.hash, 1, copied, error, errorCap)) {
            close(rfd); close(sourceFd); return -1;
        }
        close(rfd);
        char snapshotPath[PATH_MAX];
        snprintf(snapshotPath, sizeof snapshotPath, "%s/%s", snapshotRoot, relative);
        if (!is_macho_dylib_path(snapshotPath)) { close(sourceFd); set_error(error, errorCap, "REPLACEMENT_NOT_DYLIB"); return -1; }
        if (verify_code_signature(snapshotPath, 0)) { close(sourceFd); set_error(error, errorCap, "REPLACEMENT_SIGNATURE_INVALID"); return -1; }
        close(sourceFd);
        replaced = 1;
        fprintf(stderr, "TRUSTED_REPLACEMENT component=%s sha256=%s path=%s\n", relative, authorization.hash, authorization.path);
        return 0;
    }
    if (authState < 0) { close(sourceFd); set_error(error, errorCap, "AUTH_RECORD_INVALID"); return -1; }

    if (code) {
        if (!hex_equal(hash, expectedHash)) {
            close(sourceFd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_FILE:%s:hash", relative); set_error(error, errorCap, msg); return -1;
        }
    } else if (!hex_equal(hash, expectedHash)) {
        close(sourceFd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_FILE:%s:hash", relative); set_error(error, errorCap, msg); return -1;
    }
    char copied[65];
    if (copy_fd_to_snapshot(snapshotRoot, relative, sourceFd, expectedHash, code, copied, error, errorCap)) { close(sourceFd); return -1; }
    close(sourceFd);
    if (code) {
        char snapshotPath[PATH_MAX];
        snprintf(snapshotPath, sizeof snapshotPath, "%s/%s", snapshotRoot, relative);
        if (verify_code_signature(snapshotPath, 1)) {
            char msg[320]; snprintf(msg, sizeof msg, "REJECT_SIGNATURE:%s", relative); set_error(error, errorCap, msg); return -1;
        }
    }
    (void)manifest;
    return 0;
}

static int verify_no_extra_entries(int rootfd, const Manifest *manifest, char *error, size_t errorCap) {
    {
        DIR *top = fdopendir(dup(rootfd));
        if (!top) { set_error(error, errorCap, "REJECT_ROOT_UNREADABLE"); return -1; }
        struct dirent *entry;
        while ((entry = readdir(top))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            if (strcmp(entry->d_name, "bin") && strcmp(entry->d_name, "runtime") && strcmp(entry->d_name, "licenses")) {
                char nameBuf[NAME_MAX + 1];
                snprintf(nameBuf, sizeof nameBuf, "%s", entry->d_name);
                closedir(top);
                char msg[320]; snprintf(msg, sizeof msg, "REJECT_UNEXPECTED_ENTRY:%s", nameBuf);
                set_error(error, errorCap, msg); return -1;
            }
        }
        closedir(top);
    }
    const char *dirs[] = {"bin", "runtime", "runtime/bin", "runtime/lib", "runtime/lib/cmake", "runtime/lib/pkgconfig", "licenses"};
    for (size_t d = 0; d < sizeof dirs / sizeof dirs[0]; d++) {
        char leaf[NAME_MAX + 1];
        int parent = open_parent(rootfd, dirs[d], leaf);
        if (parent < 0) continue; /* optional directory (licenses) */
        int dirfd = openat(parent, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        close(parent);
        if (dirfd < 0) continue;
        DIR *dir = fdopendir(dirfd);
        if (!dir) { close(dirfd); continue; }
        struct dirent *entry;
        while ((entry = readdir(dir))) {
            if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
            char full[512];
            snprintf(full, sizeof full, "%s/%s", dirs[d], entry->d_name);
            int allowed = 0;
            if (!strcmp(full, "runtime/lib") || !strcmp(full, "runtime/bin") || !strcmp(full, "bin") || !strcmp(full, "runtime")) allowed = 1;
            if (!strcmp(full, "bin/trusted-manifest.txt")) allowed = 1; /* verified by pinned digest */
            if (!strcmp(full, "bin/trusted-launcher")) allowed = 1; /* trust anchor entry, verified by its own signature */
            for (int i = 0; i < manifest->fileCount && !allowed; i++)
                if (!strcmp(manifest->files[i].path, full)) allowed = 1;
            for (int i = 0; i < manifest->linkCount && !allowed; i++)
                if (!strcmp(manifest->links[i].path, full)) allowed = 1;
            if (!allowed) {
                closedir(dir);
                char msg[320]; snprintf(msg, sizeof msg, "REJECT_UNEXPECTED_ENTRY:%s", full);
                set_error(error, errorCap, msg); return -1;
            }
        }
        closedir(dir);
    }
    return 0;
}

static int set_dirs_readonly(const char *snapshot) {
    const char *dirs[] = {"runtime/lib/cmake", "runtime/lib/pkgconfig", "runtime/lib", "runtime/bin", "runtime", "bin", "licenses", ""};
    for (size_t i = 0; i < sizeof dirs / sizeof dirs[0]; i++) {
        char path[PATH_MAX];
        if (dirs[i][0]) snprintf(path, sizeof path, "%s/%s", snapshot, dirs[i]);
        else snprintf(path, sizeof path, "%s", snapshot);
        chmod(path, 0500);
    }
    return 0;
}

static void chmod_tree_writable(const char *snapshot) {
    const char *dirs[] = {"", "bin", "runtime", "runtime/bin", "runtime/lib", "licenses", "runtime/lib/cmake", "runtime/lib/pkgconfig"};
    for (size_t i = 0; i < sizeof dirs / sizeof dirs[0]; i++) {
        char path[PATH_MAX];
        if (dirs[i][0]) snprintf(path, sizeof path, "%s/%s", snapshot, dirs[i]);
        else snprintf(path, sizeof path, "%s", snapshot);
        chmod(path, 0700);
    }
}

static void remove_snapshot_tree(const char *snapshot, const Manifest *manifest) {
    if (!snapshot) return;
    chmod_tree_writable(snapshot);
    if (manifest) {
        for (int i = 0; i < manifest->fileCount; i++) { char p[PATH_MAX]; snprintf(p, sizeof p, "%s/%s", snapshot, manifest->files[i].path); unlink(p); }
        for (int i = 0; i < manifest->linkCount; i++) { char p[PATH_MAX]; snprintf(p, sizeof p, "%s/%s", snapshot, manifest->links[i].path); unlink(p); }
    }
    const char *dirs[] = {"runtime/lib/cmake", "runtime/lib/pkgconfig", "runtime/lib", "runtime/bin", "runtime", "bin", "licenses"};
    for (size_t i = 0; i < sizeof dirs / sizeof dirs[0]; i++) { char p[PATH_MAX]; snprintf(p, sizeof p, "%s/%s", snapshot, dirs[i]); rmdir(p); }
    rmdir(snapshot);
}

NFPTrustedRuntime *nfp_trusted_open(const char *root, char *error, size_t errorCap) {
    if (error && errorCap) error[0] = 0;
    if (!root) { set_error(error, errorCap, "REJECT_ARGUMENT"); return NULL; }
    char canonRoot[PATH_MAX];
    if (!realpath(root, canonRoot)) { set_error(error, errorCap, "REJECT_ROOT"); return NULL; }
    int rootfd = open(canonRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (rootfd < 0) { set_error(error, errorCap, "REJECT_ROOT_OPEN"); return NULL; }
    struct stat rst;
    if (fstat(rootfd, &rst) || !S_ISDIR(rst.st_mode) || (rst.st_mode & 0022) || (rst.st_uid != 0 && rst.st_uid != getuid())) {
        close(rootfd); set_error(error, errorCap, "REJECT_ROOT_PERMISSIONS"); return NULL;
    }
    /* Verify manifest file against pinned digest before parsing. */
    char manifestHash[65];
    char leaf[NAME_MAX + 1];
    int manifestParent = open_parent(rootfd, "bin/trusted-manifest.txt", leaf);
    if (manifestParent < 0 || hash_path_at(manifestParent, leaf, manifestHash)) {
        if (manifestParent >= 0) close(manifestParent);
        close(rootfd); set_error(error, errorCap, "REJECT_MANIFEST_HASH"); return NULL;
    }
    close(manifestParent);
    if (!hex_equal(manifestHash, NFP_TRUSTED_MANIFEST_SHA256)) {
        close(rootfd); set_error(error, errorCap, "REJECT_MANIFEST_HASH"); return NULL;
    }
    Manifest manifest;
    if (parse_manifest(rootfd, &manifest, error, errorCap)) { close(rootfd); return NULL; }
    if (verify_no_extra_entries(rootfd, &manifest, error, errorCap)) { close(rootfd); return NULL; }

    /* Verify links before loading anything. */
    for (int i = 0; i < manifest.linkCount; i++) {
        char parent = 0; (void)parent;
        int p = open_parent(rootfd, manifest.links[i].path, leaf);
        if (p < 0) { close(rootfd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_LINK:%s:parent", manifest.links[i].path); set_error(error, errorCap, msg); return NULL; }
        char target[NAME_MAX + 1];
        ssize_t n = readlinkat(p, leaf, target, sizeof target - 1);
        close(p);
        if (n < 0 || (size_t)n >= sizeof target - 1 || (target[n] = 0, strcmp(target, manifest.links[i].target))) {
            close(rootfd); char msg[320]; snprintf(msg, sizeof msg, "REJECT_LINK:%s", manifest.links[i].path); set_error(error, errorCap, msg); return NULL;
        }
    }
    close(rootfd);

    char templatePath[PATH_MAX];
    snprintf(templatePath, sizeof templatePath, "/private/tmp/nfp-g0-rt-XXXXXX");
    char *snapshot = mkdtemp(templatePath);
    if (!snapshot) { set_error(error, errorCap, "SNAPSHOT_MKDIR"); return NULL; }
    chmod(snapshot, 0700);
    int snapshotFd = open(snapshot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (snapshotFd < 0) { chmod(snapshot, 0700); rmdir(snapshot); set_error(error, errorCap, "SNAPSHOT_FD"); return NULL; }

    /* Materialize files from verified descriptors; signatures are checked on
     * the snapshot copy so verification and loaded bytes are the same inode. */
    for (int i = 0; i < manifest.fileCount; i++) {
        if (materialize_entry(snapshot, canonRoot, manifest.files[i].path, manifest.files[i].code,
                              manifest.files[i].hash, &manifest, snapshotFd, error, errorCap)) {
            close(snapshotFd); remove_snapshot_tree(snapshot, &manifest); return NULL;
        }
    }
    for (int i = 0; i < manifest.linkCount; i++) {
        char rel[PATH_MAX];
        snprintf(rel, sizeof rel, "%s", manifest.links[i].path);
        char *slash = strrchr(rel, '/');
        if (!slash) continue;
        *slash = 0;
        const char *leafName = manifest.links[i].path + (slash - rel) + 1;
        int dirfd = openat(snapshotFd, rel, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (dirfd < 0 || symlinkat(manifest.links[i].target, dirfd, leafName)) {
            if (dirfd >= 0) close(dirfd);
            close(snapshotFd); set_error(error, errorCap, "SNAPSHOT_LINK"); remove_snapshot_tree(snapshot, &manifest); return NULL;
        }
        close(dirfd);
    }
    close(snapshotFd);
    set_dirs_readonly(snapshot);
    NFPTrustedRuntime *runtime = calloc(1, sizeof *runtime);
    if (!runtime) { set_error(error, errorCap, "ALLOCATION"); return NULL; }
    snprintf(runtime->root, sizeof runtime->root, "%s", canonRoot);
    snprintf(runtime->snapshot, sizeof runtime->snapshot, "%s", snapshot);
    runtime->manifest = manifest;
    return runtime;
}

void nfp_trusted_close(NFPTrustedRuntime *runtime) {
    if (!runtime) return;
    chmod_tree_writable(runtime->snapshot);
    /* Remove only paths known to the manifest and standard dirs. */
    for (int i = 0; i < runtime->manifest.fileCount; i++) { char p[PATH_MAX]; snprintf(p, sizeof p, "%s/%s", runtime->snapshot, runtime->manifest.files[i].path); unlink(p); }
    for (int i = 0; i < runtime->manifest.linkCount; i++) { char p[PATH_MAX]; snprintf(p, sizeof p, "%s/%s", runtime->snapshot, runtime->manifest.links[i].path); unlink(p); }
    const char *dirs[] = {"runtime/lib/cmake", "runtime/lib/pkgconfig", "runtime/lib", "runtime/bin", "runtime", "bin", "licenses"};
    for (size_t i = 0; i < sizeof dirs / sizeof dirs[0]; i++) { char p[PATH_MAX]; snprintf(p, sizeof p, "%s/%s", runtime->snapshot, dirs[i]); rmdir(p); }
    rmdir(runtime->snapshot);
    free(runtime);
}

const char *nfp_trusted_snapshot(const NFPTrustedRuntime *runtime) {
    return runtime ? runtime->snapshot : NULL;
}

const char *nfp_trusted_path(const NFPTrustedRuntime *runtime, const char *relative) {
    static _Thread_local char path[PATH_MAX];
    if (!runtime || !relative || relative[0] == '/') return NULL;
    int n = snprintf(path, sizeof path, "%s/%s", runtime->snapshot, relative);
    return (n < 0 || (size_t)n >= sizeof path) ? NULL : path;
}
