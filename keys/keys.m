// Does Blood pass each shortcut to our code, first with its own menus armed, then with capture on?
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <pthread.h>

extern uint64_t blood_mac_nswindow(uint64_t) __attribute__((weak_import));

typedef struct { const char *name; CGKeyCode code; CGEventFlags flags; bool system; } Chord;
static const Chord chords[] = {
    {"cmd+S", kVK_ANSI_S, kCGEventFlagMaskCommand, false},
    {"cmd+C", kVK_ANSI_C, kCGEventFlagMaskCommand, false},
    {"cmd+V", kVK_ANSI_V, kCGEventFlagMaskCommand, false},
    {"cmd+shift+Z", kVK_ANSI_Z, kCGEventFlagMaskCommand | kCGEventFlagMaskShift, false},
    {"cmd+Q", kVK_ANSI_Q, kCGEventFlagMaskCommand, false},
    {"cmd+W", kVK_ANSI_W, kCGEventFlagMaskCommand, false},
    {"cmd+M", kVK_ANSI_M, kCGEventFlagMaskCommand, false},
    {"cmd+H", kVK_ANSI_H, kCGEventFlagMaskCommand, false},
    {"cmd+space", kVK_Space, kCGEventFlagMaskCommand, true},
    {"cmd+tab", kVK_Tab, kCGEventFlagMaskCommand, true},
};
enum { N = sizeof(chords) / sizeof(chords[0]) };

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static int want = -1, downs, ups, other_kind;
static bool finished;
static uint64_t failures;
static NSWindow *win;
static NSMenu *saved;
static void *hotkeys;

static void on_main(dispatch_block_t b) { dispatch_sync(dispatch_get_main_queue(), b); }

void keys_seen(uint32_t kind, uint32_t mods, int32_t a, int32_t b) {
    pthread_mutex_lock(&mu);
    if ((kind == 7 || kind == 8) && b == want && (mods & 1)) downs++;
    else if (b == want && want > 0 && kind > 8) ups++;
    else if (kind > 8 || kind == 2) other_kind = (int)kind;
    pthread_mutex_unlock(&mu);
}
uint64_t keys_done(void) { return finished; }
uint64_t keys_failures(void) { return failures; }

static void set_capture(bool on) {
    on_main(^{
        if (on) {
            saved = NSApp.mainMenu;
            NSApp.mainMenu = [[NSMenu alloc] init];
            hotkeys = PushSymbolicHotKeyMode(kHIHotKeyModeAllDisabled);
        } else {
            if (hotkeys) PopSymbolicHotKeyMode(hotkeys);
            NSApp.mainMenu = saved;
        }
    });
}

static bool in_front(void) {
    __block bool ok;
    on_main(^{ ok = NSApp.isActive && win.isKeyWindow; });
    return ok && NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == getpid();
}

static bool bring_front(void) {
    for (int i = 0; i < 20; i++) {
        on_main(^{
            if (NSApp.isHidden) [NSApp unhide:nil];
            if (win.isMiniaturized) [win deminiaturize:nil];
            [NSApp activateIgnoringOtherApps:YES];
            [win makeKeyAndOrderFront:nil];
        });
        usleep(100000);
        if (in_front()) return true;
    }
    return false;
}

static void post(CGKeyCode code, bool down, CGEventFlags flags, bool system) {
    CGEventRef e = CGEventCreateKeyboardEvent(NULL, code, down);
    CGEventSetFlags(e, flags);
    if (system) CGEventPost(kCGHIDEventTap, e); else CGEventPostToPid(getpid(), e);
    CFRelease(e);
    usleep(30000);
}

static void run(const Chord *c, bool capture) {
    if (!bring_front()) { printf("%-9s %-12s SKIPPED, window not in front\n", capture ? "capture" : "default", c->name); failures++; return; }
    pthread_mutex_lock(&mu); want = c->code; downs = ups = 0; other_kind = 0; pthread_mutex_unlock(&mu);
    if (c->system) post(kVK_Command, true, kCGEventFlagMaskCommand, true);
    post(c->code, true, c->flags, c->system);
    post(c->code, false, c->flags, c->system);
    if (c->system) post(kVK_Command, false, 0, true);
    usleep(500000);
    __block bool hidden, mini, active;
    on_main(^{ hidden = NSApp.isHidden; mini = win.isMiniaturized; active = win.isKeyWindow && NSApp.isActive; });
    pthread_mutex_lock(&mu);
    int d = downs, u = ups, o = other_kind;
    want = -1;
    pthread_mutex_unlock(&mu);
    bool ok = d == 1 && u == 1 && active && !hidden && !mini;
    if (capture && !ok) failures++;
    printf("%-9s %-12s down=%d up=%d in_front=%d hidden=%d minimized=%d other_event=%d%s\n", capture ? "capture" : "default", c->name, d, u, active, hidden, mini, o, capture ? (ok ? "  ok" : "  FAIL") : "");
    fflush(stdout);
    if (c->system && c->code == kVK_Space && !active) post(kVK_Escape, true, 0, true), post(kVK_Escape, false, 0, true);
}

uint64_t keys_start(uint64_t host) {
    win = (__bridge NSWindow *)(void *)blood_mac_nswindow(host);
    if (!win) return 0;
    [NSThread detachNewThreadWithBlock:^{
        printf("accessibility=%d\n", AXIsProcessTrusted());
        set_capture(true);
        for (int i = 0; i < N; i++) run(&chords[i], true);
        set_capture(false);
        for (int i = 0; i < N; i++) run(&chords[i], false);
        finished = true;
    }];
    return 1;
}
