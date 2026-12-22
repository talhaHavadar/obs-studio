// Creates the real macOS Screen Capture source and counts captured frames that are mostly magenta.
#include "mac-sck-common.h"
#include <util/platform.h>
#import <AppKit/AppKit.h>

extern struct obs_source_info sck_video_capture_info;
obs_data_t *stub_data_create(void);
obs_data_array_t *stub_array_create(void);
void stub_array_push(obs_data_array_t *a, obs_data_t *d);
void obs_data_set_array(obs_data_t *d, const char *n, obs_data_array_t *a);

static NSString *const kBundleID = @"com.example.MagentaTest";
static NSURL *app_url;
static struct screen_capture *sc;
static volatile long frames, leaks;
static volatile bool sampling;

static float half_to_float(uint16_t h) { __fp16 v; memcpy(&v, &h, 2); return (float) v; }

static bool frame_has_magenta(IOSurfaceRef s)
{
    IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL);
    size_t w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), bpr = IOSurfaceGetBytesPerRow(s);
    OSType fmt = IOSurfaceGetPixelFormat(s);
    uint8_t *base = IOSurfaceGetBaseAddress(s);
    long hits = 0, samples = 0;
    for (size_t y = 8; y < h; y += 24) {
        for (size_t x = 8; x < w; x += 24) {
            float r, g, b;
            if (fmt == kCVPixelFormatType_64RGBAHalf) {
                uint16_t *p = (uint16_t *) (base + y * bpr + x * 8);
                r = half_to_float(p[0]); g = half_to_float(p[1]); b = half_to_float(p[2]);
            } else {
                uint8_t *p = base + y * bpr + x * 4;
                b = p[0] / 255.f; g = p[1] / 255.f; r = p[2] / 255.f;
            }
            samples++;
            if (r > 0.7f && b > 0.7f && g < 0.4f) hits++;
        }
    }
    IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
    return samples > 0 && hits * 10 > samples;  // >10% of the display is magenta
}

static void start_sampler(void)
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        IOSurfaceRef last = NULL;
        while (true) {
            if (sampling && sc) {
                IOSurfaceRef cur = NULL;
                pthread_mutex_lock(&sc->mutex);
                cur = sc->current;
                if (cur) CFRetain(cur);
                pthread_mutex_unlock(&sc->mutex);
                if (cur && cur != last) {
                    frames++;
                    if (frame_has_magenta(cur)) leaks++;
                }
                if (last) CFRelease(last);
                last = cur;
            }
            usleep(1000);
        }
    });
}

static void pump(double seconds) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }

static void quit_app(void)
{
    for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:kBundleID]) [a forceTerminate];
    for (int i = 0; i < 100 && [NSRunningApplication runningApplicationsWithBundleIdentifier:kBundleID].count; i++) pump(0.05);
    pump(0.5);
}

static void launch_app(double delay)
{
    NSWorkspaceOpenConfiguration *cfg = [NSWorkspaceOpenConfiguration configuration];
    cfg.createsNewApplicationInstance = YES;
    if (delay > 0) cfg.arguments = @[@"--delay", [NSString stringWithFormat:@"%.2f", delay]];
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:app_url configuration:cfg completionHandler:nil];
}

static obs_data_t *make_settings(NSArray<NSString *> *excluded)
{
    obs_data_t *s = stub_data_create();
    obs_data_set_int(s, "type", ScreenCaptureDisplayStream);
    obs_data_set_bool(s, "show_cursor", true);
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(CGMainDisplayID());
    CFStringRef str = CFUUIDCreateString(NULL, uuid);
    obs_data_set_string(s, "display_uuid", [(NSString *) str UTF8String]);
    obs_data_array_t *arr = stub_array_create();
    for (NSString *e in excluded) {
        obs_data_t *item = stub_data_create();
        obs_data_set_string(item, "value", e.UTF8String);
        stub_array_push(arr, item);
    }
    obs_data_set_array(s, "excluded_apps", arr);
    return s;
}

static int failures;
static void report(const char *name, bool expect_leak)
{
    bool ok = expect_leak ? leaks > 0 : leaks == 0;
    if (!ok) failures++;
    printf("%-58s frames=%4ld magenta=%4ld  %s\n", name, frames, leaks, ok ? "PASS" : "FAIL");
    fflush(stdout);
}
static void reset_counts(void) { frames = 0; leaks = 0; }

static void scenario_launch(const char *name, NSArray *excluded, bool expect_leak, int trials, double delay)
{
    sc = sck_video_capture_info.create(make_settings(excluded), (obs_source_t *) 1);
    pump(1.0);
    for (int i = 0; i < trials; i++) {
        reset_counts(); sampling = true;
        launch_app(delay);
        pump(2.5 + delay);
        sampling = false;
        char label[128];
        snprintf(label, sizeof(label), "%s #%d", name, i + 1);
        report(label, expect_leak);
        quit_app();
    }
    struct screen_capture *old = sc; sc = NULL; usleep(5000);
    sck_video_capture_info.destroy(old);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        app_url = [NSURL fileURLWithPath:@(argv[1])];
        quit_app();
        start_sampler();

        scenario_launch("control: not excluded, launch", @[@"SomethingElse"], true, 2, 0);
        scenario_launch("excluded by bundle id, launch", @[kBundleID], false, 10, 0);
        scenario_launch("excluded by name, launch", @[@"magentatest"], false, 5, 0);
        scenario_launch("excluded, launch with window after 1.5s", @[kBundleID], false, 3, 1.5);

        // App already running with a window when the capture is created
        launch_app(0); pump(2);
        reset_counts(); sampling = true;
        sc = sck_video_capture_info.create(make_settings(@[kBundleID]), (obs_source_t *) 1);
        pump(2.5); sampling = false;
        report("excluded, already running before capture start", false);
        sck_video_capture_info.destroy(sc); sc = NULL; quit_app();

        // App running without windows when the capture starts, window appears later
        launch_app(2.0); pump(0.3);
        reset_counts(); sampling = true;
        sc = sck_video_capture_info.create(make_settings(@[kBundleID]), (obs_source_t *) 1);
        pump(4.0); sampling = false;
        report("excluded, running windowless at start, window later", false);
        sck_video_capture_info.destroy(sc); sc = NULL; quit_app();

        // Settings update adds the exclusion while the app is visible
        launch_app(0); pump(2);
        sc = sck_video_capture_info.create(make_settings(@[]), (obs_source_t *) 1);
        reset_counts(); sampling = true; pump(1.5); sampling = false;
        report("update: before exclusion (visible)", true);
        sck_video_capture_info.update(sc, make_settings(@[kBundleID]));
        pump(0.5);
        reset_counts(); sampling = true; pump(2.0); sampling = false;
        report("update: after adding exclusion", false);
        sck_video_capture_info.destroy(sc); sc = NULL; quit_app();

        printf("\n%s (%d failures)\n", failures ? "FAILED" : "ALL PASSED", failures);
        return failures ? 1 : 0;
    }
}
