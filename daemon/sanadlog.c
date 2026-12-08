/* sanadlog.c -- see sanadlog.h.
 *
 * Layout under the log directory:
 *   sanad.jsonl        one JSON object per line, append only, rotated
 *   sanad.jsonl.1..N   rotated copies, oldest highest
 *   sanad.log          the same events as plain text, for `tail`
 *   last-error.json    the newest ERROR record on its own
 *   exports/           reports written by sanad_log_export()
 *
 * Nothing is written that has not gone through the redactor first.
 */
#define _GNU_SOURCE 1

#include "sanadlog.h"

#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <unwind.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#define LINE_CAP        (48 * 1024)
#define PAYLOAD_CAP     (4096)
#define PLAIN_MAX       (256 * 1024)
#define PLAIN_KEEP      2
#define STACK_MAX       32
#define EXPORT_READ_MAX (4 * 1024 * 1024)

typedef struct {
    char *b;
    size_t len, cap;
    int trunc;
} sbuf;

typedef struct {
    void *frames[STACK_MAX];
    int n;
} uctx;

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static char g_dir[PATH_MAX];
static char g_jsonl[PATH_MAX];
static char g_plain[PATH_MAX];
static char g_lasterr[PATH_MAX];
static char g_module[64] = "sanadd";
static char g_version[64] = "0.0.0";
static int g_min_level = SANAD_LEVEL_INFO;
static size_t g_max_bytes = 512 * 1024;
static int g_keep = 3;
static int g_console = 1;
static int g_inited = 0;
static time_t g_started = 0;
static unsigned long g_counts[SANAD_LEVEL_COUNT];
static time_t g_level_mtime = 0;
static char g_device[160] = "unknown";
static char g_session[40] = "s-none";
static int g_segment = 0;
static int g_seq = 0;

/* defined with the export code below */
static void write_session_file(void);

/* ---- small string buffer ------------------------------------------------- */

static void sb_init(sbuf *s, char *mem, size_t cap) {
    s->b = mem; s->len = 0; s->cap = cap; s->trunc = 0;
    if (cap) mem[0] = 0;
}
static void sb_putc(sbuf *s, char c) {
    if (s->len + 1 >= s->cap) { s->trunc = 1; return; }
    s->b[s->len++] = c; s->b[s->len] = 0;
}
static void sb_putn(sbuf *s, const char *p, size_t n) {
    for (size_t i = 0; i < n; i++) sb_putc(s, p[i]);
}
static void sb_puts(sbuf *s, const char *p) { sb_putn(s, p, strlen(p)); }
static void sb_printf(sbuf *s, const char *fmt, ...) {
    char tmp[1024];
    va_list ap; va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    size_t len = (size_t)n < sizeof tmp ? (size_t)n : sizeof tmp - 1;
    sb_putn(s, tmp, len);
}

static void sb_json_str(sbuf *s, const char *str, size_t maxlen) {
    if (!str) { sb_puts(s, "null"); return; }
    size_t n = strlen(str);
    int cut = 0;
    if (maxlen && n > maxlen) {
        n = maxlen;
        while (n > 0 && ((unsigned char)str[n] & 0xC0) == 0x80) n--; /* keep UTF-8 whole */
        cut = 1;
    }
    sb_putc(s, '"');
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)str[i];
        switch (c) {
            case '"':  sb_puts(s, "\\\""); break;
            case '\\': sb_puts(s, "\\\\"); break;
            case '\n': sb_puts(s, "\\n"); break;
            case '\r': sb_puts(s, "\\r"); break;
            case '\t': sb_puts(s, "\\t"); break;
            case '\b': sb_puts(s, "\\b"); break;
            case '\f': sb_puts(s, "\\f"); break;
            default:
                if (c < 0x20) sb_printf(s, "\\u%04x", c);
                else sb_putc(s, (char)c);
        }
    }
    if (cut) sb_puts(s, "...[truncated]");
    sb_putc(s, '"');
}

static int looks_like_json(const char *v) {
    while (*v == ' ' || *v == '\t' || *v == '\n' || *v == '\r') v++;
    if (!*v) return 0;
    char c = *v;
    size_t n = strlen(v);
    while (n && (v[n - 1] == ' ' || v[n - 1] == '\n' || v[n - 1] == '\t' || v[n - 1] == '\r')) n--;
    if (!n) return 0;
    char e = v[n - 1];
    if (c == '{' && e == '}') return 1;
    if (c == '[' && e == ']') return 1;
    if (c == '"' && e == '"' && n > 1) return 1;
    if (c == '-' || (c >= '0' && c <= '9')) return 1;
    if (!strcmp(v, "true") || !strcmp(v, "false") || !strcmp(v, "null")) return 1;
    return 0;
}

static void sb_json_value(sbuf *s, const char *v, size_t maxlen) {
    if (!v) { sb_puts(s, "null"); return; }
    if (looks_like_json(v)) {
        size_t n = strlen(v);
        int cut = 0;
        if (n > maxlen) {
            n = maxlen;
            while (n > 0 && ((unsigned char)v[n] & 0xC0) == 0x80) n--;
            cut = 1;
        }
        sb_putn(s, v, n);
        if (cut) sb_puts(s, "\"...truncated\"");
        return;
    }
    sb_json_str(s, v, maxlen);
}

/* ---- redaction ----------------------------------------------------------- */

static const char *k_secret_words[] = {
    "token", "accesstoken", "access_token", "refreshtoken", "refresh_token",
    "password", "passwd", "passcode", "secret", "clientsecret", "client_secret",
    "apikey", "api_key", "key", "authorization", "auth", "cookie", "setcookie",
    "credential", "credentials", "cvv", "cvc", "cardnumber", "card_number",
    "pin", "privatekey", "private_key", "sessionid", "session_id", "bearer",
    "otp", "totp", "seed", "mnemonic", "signature", "signature_base64",
    NULL
};

static int is_secret_key(const char *k, size_t n) {
    if (n == 0 || n > 63) return 0;
    char low[64];
    size_t j = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = (unsigned char)k[i];
        if (c >= 'A' && c <= 'Z') c = (unsigned char)(c - 'A' + 'a');
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') low[j++] = (char)c;
    }
    low[j] = 0;
    for (int i = 0; k_secret_words[i]; i++)
        if (!strcmp(low, k_secret_words[i])) return 1;
    /* compound names: github_token, vault_password, auth_cookie ... */
    static const char *suffixes[] = {"_token", "_secret", "_password", "_passcode",
                                     "_key", "_cookie", "_auth", "_credential", NULL};
    for (int i = 0; suffixes[i]; i++) {
        size_t sl = strlen(suffixes[i]);
        if (j > sl && !strcmp(low + j - sl, suffixes[i])) return 1;
    }
    return 0;
}

static void emit(char *out, size_t cap, size_t *o, const char *src, size_t n) {
    for (size_t i = 0; i < n && *o + 1 < cap; i++) out[(*o)++] = src[i];
    if (cap) out[*o] = 0;
}

size_t sanad_log_redact(const char *in, char *out, size_t cap) {
    size_t o = 0;
    const char *p = in;
    if (!cap) return 0;
    out[0] = 0;
    while (*p) {
        if (*p == '"') {
            const char *ks = p + 1, *q = ks;
            while (*q && *q != '"') { if (*q == '\\' && q[1]) q++; q++; }
            if (!*q) { emit(out, cap, &o, p, strlen(p)); break; }
            const char *ke = q, *r = q + 1;
            while (*r == ' ' || *r == '\t' || *r == '\n' || *r == '\r') r++;
            if (*r == ':' && is_secret_key(ks, (size_t)(ke - ks))) {
                emit(out, cap, &o, p, (size_t)(q - p) + 1);   /* the key, quoted */
                emit(out, cap, &o, ":", 1);
                const char *v = r + 1;
                while (*v == ' ' || *v == '\t' || *v == '\n' || *v == '\r') v++;
                if (*v == '"') {
                    const char *ve = v + 1;
                    while (*ve && *ve != '"') { if (*ve == '\\' && ve[1]) ve++; ve++; }
                    if (*ve == '"') ve++;
                    emit(out, cap, &o, "\"[redacted]\"", 12);
                    p = ve;
                } else {
                    const char *ve = v;
                    int depth = 0;
                    while (*ve) {
                        if (*ve == '{' || *ve == '[') depth++;
                        else if (*ve == '}' || *ve == ']') { if (!depth) break; depth--; }
                        else if ((*ve == ',' || *ve == '\n') && !depth) break;
                        ve++;
                    }
                    emit(out, cap, &o, "\"[redacted]\"", 12);
                    p = ve;
                }
                continue;
            }
            emit(out, cap, &o, p, (size_t)(q - p) + 1);
            p = q + 1;
            continue;
        }
        if ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') || *p == '_') {
            const char *ws = p;
            while ((*p >= 'A' && *p <= 'Z') || (*p >= 'a' && *p <= 'z') ||
                   (*p >= '0' && *p <= '9') || *p == '_' || *p == '-') p++;
            const char *we = p, *r = p;
            int bearer = ((size_t)(we - ws) == 6 && !strncasecmp(ws, "bearer", 6));
            while (*r == ' ') r++;
            if ((bearer || *r == '=' || *r == ':') && is_secret_key(ws, (size_t)(we - ws))) {
                emit(out, cap, &o, ws, (size_t)(we - ws));
                emit(out, cap, &o, bearer ? " " : "=", 1);
                const char *v = bearer ? r : r + 1;
                while (*v == ' ' || *v == '\t') v++;
                const char *ve = v;
                while (*ve && *ve != ' ' && *ve != '\t' && *ve != '\n' && *ve != '\r' &&
                       *ve != ',' && *ve != '&' && *ve != '"' && *ve != '}')
                    ve++;
                emit(out, cap, &o, "[redacted]", 10);
                p = ve;
                continue;
            }
            emit(out, cap, &o, ws, (size_t)(we - ws));
            continue;
        }
        emit(out, cap, &o, p, 1);
        p++;
    }
    return o;
}

/* ---- time, stack, files -------------------------------------------------- */

static void iso8601_now(char *out, size_t n) {
    struct timeval tv;
    struct tm tm;
    gettimeofday(&tv, NULL);
    localtime_r(&tv.tv_sec, &tm);
    char base[32];
    strftime(base, sizeof base, "%Y-%m-%dT%H:%M:%S", &tm);
    long off = tm.tm_gmtoff;
    long a = off < 0 ? -off : off;
    snprintf(out, n, "%s.%03d%c%02ld:%02ld", base, (int)(tv.tv_usec / 1000),
             off < 0 ? '-' : '+', a / 3600, (a % 3600) / 60);
}

static _Unwind_Reason_Code unwind_cb(struct _Unwind_Context *ctx, void *arg) {
    uctx *u = (uctx *)arg;
    uintptr_t ip = (uintptr_t)_Unwind_GetIP(ctx);
    if (ip && u->n < STACK_MAX) u->frames[u->n++] = (void *)ip;
    return u->n >= STACK_MAX ? _URC_END_OF_STACK : _URC_NO_REASON;
}

static void emit_stack(sbuf *s) {
    uctx u;
    memset(&u, 0, sizeof u);
    _Unwind_Backtrace(unwind_cb, &u);
    sb_putc(s, '[');
    int first = 1;
    for (int i = 2; i < u.n; i++) { /* skip unwind_cb and emit_stack */
        Dl_info info;
        char tmp[256];
        if (dladdr(u.frames[i], &info) && info.dli_sname)
            snprintf(tmp, sizeof tmp, "%s+0x%lx", info.dli_sname,
                     (unsigned long)((uintptr_t)u.frames[i] - (uintptr_t)info.dli_saddr));
        else
            snprintf(tmp, sizeof tmp, "0x%lx", (unsigned long)(uintptr_t)u.frames[i]);
        if (!first) sb_putc(s, ',');
        first = 0;
        sb_json_str(s, tmp, 0);
    }
    sb_putc(s, ']');
}

static void mkdirs(const char *path) {
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof tmp, "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') { *p = 0; mkdir(tmp, 0755); *p = '/'; }
    }
    mkdir(tmp, 0755);
}

static long file_size(const char *path) {
    struct stat st;
    return stat(path, &st) == 0 ? (long)st.st_size : -1;
}

static void rotate_path(const char *path, size_t max, int keep) {
    long sz = file_size(path);
    if (sz < 0 || (size_t)sz < max) return;
    char a[PATH_MAX], b[PATH_MAX];
    if (keep < 1) keep = 1;
    snprintf(a, sizeof a, "%s.%d", path, keep);
    unlink(a);
    for (int i = keep - 1; i >= 1; i--) {
        snprintf(a, sizeof a, "%s.%d", path, i);
        snprintf(b, sizeof b, "%s.%d", path, i + 1);
        rename(a, b);
    }
    snprintf(b, sizeof b, "%s.1", path);
    rename(path, b);
}

static void append_file(const char *path, const char *data, size_t len) {
    FILE *f = fopen(path, "a");
    if (!f) return;
    fwrite(data, 1, len, f);
    fflush(f);
    fclose(f);
}

static char *read_file(const char *path, size_t *len) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
    long sz = ftell(f);
    if (sz < 0 || sz > EXPORT_READ_MAX) { fclose(f); return NULL; }
    rewind(f);
    char *buf = malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return NULL; }
    size_t got = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    buf[got] = 0;
    if (len) *len = got;
    return buf;
}

/* ---- levels -------------------------------------------------------------- */

const char *sanad_log_level_name(int level) {
    switch (level) {
        case SANAD_LEVEL_DEBUG: return "DEBUG";
        case SANAD_LEVEL_INFO: return "INFO";
        case SANAD_LEVEL_WARNING: return "WARNING";
        case SANAD_LEVEL_ERROR: return "ERROR";
        default: return "INFO";
    }
}

int sanad_log_parse_level(const char *name) {
    if (!name) return SANAD_LEVEL_INFO;
    while (*name == ' ' || *name == '\t') name++;
    if (!strncasecmp(name, "debug", 5)) return SANAD_LEVEL_DEBUG;
    if (!strncasecmp(name, "info", 4)) return SANAD_LEVEL_INFO;
    if (!strncasecmp(name, "warn", 4)) return SANAD_LEVEL_WARNING;
    if (!strncasecmp(name, "error", 5)) return SANAD_LEVEL_ERROR;
    return SANAD_LEVEL_INFO;
}

const char *sanad_log_dir(void) { return g_dir; }

void sanad_log_set_level(int level) {
    if (level < 0 || level >= SANAD_LEVEL_COUNT) level = SANAD_LEVEL_INFO;
    pthread_mutex_lock(&g_lock);
    g_min_level = level;
    pthread_mutex_unlock(&g_lock);
}

int sanad_log_level(void) {
    pthread_mutex_lock(&g_lock);
    int l = g_min_level;
    pthread_mutex_unlock(&g_lock);
    return l;
}

void sanad_log_reload_level(void) {
    char path[PATH_MAX];
    struct stat st;
    snprintf(path, sizeof path, "%s/%s", g_dir, SANAD_LOG_LEVEL_FILE);
    if (stat(path, &st) != 0) return;
    if (st.st_mtime == g_level_mtime) return;
    g_level_mtime = st.st_mtime;
    size_t len = 0;
    char *txt = read_file(path, &len);
    if (!txt) return;
    int lvl = sanad_log_parse_level(txt);
    free(txt);
    sanad_log_set_level(lvl);
    /* filtered like any other INFO record: a level change is not urgent enough
     * to bypass the filter, and an unfiltered record after a clear would rotate
     * the log again behind the handover's back */
    sanad_log_write(SANAD_LEVEL_INFO, "log", __func__, "log.level", path, NULL, 0.0,
                    "log level set to %s from %s", sanad_log_level_name(lvl), path);
}

/* s-20261208T231001-a1b2c3: the run of the daemon this log belongs to. */
static void mint_session(void) {
    char ts[48];
    iso8601_now(ts, sizeof ts);
    unsigned r = 0;
#ifdef __APPLE__
    r = arc4random();
#else
    r = (unsigned)random();
#endif
    snprintf(g_session, sizeof g_session, "s-%c%c%c%c%c%c%c%c-%c%c%c%c%c%c-%06x",
             ts[0], ts[1], ts[2], ts[3], ts[5], ts[6], ts[8], ts[9],
             ts[11], ts[12], ts[14], ts[15], ts[17], ts[18], r & 0xffffff);
}

int sanad_log_init(const sanad_log_config *cfg) {
    if (!cfg || !cfg->dir) return -1;
    pthread_mutex_lock(&g_lock);
    snprintf(g_dir, sizeof g_dir, "%s", cfg->dir);
    snprintf(g_jsonl, sizeof g_jsonl, "%s/sanad.jsonl", g_dir);
    snprintf(g_plain, sizeof g_plain, "%s/sanad.log", g_dir);
    snprintf(g_lasterr, sizeof g_lasterr, "%s/last-error.json", g_dir);
    if (cfg->module) snprintf(g_module, sizeof g_module, "%s", cfg->module);
    if (cfg->version) snprintf(g_version, sizeof g_version, "%s", cfg->version);
    if (cfg->device) snprintf(g_device, sizeof g_device, "%s", cfg->device);
    g_min_level = cfg->min_level;
    g_max_bytes = cfg->max_bytes ? cfg->max_bytes : 512 * 1024;
    g_keep = cfg->keep > 0 ? cfg->keep : 3;
    g_console = cfg->console;
    g_started = time(NULL);
    memset(g_counts, 0, sizeof g_counts);
    srandom((unsigned)(time(NULL) ^ ((unsigned)getpid() << 8)));
    mint_session();
    g_segment = 0;
    g_seq = 0;
    g_inited = 1;
    pthread_mutex_unlock(&g_lock);
    mkdirs(g_dir);
    char exports[PATH_MAX];
    snprintf(exports, sizeof exports, "%s/exports", g_dir);
    mkdirs(exports);
    write_session_file();
    return 0;
}

const char *sanad_log_session(void) { return g_session; }

void sanad_log_shutdown(void) {
    pthread_mutex_lock(&g_lock);
    g_inited = 0;
    pthread_mutex_unlock(&g_lock);
}

/* ---- the writer ---------------------------------------------------------- */

static void write_record(sanad_level level, const char *module, const char *fn, const char *op,
                         const char *input_json, const char *output_json, double duration_ms,
                         const sanad_error *err, const char *state_json, const char *msg) {
    static char raw[LINE_CAP];
    static char clean[LINE_CAP];
    sbuf s;
    char ts[48];
    iso8601_now(ts, sizeof ts);

    sb_init(&s, raw, sizeof raw);
    sb_puts(&s, "{\"schema\":1,\"ts\":");
    sb_json_str(&s, ts, 0);
    sb_printf(&s, ",\"level\":\"%s\",\"pid\":%d,\"session\":\"%s\",\"segment\":%d",
              sanad_log_level_name(level), (int)getpid(), g_session, g_segment);
    sb_puts(&s, ",\"module\":");
    sb_json_str(&s, module && *module ? module : g_module, 64);
    sb_puts(&s, ",\"fn\":");
    sb_json_str(&s, fn ? fn : "", 96);
    sb_puts(&s, ",\"op\":");
    sb_json_str(&s, op ? op : "", 96);
    sb_printf(&s, ",\"dur_ms\":%.3f", duration_ms);
    sb_puts(&s, ",\"msg\":");
    sb_json_str(&s, msg ? msg : "", PAYLOAD_CAP);
    if (input_json) {
        sb_puts(&s, ",\"in\":");
        sb_json_value(&s, input_json, PAYLOAD_CAP);
    }
    if (output_json) {
        sb_puts(&s, ",\"out\":");
        sb_json_value(&s, output_json, PAYLOAD_CAP);
    }
    if (err) {
        sb_puts(&s, ",\"err\":{\"domain\":");
        sb_json_str(&s, err->domain ? err->domain : "", 64);
        sb_printf(&s, ",\"code\":%lld,\"desc\":", (long long)err->code);
        sb_json_str(&s, err->desc ? err->desc : "", PAYLOAD_CAP);
        sb_putc(&s, '}');
    }
    if (level == SANAD_LEVEL_ERROR) {
        sb_puts(&s, ",\"stack\":");
        emit_stack(&s);
    }
    if (state_json) {
        sb_puts(&s, ",\"state\":");
        sb_json_value(&s, state_json, PAYLOAD_CAP);
    }
    sb_puts(&s, "}\n");

    if (s.trunc) {
        /* never write a half object: fall back to a valid, minimal record */
        sb_init(&s, raw, sizeof raw);
        sb_puts(&s, "{\"schema\":1,\"ts\":");
        sb_json_str(&s, ts, 0);
        sb_printf(&s, ",\"level\":\"%s\",\"pid\":%d,\"session\":\"%s\",\"module\":",
                  sanad_log_level_name(level), (int)getpid(), g_session);
        sb_json_str(&s, module && *module ? module : g_module, 64);
        sb_puts(&s, ",\"fn\":");
        sb_json_str(&s, fn ? fn : "", 96);
        sb_puts(&s, ",\"op\":");
        sb_json_str(&s, op ? op : "", 96);
        sb_puts(&s, ",\"msg\":\"record truncated: payloads exceeded the line cap\"}\n");
    }

    size_t clean_len = sanad_log_redact(raw, clean, sizeof clean);
    if (!clean_len) return;

    append_file(g_jsonl, clean, clean_len);
    if (level == SANAD_LEVEL_ERROR) {
        FILE *f = fopen(g_lasterr, "w");
        if (f) { fwrite(clean, 1, clean_len, f); fclose(f); }
    }

    char plain[1024];
    int pn = snprintf(plain, sizeof plain, "%s [%s] %s%s%s%s%s: %s%s",
                      ts, sanad_log_level_name(level),
                      module && *module ? module : g_module,
                      op && *op ? "." : "", op ? op : "",
                      err ? " " : "", err ? "FAILED" : "", msg ? msg : "",
                      s.trunc ? " (truncated)" : "");
    if (pn > 0) {
        size_t len = (size_t)pn < sizeof plain ? (size_t)pn : sizeof plain - 1;
        plain[len++] = '\n';
        rotate_path(g_plain, PLAIN_MAX, PLAIN_KEEP);
        append_file(g_plain, plain, len);
        if (g_console) { fwrite(plain, 1, len, stderr); fflush(stderr); }
    }
    g_counts[level]++;
}

void sanad_log_write(sanad_level level, const char *module, const char *fn, const char *op,
                     const char *input_json, const char *output_json,
                     double duration_ms, const char *fmt, ...) {
    char msg[PAYLOAD_CAP];
    va_list ap;
    msg[0] = 0;
    if (fmt) {
        va_start(ap, fmt);
        vsnprintf(msg, sizeof msg, fmt, ap);
        va_end(ap);
    }
    pthread_mutex_lock(&g_lock);
    if (g_inited && level >= g_min_level) {
        rotate_path(g_jsonl, g_max_bytes, g_keep);
        write_record(level, module, fn, op, input_json, output_json, duration_ms, NULL, NULL, msg);
    }
    pthread_mutex_unlock(&g_lock);
}

void sanad_log_forced(sanad_level level, const char *module, const char *fn,
                      const char *op, const char *fmt, ...) {
    char msg[PAYLOAD_CAP];
    va_list ap;
    msg[0] = 0;
    if (fmt) {
        va_start(ap, fmt);
        vsnprintf(msg, sizeof msg, fmt, ap);
        va_end(ap);
    }
    pthread_mutex_lock(&g_lock);
    if (g_inited) {
        rotate_path(g_jsonl, g_max_bytes, g_keep);
        write_record(level, module, fn, op, NULL, NULL, 0.0, NULL, NULL, msg);
    }
    pthread_mutex_unlock(&g_lock);
}

void sanad_log_failure(const char *module, const char *fn, const char *op,
                       const char *input_json, const char *output_json, double duration_ms,
                       const sanad_error *err, const char *state_json,
                       const char *fmt, ...) {
    char msg[PAYLOAD_CAP];
    va_list ap;
    msg[0] = 0;
    if (fmt) {
        va_start(ap, fmt);
        vsnprintf(msg, sizeof msg, fmt, ap);
        va_end(ap);
    }
    pthread_mutex_lock(&g_lock);
    if (g_inited) { /* errors are written even when the level filter is above them */
        rotate_path(g_jsonl, g_max_bytes, g_keep);
        write_record(SANAD_LEVEL_ERROR, module, fn, op, input_json, output_json, duration_ms,
                     err, state_json, msg);
    }
    pthread_mutex_unlock(&g_lock);
}

/* ---- export -------------------------------------------------------------- */

/* Concatenate the rotated log oldest-first so the result reads chronologically. */
static char *read_log_history(size_t *len) {
    size_t cap = EXPORT_READ_MAX;
    char *out = malloc(cap);
    if (!out) return NULL;
    size_t used = 0;
    out[0] = 0;
    for (int i = g_keep; i >= 1; i--) {
        char path[PATH_MAX];
        snprintf(path, sizeof path, "%s.%d", g_jsonl, i);
        size_t n = 0;
        char *chunk = read_file(path, &n);
        if (!chunk) continue;
        if (used + n + 1 > cap) { free(chunk); break; }
        memcpy(out + used, chunk, n);
        used += n;
        out[used] = 0;
        free(chunk);
    }
    size_t n = 0;
    char *cur = read_file(g_jsonl, &n);
    if (cur) {
        if (used + n + 1 > cap) n = cap - used - 1;
        memcpy(out + used, cur, n);
        used += n;
        out[used] = 0;
        free(cur);
    }
    if (len) *len = used;
    return out;
}

static int line_level(const char *line, size_t n) {
    if (n < 8) return -1;
    static const char *names[] = {"DEBUG", "INFO", "WARNING", "ERROR"};
    for (int i = 0; i < 4; i++) {
        char pat[32];
        int pl = snprintf(pat, sizeof pat, "\"level\":\"%s\"", names[i]);
        for (size_t j = 0; j + (size_t)pl <= n; j++)
            if (!memcmp(line + j, pat, (size_t)pl)) return i;
    }
    return -1;
}

/* ---- sha256, so the handover record can prove what was handed over -------- */

typedef struct {
    uint32_t h[8];
    uint64_t total;
    unsigned char buf[64];
    size_t used;
} sha256_ctx;

static const uint32_t k256[64] = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
};

#define ROTR32(x, n) (((x) >> (n)) | ((x) << (32 - (n))))

static void sha256_init(sha256_ctx *c) {
    c->h[0] = 0x6a09e667; c->h[1] = 0xbb67ae85; c->h[2] = 0x3c6ef372; c->h[3] = 0xa54ff53a;
    c->h[4] = 0x510e527f; c->h[5] = 0x9b05688c; c->h[6] = 0x1f83d9ab; c->h[7] = 0x5be0cd19;
    c->total = 0;
    c->used = 0;
}

static void sha256_block(sha256_ctx *c, const unsigned char *p) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++)
        w[i] = ((uint32_t)p[i * 4] << 24) | ((uint32_t)p[i * 4 + 1] << 16) |
               ((uint32_t)p[i * 4 + 2] << 8) | (uint32_t)p[i * 4 + 3];
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = ROTR32(w[i - 15], 7) ^ ROTR32(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = ROTR32(w[i - 2], 17) ^ ROTR32(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = c->h[0], b = c->h[1], cc = c->h[2], d = c->h[3];
    uint32_t e = c->h[4], f = c->h[5], g = c->h[6], hh = c->h[7];
    for (int i = 0; i < 64; i++) {
        uint32_t s1 = ROTR32(e, 6) ^ ROTR32(e, 11) ^ ROTR32(e, 25);
        uint32_t ch = (e & f) ^ ((~e) & g);
        uint32_t t1 = hh + s1 + ch + k256[i] + w[i];
        uint32_t s0 = ROTR32(a, 2) ^ ROTR32(a, 13) ^ ROTR32(a, 22);
        uint32_t maj = (a & b) ^ (a & cc) ^ (b & cc);
        uint32_t t2 = s0 + maj;
        hh = g; g = f; f = e; e = d + t1;
        d = cc; cc = b; b = a; a = t1 + t2;
    }
    c->h[0] += a; c->h[1] += b; c->h[2] += cc; c->h[3] += d;
    c->h[4] += e; c->h[5] += f; c->h[6] += g; c->h[7] += hh;
}

static void sha256_update(sha256_ctx *c, const void *data, size_t n) {
    const unsigned char *p = data;
    c->total += n;
    while (n) {
        size_t take = 64 - c->used;
        if (take > n) take = n;
        memcpy(c->buf + c->used, p, take);
        c->used += take;
        p += take;
        n -= take;
        if (c->used == 64) { sha256_block(c, c->buf); c->used = 0; }
    }
}

static void sha256_final(sha256_ctx *c, unsigned char out[32]) {
    uint64_t bits = c->total * 8;
    unsigned char pad = 0x80;
    sha256_update(c, &pad, 1);
    unsigned char zero = 0;
    while (c->used != 56) sha256_update(c, &zero, 1);
    unsigned char len[8];
    for (int i = 0; i < 8; i++) len[i] = (unsigned char)(bits >> (56 - 8 * i));
    sha256_update(c, len, 8);
    for (int i = 0; i < 8; i++) {
        out[i * 4] = (unsigned char)(c->h[i] >> 24);
        out[i * 4 + 1] = (unsigned char)(c->h[i] >> 16);
        out[i * 4 + 2] = (unsigned char)(c->h[i] >> 8);
        out[i * 4 + 3] = (unsigned char)(c->h[i]);
    }
}

static void hex_of(const unsigned char *in, size_t n, char *out, size_t cap) {
    static const char *d = "0123456789abcdef";
    size_t o = 0;
    for (size_t i = 0; i < n && o + 2 < cap; i++) {
        out[o++] = d[in[i] >> 4];
        out[o++] = d[in[i] & 0xf];
    }
    if (cap) out[o] = 0;
}

static void sha256_hex_file(const char *path, char *out, size_t cap) {
    FILE *f = fopen(path, "rb");
    if (!f) { if (cap) out[0] = 0; return; }
    sha256_ctx c;
    sha256_init(&c);
    unsigned char buf[8192];
    size_t n;
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) sha256_update(&c, buf, n);
    fclose(f);
    unsigned char d[32];
    sha256_final(&c, d);
    hex_of(d, 32, out, cap);
}

/* ---- session, handover record, cleanup ----------------------------------- */

static int gather(const char *hist, char ***out_lines, size_t **out_lens,
                  unsigned long counts[4]) {
    int cap = 512, n = 0;
    char **lines = malloc(sizeof(char *) * (size_t)cap);
    size_t *lens = malloc(sizeof(size_t) * (size_t)cap);
    if (!lines || !lens) { free(lines); free(lens); *out_lines = NULL; *out_lens = NULL; return 0; }
    const char *p = hist;
    while (hist && p && *p) {
        const char *nl = strchr(p, '\n');
        size_t len = nl ? (size_t)(nl - p) : strlen(p);
        int lvl = len ? line_level(p, len) : -1;
        if (lvl >= 0) {
            if (n == cap) {
                int ncap = cap * 2;
                char **l2 = realloc(lines, sizeof(char *) * (size_t)ncap);
                size_t *n2 = realloc(lens, sizeof(size_t) * (size_t)ncap);
                if (!l2 || !n2) break;
                lines = l2; lens = n2; cap = ncap;
            }
            lines[n] = (char *)p;
            lens[n] = len;
            n++;
            counts[lvl]++;
        }
        if (!nl) break;
        p = nl + 1;
    }
    *out_lines = lines;
    *out_lens = lens;
    return n;
}

static void copy_file(const char *from, const char *to) {
    size_t n = 0;
    char *body = read_file(from, &n);
    if (!body) return;
    FILE *f = fopen(to, "wb");
    if (f) { fwrite(body, 1, n, f); fclose(f); chmod(to, 0644); }
    free(body);
}

static void write_session_file(void) {
    char path[PATH_MAX];
    char ts[48];
    snprintf(path, sizeof path, "%s/session.json", g_dir);
    iso8601_now(ts, sizeof ts);
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "{\"schema\":%d,\"kind\":\"sanad.session\",\"session\":\"%s\",\"segment\":%d",
            SANAD_LOG_SCHEMA, g_session, g_segment);
    fprintf(f, ",\"started_at\":\"%s\",\"pid\":%d,\"version\":\"%s\",\"device\":\"%s\"}\n",
            ts, (int)getpid(), g_version, g_device);
    fclose(f);
    chmod(path, 0644);
}

static void write_handover(const char *status, const char *bundle, const char *sha, long bytes,
                           int records) {
    char path[PATH_MAX], ts[48];
    snprintf(path, sizeof path, "%s/handover.json", g_dir);
    iso8601_now(ts, sizeof ts);
    FILE *f = fopen(path, "w");
    if (!f) return;
    fprintf(f, "{\"schema\":%d,\"kind\":\"sanad.handover\",\"session\":\"%s\",\"segment\":%d",
            SANAD_LOG_SCHEMA, g_session, g_segment);
    fprintf(f, ",\"bundle\":\"%s\",\"sha256\":\"%s\",\"bytes\":%ld,\"records\":%d",
            bundle, sha, bytes, records);
    fprintf(f, ",\"exported_at\":\"%s\",\"status\":\"%s\"", ts, status);
    if (!strcmp(status, "handed_over")) fprintf(f, ",\"handed_over_at\":\"%s\"}\n", ts);
    else fprintf(f, ",\"handed_over_at\":null}\n");
    fclose(f);
    chmod(path, 0644);
}

static int json_get_str(const char *json, const char *key, char *out, size_t cap) {
    char pat[64];
    snprintf(pat, sizeof pat, "\"%s\":\"", key);
    const char *p = strstr(json, pat);
    if (!p) { if (cap) out[0] = 0; return -1; }
    p += strlen(pat);
    size_t o = 0;
    while (*p && *p != '"' && o + 1 < cap) out[o++] = *p++;
    out[o] = 0;
    return 0;
}

static void trim_plain_log(int keep_lines) {
    size_t n = 0;
    char *body = read_file(g_plain, &n);
    if (!body) return;
    int lines = 0;
    for (size_t i = 0; i < n; i++) if (body[i] == '\n') lines++;
    int drop = lines - keep_lines;
    if (drop > 0) {
        const char *p = body;
        for (int i = 0; i < drop && *p; i++) {
            const char *nl = strchr(p, '\n');
            if (!nl) break;
            p = nl + 1;
        }
        FILE *f = fopen(g_plain, "w");
        if (f) { fputs(p, f); fclose(f); }
    }
    free(body);
}

int sanad_log_cleanup(int keep_lines) {
    pthread_mutex_lock(&g_lock);
    size_t hist_len = 0;
    char *hist = read_log_history(&hist_len);
    char **lines = NULL;
    size_t *lens = NULL;
    unsigned long counts[4] = {0, 0, 0, 0};
    int n = hist ? gather(hist, &lines, &lens, counts) : 0;
    int keep = keep_lines > 0 ? keep_lines : SANAD_TAIL_KEEP;
    int start = n > keep ? n - keep : 0;

    FILE *f = fopen(g_jsonl, "w");
    if (f) {
        for (int i = start; i < n; i++) {
            fwrite(lines[i], 1, lens[i], f);
            fputc('\n', f);
        }
        fclose(f);
        chmod(g_jsonl, 0644);
    }
    for (int i = 1; i <= g_keep; i++) {
        char p[PATH_MAX];
        snprintf(p, sizeof p, "%s.%d", g_jsonl, i);
        unlink(p);
    }
    trim_plain_log(30);
    memset(g_counts, 0, sizeof g_counts);
    g_segment++;
    write_session_file();
    char msg[256];
    snprintf(msg, sizeof msg, "log cleared after handover: kept %d of %d records, segment %d",
             n - start, n, g_segment);
    write_record(SANAD_LEVEL_INFO, "log", "sanad_log_cleanup", "log.clear", NULL, NULL, 0.0,
                 NULL, NULL, msg);
    free(lines);
    free(lens);
    free(hist);
    pthread_mutex_unlock(&g_lock);
    return 0;
}

int sanad_log_handover_json(char *out, size_t cap) {
    char path[PATH_MAX];
    snprintf(path, sizeof path, "%s/handover.json", g_dir);
    size_t n = 0;
    char *body = read_file(path, &n);
    if (!body) { if (cap) out[0] = 0; return -1; }
    snprintf(out, cap, "%s", body);
    free(body);
    return 0;
}

/* ---- bundle export ------------------------------------------------------- */

static int write_bundle(const char *path, int tail_lines, char *sha_out, size_t sha_cap,
                        int *records_out) {
    size_t hist_len = 0;
    char *hist = read_log_history(&hist_len);
    char **lines = NULL;
    size_t *lens = NULL;
    unsigned long counts[4] = {0, 0, 0, 0};
    int n = hist ? gather(hist, &lines, &lens, counts) : 0;
    const char *last_err = NULL;
    size_t last_err_len = 0;
    for (int i = 0; i < n; i++)
        if (line_level(lines[i], lens[i]) == SANAD_LEVEL_ERROR) {
            last_err = lines[i];
            last_err_len = lens[i];
        }
    int want = tail_lines > 0 ? tail_lines : SANAD_EXPORT_LINES;
    int start = n > want ? n - want : 0;
    char ts[48];
    iso8601_now(ts, sizeof ts);

    FILE *f = fopen(path, "w");
    if (!f) { free(lines); free(lens); free(hist); return -1; }
    fprintf(f, "sanad bundle\n");
    fprintf(f, "session: %s\n", g_session);
    fprintf(f, "segment: %d\n", g_segment);
    fprintf(f, "generated: %s\n", ts);
    fprintf(f, "daemon: version=%s pid=%d uptime=%lds level=%s\n", g_version, (int)getpid(),
            g_started ? (long)(time(NULL) - g_started) : 0, sanad_log_level_name(g_min_level));
    fprintf(f, "device: %s\n", g_device);
    fprintf(f, "counts: DEBUG=%lu INFO=%lu WARNING=%lu ERROR=%lu records=%d\n",
            counts[0], counts[1], counts[2], counts[3], n);
    fprintf(f, "--- last error\n");
    if (last_err) fwrite(last_err, 1, last_err_len, f);
    else fputs("(none)", f);
    fprintf(f, "\n--- records %d..%d of %d, JSONL, newest last\n", start + 1, n, n);
    for (int i = start; i < n; i++) {
        fwrite(lines[i], 1, lens[i], f);
        fputc('\n', f);
    }
    fprintf(f, "--- end of bundle\n");
    fclose(f);
    chmod(path, 0644);
    free(lines);
    free(lens);
    free(hist);
    if (sha_out) sha256_hex_file(path, sha_out, sha_cap);
    if (records_out) *records_out = n;
    return 0;
}

int sanad_log_export_bundle(const char *out_dir, int tail_lines, char *path, size_t cap,
                            char *sha, size_t sha_cap) {
    char dir[PATH_MAX], ts[48], stamp[32];
    snprintf(dir, sizeof dir, "%s", out_dir ? out_dir : g_dir);
    mkdirs(dir);
    iso8601_now(ts, sizeof ts);
    snprintf(stamp, sizeof stamp, "%c%c%c%c%c%c%c%c-%c%c%c%c%c%c",
             ts[0], ts[1], ts[2], ts[3], ts[5], ts[6], ts[8], ts[9],
             ts[11], ts[12], ts[14], ts[15], ts[17], ts[18]);

    pthread_mutex_lock(&g_lock);
    g_seq++;
    char bp[PATH_MAX], latest[PATH_MAX], sh[80] = "";
    snprintf(bp, sizeof bp, "%s/sanad-bundle-%s-%d.txt", dir, g_session, g_seq);
    int records = 0;
    int rc = write_bundle(bp, tail_lines, sh, sizeof sh, &records);
    if (rc == 0) {
        snprintf(latest, sizeof latest, "%s/latest-bundle.txt", dir);
        copy_file(bp, latest);
        write_handover("pending", bp, sh, file_size(bp), records);
        char msg[256];
        snprintf(msg, sizeof msg, "bundle written (%ld bytes, sha256 %s), handover pending",
                 file_size(bp), sh);
        write_record(SANAD_LEVEL_INFO, "log", "sanad_log_export_bundle", "log.export", bp, NULL,
                     0.0, NULL, NULL, msg);
    }
    pthread_mutex_unlock(&g_lock);

    if (rc == 0) {
        if (path && cap) snprintf(path, cap, "%s", bp);
        if (sha && sha_cap) snprintf(sha, sha_cap, "%s", sh);
    }
    return rc;
}

int sanad_log_confirm_handover(int keep_lines) {
    char hp[PATH_MAX + 32], buf[4096], bundle[PATH_MAX], sha[80], now_sha[80];
    snprintf(hp, sizeof hp, "%s/handover.json", g_dir);

    pthread_mutex_lock(&g_lock);
    size_t n = 0;
    char *body = read_file(hp, &n);
    if (!body) {
        write_record(SANAD_LEVEL_WARNING, "log", "sanad_log_confirm_handover", "log.handover", NULL,
                     NULL, 0.0, NULL, NULL, "handover not confirmed: no handover record");
        pthread_mutex_unlock(&g_lock);
        return -1;
    }
    snprintf(buf, sizeof buf, "%s", body);
    free(body);
    if (!strstr(buf, "\"status\":\"pending\"")) {
        write_record(SANAD_LEVEL_WARNING, "log", "sanad_log_confirm_handover", "log.handover", NULL,
                     NULL, 0.0, NULL, NULL, "handover not confirmed: no pending export");
        pthread_mutex_unlock(&g_lock);
        return -1;
    }
    bundle[0] = sha[0] = 0;
    json_get_str(buf, "bundle", bundle, sizeof bundle);
    json_get_str(buf, "sha256", sha, sizeof sha);
    now_sha[0] = 0;
    if (bundle[0]) sha256_hex_file(bundle, now_sha, sizeof now_sha);
    if (!bundle[0] || !sha[0] || strcmp(sha, now_sha) != 0) {
        write_record(SANAD_LEVEL_WARNING, "log", "sanad_log_confirm_handover", "log.handover", bundle,
                     NULL, 0.0, NULL, NULL,
                     "handover not confirmed: bundle missing or changed, log kept");
        pthread_mutex_unlock(&g_lock);
        return -1;
    }
    write_handover("handed_over", bundle, sha, file_size(bundle), 0);
    pthread_mutex_unlock(&g_lock);

    sanad_log_cleanup(keep_lines);
    return 0;
}

int sanad_log_export_tail(const char *out_path, int min_level, int max_lines) {
    if (!out_path) return -1;
    size_t hist_len = 0;
    char *hist = read_log_history(&hist_len);
    if (!hist) return -1;
    int want = max_lines > 0 ? max_lines : 200;
    FILE *f = fopen(out_path, "w");
    if (!f) { free(hist); return -1; }
    const char **keep = malloc(sizeof(char *) * (size_t)want);
    size_t *keep_len = malloc(sizeof(size_t) * (size_t)want);
    int n = 0;
    if (keep && keep_len) {
        const char *p = hist;
        while (*p) {
            const char *nl = strchr(p, '\n');
            size_t len = nl ? (size_t)(nl - p) : strlen(p);
            int lvl = len ? line_level(p, len) : -1;
            if (lvl >= min_level) {
                if (n == want) {
                    memmove(keep, keep + 1, sizeof(char *) * (size_t)(want - 1));
                    memmove(keep_len, keep_len + 1, sizeof(size_t) * (size_t)(want - 1));
                    n--;
                }
                keep[n] = p;
                keep_len[n] = len;
                n++;
            }
            if (!nl) break;
            p = nl + 1;
        }
        for (int i = 0; i < n; i++) { fwrite(keep[i], 1, keep_len[i], f); fputc('\n', f); }
    }
    free(keep);
    free(keep_len);
    fclose(f);
    free(hist);
    chmod(out_path, 0644);
    return 0;
}
