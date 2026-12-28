#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <sys/resource.h>

#define MAX_SAMPLES 20000

typedef struct { double v[MAX_SAMPLES]; int n; } Series;

static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static CVPixelBufferRef newest, held;
static double newest_arrival, pending_arrival;
static Series glass, latency, decode_ms, key_ms, scroll_gap;
static double key_posted[MAX_SAMPLES];
static int keys_posted, keys_seen, keys_wrong, scrolls_posted, scrolls_seen, fed, decoded, replaced, taken, undisplayed, decode_errors;
static double scroll_sent, scroll_got;
static bool finished;
static uint64_t host_id;
static double t_start, t_end;
static struct rusage ru0;
static void (*on_frame)(void);
static IMP real_next;

extern uint64_t blood_ui_post_event(uint64_t, uint64_t, uint64_t, int64_t, int64_t) __attribute__((weak_import));

static void add(Series *s, double x) { if (s->n < MAX_SAMPLES) s->v[s->n++] = x; }
static int cmp(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return d < 0 ? -1 : d > 0; }

static id<CAMetalDrawable> timed_next(CAMetalLayer *self, SEL _cmd) {
    id<CAMetalDrawable> d = ((id<CAMetalDrawable> (*)(id, SEL))real_next)(self, _cmd);
    pthread_mutex_lock(&mu);
    double arrival = pending_arrival;
    pending_arrival = 0;
    pthread_mutex_unlock(&mu);
    [d addPresentedHandler:^(id<MTLDrawable> shown) {
        pthread_mutex_lock(&mu);
        if (shown.presentedTime > 0) {
            add(&glass, shown.presentedTime);
            if (arrival > 0) add(&latency, (shown.presentedTime - arrival) * 1000);
        } else {
            undisplayed++;
        }
        pthread_mutex_unlock(&mu);
    }];
    return d;
}

static void hook_layer(void) {
    Method m = class_getInstanceMethod([CAMetalLayer class], @selector(nextDrawable));
    real_next = method_setImplementation(m, (IMP)timed_next);
}

static void got_picture(void *ctx, void *frame, OSStatus st, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime dur) {
    double arrival = *(double *)frame;
    free(frame);
    pthread_mutex_lock(&mu);
    if (st != noErr || !image) {
        decode_errors++;
        pthread_mutex_unlock(&mu);
        return;
    }
    decoded++;
    add(&decode_ms, (CACurrentMediaTime() - arrival) * 1000);
    if (newest) { CVPixelBufferRelease(newest); replaced++; }
    newest = CVPixelBufferRetain(image);
    newest_arrival = arrival;
    pthread_mutex_unlock(&mu);
    on_frame();
}

static void sleep_until(double t) {
    double left = t - CACurrentMediaTime();
    if (left > 0) usleep((useconds_t)(left * 1e6));
}

static NSArray *load_samples(CMFormatDescriptionRef *fmt) {
    const char *path = getenv("SPIKE_CLIP");
    AVURLAsset *asset = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:@(path ? path : "clip444.mp4")]];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
#pragma clang diagnostic pop
    if (!track) return nil;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil];
    [reader addOutput:out];
    [reader startReading];
    NSMutableArray *all = [NSMutableArray array];
    CMSampleBufferRef s;
    while ((s = [out copyNextSampleBuffer])) {
        if (CMSampleBufferGetNumSamples(s) > 0) {
            if (!*fmt) *fmt = (CMFormatDescriptionRef)CFRetain(CMSampleBufferGetFormatDescription(s));
            [all addObject:(__bridge id)s];
        }
        CFRelease(s);
    }
    return all;
}

static void post_input(NSInteger window_number, double until) {
    double next = CACurrentMediaTime();
    int i = 0;
    while (CACurrentMediaTime() < until) {
        @autoreleasepool {
            unsigned short code = (unsigned short)(i % 2 ? 1 : 0);
            NSString *ch = code ? @"s" : @"a";
            NSEvent *down = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:window_number context:nil characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:code];
            pthread_mutex_lock(&mu);
            key_posted[keys_posted++] = CACurrentMediaTime();
            pthread_mutex_unlock(&mu);
            [NSApp postEvent:down atStart:NO];
            NSEvent *up = [NSEvent keyEventWithType:NSEventTypeKeyUp location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:window_number context:nil characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:code];
            [NSApp postEvent:up atStart:NO];
            i++;
        }
        next += 1.0 / 50;
        sleep_until(next);
    }
}

static void feed(uint64_t window_number) {
    @autoreleasepool {
        CMFormatDescriptionRef fmt = NULL;
        NSArray *samples = load_samples(&fmt);
        NSDictionary *attrs = @{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (id)kCVPixelBufferMetalCompatibilityKey: @YES,
        };
        NSDictionary *spec = @{ (id)kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: @YES };
        VTDecompressionOutputCallbackRecord cb = { got_picture, NULL };
        VTDecompressionSessionRef session = NULL;
        OSStatus st = fmt ? VTDecompressionSessionCreate(NULL, fmt, (__bridge CFDictionaryRef)spec, (__bridge CFDictionaryRef)attrs, &cb, &session) : -1;
        fprintf(stderr, "samples=%lu hardware_decoder_status=%d\n", (unsigned long)samples.count, (int)st);
        if (st != noErr) { finished = true; on_frame(); return; }
        VTSessionSetProperty(session, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
        int loops = getenv("SPIKE_LOOPS") ? atoi(getenv("SPIKE_LOOPS")) : 2;
        t_start = CACurrentMediaTime();
        getrusage(RUSAGE_SELF, &ru0);
        double next = t_start, total = (double)samples.count * loops / 60.0;
        if (window_number) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{ post_input((NSInteger)window_number, t_start + total - 0.5); });
        }
        for (int l = 0; l < loops; l++) {
            for (id s in samples) {
                sleep_until(next);
                next += 1.0 / 60;
                double *arrival = malloc(sizeof(double));
                *arrival = CACurrentMediaTime();
                fed++;
                VTDecompressionSessionDecodeFrame(session, (__bridge CMSampleBufferRef)s, kVTDecodeFrame_EnableAsynchronousDecompression | kVTDecodeFrame_1xRealTimePlayback, arrival, NULL);
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session);
        usleep(300000);
        t_end = CACurrentMediaTime();
        finished = true;
        on_frame();
    }
}

uint64_t spike_take(void) {
    pthread_mutex_lock(&mu);
    CVPixelBufferRef p = newest;
    newest = NULL;
    if (p) {
        if (held) CVPixelBufferRelease(held);
        held = p;
        pending_arrival = newest_arrival;
        taken++;
    }
    pthread_mutex_unlock(&mu);
    return (uint64_t)p;
}

uint64_t spike_done(void) { return finished ? 1 : 0; }

void spike_seen(uint32_t kind, uint32_t mods, int32_t a, int32_t b) {
    if (kind != 7 && kind != 8) return;
    pthread_mutex_lock(&mu);
    if (keys_seen < keys_posted) {
        add(&key_ms, (CACurrentMediaTime() - key_posted[keys_seen]) * 1000);
        keys_seen++;
    } else {
        keys_wrong++;
    }
    pthread_mutex_unlock(&mu);
}

static void show(const char *name, Series *s) {
    if (!s->n) { printf("%-28s none\n", name); return; }
    double *c = malloc(sizeof(double) * s->n);
    memcpy(c, s->v, sizeof(double) * s->n);
    qsort(c, s->n, sizeof(double), cmp);
    printf("%-28s n=%d p50=%.2f p95=%.2f p99=%.2f max=%.2f\n", name, s->n, c[s->n / 2], c[(int)(s->n * .95)], c[(int)(s->n * .99)], c[s->n - 1]);
    free(c);
}

void spike_report(void) {
    struct rusage r;
    getrusage(RUSAGE_SELF, &r);
    double cpu = (r.ru_utime.tv_sec - ru0.ru_utime.tv_sec) + (r.ru_utime.tv_usec - ru0.ru_utime.tv_usec) / 1e6 + (r.ru_stime.tv_sec - ru0.ru_stime.tv_sec) + (r.ru_stime.tv_usec - ru0.ru_stime.tv_usec) / 1e6;
    task_vm_info_data_t vm;
    mach_msg_type_number_t cnt = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &cnt);
    pthread_mutex_lock(&mu);
    static Series gaps;
    qsort(glass.v, glass.n, sizeof(double), cmp);
    int late = 0, frozen = 0;
    for (int i = 1; i < glass.n; i++) {
        double g = (glass.v[i] - glass.v[i - 1]) * 1000;
        add(&gaps, g);
        if (g > 25) late++;
        if (g > 100) frozen++;
    }
    double secs = t_end - t_start;
    printf("fed=%d decoded=%d errors=%d taken=%d superseded=%d on_glass=%d undisplayed=%d\n", fed, decoded, decode_errors, taken, replaced, glass.n, undisplayed);
    printf("fps_on_glass=%.2f gaps_over_25ms=%d gaps_over_100ms=%d\n", glass.n > 1 ? (glass.n - 1) / (glass.v[glass.n - 1] - glass.v[0]) : 0, late, frozen);
    show("gap_between_frames_ms", &gaps);
    show("decode_ms", &decode_ms);
    show("arrival_to_glass_ms", &latency);
    printf("keys_posted=%d keys_seen=%d extra=%d\n", keys_posted, keys_seen, keys_wrong);
    show("key_delay_ms", &key_ms);
    printf("cpu=%.1f%% of one core, footprint=%.0f MB\n", cpu / secs * 100, vm.phys_footprint / 1048576.0);
    pthread_mutex_unlock(&mu);
    fflush(stdout);
}

static void wake_blood(void) { blood_ui_post_event(host_id, 900, 0, 0, 0); }

uint64_t spike_start(uint64_t host) {
    host_id = host;
    on_frame = wake_blood;
    hook_layer();
    extern uint64_t blood_mac_nswindow(uint64_t) __attribute__((weak_import));
    NSWindow *w = (__bridge NSWindow *)(void *)blood_mac_nswindow(host);
    uint64_t number = w ? (uint64_t)w.windowNumber : 0;
    [NSThread detachNewThreadWithBlock:^{ [NSThread currentThread].qualityOfService = NSQualityOfServiceUserInteractive; feed(number); }];
    return 1;
}

#ifdef NATIVE
static CAMetalLayer *layer;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static CVMetalTextureCacheRef cache;

static void draw_native(void) {
    if (finished) { spike_report(); exit(0); }
    CVPixelBufferRef p = (CVPixelBufferRef)spike_take();
    if (!p) return;
    CVMetalTextureRef ref = NULL;
    CVMetalTextureCacheCreateTextureFromImage(NULL, cache, p, NULL, MTLPixelFormatBGRA8Unorm, CVPixelBufferGetWidth(p), CVPixelBufferGetHeight(p), 0, &ref);
    id<CAMetalDrawable> d = [layer nextDrawable];
    if (!ref || !d) return;
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [cb blitCommandEncoder];
    [e copyFromTexture:CVMetalTextureGetTexture(ref) toTexture:d.texture];
    [e endEncoding];
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) { CFRelease(ref); }];
    [cb presentDrawable:d];
    [cb commit];
}

static void wake_native(void) { dispatch_async(dispatch_get_main_queue(), ^{ draw_native(); }); }

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 150, 1920, 1080) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        w.title = @"Native baseline";
        dev = MTLCreateSystemDefaultDevice();
        queue = [dev newCommandQueue];
        CVMetalTextureCacheCreate(NULL, NULL, dev, NULL, &cache);
        layer = [CAMetalLayer layer];
        layer.device = dev;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = NO;
        layer.drawableSize = CGSizeMake(3840, 2160);
        w.contentView.wantsLayer = YES;
        w.contentView.layer = layer;
        [w makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) { spike_seen(7, 0, 0, 0); return nil; }];
        on_frame = wake_native;
        hook_layer();
        uint64_t number = (uint64_t)w.windowNumber;
        [NSThread detachNewThreadWithBlock:^{ [NSThread currentThread].qualityOfService = NSQualityOfServiceUserInteractive; feed(number); }];
        [NSApp run];
    }
    return 0;
}
#endif
