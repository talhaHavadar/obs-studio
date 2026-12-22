#include "mac-sck-common.h"
#include "mac-sck-exclusion.h"

#include <util/platform.h>

static const uint64_t exclusion_hold_timeout_ns = 3000000000ULL;
static const uint64_t exclusion_fast_poll_ms = 16;
static const uint64_t exclusion_slow_poll_ms = 250;
// ScreenCaptureKit calls the completion handler of a content filter update before the frames it delivers use the new
// filter. Frames captured up to one frame interval after the completion still show excluded windows.
static const uint64_t exclusion_filter_settle_ns = 200000000ULL;

NSArray<NSString *> *copy_excluded_apps(obs_data_t *settings)
{
    NSMutableArray<NSString *> *excluded_apps = [[NSMutableArray alloc] init];
    NSCharacterSet *whitespace = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    obs_data_array_t *array = obs_data_get_array(settings, "excluded_apps");
    size_t count = obs_data_array_count(array);
    for (size_t i = 0; i < count; i++) {
        obs_data_t *item = obs_data_array_item(array, i);
        if (!obs_data_get_bool(item, "hidden")) {
            NSString *value = [NSString stringWithUTF8String:obs_data_get_string(item, "value")];
            NSString *entry = [value stringByTrimmingCharactersInSet:whitespace];
            if (entry.length > 0) {
                [excluded_apps addObject:entry];
            }
        }
        obs_data_release(item);
    }
    obs_data_array_release(array);

    return excluded_apps;
}

static bool is_application_excluded(NSArray<NSString *> *excluded_apps, NSString *name, NSString *bundle_id)
{
    for (NSString *entry in excluded_apps) {
        if (name && [entry caseInsensitiveCompare:name] == NSOrderedSame) {
            return true;
        }
        if (bundle_id && [entry caseInsensitiveCompare:bundle_id] == NSOrderedSame) {
            return true;
        }
    }
    return false;
}

API_AVAILABLE(macos(12.5))
NSArray<SCRunningApplication *> *copy_application_exclusions(struct screen_capture *sc, SCShareableContent *content)
{
    NSMutableArray<SCRunningApplication *> *exclusions = [[NSMutableArray alloc] init];
    NSString *main_bundle_id = [[NSBundle mainBundle] bundleIdentifier];

    for (SCRunningApplication *app in content.applications) {
        bool is_obs = sc->hide_obs && [app.bundleIdentifier isEqualToString:main_bundle_id];
        if (is_obs || is_application_excluded(sc->excluded_apps, app.applicationName, app.bundleIdentifier)) {
            [exclusions addObject:app];
        }
    }

    return exclusions;
}

@implementation ScreenCaptureExclusionMonitor {
    pthread_mutex_t _mutex;
    struct screen_capture *_capture;
    NSMutableSet<NSNumber *> *_pendingProcessIDs;
    NSMutableSet<NSNumber *> *_submittedProcessIDs;
    uint64_t _holdDeadline;
    uint64_t _scheduledRefreshTime;
    uint64_t _requestedSequence;
    uint64_t _appliedSequence;
    dispatch_queue_t _queue;
    id _activationObserver;
}

- (instancetype)initWithCapture:(struct screen_capture *)sc
{
    self = [super init];
    if (self) {
        pthread_mutex_init(&_mutex, NULL);
        _capture = sc;
        _pendingProcessIDs = [[NSMutableSet alloc] init];
        _submittedProcessIDs = [[NSMutableSet alloc] init];
        _queue = dispatch_queue_create("com.obsproject.mac-capture.exclusions", DISPATCH_QUEUE_SERIAL);

        NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
        [workspace addObserver:self forKeyPath:@"runningApplications" options:NSKeyValueObservingOptionNew
                       context:NULL];

        _activationObserver = [[workspace.notificationCenter
            addObserverForName:NSWorkspaceDidActivateApplicationNotification
                        object:nil
                         queue:nil usingBlock:^(NSNotification *notification) {
                             [self applicationActivated:notification.userInfo[NSWorkspaceApplicationKey]];
                         }] retain];
    }
    return self;
}

- (void)dealloc
{
    [_pendingProcessIDs release];
    [_submittedProcessIDs release];
    dispatch_release(_queue);
    pthread_mutex_destroy(&_mutex);
    [super dealloc];
}

- (void)invalidate
{
    NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
    [workspace removeObserver:self forKeyPath:@"runningApplications"];
    [workspace.notificationCenter removeObserver:_activationObserver];
    [_activationObserver release];
    _activationObserver = nil;

    pthread_mutex_lock(&_mutex);
    _capture = NULL;
    pthread_mutex_unlock(&_mutex);
}

- (void)lock
{
    pthread_mutex_lock(&_mutex);
}

- (void)unlock
{
    pthread_mutex_unlock(&_mutex);
}

- (bool)isExclusionActive
{
    return _capture && _capture->capture_type == ScreenCaptureDisplayStream && _capture->excluded_apps.count > 0;
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context
{
    if (![keyPath isEqualToString:@"runningApplications"]) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }

    NSArray<NSRunningApplication *> *launched_apps = change[NSKeyValueChangeNewKey];
    if (![launched_apps isKindOfClass:[NSArray class]]) {
        return;
    }

    pthread_mutex_lock(&_mutex);
    [self holdForApplications:launched_apps];
    pthread_mutex_unlock(&_mutex);
}

- (void)applicationActivated:(NSRunningApplication *)app
{
    pthread_mutex_lock(&_mutex);
    if (app && [_pendingProcessIDs containsObject:@(app.processIdentifier)]) {
        NSArray<NSRunningApplication *> *apps = [[NSArray alloc] initWithObjects:app, nil];
        [self holdForApplications:apps];
        [apps release];
    }
    pthread_mutex_unlock(&_mutex);
}

- (void)rescanRunningApplications
{
    pthread_mutex_lock(&_mutex);
    if ([self isExclusionActive]) {
        for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
            if (is_application_excluded(_capture->excluded_apps, app.localizedName, app.bundleIdentifier)) {
                [_pendingProcessIDs addObject:@(app.processIdentifier)];
            }
        }
        if (_pendingProcessIDs.count > 0) {
            [self scheduleRefreshAfter:0];
        }
    }
    pthread_mutex_unlock(&_mutex);
}

// Must be called with the mutex held
- (void)holdForApplications:(NSArray<NSRunningApplication *> *)apps
{
    if (![self isExclusionActive]) {
        return;
    }

    bool matched = false;
    for (NSRunningApplication *app in apps) {
        if (is_application_excluded(_capture->excluded_apps, app.localizedName, app.bundleIdentifier)) {
            [_pendingProcessIDs addObject:@(app.processIdentifier)];
            matched = true;
        }
    }

    if (matched) {
        _holdDeadline = os_gettime_ns() + exclusion_hold_timeout_ns;
        os_atomic_set_bool(&_capture->exclusion_pending, true);
        [self scheduleRefreshAfter:0];
    }
}

// Must be called with the mutex held
- (void)scheduleRefreshAfter:(uint64_t)delay_ms
{
    uint64_t refresh_time = os_gettime_ns() + delay_ms * NSEC_PER_MSEC;
    if (_scheduledRefreshTime != 0 && _scheduledRefreshTime <= refresh_time) {
        return;
    }
    _scheduledRefreshTime = refresh_time;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (delay_ms * NSEC_PER_MSEC)), _queue, ^{
        pthread_mutex_lock(&self->_mutex);
        uint64_t sequence = ++self->_requestedSequence;
        pthread_mutex_unlock(&self->_mutex);

        [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:NO
                                                     completionHandler:^(SCShareableContent *content, NSError *error) {
                                                         dispatch_async(self->_queue, ^{
                                                             [self applyShareableContent:content error:error
                                                                                sequence:sequence];
                                                         });
                                                     }];
    });
}

// Must be called with the mutex held
- (void)updateHoldState
{
    bool unresolved = _pendingProcessIDs.count > 0 || _submittedProcessIDs.count > 0;
    bool hold = unresolved && os_gettime_ns() < _holdDeadline;
    if (!hold && unresolved && os_atomic_load_bool(&_capture->exclusion_pending)) {
        MACCAP_LOG(LOG_WARNING, "Excluded application did not become capturable in time, resuming capture");
    }
    os_atomic_set_bool(&_capture->exclusion_pending, hold);
}

- (void)applyShareableContent:(SCShareableContent *)content error:(NSError *)error sequence:(uint64_t)sequence
{
    SCStream *stream = nil;
    SCContentFilter *content_filter = nil;
    NSSet<NSNumber *> *resolved = nil;

    pthread_mutex_lock(&_mutex);

    if (sequence == _requestedSequence) {
        _scheduledRefreshTime = 0;
    }

    if (!_capture || sequence <= _appliedSequence) {
        pthread_mutex_unlock(&_mutex);
        return;
    }
    _appliedSequence = sequence;

    if (error || !content) {
        MACCAP_LOG(LOG_WARNING, "Unable to get shareable content to update excluded applications: %s",
                   error.localizedDescription.UTF8String);
    } else {
        [self copyContentFilterForContent:content stream:&stream filter:&content_filter resolved:&resolved];
    }

    [self updateHoldState];
    [self schedulePendingRefresh];

    pthread_mutex_unlock(&_mutex);

    if (!stream) {
        return;
    }

    // ScreenCaptureKit might call the completion handler synchronously, so the mutex must not be held here
    [stream updateContentFilter:content_filter completionHandler:^(NSError *_Nullable update_error) {
        pthread_mutex_lock(&self->_mutex);
        if (self->_capture) {
            [self->_submittedProcessIDs minusSet:resolved];
            if (update_error) {
                MACCAP_ERR("Failed to update content filter with excluded applications: %s\n",
                           update_error.localizedDescription.UTF8String);
                [self->_pendingProcessIDs unionSet:resolved];
            } else {
                CMTime now = CMClockGetTime(CMClockGetHostTimeClock());
                os_atomic_set_long(&self->_capture->exclusion_resume_time,
                                   (long) (CMTimeGetSeconds(now) * NSEC_PER_SEC + exclusion_filter_settle_ns));
            }
            [self updateHoldState];
            [self schedulePendingRefresh];
        }
        pthread_mutex_unlock(&self->_mutex);
    }];

    [stream release];
    [content_filter release];
    [resolved release];
}

// Must be called with the mutex held
- (void)schedulePendingRefresh
{
    if (_pendingProcessIDs.count > 0) {
        bool holding = os_atomic_load_bool(&_capture->exclusion_pending);
        [self scheduleRefreshAfter:holding ? exclusion_fast_poll_ms : exclusion_slow_poll_ms];
    }
}

// Must be called with the mutex held
- (void)copyContentFilterForContent:(SCShareableContent *)content
                             stream:(SCStream **)stream
                             filter:(SCContentFilter **)content_filter
                           resolved:(NSSet<NSNumber *> **)resolved
{
    if (![self isExclusionActive]) {
        [_pendingProcessIDs removeAllObjects];
        [_submittedProcessIDs removeAllObjects];
        return;
    }

    NSArray<NSNumber *> *pending_process_ids = [_pendingProcessIDs allObjects];
    for (NSNumber *process_id in pending_process_ids) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:process_id.intValue];
        if (!app || app.terminated) {
            [_pendingProcessIDs removeObject:process_id];
        }
    }

    NSMutableSet<NSNumber *> *resolved_process_ids = [[NSMutableSet alloc] init];
    for (SCRunningApplication *app in content.applications) {
        NSNumber *process_id = @(app.processID);
        if ([_pendingProcessIDs containsObject:process_id]) {
            [resolved_process_ids addObject:process_id];
        }
    }

    SCDisplay *target_display = nil;
    for (SCDisplay *display in content.displays) {
        if (display.displayID == _capture->display) {
            target_display = display;
            break;
        }
    }

    if (resolved_process_ids.count == 0) {
        [resolved_process_ids release];
        return;
    }

    if (!_capture->disp || !target_display) {
        [_pendingProcessIDs minusSet:resolved_process_ids];
        [resolved_process_ids release];
        return;
    }

    NSArray<SCRunningApplication *> *exclusions = copy_application_exclusions(_capture, content);
    NSArray *empty = [[NSArray alloc] init];
    *content_filter = [[SCContentFilter alloc] initWithDisplay:target_display excludingApplications:exclusions
                                              exceptingWindows:empty];
    [empty release];
    [exclusions release];

    [_pendingProcessIDs minusSet:resolved_process_ids];
    [_submittedProcessIDs unionSet:resolved_process_ids];

    *stream = [_capture->disp retain];
    *resolved = resolved_process_ids;
}

@end
