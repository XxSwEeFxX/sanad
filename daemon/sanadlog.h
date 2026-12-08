/* sanadlog.h -- structured logging for سند's daemon.
 *
 * One writer, one file, one schema. The daemon is the only thing that writes
 * the log; the tweak's Debug Console reads the same stream instead of keeping
 * a second one (see docs/debug-console-spec.md).
 *
 * Lifecycle, by the user's rule: saved, sent, then deleted. A session id is
 * minted at start. An export writes one bundle file and records a pending
 * handover with its SHA256. Only after the handover is confirmed does the log
 * get cleared, and clearing keeps a short rolling tail for context. If the
 * handover never confirms, nothing is deleted.
 *
 * Written in plain C with no Foundation so the same code builds for iOS and
 * for a host test that actually exercises rotation, redaction and export.
 */
#ifndef SANADLOG_H
#define SANADLOG_H

#include <stddef.h>
#include <stdint.h>

#define SANAD_LOG_SCHEMA 1
#define SANAD_LOG_LEVEL_FILE "log-level"
#define SANAD_TAIL_KEEP 50      /* records kept when the log is cleared */
#define SANAD_EXPORT_LINES 400  /* records carried in one bundle */

typedef enum {
    SANAD_LEVEL_DEBUG = 0,
    SANAD_LEVEL_INFO = 1,
    SANAD_LEVEL_WARNING = 2,
    SANAD_LEVEL_ERROR = 3,
    SANAD_LEVEL_COUNT = 4
} sanad_level;

typedef struct {
    const char *dir;      /* /var/mobile/sanad */
    const char *module;   /* default module name for records that pass none */
    const char *version;  /* package version, reported in the export */
    const char *device;   /* free-form device string, reported in the export */
    int min_level;        /* SANAD_LEVEL_INFO by default */
    size_t max_bytes;     /* rotation threshold per file, 0 = 512 KB */
    int keep;             /* rotated copies to keep, 0 = 3 */
    int console;          /* also print a plain line to stderr */
} sanad_log_config;

typedef struct {
    const char *domain;   /* "posix", "frontmost", "notify", ... */
    int64_t code;         /* errno or a domain-specific code */
    const char *desc;
} sanad_error;

int  sanad_log_init(const sanad_log_config *cfg);
void sanad_log_shutdown(void);
const char *sanad_log_dir(void);
const char *sanad_log_session(void);
void sanad_log_set_level(int level);
int  sanad_log_level(void);
int  sanad_log_parse_level(const char *name);
const char *sanad_log_level_name(int level);
/* Writes one record whatever the level filter says. Used for boot.start and for
 * the level change itself: a record that explains the filter must not be eaten
 * by the filter. */
void sanad_log_forced(sanad_level level, const char *module, const char *fn,
                      const char *op, const char *fmt, ...);
/* Re-read <dir>/log-level when its mtime changed. Cheap, called from the loop. */
void sanad_log_reload_level(void);

/* Core record writer. module/fn/op may be NULL. input_json/output_json may be
 * NULL, a JSON literal (object, array, string, number) or plain text; plain
 * text is quoted, JSON is embedded as-is. Everything written is passed through
 * the secret redactor. */
void sanad_log_write(sanad_level level, const char *module, const char *fn, const char *op,
                     const char *input_json, const char *output_json,
                     double duration_ms, const char *fmt, ...)
    __attribute__((format(printf, 8, 9)));

/* One self-contained failure record: level ERROR plus err, a stack trace and
 * the state snapshot that made the failure diagnosable without a round trip. */
void sanad_log_failure(const char *module, const char *fn, const char *op,
                       const char *input_json, const char *output_json, double duration_ms,
                       const sanad_error *err, const char *state_json,
                       const char *fmt, ...)
    __attribute__((format(printf, 9, 10)));

/* Writes ONE bundle file under <out_dir> (plus exports/latest-bundle.txt), and
 * records a pending handover with the bundle's path, size and SHA256.
 * path/sha may be NULL. Returns 0 on success. */
int sanad_log_export_bundle(const char *out_dir, int tail_lines,
                            char *path, size_t cap, char *sha, size_t sha_cap);

/* Confirms the pending handover: verifies the bundle still exists and hashes to
 * the recorded SHA256, marks it handed over, then clears the log down to the
 * rolling tail. Returns 0 when the log was cleared, -1 when the handover could
 * not be verified (nothing is deleted in that case). */
int sanad_log_confirm_handover(int keep_lines);

/* Clears the log to the last keep_lines records. Only called after a confirmed
 * handover, or by hand for tests. */
int sanad_log_cleanup(int keep_lines);

/* The handover record as JSON (pending or handed_over), empty string if none. */
int sanad_log_handover_json(char *out, size_t cap);

/* Writes the last max_lines records at or above min_level to out_path. */
int sanad_log_export_tail(const char *out_path, int min_level, int max_lines);

/* Exposed for the tests: redact a chunk of text the way the writer does. */
size_t sanad_log_redact(const char *in, char *out, size_t cap);

#define SANAD_LOG_DEBUG(mod, op, in, out, dur, ...) \
    sanad_log_write(SANAD_LEVEL_DEBUG, (mod), __func__, (op), (in), (out), (dur), __VA_ARGS__)
#define SANAD_LOG_INFO(mod, op, in, out, dur, ...) \
    sanad_log_write(SANAD_LEVEL_INFO, (mod), __func__, (op), (in), (out), (dur), __VA_ARGS__)
#define SANAD_LOG_WARN(mod, op, in, out, dur, ...) \
    sanad_log_write(SANAD_LEVEL_WARNING, (mod), __func__, (op), (in), (out), (dur), __VA_ARGS__)
#define SANAD_LOG_ERROR(mod, op, in, out, dur, ...) \
    sanad_log_write(SANAD_LEVEL_ERROR, (mod), __func__, (op), (in), (out), (dur), __VA_ARGS__)

#endif /* SANADLOG_H */
