// One Standard mode session with a Mac's built-in screen sharing server: login, encrypted records,
// zlib picture, keyboard, mouse, scroll and cursor. Wire format from Marionette's protocol notes and
// its Apache-2.0 packages (Copyright 2026 Turing Software, LLC). Blood owns the window and draws.
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CommonCrypto/CommonCrypto.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <netdb.h>
#import <netinet/tcp.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <sys/socket.h>
#import <zlib.h>
#include "srp.h"

extern uint64_t blood_mac_nswindow(uint64_t) __attribute__((weak_import));
extern uint64_t blood_ui_post_event(uint64_t, uint64_t, uint64_t, int64_t, int64_t) __attribute__((weak_import));

// lib/libfast.dylib: our own sender's link, picture and all (../fast/embed.swift)
extern int32_t fast_installed(void);
extern int32_t fast_pair(const char *code, uint8_t *key);
extern int32_t fast_open(void *window, const char *host, uint16_t port, const uint8_t *key, void (*cursor)(void *));
extern int32_t fast_state(void), fast_shown(void);
extern void fast_size(double *w, double *h), fast_input(uint8_t kind, double a, double b, uint32_t c), fast_close(void);

static uint64_t host_id;
static bool fast; // this session uses our sender rather than Apple's server
static double fast_deadline;
static NSWindow *win;
static NSString *server, *port, *account;
static bool testing;
static double test_until;

// ---- shared state, under mu
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
typedef enum { IDLE, CONNECTING, LIVE, FAILED } State;
static State state;
static NSString *problem;
static bool wrong_password;
static int fb_w, fb_h;
static CGRect screen_px; // the main screen inside the framebuffer
#define BUFS 4
static CVPixelBufferRef bufs[BUFS], newest, held, held_before;
static CGRect stale[BUFS];
static uint8_t *master;
static int frames, taken;
static double live_at;

static void wake(void) { blood_ui_post_event(host_id, 900, 0, 0, 0); }

// ---- sending: everything that touches the outgoing cipher runs on this queue
static dispatch_queue_t out;
static _Atomic int sock = -1;
static CCCryptorRef seal_ctx, open_ctx, block_ctx;
static uint32_t seal_seq, open_seq;

static void put16(NSMutableData *d, uint32_t v) { uint8_t b[2] = {v >> 8, v}; [d appendBytes:b length:2]; }
static void put32(NSMutableData *d, uint32_t v) { uint8_t b[4] = {v >> 24, v >> 16, v >> 8, v}; [d appendBytes:b length:4]; }
static void put8(NSMutableData *d, uint8_t v) { [d appendBytes:&v length:1]; }

static void write_all(const uint8_t *p, size_t n) {
    int fd = sock;
    while (n && fd >= 0) {
        ssize_t k = send(fd, p, n, 0);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) { shutdown(fd, SHUT_RDWR); return; } // the reader reports it
        p += k; n -= (size_t)k;
    }
}
static void send_now(NSData *m) {
    if (!seal_ctx) { write_all(m.bytes, m.length); return; }
    const uint8_t *p = m.bytes;
    size_t left = m.length;
    while (left) {
        size_t n = MIN(left, 60000), fill = (16 - (2 + n + 20) % 16) % 16, covered = 2 + n + fill, total = covered + 20, moved = 0;
        uint8_t *plain = calloc(1, 4 + total), *rec = malloc(2 + total);
        uint32_t seq = htonl(seal_seq++);
        memcpy(plain, &seq, 4);
        plain[4] = n >> 8; plain[5] = n;
        memcpy(plain + 6, p, n);
        CC_SHA1(plain, (CC_LONG)(4 + covered), plain + 4 + covered);
        rec[0] = total >> 8; rec[1] = total;
        CCCryptorUpdate(seal_ctx, plain + 4, total, rec + 2, total, &moved);
        write_all(rec, 2 + total);
        free(plain); free(rec);
        p += n; left -= n;
    }
}
static void post(NSData *m) { dispatch_async(out, ^{ send_now(m); }); }

// ---- receiving: runs on the session thread, blocking; any problem is an exception
static uint8_t *wire, *plain_buf;
static size_t wire_at, wire_len, plain_at, plain_len;
#define WIRE_CAP (1 << 18)

__attribute__((noreturn)) static void fail(NSString *why) { @throw [NSException exceptionWithName:@"session" reason:why userInfo:nil]; }

static void wire_read(void *dst, size_t n) {
    uint8_t *d = dst;
    while (n) {
        if (wire_at == wire_len) {
            ssize_t k = recv(sock, wire, WIRE_CAP, 0);
            if (k < 0 && errno == EINTR) continue;
            if (k < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) fail(@"The Mac stopped responding.");
            if (k <= 0) fail(@"The Mac closed the connection.");
            wire_at = 0; wire_len = (size_t)k;
        }
        size_t k = MIN(n, wire_len - wire_at);
        memcpy(d, wire + wire_at, k);
        wire_at += k; d += k; n -= k;
    }
}
static void next_record(void) {
    uint8_t h[2];
    static uint8_t rec[65536], clear[4 + 65536];
    wire_read(h, 2);
    size_t len = (size_t)h[0] << 8 | h[1], moved = 0;
    if (len % 16 || len < 32) fail(@"The encrypted connection was damaged (bad record size).");
    wire_read(rec, len);
    CCCryptorUpdate(open_ctx, rec, len, clear + 4, len, &moved);
    uint32_t seq = htonl(open_seq++);
    memcpy(clear, &seq, 4);
    uint8_t mac[20], diff = 0;
    CC_SHA1(clear, (CC_LONG)(4 + len - 20), mac);
    for (int i = 0; i < 20; i++) diff |= mac[i] ^ clear[4 + len - 20 + i];
    size_t body = (size_t)clear[4] << 8 | clear[5];
    if (diff || body > len - 22) fail(@"The encrypted connection was damaged or tampered with.");
    memcpy(plain_buf, clear + 6, body);
    plain_at = 0; plain_len = body;
}
static void rd(void *dst, size_t n) {
    if (!open_ctx) { wire_read(dst, n); return; }
    uint8_t *d = dst;
    while (n) {
        if (plain_at == plain_len) { next_record(); continue; }
        size_t k = MIN(n, plain_len - plain_at);
        memcpy(d, plain_buf + plain_at, k);
        plain_at += k; d += k; n -= k;
    }
}
static uint8_t r8(void) { uint8_t b; rd(&b, 1); return b; }
static uint32_t r16(void) { uint8_t b[2]; rd(b, 2); return (uint32_t)b[0] << 8 | b[1]; }
static uint32_t r32(void) { uint8_t b[4]; rd(b, 4); return (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3]; }
static NSMutableData *take(size_t n, size_t cap) {
    if (n > cap) fail([NSString stringWithFormat:@"The Mac sent an impossible length (%zu bytes).", n]);
    NSMutableData *d = [NSMutableData dataWithLength:n];
    rd(d.mutableBytes, n);
    return d;
}
static void skip(size_t n) { (void)take(n, 100 << 20); }

// Reads fields out of one length-framed piece.
typedef struct { const uint8_t *p; size_t n; } Span;
static const uint8_t *cut(Span *s, size_t n) {
    if (s->n < n) fail(@"The Mac sent a message that was cut short.");
    const uint8_t *p = s->p; s->p += n; s->n -= n; return p;
}
static uint32_t c16(Span *s) { const uint8_t *p = cut(s, 2); return (uint32_t)p[0] << 8 | p[1]; }
static uint32_t c32(Span *s) { uint32_t a = c16(s); return a << 16 | c16(s); }

// ---- login
static void login(NSString *password, uint8_t wrap[16]) {
    char version[12];
    rd(version, 12);
    if (memcmp(version, "RFB 003.889\n", 12)) fail(@"That computer isn't a Mac with Screen Sharing turned on.");
    post([NSData dataWithBytes:version length:12]);
    int count = r8();
    if (!count) fail(@"The Mac refused the connection.");
    NSData *types = take((size_t)count, 255);
    // Only the login that proves the Mac's identity and never reveals the password.
    if (!memchr(types.bytes, 36, types.length)) fail(@"This Mac doesn't offer the secure login (SRP), so nothing was sent.");

    NSData *name = [account dataUsingEncoding:NSUTF8StringEncoding];
    if (!name.length || name.length > 255) fail(@"The account name is empty or too long.");
    NSMutableData *f = [NSMutableData data], *m = [NSMutableData data];
    put16(f, (uint32_t)name.length); [f appendData:name];
    put16(f, (uint32_t)name.length); [f appendData:name];
    put16(f, 0); put8(f, 0);
    put8(m, 36); put32(m, (uint32_t)f.length + 4); put32(m, (uint32_t)f.length); [m appendData:f];
    post(m); // one write: macOS 15.6 can loop and block later logins if it arrives in two pieces

    NSData *d = take(r32(), 1 << 16);
    Span s = {d.bytes, d.length};
    if (c32(&s) != s.n || *cut(&s, 1) != 0) fail(@"The Mac's login reply made no sense.");
    size_t nl = c16(&s); const uint8_t *N = cut(&s, nl);
    size_t gl = c16(&s); const uint8_t *g = cut(&s, gl);
    size_t sl = *cut(&s, 1); const uint8_t *salt = cut(&s, sl);
    size_t bl = c16(&s); const uint8_t *b = cut(&s, bl);
    uint64_t rounds = (uint64_t)c32(&s) << 32; rounds |= c32(&s);
    size_t ol = c16(&s);
    NSString *opts = [[NSString alloc] initWithBytes:cut(&s, ol) length:ol encoding:NSUTF8StringEncoding].lowercaseString;
    if (!srp_group_ok(N, nl, g, gl) || !sl || !bl || bl > SRP_LEN || rounds < 1000 || rounds > 20000000 ||
        ![opts containsString:@"mda=sha-512"] || ![opts containsString:@"kdf=salted-sha512-pbkdf2"])
        fail(@"The Mac offered weak or unknown login settings, so the password was not used.");
    uint8_t B[SRP_LEN] = {0}, a[64], A[SRP_LEN], M1[64], M2[64];
    memcpy(B + SRP_LEN - bl, b, bl);
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof a, a)) fail(@"No random numbers available.");
    const char *pw = password.UTF8String;
    bool ok = srp_respond(B, salt, sl, (uint32_t)rounds, pw, strlen(pw), a, A, M1, M2, wrap);
    memset_s(a, sizeof a, 0, sizeof a);
    if (!ok) fail(@"The Mac sent an unusable login key.");

    const char *want = "mda=SHA-512,replay_detection,kdf=SALTED-SHA512-PBKDF2";
    f = [NSMutableData data]; m = [NSMutableData data];
    put16(f, SRP_LEN); [f appendBytes:A length:SRP_LEN];
    put8(f, 64); [f appendBytes:M1 length:64];
    put16(f, (uint32_t)strlen(want)); [f appendBytes:want length:strlen(want)];
    put8(f, 0);
    put32(m, (uint32_t)f.length + 4); put32(m, (uint32_t)f.length); [m appendData:f];
    post(m);

    uint32_t len = r32();
    if (len < 8) { wrong_password = true; fail(@"That password wasn't accepted."); }
    d = take(len, 1 << 16);
    s = (Span){d.bytes, d.length};
    c32(&s);
    size_t pl = *cut(&s, 1);
    const uint8_t *proof = cut(&s, pl);
    uint8_t diff = pl != 64;
    for (size_t i = 0; i < 64 && pl == 64; i++) diff |= proof[i] ^ M2[i];
    if (diff) fail(@"That computer could not prove it is your Mac. Disconnected.");
    if (r32() != 0) { wrong_password = true; fail(@"The Mac refused the login."); }
}

// ---- input; NSEvents are read as AppKit hands them over, before Blood sees them
static _Atomic bool capturing, user_released;
static void *hotkeys;
static NSMutableDictionary<NSNumber *, NSNumber *> *held_keys;
static uint8_t buttons;
static double last_event;
static double scroll_x, scroll_y;
static NSCursor *cursor;

static uint32_t elapsed(void) {
    double now = CACurrentMediaTime(), d = last_event ? now - last_event : 0;
    last_event = now;
    return d > 4000 ? UINT32_MAX : (uint32_t)(d * 1e6);
}
static bool can_send(void) {
    pthread_mutex_lock(&mu);
    // A Mac drops whatever arrives in the first two seconds or so after a login.
    bool ok = state == LIVE && live_at && CACurrentMediaTime() - live_at > 2.6;
    pthread_mutex_unlock(&mu);
    return ok;
}
static void send_block(uint8_t flags, NSData *block) {
    dispatch_async(out, ^{
        if (!block_ctx) return;
        uint8_t m[18] = {0x10, flags};
        size_t moved = 0;
        CCCryptorUpdate(block_ctx, block.bytes, 16, m + 2, 16, &moved);
        send_now([NSData dataWithBytes:m length:18]);
    });
}
static void send_key(uint32_t sym, uint16_t code, uint16_t kind, bool down) {
    if (fast) { fast_input(down ? 3 : 4, 0, 0, code); return; }
    NSMutableData *b = [NSMutableData data];
    put8(b, 0xff); put8(b, down); put32(b, sym); put32(b, elapsed()); put16(b, 0); put16(b, kind); put16(b, code);
    send_block(3, b);
}
static uint32_t keysym(NSEvent *e) {
    switch (e.keyCode) {
        case kVK_Return: return 0xff0d; case kVK_ANSI_KeypadEnter: return 0xff8d; case kVK_Tab: return 0xff09;
        case kVK_Escape: return 0xff1b; case kVK_Delete: return 0xff08; case kVK_ForwardDelete: return 0xffff;
        case kVK_LeftArrow: return 0xff51; case kVK_UpArrow: return 0xff52; case kVK_RightArrow: return 0xff53; case kVK_DownArrow: return 0xff54;
        case kVK_Home: return 0xff50; case kVK_End: return 0xff57; case kVK_PageUp: return 0xff55; case kVK_PageDown: return 0xff56;
        case kVK_F1: return 0xffbe; case kVK_F2: return 0xffbf; case kVK_F3: return 0xffc0; case kVK_F4: return 0xffc1;
        case kVK_F5: return 0xffc2; case kVK_F6: return 0xffc3; case kVK_F7: return 0xffc4; case kVK_F8: return 0xffc5;
        case kVK_F9: return 0xffc6; case kVK_F10: return 0xffc7; case kVK_F11: return 0xffc8; case kVK_F12: return 0xffc9;
    }
    NSString *s = e.charactersIgnoringModifiers;
    if (!s.length) return 0;
    uint32_t c = [s characterAtIndex:0];
    return c < 0x100 ? c : 0x01000000 | c;
}
static void release_all(void) {
    for (NSNumber *code in held_keys.allKeys) send_key(held_keys[code].unsignedIntValue, code.unsignedShortValue, LMGetKbdType(), false);
    [held_keys removeAllObjects];
}
// Spotlight, a screenshot shortcut or any other app can swallow a key's release, and the other Mac would
// go on thinking it is held: every click a command-click. So let go of whatever isn't really down.
static void let_go(void) {
    if (!held_keys.count || getenv("SCREENSHARE_TEST_NO_LET_GO")) return;
    CGEventFlags f = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState) | CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState);
    for (NSNumber *code in held_keys.allKeys) {
        uint16_t c = code.unsignedShortValue;
        CGEventFlags mask = c == kVK_Command || c == kVK_RightCommand ? kCGEventFlagMaskCommand : c == kVK_Shift || c == kVK_RightShift ? kCGEventFlagMaskShift
            : c == kVK_Option || c == kVK_RightOption ? kCGEventFlagMaskAlternate : c == kVK_Control || c == kVK_RightControl ? kCGEventFlagMaskControl : 0;
        bool held = mask ? (f & mask) != 0 : CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, c) || CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, c);
        if (held) continue;
        send_key(held_keys[code].unsignedIntValue, c, LMGetKbdType(), false);
        [held_keys removeObjectForKey:code];
    }
}
static void key_changed(uint16_t code, uint32_t sym, bool down) {
    NSNumber *before = held_keys[@(code)];
    if (down) {
        if (!capturing || !can_send()) return;
        uint32_t s = before ? before.unsignedIntValue : sym;
        held_keys[@(code)] = @(s);
        send_key(s, code, LMGetKbdType(), true);
    } else if (before) {
        [held_keys removeObjectForKey:@(code)];
        send_key(before.unsignedIntValue, code, LMGetKbdType(), false);
    }
}
enum { MISSION_CONTROL_KEY = 160, LAUNCHPAD_KEY = 131, SPOTLIGHT_KEY = 177 };
static bool macos_drops(int64_t code) { return code == MISSION_CONTROL_KEY || code == LAUNCHPAD_KEY || code == SPOTLIGHT_KEY; }
static CFMachPortRef dropped_keys_tap;
static CGEventRef catch_dropped_key(CGEventTapProxy proxy, CGEventType type, CGEventRef e, void *unused) {
    if (type == kCGEventTapDisabledByTimeout) { if (capturing) CGEventTapEnable(dropped_keys_tap, true); return e; }
    if (type != kCGEventKeyDown && type != kCGEventKeyUp) return e;
    int64_t code = CGEventGetIntegerValueField(e, kCGKeyboardEventKeycode);
    if (!capturing || !macos_drops(code)) return e;
    dispatch_async(dispatch_get_main_queue(), ^{ key_changed((uint16_t)code, 0, type == kCGEventKeyDown); });
    return NULL;
}
static void catch_dropped_keys(bool on) {
    if (on && !dropped_keys_tap) {
        dropped_keys_tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault, CGEventMaskBit(kCGEventKeyDown) | CGEventMaskBit(kCGEventKeyUp), catch_dropped_key, NULL);
        if (!dropped_keys_tap) return;
        NSThread *t = [[NSThread alloc] initWithBlock:^{
            CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, dropped_keys_tap, 0);
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, kCFRunLoopCommonModes);
            CFRunLoopRun();
        }];
        t.qualityOfService = NSQualityOfServiceUserInteractive;
        [t start];
    }
    if (dropped_keys_tap) CGEventTapEnable(dropped_keys_tap, on);
}
static void set_title(NSString *hint) {
    bool numeric = [server rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789.:"].invertedSet].location == NSNotFound;
    win.title = [NSString stringWithFormat:@"%@ (%@)", numeric ? server : [server componentsSeparatedByString:@"."][0], hint];
}
static NSString *capture_hint(void) {
    if (!capturing) return @"click to control";
    return AXIsProcessTrusted() ? @"press both \u2318 keys to release the keyboard" : @"\u2318Tab and F3 stay on this Mac, allow Farside in Privacy & Security to send them";
}
static void set_capture(bool on) {
    if (on == capturing) return;
    capturing = on;
    if (on) {
        hotkeys = PushSymbolicHotKeyMode(kHIHotKeyModeAllDisabled);
        catch_dropped_keys(true);
    } else {
        catch_dropped_keys(false);
        release_all();
        if (hotkeys) PopSymbolicHotKeyMode(hotkeys);
        hotkeys = NULL;
    }
    set_title(capture_hint());
}
static void capture_if_in_front(void) {
    pthread_mutex_lock(&mu); bool live = state == LIVE; pthread_mutex_unlock(&mu);
    if (live && !user_released && NSApp.isActive && win.isKeyWindow) set_capture(true);
}
static void take_keyboard_back(void) {
    if (NSApp.isActive && !NSApp.keyWindow && !NSApp.modalWindow && win.isVisible) [win makeKeyWindow];
}
static IMP real_menu_shortcut;
static BOOL menu_shortcut_unless_capturing(NSMenu *menu, SEL cmd, NSEvent *e) {
    for (NSMenu *m = menu; capturing && m; m = m.supermenu) if (m == NSApp.mainMenu) return NO;
    return ((BOOL (*)(id, SEL, NSEvent *))real_menu_shortcut)(menu, cmd, e);
}
static void keep_menu_usable(void) {
    real_menu_shortcut = method_setImplementation(class_getInstanceMethod(NSMenu.class, @selector(performKeyEquivalent:)), (IMP)menu_shortcut_unless_capturing);
    void (^on)(NSNotificationName, id, void (^)(void)) = ^(NSNotificationName name, id from, void (^then)(void)) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:from queue:nil usingBlock:^(NSNotification *n) { then(); }];
    };
    on(NSApplicationDidResignActiveNotification, nil, ^{ set_capture(false); });
    on(NSApplicationDidBecomeActiveNotification, nil, ^{ capture_if_in_front(); });
    on(NSWindowDidResignKeyNotification, win, ^{ set_capture(false); });
    on(NSWindowDidBecomeKeyNotification, win, ^{ capture_if_in_front(); });
    on(NSMenuDidBeginTrackingNotification, NSApp.mainMenu, ^{ set_capture(false); });
    on(NSMenuDidEndTrackingNotification, NSApp.mainMenu, ^{ capture_if_in_front(); });
}

static CGRect fit_rect(void) { // top-left origin, points
    CGSize v = win.contentView.bounds.size;
    pthread_mutex_lock(&mu);
    CGSize p = screen_px.size;
    pthread_mutex_unlock(&mu);
    if (p.width < 1 || v.width < 1) return CGRectZero;
    double k = MIN(v.width / p.width, v.height / p.height);
    CGSize s = {p.width * k, p.height * k};
    return CGRectMake((v.width - s.width) / 2, (v.height - s.height) / 2, s.width, s.height);
}
static bool locate(NSEvent *e, uint16_t *x, uint16_t *y) {
    CGRect r = fit_rect();
    if (r.size.width < 1) return false;
    NSPoint p = [win.contentView convertPoint:e.locationInWindow fromView:nil];
    if (!win.contentView.isFlipped) p.y = win.contentView.bounds.size.height - p.y;
    bool inside = CGRectContainsPoint(r, p);
    pthread_mutex_lock(&mu);
    CGRect s = screen_px;
    pthread_mutex_unlock(&mu);
    *x = (uint16_t)(s.origin.x + MIN(MAX((p.x - r.origin.x) / r.size.width, 0) * s.size.width, s.size.width - 1));
    *y = (uint16_t)(s.origin.y + MIN(MAX((p.y - r.origin.y) / r.size.height, 0) * s.size.height, s.size.height - 1));
    return inside;
}
static int click_count = 1;
static void send_pointer(uint16_t x, uint16_t y) {
    if (fast) {
        static uint8_t before;
        double a = x / MAX(screen_px.size.width - 1, 1), b = y / MAX(screen_px.size.height - 1, 1);
        uint8_t changed = before ^ buttons;
        if (!changed) fast_input(0, a, b, 0);
        for (int i = 0; i < 3; i++) if (changed >> i & 1) fast_input(buttons >> i & 1 ? 1 : 2, a, b, (uint32_t)click_count << 8 | i);
        before = buttons;
        return;
    }
    NSMutableData *b = [NSMutableData dataWithLength:6];
    put32(b, elapsed()); put8(b, 0xff); put8(b, buttons); put16(b, x); put16(b, y);
    send_block(0, b);
}
static uint32_t phase(NSEventPhase p, bool momentum) {
    if (p & NSEventPhaseBegan) return 1;
    if (p & (NSEventPhaseChanged | NSEventPhaseStationary)) return 2;
    if (p & NSEventPhaseEnded) return momentum ? 3 : 4;
    if (p & NSEventPhaseCancelled) return momentum ? 3 : 8;
    return p & NSEventPhaseMayBegin ? 128 : 0;
}
static void send_scroll(NSEvent *e, uint16_t x, uint16_t y) {
    double k = e.hasPreciseScrollingDeltas ? 1 : 10;
    if (fast) { if (e.scrollingDeltaX || e.scrollingDeltaY) fast_input(5, e.scrollingDeltaX * k, e.scrollingDeltaY * k, 0); return; }
    scroll_x += e.scrollingDeltaX * k; scroll_y += e.scrollingDeltaY * k;
    int32_t dx = (int32_t)scroll_x, dy = (int32_t)scroll_y;
    uint32_t p = phase(e.phase, false), mo = phase(e.momentumPhase, true);
    if (!dx && !dy && (!p || p == 2) && (!mo || mo == 2)) return;
    scroll_x -= dx; scroll_y -= dy;
    int32_t axis[3] = {dx, dy, 0};
    NSMutableData *m = [NSMutableData data];
    put8(m, 0x17); put8(m, 0); put16(m, 54); put16(m, 1); put16(m, 11);
    for (int i = 0; i < 3; i++) put16(m, (uint32_t)(axis[i] / 10));
    for (int i = 0; i < 3; i++) put32(m, (uint32_t)(int32_t)((int64_t)axis[i] * 65536 / 10));
    for (int i = 0; i < 3; i++) put32(m, (uint32_t)axis[i]);
    put32(m, p); put32(m, mo); put32(m, 0);
    put32(m, (e.hasPreciseScrollingDeltas ? 2 : 0) | (e.isDirectionInvertedFromDevice ? 4 : 0));
    put16(m, x); put16(m, y);
    post(m);
}

static void modifiers(NSEvent *e) {
    static const struct { uint16_t code; uint32_t bit, sym; } keys[] = {
        {kVK_Shift, 0x2, 0xffe1}, {kVK_RightShift, 0x4, 0xffe2}, {kVK_Control, 0x1, 0xffe3}, {kVK_RightControl, 0x2000, 0xffe4},
        {kVK_Option, 0x20, 0xffe7}, {kVK_RightOption, 0x40, 0xffe8}, {kVK_Command, 0x8, 0xffeb}, {kVK_RightCommand, 0x10, 0xffec},
    };
    NSUInteger f = e.modifierFlags;
    static bool both_before;
    bool both = (f & 0x18) == 0x18;
    if (both && !both_before) {
        both_before = true;
        user_released = capturing;
        set_capture(!capturing);
        return;
    }
    both_before = both;
    if (!capturing || !can_send()) return;
    if (e.keyCode == kVK_CapsLock) {
        send_key(0xffe5, kVK_CapsLock, LMGetKbdType(), true);
        send_key(0xffe5, kVK_CapsLock, LMGetKbdType(), false);
        return;
    }
    for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++) {
        if (keys[i].code != e.keyCode) continue;
        NSNumber *code = @(e.keyCode);
        bool down = (f & keys[i].bit) != 0;
        if (down == (held_keys[code] != nil)) return;
        if (down) held_keys[code] = @(keys[i].sym); else [held_keys removeObjectForKey:code];
        send_key(keys[i].sym, e.keyCode, LMGetKbdType(), down);
    }
}

static void observe(NSEvent *e) {
    bool loose = testing && e.type == NSEventTypeScrollWheel && !e.window; // a synthetic scroll has no window
    if (e.window != win && !loose && !(e.type == NSEventTypeFlagsChanged && win.isKeyWindow)) return;
    uint16_t x, y;
    switch (e.type) {
        case NSEventTypeFlagsChanged: modifiers(e); break;
        case NSEventTypeKeyDown: key_changed(e.keyCode, keysym(e), true); break;
        case NSEventTypeKeyUp: key_changed(e.keyCode, 0, false); break;
        case NSEventTypeLeftMouseDown: case NSEventTypeRightMouseDown: case NSEventTypeOtherMouseDown: {
            if (!locate(e, &x, &y)) break; // title bar
            if (!capturing) { user_released = false; set_capture(true); }
            if (!can_send()) break;
            let_go();
            click_count = (int)MAX(e.clickCount, 1);
            buttons |= e.type == NSEventTypeLeftMouseDown ? 1 : e.type == NSEventTypeRightMouseDown ? 2 : 4;
            send_pointer(x, y);
            break;
        }
        case NSEventTypeLeftMouseUp: case NSEventTypeRightMouseUp: case NSEventTypeOtherMouseUp: {
            uint8_t bit = e.type == NSEventTypeLeftMouseUp ? 1 : e.type == NSEventTypeRightMouseUp ? 2 : 4;
            if (!(buttons & bit)) break;
            buttons &= ~bit;
            locate(e, &x, &y);
            send_pointer(x, y);
            break;
        }
        case NSEventTypeMouseMoved: case NSEventTypeLeftMouseDragged: case NSEventTypeRightMouseDragged: case NSEventTypeOtherMouseDragged: {
            bool inside = locate(e, &x, &y);
            if (!capturing || !can_send() || (!inside && !buttons)) break;
            send_pointer(x, y);
            if (inside) [cursor set];
            break;
        }
        case NSEventTypeScrollWheel:
            if (locate(e, &x, &y) && capturing && can_send()) send_scroll(e, x, y);
            break;
        default: break;
    }
}
static IMP real_next_event;
static NSEvent *hooked_next(id self, SEL cmd, NSEventMask mask, NSDate *until, NSRunLoopMode mode, BOOL dequeue) {
    NSEvent *e = ((NSEvent *(*)(id, SEL, NSEventMask, NSDate *, NSRunLoopMode, BOOL))real_next_event)(self, cmd, mask, until, mode, dequeue);
    if (e && dequeue) observe(e);
    return e;
}

// ---- picture
static void set_layout(int w, int h, CGRect screen) {
    pthread_mutex_lock(&mu);
    if (w != fb_w || h != fb_h) {
        for (int i = 0; i < BUFS; i++) { if (bufs[i]) CVPixelBufferRelease(bufs[i]); bufs[i] = NULL; }
        newest = NULL;
        free(master);
        master = calloc((size_t)w * h, 4);
        fb_w = w; fb_h = h;
        screen_px = CGRectNull; // sizes the shown buffers below
    }
    if (!CGRectEqualToRect(screen, screen_px)) {
        screen_px = screen;
        newest = NULL;
        NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{}, (id)kCVPixelBufferMetalCompatibilityKey: @YES };
        for (int i = 0; i < BUFS; i++) {
            if (bufs[i]) CVPixelBufferRelease(bufs[i]);
            bufs[i] = NULL;
            CVPixelBufferCreate(NULL, (size_t)screen.size.width, (size_t)screen.size.height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attrs, &bufs[i]);
            stale[i] = screen;
        }
    }
    bool ok = master && bufs[BUFS - 1];
    pthread_mutex_unlock(&mu);
    if (!ok) fail(@"Not enough memory for the Mac's screen.");
}
static void publish(CGRect damage) {
    damage = CGRectIntersection(damage, screen_px);
    if (CGRectIsEmpty(damage)) return;
    pthread_mutex_lock(&mu);
    int pick = -1;
    for (int i = 0; i < BUFS; i++) {
        stale[i] = CGRectIsEmpty(stale[i]) ? damage : CGRectUnion(stale[i], damage);
        if (pick < 0 && bufs[i] != newest && bufs[i] != held && bufs[i] != held_before) pick = i;
    }
    CVPixelBufferRef b = bufs[pick];
    pthread_mutex_unlock(&mu); // only this thread writes master or replaces bufs
    CVPixelBufferLockBaseAddress(b, 0);
    uint8_t *base = CVPixelBufferGetBaseAddress(b);
    size_t row = CVPixelBufferGetBytesPerRow(b);
    CGRect s = stale[pick];
    int x0 = (int)s.origin.x, w = (int)s.size.width, ox = (int)screen_px.origin.x, oy = (int)screen_px.origin.y;
    for (int y = (int)s.origin.y; y < (int)CGRectGetMaxY(s); y++) {
        const uint32_t *from = (const uint32_t *)master + (size_t)y * fb_w + x0;
        uint32_t *to = (uint32_t *)(base + (size_t)(y - oy) * row) + (x0 - ox);
        for (int x = 0; x < w; x++) to[x] = from[x] | 0xff000000u; // the Mac leaves alpha unset
    }
    CVPixelBufferUnlockBaseAddress(b, 0);
    pthread_mutex_lock(&mu);
    stale[pick] = CGRectNull;
    newest = b;
    frames++;
    if (!live_at) live_at = CACurrentMediaTime();
    pthread_mutex_unlock(&mu);
    wake();
}
uint64_t ss_take(void) {
    pthread_mutex_lock(&mu);
    CVPixelBufferRef p = newest;
    newest = NULL;
    if (p) {
        if (held_before) CVPixelBufferRelease(held_before);
        held_before = held;
        held = CVPixelBufferRetain(p);
        taken++;
    }
    pthread_mutex_unlock(&mu);
    return (uint64_t)p;
}
static uint64_t pack(double v) { return (uint64_t)(MIN(MAX(v, 0), 4095) * 16) & 0xffff; }
uint64_t ss_fit(void) { CGRect r = fit_rect(); return pack(r.origin.x) << 48 | pack(r.origin.y) << 32 | pack(r.size.width) << 16 | pack(r.size.height); }
uint64_t ss_size(void) { CGSize s = win.contentView.bounds.size; return pack(s.width) << 16 | pack(s.height); }
uint64_t ss_testing(void) { return testing; }

// ---- messages after login
static z_stream pixels_z;
static bool pixels_open;
static NSMutableDictionary<NSNumber *, NSCursor *> *cursors;
static bool chose_screen;

static void inflate_pixels(NSData *in, uint8_t *to, size_t want) {
    pixels_z.next_in = (Bytef *)in.bytes; pixels_z.avail_in = (uInt)in.length;
    pixels_z.next_out = to; pixels_z.avail_out = (uInt)want;
    int st = inflate(&pixels_z, Z_SYNC_FLUSH);
    if ((st != Z_OK && st != Z_BUF_ERROR) || pixels_z.avail_out) fail(@"The Mac's picture could not be decompressed.");
}
static void got_cursor(int hx, int hy, int w, int h) {
    uint32_t cache = r32();
    NSData *z = take(r32(), 1 << 20);
    if (z.length) {
        if (w < 1 || h < 1 || w > 512 || h > 512) return;
        uLongf n = (uLongf)w * h * 5;
        NSMutableData *raw = [NSMutableData dataWithLength:n];
        // The stream may end in a flush rather than an end marker, so uncompress() won't do.
        z_stream s = {0};
        inflateInit(&s);
        s.next_in = (Bytef *)z.bytes; s.avail_in = (uInt)z.length; s.next_out = raw.mutableBytes; s.avail_out = (uInt)n;
        inflate(&s, Z_SYNC_FLUSH);
        bool whole = !s.avail_out;
        inflateEnd(&s);
        if (!whole) return;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:w * 4 bitsPerPixel:32];
        const uint8_t *px = raw.bytes, *al = px + (size_t)w * h * 4;
        uint8_t *o = rep.bitmapData;
        for (int i = 0; i < w * h; i++) {
            uint8_t a = al[i];
            o[4 * i] = MIN(px[4 * i + 2], a); o[4 * i + 1] = MIN(px[4 * i + 1], a); o[4 * i + 2] = MIN(px[4 * i], a); o[4 * i + 3] = a;
        }
        NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(w, h)];
        [img addRepresentation:rep];
        if (cursors.count >= 256) [cursors removeAllObjects];
        cursors[@(cache)] = [[NSCursor alloc] initWithImage:img hotSpot:NSMakePoint(MIN(hx, w), MIN(hy, h))];
    }
    NSCursor *c = cursors[@(cache)];
    if (c) dispatch_async(dispatch_get_main_queue(), ^{ cursor = c; if (capturing) [c set]; });
}
static void got_layout(void) {
    NSData *d = take(r16(), 65535);
    Span s = {d.bytes, d.length};
    cut(&s, 6);
    int w = (int)c16(&s), h = (int)c16(&s);
    uint32_t current = c32(&s);
    c32(&s);
    int n = (int)c16(&s);
    if (w < 1 || h < 1 || (long)w * h > 1 << 26) return;
    CGRect screen = CGRectMake(0, 0, w, h);
    uint32_t main_id = 0;
    int pw = 0, ph = 0;
    for (int i = 0; i < n; i++) {
        Span r = {cut(&s, 0x38), 0x38};
        cut(&r, 16);
        uint32_t ident = c32(&r);
        int pt = (int16_t)c16(&r), pl = (int16_t)c16(&r), pb = (int16_t)c16(&r), pr = (int16_t)c16(&r);
        int t = (int16_t)c16(&r), l = (int16_t)c16(&r), b = (int16_t)c16(&r), rt = (int16_t)c16(&r);
        uint32_t flags = c32(&r);
        if (flags & 1 || n == 1) {
            main_id = ident; pw = pr - pl; ph = pb - pt;
            CGRect mine = CGRectIntersection(CGRectMake(l, t, rt - l, b - t), CGRectMake(0, 0, w, h));
            if (!CGRectIsEmpty(mine)) screen = mine;
        }
    }
    fprintf(stderr, "layout: framebuffer %dx%d, %d screen(s), main %dx%d px (%dx%d pt)\n", w, h, n, (int)screen.size.width, (int)screen.size.height, pw, ph);
    if (n > 1 && current == UINT32_MAX && main_id && !chose_screen) {
        chose_screen = true;
        NSMutableData *m = [NSMutableData data];
        put8(m, 0x0d); put8(m, 0); put16(m, 0); put32(m, main_id);
        post(m); // ask for the main screen alone; another layout follows
    }
    set_layout(w, h, screen);
    NSMutableData *m = [NSMutableData data];
    put8(m, 3); put8(m, 0); put16(m, 0); put16(m, 0); put16(m, (uint32_t)w); put16(m, (uint32_t)h);
    put8(m, 9); put8(m, 0); put16(m, 1); put32(m, 0); put16(m, 0); put16(m, 0); put16(m, (uint32_t)w); put16(m, (uint32_t)h);
    post(m); // the whole picture now, then changes as they happen
}
static void got_update(void) {
    skip(1);
    int count = (int)r16();
    CGRect damage = CGRectNull;
    static uint8_t *scratch;
    static size_t scratch_cap;
    for (int i = 0; i < count; i++) {
        int x = (int)r16(), y = (int)r16(), w = (int)r16(), h = (int)r16();
        int32_t enc = (int32_t)r32();
        if (enc == 0 || enc == 6) {
            if (!master || x + w > fb_w || y + h > fb_h) fail(@"The Mac sent a picture that doesn't fit its own screen.");
            size_t want = (size_t)w * h * 4;
            if (want > scratch_cap) { free(scratch); scratch = malloc(want); scratch_cap = scratch ? want : 0; if (!scratch) fail(@"Not enough memory for the Mac's screen."); }
            if (enc == 0) rd(scratch, want);
            else { NSData *z = take(r32(), 256 << 20); if (want) inflate_pixels(z, scratch, want); }
            for (int r = 0; r < h; r++) memcpy(master + ((size_t)(y + r) * fb_w + x) * 4, scratch + (size_t)r * w * 4, (size_t)w * 4);
            if (want) damage = CGRectUnion(damage, CGRectMake(x, y, w, h));
        } else switch (enc) {
            case 0x450: got_cursor(x, y, w, h); break;
            case 0x451: got_layout(); break;
            case 0x44c: case -223: break;
            case -224: i = count; break;
            case 0x44d: { skip(8); skip((size_t)r16() * 0x1c); break; }
            case 0x44e: case 0x453: case 0x455: case 0x456: skip(r16()); break;
            default: fail([NSString stringWithFormat:@"The Mac sent picture type 0x%x, which this app can't read.", enc]);
        }
    }
    if (!CGRectIsNull(damage)) publish(damage);
}
static void got_message(void) {
    int type = r8();
    switch (type) {
        case 0x00: got_update(); break;
        case 0x02: break;
        case 0x03: skip(3); skip(r32()); break;
        case 0x14: skip(1); skip(r16()); break;
        case 0x15: { skip(12); uint32_t n = r16(); skip((n >> 8 | n << 8) & 0xffff); break; }
        case 0x1e: skip(7); skip(r32()); break;
        case 0x1f: skip(11); skip(r32()); break;
        case 0x20: skip(11); skip(r32()); break;
        case 0x22: skip(1); skip(r32()); break;
        case 0x23: { skip(1); uint32_t n = r16(); skip(MAX(n, 14)); break; }
        case 0x51: skip(1); skip(r32()); break;
        default: fail([NSString stringWithFormat:@"The Mac sent message type 0x%02x, which this app can't read.", type]);
    }
}

// ---- opening
static int dial(void) {
    struct addrinfo hint = {.ai_socktype = SOCK_STREAM}, *list = NULL;
    if (getaddrinfo(server.UTF8String, port.UTF8String, &hint, &list)) fail(@"Can't find that Mac. Check the address and your network or VPN.");
    int fd = -1;
    for (struct addrinfo *a = list; a; a = a->ai_next) {
        fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        if (fd < 0) continue;
        int one = 1, wait = 15;
        struct timeval quiet = {.tv_sec = 20}; // a Mac says something every 2 to 4 seconds
        setsockopt(fd, IPPROTO_TCP, TCP_CONNECTIONTIMEOUT, &wait, sizeof wait);
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &quiet, sizeof quiet);
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &quiet, sizeof quiet);
        if (!connect(fd, a->ai_addr, a->ai_addrlen)) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(list);
    if (fd < 0) fail(@"The Mac didn't answer.");
    return fd;
}
static void set_encodings(void) {
    static const int32_t list[] = {0, 0x44c, 0x44d, 0x44f, 0x450, 0x451, 0x453, 0x455, -223, -224, 6};
    NSMutableData *m = [NSMutableData data];
    static const uint8_t format[20] = {0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0};
    [m appendBytes:format length:20];
    int n = sizeof list / 4;
    put8(m, 2); put8(m, 0); put16(m, (uint32_t)n);
    for (int i = 0; i < n; i++) put32(m, (uint32_t)list[i]);
    static const uint8_t every_screen[8] = {0x0d, 1};
    [m appendBytes:every_screen length:8];
    post(m);
}
static void open_session(NSString *password) {
    sock = dial();
    double t0 = CACurrentMediaTime();
    uint8_t wrap[16];
    login(password, wrap);
    static const uint8_t hello = 0x81;
    post([NSData dataWithBytes:&hello length:1]);
    int w = (int)r16(), h = (int)r16();
    skip(16);
    NSData *name = take(r32(), 4096);
    Span s = {name.bytes, name.length};
    if (name.length < 22 || c16(&s) != 0) fail(@"The Mac answered in a form this app doesn't know.");
    uint32_t flags = c32(&s);
    const uint8_t *accepts = cut(&s, 16);
#define ACCEPTS(t) (accepts[(t) / 8] & (0x80 >> ((t) % 8)))
    if (!ACCEPTS(0x12) || !ACCEPTS(0x10)) fail(@"The Mac won't encrypt the session, so it was stopped.");
    if (flags & 1) fail(@"This account may only watch the Mac, not control it.");

    NSMutableData *m = [NSMutableData data];
    put8(m, 0x21); put8(m, 0); put16(m, 62); put16(m, 1); put32(m, 2);
    for (int i = 0; i < 6; i++) put32(m, (uint32_t[]){6, 1, 0, 26, 6, 2}[i]);
    uint8_t handles[32] = {[0] = 0xb0, [2] = 0x0c, [3] = 0x03, [4] = 0x90, [10] = 0x40};
    [m appendBytes:handles length:32];
    static const uint8_t rest[] = {
        0x0a, 0, 0, 1,                              // control
        0x15, 0, 0, 1, 0, 0, 0, 0,                  // status messages
        0x12, 0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 1,      // start encryption
        0x12, 0, 0, 2, 0, 1, 0, 0,                  // and in this direction
    };
    [m appendBytes:rest length:sizeof rest];
    post(m);

    for (;;) { // until the new key; only small status messages may come first
        int type = r8();
        if (type == 0x14) { skip(1); skip(r16()); continue; }
        if (type == 0x02) continue;
        if (type != 0) fail(@"The Mac sent something unexpected before encryption started.");
        skip(1);
        uint32_t n = r16();
        if (n == 0) continue;
        skip(8);
        if (n != 1 || r32() != 0x44f) fail(@"The Mac sent a picture before encryption started.");
        break;
    }
    uint8_t body[36], key[16], iv[16];
    size_t moved;
    rd(body, 36);
    CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionECBMode, wrap, 16, NULL, body + 4, 16, key, 16, &moved);
    CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionECBMode, wrap, 16, NULL, body + 20, 16, iv, 16, &moved);
    memset_s(wrap, sizeof wrap, 0, sizeof wrap);
    NSData *k = [NSData dataWithBytes:key length:16], *v = [NSData dataWithBytes:iv length:16];
    CCCryptorCreateWithMode(kCCDecrypt, kCCModeCBC, kCCAlgorithmAES, ccNoPadding, iv, key, 16, NULL, 0, 0, 0, &open_ctx);
    memset_s(key, sizeof key, 0, sizeof key); memset_s(iv, sizeof iv, 0, sizeof iv);
    dispatch_async(out, ^{
        CCCryptorCreateWithMode(kCCEncrypt, kCCModeCBC, kCCAlgorithmAES, ccNoPadding, v.bytes, k.bytes, 16, NULL, 0, 0, 0, &seal_ctx);
        CCCryptorCreateWithMode(kCCEncrypt, kCCModeECB, kCCAlgorithmAES, ccNoPadding, NULL, k.bytes, 16, NULL, 0, 0, 0, &block_ctx);
    });
    fprintf(stderr, "logged in and encrypted in %.2f s, screen %dx%d\n", CACurrentMediaTime() - t0, w, h);
    pthread_mutex_lock(&mu);
    state = LIVE;
    pthread_mutex_unlock(&mu);
    set_encodings();
}
static void close_session(void) { // on the session thread, or once it has ended
    int fd = sock;
    dispatch_sync(out, ^{
        sock = -1;
        if (fd >= 0) close(fd);
        if (seal_ctx) CCCryptorRelease(seal_ctx);
        if (block_ctx) CCCryptorRelease(block_ctx);
        seal_ctx = block_ctx = NULL;
        seal_seq = 0;
    });
    if (open_ctx) CCCryptorRelease(open_ctx);
    open_ctx = NULL;
    open_seq = 0;
    wire_at = wire_len = plain_at = plain_len = 0;
    if (pixels_open) inflateEnd(&pixels_z);
    pixels_open = false;
    chose_screen = false;
}
static void begin(NSString *password) {
    pthread_mutex_lock(&mu);
    state = CONNECTING; problem = nil; wrong_password = false; live_at = 0; frames = taken = 0;
    pthread_mutex_unlock(&mu);
    set_title(@"connecting\u2026");
    NSThread *t = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            NSString *why = nil;
            @try {
                memset(&pixels_z, 0, sizeof pixels_z);
                pixels_open = inflateInit(&pixels_z) == Z_OK;
                open_session(password);
                for (;;) @autoreleasepool { got_message(); }
            } @catch (NSException *e) { why = e.reason; }
            close_session();
            pthread_mutex_lock(&mu);
            state = FAILED; problem = why;
            pthread_mutex_unlock(&mu);
            wake();
        }
    }];
    t.stackSize = 1 << 20;
    t.qualityOfService = NSQualityOfServiceUserInteractive;
    [t start];
}

// ---- called by Blood on the main thread
static NSUserDefaults *saved; // address and account only, never the password
// One key per paired Mac, in a file only this account can read.
static NSString *key_path(NSString *mac) {
    NSCharacterSet *odd = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz0123456789.-_"].invertedSet;
    NSString *name = [[mac.lowercaseString componentsSeparatedByCharactersInSet:odd] componentsJoinedByString:@"_"];
    return [NSHomeDirectory() stringByAppendingPathComponent:[@".config/mac-screen-sharing/keys" stringByAppendingPathComponent:[name stringByAppendingString:@".key"]]];
}
static NSData *key_for(NSString *mac) {
    NSData *k = mac.length ? [NSData dataWithContentsOfFile:key_path(mac)] : nil;
    return k.length == 32 ? k : nil;
}
static bool keep_key(NSString *mac, NSData *k) {
    NSString *p = key_path(mac), *dir = p.stringByDeletingLastPathComponent;
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    return [NSFileManager.defaultManager createFileAtPath:p contents:k attributes:@{ NSFilePosixPermissions: @0600 }];
}
static void fast_cursor(void *c) { cursor = (__bridge_transfer NSCursor *)c; if (capturing) [cursor set]; }
static bool begin_fast(NSData *k) {
    const char *p = getenv("SCREENSHARE_FAST_PORT");
    pthread_mutex_lock(&mu);
    state = CONNECTING; problem = nil; wrong_password = false; live_at = 0; frames = taken = 0;
    pthread_mutex_unlock(&mu);
    set_title(@"connecting\u2026");
    fast = fast_open((__bridge void *)win, server.UTF8String, p ? (uint16_t)atoi(p) : 60003, k.bytes, fast_cursor) != 0;
    fast_deadline = CACurrentMediaTime() + 4;
    return fast;
}
// Follows our own link. Returns why it can't be used, once, or nil.
static NSString *watch_fast(void) {
    static int before;
    int now = fast_state();
    if (now == 3) {
        double w, h;
        fast_size(&w, &h);
        pthread_mutex_lock(&mu);
        screen_px = CGRectMake(0, 0, w, h);
        frames = taken = fast_shown();
        if (state != LIVE) { state = LIVE; live_at = CACurrentMediaTime() - 10; }
        pthread_mutex_unlock(&mu);
        if (before != 3 && fast_deadline == 0) set_title(capture_hint());
        fast_deadline = 0;
    } else if (before == 3) {
        set_title(@"connection lost, trying again\u2026"); // the link keeps calling until the other Mac answers
    }
    before = now;
    if (!fast_deadline || CACurrentMediaTime() < fast_deadline) return nil;
    fast_close();
    fast = false; before = 0;
    pthread_mutex_lock(&mu); state = IDLE; pthread_mutex_unlock(&mu);
    return now == 1 ? @"Farside Host didn't answer on that Mac. Check that it's running there and that the pairing code is right, or log in with your account to use Apple's built-in sharing."
                    : @"That Mac answered but sent no picture. Check that Farside Host is allowed to record the screen there.";
}
static NSTextField *field(NSView *box, NSString *label, double y, Class kind, NSString *value) {
    NSTextField *l = [NSTextField labelWithString:label];
    l.frame = NSMakeRect(0, y + 3, 70, 18);
    l.alignment = NSTextAlignmentRight;
    NSTextField *f = [[kind alloc] initWithFrame:NSMakeRect(78, y, 232, 24)];
    f.stringValue = value;
    [box addSubview:l];
    [box addSubview:f];
    return f;
}
static bool ask(NSString *note) {
    for (;;) {
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = @"Connect to a Mac";
        a.informativeText = [NSString stringWithFormat:@"%@If that Mac runs Farside Host, type its pairing code (once). Otherwise use the account you log in to it with. The password is kept only while this app is open.", note ? [note stringByAppendingString:@"\n\n"] : @""];
        NSView *box = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 310, 134)];
        NSTextField *mac = field(box, @"Address", 108, NSTextField.class, server), *who = field(box, @"Account", 34, NSTextField.class, account);
        NSTextField *pw = field(box, @"Password", 2, NSSecureTextField.class, @""), *code = field(box, @"Pair code", 76, NSTextField.class, @"");
        code.placeholderString = key_for(server) ? @"already paired" : @"XXXXX-XXXXX-XXXXX-XXXXX";
        mac.nextKeyView = code; code.nextKeyView = who; who.nextKeyView = pw; pw.nextKeyView = mac;
        a.accessoryView = box;
        [a addButtonWithTitle:@"Connect"];
        [a addButtonWithTitle:@"Quit"];
        a.window.initialFirstResponder = !server.length ? mac : code;
        [NSApp activateIgnoringOtherApps:YES];
        if ([a runModal] != NSAlertFirstButtonReturn) return false;
        NSCharacterSet *blank = NSCharacterSet.whitespaceAndNewlineCharacterSet;
        server = [mac.stringValue stringByTrimmingCharactersInSet:blank];
        account = [who.stringValue stringByTrimmingCharactersInSet:blank];
        NSString *secret = pw.stringValue;
        pw.stringValue = @"";
        NSString *typed = [code.stringValue stringByTrimmingCharactersInSet:blank];
        if (server.length && (typed.length || (!secret.length && key_for(server)))) {
            NSData *k = key_for(server);
            if (typed.length) {
                uint8_t raw[32];
                if (!fast_pair(typed.UTF8String, raw)) { note = @"That pairing code isn't complete. It has 20 letters and numbers."; continue; }
                k = [NSData dataWithBytes:raw length:32];
                memset_s(raw, 32, 0, 32);
                if (!keep_key(server, k)) { note = @"The pairing couldn't be saved on this Mac."; continue; }
            }
            [saved setObject:server forKey:@"address"];
            if (begin_fast(k)) return true;
            note = @"That address couldn't be found.";
            continue;
        }
        if (!server.length || !account.length) { note = @"Enter the Mac's address and your account name."; continue; }
        [saved setObject:server forKey:@"address"];
        [saved setObject:account forKey:@"account"];
        begin(secret);
        return true;
    }
}
@interface ShortcutSetup : NSObject
@end
@implementation ShortcutSetup
- (void)openSettings {
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt: @YES });
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
- (void)continueOnceAllowed:(NSTimer *)t { if (AXIsProcessTrusted()) { [t invalidate]; [NSApp stopModalWithCode:NSModalResponseContinue]; } }
@end
static void set_up_shortcuts(void) {
    if (AXIsProcessTrusted() || [saved boolForKey:@"skipShortcutSetup"]) return;
    ShortcutSetup *setup = [[ShortcutSetup alloc] init];
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Send your shortcuts to the other Mac";
    a.informativeText = @"macOS keeps shortcuts like \u2318Tab, \u2318Space and F3 on this Mac until you allow Farside to pass them on.\n\nClick Open Settings, then turn on Farside in the list. This window closes by itself once it's on.\n\nmacOS calls this full control of your Mac. Farside uses it only to pass your keys on while you're controlling the other Mac.";
    NSButton *open = [a addButtonWithTitle:@"Open Settings"];
    [a addButtonWithTitle:@"Not Now"];
    open.target = setup; open.action = @selector(openSettings);
    a.showsSuppressionButton = YES;
    a.suppressionButton.title = @"Don't ask again";
    NSTimer *t = [NSTimer timerWithTimeInterval:0.5 target:setup selector:@selector(continueOnceAllowed:) userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:t forMode:NSModalPanelRunLoopMode];
    [NSApp activateIgnoringOtherApps:YES];
    NSModalResponse answer = [a runModal];
    [t invalidate]; [a.window orderOut:nil];
    if (answer == NSAlertSecondButtonReturn && a.suppressionButton.state == NSControlStateValueOn) [saved setBool:YES forKey:@"skipShortcutSetup"];
    [NSApp activateIgnoringOtherApps:YES];
}
static NSString *setting(const char *name, NSString *otherwise) { const char *v = getenv(name); return v && *v ? @(v) : otherwise; }

uint64_t ss_start(uint64_t h) {
    host_id = h;
    win = (__bridge NSWindow *)(void *)blood_mac_nswindow(h);
    if (!win) return 0;
    saved = [[NSUserDefaults alloc] initWithSuiteName:@"mac-screen-sharing"];
    server = setting("SCREENSHARE_HOST", [saved stringForKey:@"address"] ?: @"");
    port = setting("SCREENSHARE_PORT", @"5900");
    account = setting("SCREENSHARE_USER", [saved stringForKey:@"account"] ?: NSUserName());
    out = dispatch_queue_create("send", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    held_keys = [NSMutableDictionary dictionary];
    cursors = [NSMutableDictionary dictionary];
    wire = malloc(WIRE_CAP); plain_buf = malloc(65536);
    win.acceptsMouseMovedEvents = YES;
    Method m = class_getInstanceMethod([NSApplication class], @selector(nextEventMatchingMask:untilDate:inMode:dequeue:));
    real_next_event = method_setImplementation(m, (IMP)hooked_next);
    keep_menu_usable();
    // The stand-in server on this Mac may be given a password this way; a real Mac never.
    const char *pw = getenv("SCREENSHARE_TEST_PASSWORD");
    if (pw && *pw && [server isEqualToString:@"127.0.0.1"]) {
        testing = true;
        test_until = CACurrentMediaTime() + setting("SCREENSHARE_TEST_SECONDS", @"8").doubleValue;
        begin(@(pw));
        return 1;
    }
    // The same for a test sender on this Mac.
    const char *tk = getenv("SCREENSHARE_FAST_TEST_KEY");
    if (tk && [server isEqualToString:@"127.0.0.1"]) {
        testing = true;
        test_until = CACurrentMediaTime() + setting("SCREENSHARE_TEST_SECONDS", @"8").doubleValue;
        NSData *k = [NSData dataWithContentsOfFile:@(tk)];
        return k.length == 32 && begin_fast(k);
    }
    if (!fast_installed()) return 0;
    set_up_shortcuts();
    NSData *paired = key_for(server);
    if (paired && begin_fast(paired)) return 1;
    return ask(nil) ? 1 : 0;
}

static void test_input(void);
uint64_t ss_tick(void) {
    static bool was_live;
    static int last_frames;
    static double last_report;
    if (fast) {
        NSString *no = watch_fast();
        if (no) {
            was_live = false;
            set_capture(false);
            fprintf(stderr, "ended: %s\n", no.UTF8String);
            return !testing && ask(no) ? 1 : 0;
        }
    }
    pthread_mutex_lock(&mu);
    State st = state; NSString *why = problem; bool wrong = wrong_password; bool pictured = live_at != 0; int f = frames;
    if (st == FAILED) state = IDLE;
    pthread_mutex_unlock(&mu);
    if (st == LIVE && pictured && !was_live) {
        was_live = true;
        user_released = false;
        capture_if_in_front();
        set_title(capture_hint());
    }
    double now = CACurrentMediaTime();
    if (now - last_report > 5) {
        if (last_report && f > last_frames) fprintf(stderr, "%.1f pictures a second\n", (f - last_frames) / (now - last_report));
        last_report = now; last_frames = f;
    }
    if (st == FAILED) {
        was_live = false;
        set_capture(false);
        fprintf(stderr, "ended: %s\n", why.UTF8String);
        if (testing) return 0;
        (void)wrong;
        return ask(why) ? 1 : 0;
    }
    let_go();
    take_keyboard_back();
    if (testing) {
        if (now > test_until) return 0;
        test_input();
    }
    return 1;
}
uint64_t ss_stop(void) {
    set_capture(false);
    if (fast) { usleep(30000); fast_close(); }
    pthread_mutex_lock(&mu);
    bool good = state == LIVE && frames > 0;
    fprintf(stderr, "pictures received %d, shown %d\n", frames, taken);
    pthread_mutex_unlock(&mu);
    dispatch_sync(out, ^{ if (sock >= 0) shutdown(sock, SHUT_RDWR); });
    return good || !testing ? 0 : 1;
}

// Test only: events go to this process and nowhere else.
static void test_input(void) {
    static int step;
    static double next;
    double now = CACurrentMediaTime();
    if (!can_send() || now < next) return;
    next = now + 0.15;
    if (step == 0 && !(NSApp.isActive && win.isKeyWindow)) { [NSApp activateIgnoringOtherApps:YES]; [win makeKeyAndOrderFront:nil]; return; }
    CGRect r = fit_rect();
    NSSize v = win.contentView.bounds.size;
    NSPoint mid = NSMakePoint(r.origin.x + r.size.width / 4, v.height - (r.origin.y + r.size.height / 2));
    void (^mouse)(NSEventType) = ^(NSEventType t) {
        [NSApp postEvent:[NSEvent mouseEventWithType:t location:mid modifierFlags:0 timestamp:0 windowNumber:win.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1] atStart:NO];
    };
    void (^key)(CGKeyCode, bool, CGEventFlags) = ^(CGKeyCode c, bool down, CGEventFlags f) {
        CGEventRef e = CGEventCreateKeyboardEvent(NULL, c, down);
        CGEventSetFlags(e, f);
        CGEventPostToPid(getpid(), e);
        CFRelease(e);
    };
    CGEventFlags cmd = kCGEventFlagMaskCommand | 0x8, both = cmd | 0x10;
    switch (step++) {
        case 0: mouse(NSEventTypeMouseMoved); break;
        case 1: mouse(NSEventTypeLeftMouseDown); break;
        case 2: mouse(NSEventTypeLeftMouseUp); break;
        case 3: { CGEventFlags shift = kCGEventFlagMaskShift | 0x2; key(kVK_ANSI_A, true, 0); key(kVK_ANSI_A, false, 0); // then a capital, all at once
            key(kVK_Shift, true, shift); key(kVK_ANSI_S, true, shift); key(kVK_ANSI_S, false, shift); key(kVK_Shift, false, 0); key(kVK_ANSI_D, true, 0); key(kVK_ANSI_D, false, 0); break; }
        case 4: key(kVK_Command, true, cmd); for (int i = 0; i < 4; i++) { CGKeyCode c = (CGKeyCode[]){kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_H, kVK_ANSI_M}[i]; key(c, true, cmd); key(c, false, cmd); } key(kVK_Command, false, 0); break;
        case 5: { CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, -30, 0);
            NSRect at = [win convertRectToScreen:NSMakeRect(mid.x, mid.y, 0, 0)];
            CGEventSetLocation(e, CGPointMake(at.origin.x, NSScreen.screens[0].frame.size.height - at.origin.y));
            CGEventPostToPid(getpid(), e); CFRelease(e); break; }
        case 6: key(kVK_Option, true, kCGEventFlagMaskAlternate | 0x20); break; // its release never comes
        case 7: for (int down = 1; down >= 0; down--) { CGEventRef e = CGEventCreateKeyboardEvent(NULL, MISSION_CONTROL_KEY, down); CGEventSetFlags(e, 0); CGEventPost(kCGSessionEventTap, e); CFRelease(e); } break;
        case 8: mouse(NSEventTypeRightMouseDown); mouse(NSEventTypeRightMouseUp); break;
        case 9: {
            bool before = capturing, shown = NSApp.mainMenu.numberOfItems > 0 && NSApp.mainMenu.itemArray[0].submenu.numberOfItems > 0;
            [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidBeginTrackingNotification object:NSApp.mainMenu]; bool during = capturing;
            [NSNotificationCenter.defaultCenter postNotificationName:NSMenuDidEndTrackingNotification object:NSApp.mainMenu]; bool after = capturing;
            NSPanel *other = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 200, 80) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
            other.releasedWhenClosed = NO;
            [other makeKeyAndOrderFront:nil]; bool elsewhere = capturing;
            [other close];
            fprintf(stderr, "menu stays while controlling: %s\n", before && shown ? "yes" : "NO");
            fprintf(stderr, "an open menu gets the keyboard: %s\n", !during && after ? "yes" : "NO");
            fprintf(stderr, "another window gets the keyboard: %s\n", !elsewhere ? "yes" : "NO");
            break; }
        case 10: fprintf(stderr, "closing it gives the keyboard back: %s\n", capturing && win.isKeyWindow ? "yes" : "NO"); break;
        case 11: key(kVK_Command, true, cmd); key(kVK_RightCommand, true, both); break;
        case 12: fprintf(stderr, "both command keys released the keyboard: %s\n", capturing ? "NO" : "yes"); key(kVK_ANSI_Z, true, 0); key(kVK_ANSI_Z, false, 0); break;
        default: break;
    }
}
