/* sanadprobe -- one run, one copyable answer.
 *
 * Answers two questions with evidence instead of opinion: can a root process
 * outside the app sandbox inject a touch on this device, and can it see the
 * screen. Every stage runs in a forked child behind a pipe and an alarm, so a
 * stage that crashes is reported as a crash instead of taking the whole probe
 * down with it.
 *
 * The tap it attempts lands at the top edge of the screen, in the status bar
 * strip, where nothing sends, buys or deletes anything.
 */
#import <Foundation/Foundation.h>
#import <objc/message.h>
#include "sanadprobe_core.h"
#include <dlfcn.h>
#include <stdarg.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOMobileFramebuffer *IOMobileFramebufferRef;
typedef struct __IOSurface *IOSurfaceRef;

/* digitizer constants as the private headers define them */
enum {
    kIOHIDEventTypeDigitizer = 11,
    kIOHIDDigitizerTransducerTypeHand = 3,
    kIOHIDDigitizerEventRange = 1 << 0,
    kIOHIDDigitizerEventTouch = 1 << 1,
    kIOHIDEventFieldDigitizerX = 11 | (1 << 16) | (1 << 24),
    kIOHIDEventFieldDigitizerY = 12 | (1 << 16) | (1 << 24),
    kIOHIDEventFieldDigitizerIsDisplayIntegrated = 21 | (1 << 16) | (1 << 24),
};

static void *iokit = NULL;
static void *uikit = NULL;

static void *sym(const char *name) {
    if (!iokit) iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    return iokit ? dlsym(iokit, name) : NULL;
}

typedef IOHIDEventSystemClientRef (*create_fn)(CFAllocatorRef);
typedef IOHIDEventSystemClientRef (*create_type_fn)(int, CFDictionaryRef, CFDictionaryRef);
typedef void (*dispatch_fn)(IOHIDEventSystemClientRef, IOHIDEventRef);
typedef IOHIDEventRef (*digitizer_fn)(CFAllocatorRef, int64_t, int, uint32_t, uint32_t,
                                      uint32_t, uint32_t, double, double, double, double,
                                      double, double, double, double, double, double);
typedef IOHIDEventRef (*finger_fn)(CFAllocatorRef, int64_t, int, int, uint32_t, uint32_t,
                                   double, double, double, double, double, double, double,
                                   double, double);
typedef void (*append_fn)(IOHIDEventRef, IOHIDEventRef, uint32_t);
typedef void (*set_int_fn)(IOHIDEventRef, uint32_t, int64_t);
typedef IOMobileFramebufferRef (*fb_main_fn)(void);
typedef int (*fb_surface_fn)(IOMobileFramebufferRef, int, IOSurfaceRef *);
typedef int (*fb_size_fn)(IOMobileFramebufferRef, size_t *, size_t *);
typedef size_t (*surface_w_fn)(IOSurfaceRef);
typedef size_t (*surface_h_fn)(IOSurfaceRef);

/* Runs one stage in a child. The child writes at most one line into the pipe. */
typedef void (*stage_fn)(char *out, size_t cap);

static int run_stage(stage_fn fn, char *out, size_t cap) {
    int fds[2];
    if (pipe(fds) != 0) { snprintf(out, cap, "NO (pipe failed)"); return -1; }
    pid_t pid = fork();
    if (pid == 0) {
        close(fds[0]);
        alarm(3);
        char buf[512];
        buf[0] = 0;
        fn(buf, sizeof buf);
        ssize_t n = write(fds[1], buf, strlen(buf));
        (void)n;
        close(fds[1]);
        _exit(0);
    }
    close(fds[1]);
    char buf[512];
    ssize_t n = read(fds[0], buf, sizeof buf - 1);
    close(fds[0]);
    int status = 0;
    waitpid(pid, &status, 0);
    if (n > 0) { buf[n] = 0; snprintf(out, cap, "%s", buf); }
    else if (WIFSIGNALED(status)) snprintf(out, cap, "NO (child killed by signal %d)", WTERMSIG(status));
    else snprintf(out, cap, "NO (no answer)");
    return 0;
}

static void st_iokit(char *out, size_t cap) {
    void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    snprintf(out, cap, h ? "YES" : "NO (%s)", dlerror() ?: "no handle");
}

static void st_client(char *out, size_t cap) {
    create_fn f = (create_fn)sym("IOHIDEventSystemClientCreate");
    if (!f) { snprintf(out, cap, "NO (symbol missing)"); return; }
    IOHIDEventSystemClientRef c = f(kCFAllocatorDefault);
    snprintf(out, cap, c ? "YES (client %p)" : "NO (returned NULL)", (void *)c);
}

static void st_client_admin(char *out, size_t cap) {
    create_type_fn f = (create_type_fn)sym("IOHIDEventSystemClientCreateWithType");
    if (!f) { snprintf(out, cap, "NO (symbol missing)"); return; }
    IOHIDEventSystemClientRef c = f(1, NULL, NULL);
    snprintf(out, cap, c ? "YES (client %p)" : "NO (returned NULL)", (void *)c);
}

static void st_event(char *out, size_t cap) {
    digitizer_fn mk = (digitizer_fn)sym("IOHIDEventCreateDigitizerEvent");
    finger_fn mkf = (finger_fn)sym("IOHIDEventCreateDigitizerFingerEvent");
    append_fn app = (append_fn)sym("IOHIDEventAppendEvent");
    if (!mk || !mkf || !app) { snprintf(out, cap, "NO (symbol missing)"); return; }
    IOHIDEventRef hand = mk(kCFAllocatorDefault, 0, kIOHIDDigitizerTransducerTypeHand, 0, 0,
                            kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch, 1,
                            100.0, 100.0, 0, 0, 0, 0, 0, 0, 0, 0);
    IOHIDEventRef finger = mkf(kCFAllocatorDefault, 0, 1, 1,
                               kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch, 1,
                               100.0, 100.0, 0, 0, 0, 0, 0, 0, 0);
    if (!hand || !finger) { snprintf(out, cap, "NO (hand %p finger %p)", (void *)hand, (void *)finger); return; }
    app(hand, finger, 0);
    snprintf(out, cap, "YES (hand %p finger %p)", (void *)hand, (void *)finger);
}

static void st_fb_size(char *out, size_t cap) {
    fb_main_fn main_f = (fb_main_fn)sym("IOMobileFramebufferGetMainDisplay");
    fb_size_fn size_f = (fb_size_fn)sym("IOMobileFramebufferGetDisplaySize");
    if (!main_f) { snprintf(out, cap, "NO (symbol missing)"); return; }
    IOMobileFramebufferRef fb = main_f();
    if (!fb) { snprintf(out, cap, "NO (no main display)"); return; }
    if (!size_f) { snprintf(out, cap, "NO (GetDisplaySize missing)"); return; }
    size_t w = 0, h = 0;
    int rc = size_f(fb, &w, &h);
    if (rc == 0 && w && h) snprintf(out, cap, "YES (%zux%zu)", w, h);
    else snprintf(out, cap, "NO (rc=%d %zux%zu)", rc, w, h);
}

static void st_ui_size(char *out, size_t cap) {
    if (!uikit) uikit = dlopen("/System/Library/Frameworks/UIKit.framework/UIKit", RTLD_LAZY);
    if (!uikit) { snprintf(out, cap, "NO (UIKit did not load)"); return; }
    Class screen = NSClassFromString(@"UIScreen");
    if (!screen) { snprintf(out, cap, "NO (no UIScreen class)"); return; }
    id s = ((id (*)(id, SEL))objc_msgSend)(screen, @selector(mainScreen));
    if (!s) { snprintf(out, cap, "NO (no main screen)"); return; }
    CGRect r = ((CGRect (*)(id, SEL))objc_msgSend)(s, @selector(bounds));
    CGFloat scale = ((CGFloat (*)(id, SEL))objc_msgSend)(s, @selector(scale));
    snprintf(out, cap, "YES (%.0fx%.0f points, scale %.0f)", r.size.width, r.size.height, scale);
}

/* Filled in from whichever display-size stage answered, so the tap lands inside
 * the screen instead of at a guessed coordinate. */
static double g_tap_x = -1.0, g_tap_y = -1.0;
static char g_space[64] = "unknown";

/* The tap: two digitizer events, down then up, at the top edge. */
static void st_tap(char *out, size_t cap) {
    create_type_fn mk_admin = (create_type_fn)sym("IOHIDEventSystemClientCreateWithType");
    create_fn mk_plain = (create_fn)sym("IOHIDEventSystemClientCreate");
    dispatch_fn dispatch = (dispatch_fn)sym("IOHIDEventSystemClientDispatchEvent");
    digitizer_fn mk = (digitizer_fn)sym("IOHIDEventCreateDigitizerEvent");
    finger_fn mkf = (finger_fn)sym("IOHIDEventCreateDigitizerFingerEvent");
    append_fn app = (append_fn)sym("IOHIDEventAppendEvent");
    set_int_fn seti = (set_int_fn)sym("IOHIDEventSetIntegerValue");
    if (!dispatch || !mk || !mkf || !app) { snprintf(out, cap, "NO (symbol missing)"); return; }

    IOHIDEventSystemClientRef c = NULL;
    const char *route = "plain";
    if (mk_admin) { c = mk_admin(1, NULL, NULL); if (c) route = "admin"; }
    if (!c && mk_plain) { c = mk_plain(kCFAllocatorDefault); route = "plain"; }
    if (!c) { snprintf(out, cap, "NO (no client)"); return; }
    if (g_tap_x < 0) { snprintf(out, cap, "SKIPPED (no display size, so no tap was attempted)"); return; }

    /* the top edge, in the middle: status bar strip, nothing tappable there */
    double x = g_tap_x, y = g_tap_y;
    IOHIDEventRef down = mk(kCFAllocatorDefault, 0, kIOHIDDigitizerTransducerTypeHand, 0, 0,
                            kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch, 1,
                            x, y, 0, 0, 0, 0, 0, 0, 0, 0);
    IOHIDEventRef finger = mkf(kCFAllocatorDefault, 0, 1, 1,
                               kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch, 1,
                               x, y, 0, 0, 0, 0, 0, 0, 0);
    if (!down || !finger) { snprintf(out, cap, "NO (event build failed)"); return; }
    app(down, finger, 0);
    if (seti) seti(down, kIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);
    dispatch(c, down);
    usleep(60 * 1000);
    IOHIDEventRef up = mk(kCFAllocatorDefault, 0, kIOHIDDigitizerTransducerTypeHand, 0, 0,
                          kIOHIDDigitizerEventRange, 0, x, y, 0, 0, 0, 0, 0, 0, 0, 0);
    if (up) {
        if (seti) seti(up, kIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);
        dispatch(c, up);
    }
    snprintf(out, cap, "YES (%s client, %.0f,%.0f in %s; the probe cannot see whether it landed)",
             route, x, y, g_space);
}

static void st_fb_surface(char *out, size_t cap) {
    fb_main_fn main_f = (fb_main_fn)sym("IOMobileFramebufferGetMainDisplay");
    fb_surface_fn surf_f = (fb_surface_fn)sym("IOMobileFramebufferGetLayerDefaultSurface");
    surface_w_fn wf = (surface_w_fn)sym("IOSurfaceGetWidth");
    surface_h_fn hf = (surface_h_fn)sym("IOSurfaceGetHeight");
    if (!main_f || !surf_f) { snprintf(out, cap, "NO (symbol missing)"); return; }
    IOMobileFramebufferRef fb = main_f();
    if (!fb) { snprintf(out, cap, "NO (no main display)"); return; }
    IOSurfaceRef s = NULL;
    int rc = surf_f(fb, 0, &s);
    if (rc != 0 || !s) { snprintf(out, cap, "NO (rc=%d surface=%p)", rc, (void *)s); return; }
    size_t w = wf ? wf(s) : 0, h = hf ? hf(s) : 0;
    snprintf(out, cap, "YES (surface %zux%zu)", w, h);
}


/* append that never runs past the end of the buffer */
static void ap(char **p, char *end, const char *fmt, ...) {
    va_list v;
    va_start(v, fmt);
    int n = vsnprintf(*p, (size_t)(end - *p), fmt, v);
    va_end(v);
    if (n > 0) {
        *p += n;
        if (*p > end) *p = end;
    }
}

void sanadprobe_block(char *out, size_t cap) {
    if (!out || cap < 512) return;
    out[0] = 0;
    @autoreleasepool {
        char *p = out;
        char *end = out + cap - 1;
        char a[512], b[512], c[512], d[512], e[512], f[512], g[512], h[512];
        /* a second run in the same process must not inherit the first run's
         * coordinate */
        g_tap_x = -1.0; g_tap_y = -1.0;
        snprintf(g_space, sizeof g_space, "unknown");

        ap(&p, end, "sanad probe -- one run, read top to bottom\n");
        ap(&p, end, "run it with the home screen showing and the app switcher closed\n\n");
        ap(&p, end, "0. running as:                        %s (uid %d)\n",
           getuid() == 0 ? "root" : "NOT root, results below do not count", getuid());
        run_stage(st_iokit, a, sizeof a);         ap(&p, end, "1. IOKit opens:                       %s\n", a);
        run_stage(st_client, b, sizeof b);        ap(&p, end, "2. HID client, plain:                 %s\n", b);
        run_stage(st_client_admin, c, sizeof c);  ap(&p, end, "3. HID client, admin type:            %s\n", c);
        run_stage(st_event, d, sizeof d);         ap(&p, end, "4. digitizer events build:            %s\n", d);
        run_stage(st_fb_size, e, sizeof e);       ap(&p, end, "5. display size from framebuffer:     %s\n", e);
        run_stage(st_ui_size, f, sizeof f);       ap(&p, end, "6. display size from UIKit:           %s\n", f);

        /* the tap needs a real coordinate; prefer the framebuffer's pixels */
        double dw = 0, dh = 0;
        if (strncmp(e, "YES", 3) == 0 && sscanf(e, "YES (%lfx%lf)", &dw, &dh) == 2 && dw > 0) {
            g_tap_x = dw / 2.0; g_tap_y = 1.0;
            snprintf(g_space, sizeof g_space, "pixels %.0fx%.0f", dw, dh);
        } else if (strncmp(f, "YES", 3) == 0) {
            double pw = 0, ph = 0, sc = 0;
            if (sscanf(f, "YES (%lfx%lf points, scale %lf)", &pw, &ph, &sc) == 3 && pw > 0 && sc > 0) {
                g_tap_x = pw * sc / 2.0; g_tap_y = 1.0;
                snprintf(g_space, sizeof g_space, "points x%.0f = %.0fx%.0f", sc, pw * sc, ph * sc);
            }
        }
        run_stage(st_tap, g, sizeof g);           ap(&p, end, "7. tap at the top edge dispatched:    %s\n", g);
        run_stage(st_fb_surface, h, sizeof h);    ap(&p, end, "8. framebuffer surface:               %s\n", h);

        BOOL tap = strncmp(g, "YES", 3) == 0;
        BOOL screen = strncmp(h, "YES", 3) == 0 || strncmp(e, "YES", 3) == 0;
        ap(&p, end, "\nVERDICT: touch injection %s, screen capture from a root process %s\n",
           tap ? "accepted the call (still to be watched on screen)" : "refused",
           screen ? "answered" : "refused");
        if (tap && !screen)
            ap(&p, end, "meaning: blind taps only. Watching the screen needs a SpringBoard tweak.\n");
        if (tap)
            ap(&p, end, "while it ran, nothing should have happened: the tap is in the status bar strip.\n");
        ap(&p, end, "\ncopy this whole block and send it as it is.\n");
    }
}
