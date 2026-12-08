/* test_log.c -- host-side exercise of the daemon's logger.
 *
 * Builds and runs on Linux, where the JSONL, the rotation, the redaction, the
 * bundle, the handover and the cleanup can be inspected for real. The iOS
 * build uses the same source.
 */
#include "../daemon/sanadlog.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *dir = argc > 1 ? argv[1] : "/tmp/sanad-test";
    sanad_log_config cfg;
    memset(&cfg, 0, sizeof cfg);
    cfg.dir = dir;
    cfg.module = "sanadd";
    cfg.version = "0.2.0";
    cfg.device = "iPhone11,2 arm64e iOS 16.3.1";
    cfg.min_level = SANAD_LEVEL_DEBUG;
    cfg.max_bytes = 3000;   /* small, so the test forces rotation */
    cfg.keep = 2;
    cfg.console = 0;

    if (sanad_log_init(&cfg) != 0) { fprintf(stderr, "init failed\n"); return 1; }
    printf("session=%s\n", sanad_log_session());

    SANAD_LOG_INFO("boot", "boot.start", "{\"uid\":0}", "{\"pid\":1}", 1.5,
                   "daemon started version=%s", "0.2.0");
    SANAD_LOG_DEBUG("frontmost", "frontmost.poll", "{\"apps\":412}",
                    "{\"bundleId\":\"com.apple.mobilesafari\",\"route\":\"backboard\"}", 12.25,
                    "poll ok");
    SANAD_LOG_WARN("notify", "notify.post", NULL, "{\"route\":\"cf\"}", 4.0,
                   "UN refused, fell back to CFUserNotification");

    /* secrets that must never reach the file */
    SANAD_LOG_INFO("vault", "vault.read",
                   "{\"entry\":\"github\",\"token\":\"abc123secretvalue\",\"password\":\"hunter2\"}",
                   "{\"ok\":true}", 0.4, "read vault entry");
    SANAD_LOG_WARN("net", "net.connect", NULL, NULL, 0.0,
                   "trying token=ghp_livevalue123 password=hunter2 bearer sk-live-999");

    sanad_error e;
    e.domain = "posix";
    e.code = 13;
    e.desc = "Permission denied";
    sanad_log_failure("frontmost", "frontmost_now", "frontmost.poll", "{\"apps\":412}", NULL, 88.5,
                      &e, "{\"lastBundleId\":\"com.apple.springboard\",\"installed\":412}",
                      "BKSApplicationStateMonitor returned nothing usable");

    char tailp[512];
    snprintf(tailp, sizeof tailp, "%s/exports/tail-warning.jsonl", dir);
    sanad_log_export_tail(tailp, SANAD_LEVEL_WARNING, 20);
    printf("tail=%s\n", tailp);

    for (int i = 0; i < 200; i++)
        SANAD_LOG_DEBUG("loop", "loop.tick", "{\"i\":10}", NULL, 0.1, "tick %d", i);

    char rot[512];
    snprintf(rot, sizeof rot, "%s/sanad.jsonl.1", dir);
    printf("rotated=%d\n", access(rot, F_OK) == 0 ? 1 : 0);

    SANAD_LOG_INFO("ui", "ui.string", NULL, NULL, 0.0,
                   "أنا شغال. قدامك دلوقتي: Safari");

    /* --- export, then a handover that must not confirm (bundle is tampered) */
    char b1[512], sha1[80];
    if (sanad_log_export_bundle(NULL, 0, b1, sizeof b1, sha1, sizeof sha1) != 0) {
        fprintf(stderr, "export failed\n");
        return 1;
    }
    printf("bundle1=%s\nsha1=%s\n", b1, sha1);

    FILE *tamper = fopen(b1, "a");
    if (tamper) { fputs("tampered\n", tamper); fclose(tamper); }
    int bad = sanad_log_confirm_handover(50);
    printf("confirm_after_tamper=%d\n", bad);

    /* --- a clean export and handover that must confirm and clear */
    char b2[512], sha2[80];
    if (sanad_log_export_bundle(NULL, 0, b2, sizeof b2, sha2, sizeof sha2) != 0) {
        fprintf(stderr, "second export failed\n");
        return 1;
    }
    printf("bundle2=%s\nsha2=%s\n", b2, sha2);
    int ok = sanad_log_confirm_handover(20);
    printf("confirm_clean=%d\n", ok);

    char hj[4096];
    sanad_log_handover_json(hj, sizeof hj);
    printf("handover=%s\n", hj);

    char lp[512];
    snprintf(lp, sizeof lp, "%s/log-level", dir);
    FILE *f = fopen(lp, "w");
    if (f) { fputs("WARNING\n", f); fclose(f); }
    sleep(2); /* mtime granularity */
    sanad_log_reload_level();
    printf("level_after_reload=%s\n", sanad_log_level_name(sanad_log_level()));

    SANAD_LOG_INFO("loop", "loop.tick", NULL, NULL, 0.0, "this one must be filtered out");
    sanad_log_shutdown();
    return 0;
}
