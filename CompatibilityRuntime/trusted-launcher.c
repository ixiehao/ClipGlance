// Trusted runtime launcher: verifies the pinned manifest, code signatures and
// authorized LGPL replacements, materializes a private read-only snapshot and
// executes the coordinator driver from that snapshot. No runtime path is taken
// from the environment.
#include <mach-o/dyld.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/types.h>
#include <signal.h>
#include <limits.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <pwd.h>
#include "CMPV.h"

static volatile sig_atomic_t childSignal = 0;
static pid_t childPid = 0;
static void forwardSignal(int sig) {
    childSignal = sig;
    if (childPid > 0) kill(childPid, sig);
}

static int deriveRoot(char root[PATH_MAX]) {
    char exe[PATH_MAX];
    uint32_t length = sizeof exe;
    if (_NSGetExecutablePath(exe, &length)) return -1;
    char resolved[PATH_MAX];
    if (!realpath(exe, resolved)) return -1;
    char *slash = strrchr(resolved, '/');
    if (!slash) return -1;
    *slash = 0; /* bin */
    slash = strrchr(resolved, '/');
    if (!slash) return -1;
    *slash = 0; /* runtime root */
    if (strlen(resolved) >= PATH_MAX) return -1;
    strcpy(root, resolved);
    return 0;
}

int main(int argc, char **argv) {
    char root[PATH_MAX];
    if (deriveRoot(root)) { fprintf(stderr, "TRUSTED_ROOT_DERIVE_FAILED\n"); return 10; }
    char error[512];
    if (argc >= 2 && !strcmp(argv[1], "--verify")) {
        NFPTrustedRuntime *runtime = nfp_trusted_open(root, error, sizeof error);
        if (!runtime) { fprintf(stderr, "REJECT %s\n", error); return 11; }
        nfp_trusted_close(runtime);
        puts("TRUSTED_SET_OK");
        return 0;
    }
    if (argc == 2 && !strcmp(argv[1], "--list-replacements")) {
        char buffer[65536];
        if (nfp_trusted_list_replacements(buffer, sizeof buffer)) {
            fprintf(stderr, "AUTH_LIST_FAILED\n");
            return 14;
        }
        fputs(buffer, stdout);
        return 0;
    }
    if (argc >= 3 && !strcmp(argv[1], "--revoke-replacement")) {
        if (nfp_trusted_revoke_replacement(root, argv[2], error, sizeof error)) {
            fprintf(stderr, "REVOKE_REJECTED %s\n", error); return 12;
        }
        printf("REPLACEMENT_REVOKED %s\n", argv[2]);
        return 0;
    }
    if (argc >= 4 && !strcmp(argv[1], "--authorize-replacement")) {
        const char *component = argv[2], *replacement = argv[3], *reason = NULL;
        int confirmed = 0;
        for (int i = 4; i < argc; i++) {
            if (!strcmp(argv[i], "--reason") && i + 1 < argc) reason = argv[++i];
            else if (!strcmp(argv[i], "--confirm-replacement")) confirmed = 1;
            else { fprintf(stderr, "AUTH_USAGE\n"); return 2; }
        }
        if (!reason) { fprintf(stderr, "AUTH_REASON_REQUIRED\n"); return 2; }
        if (!confirmed) {
            fprintf(stderr, "AUTH_CONFIRMATION_REQUIRED: rerun with --confirm-replacement after reviewing the component, file and digest\n");
            return 2;
        }
        if (nfp_trusted_authorize_replacement(root, component, replacement, reason, error, sizeof error)) {
            fprintf(stderr, "AUTH_REJECTED %s\n", error); return 13;
        }
        printf("REPLACEMENT_AUTHORIZED %s <- %s\n", component, replacement);
        return 0;
    }
    if (argc != 4) { fprintf(stderr, "USAGE: trusted-launcher <media> <audio-uid> <screen-index> | --verify | --authorize-replacement ...\n"); return 2; }
    NFPTrustedRuntime *runtime = nfp_trusted_open(root, error, sizeof error);
    if (!runtime) { fprintf(stderr, "REJECT %s\n", error); return 11; }
    const char *driver = nfp_trusted_path(runtime, "bin/coordinator-driver");
    const char *snapshot = nfp_trusted_snapshot(runtime);
    if (!driver || !snapshot) { nfp_trusted_close(runtime); return 10; }
    char *env[8]; int envCount = 0;
    static char pathEnv[] = "PATH=/usr/bin:/bin";
    static char langEnv[] = "LANG=C.UTF-8";
    char homeEnv[PATH_MAX + 16];
    struct passwd *pw = getpwuid(getuid());
    snprintf(homeEnv, sizeof homeEnv, "HOME=%s", pw && pw->pw_dir ? pw->pw_dir : "/tmp");
    env[envCount++] = pathEnv; env[envCount++] = langEnv; env[envCount++] = homeEnv;
    if (getenv("NFP_G0_FRAME_LOG")) { static char flag[] = "NFP_G0_FRAME_LOG=1"; env[envCount++] = flag; }
    if (getenv("NFP_G0_MARKERS")) { static char flag[] = "NFP_G0_MARKERS=1"; env[envCount++] = flag; }
    env[envCount] = NULL;
    pid_t pid = fork();
    if (pid < 0) { nfp_trusted_close(runtime); return 13; }
    if (pid == 0) {
        char *args[] = {(char *)driver, argv[1], argv[2], argv[3], NULL};
        execve(driver, args, env);
        fprintf(stderr, "EXEC_FAILURE %s\n", strerror(errno));
        _exit(127);
    }
    childPid = pid;
    struct sigaction action; memset(&action, 0, sizeof action);
    action.sa_handler = forwardSignal;
    sigaction(SIGTERM, &action, NULL); sigaction(SIGINT, &action, NULL); sigaction(SIGHUP, &action, NULL);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    childPid = 0;
    nfp_trusted_close(runtime);
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}
