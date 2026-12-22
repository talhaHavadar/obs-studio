#pragma once

NSArray<NSString *> *copy_excluded_apps(obs_data_t *settings);

API_AVAILABLE(macos(12.5))
NSArray<SCRunningApplication *> *copy_application_exclusions(struct screen_capture *sc, SCShareableContent *content);

// ScreenCaptureKit only lists an application in its shareable content after the application creates a window, and
// a content filter can only exclude listed applications.
API_AVAILABLE(macos(12.5))
@interface ScreenCaptureExclusionMonitor : NSObject

- (instancetype)initWithCapture:(struct screen_capture *)sc;
- (void)invalidate;
- (void)lock;
- (void)unlock;
- (void)rescanRunningApplications;

@end
