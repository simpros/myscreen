// Picking what to capture, taking screenshots, and recording with a cursor track.
#import "ms.h"
#import <QuartzCore/QuartzCore.h>

@implementation MSTarget
@end

static NSScreen *screen_with_mouse(void) {
    NSPoint p = NSEvent.mouseLocation;
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(p, s.frame)) return s;
    return NSScreen.mainScreen;
}

static CGDirectDisplayID display_id(NSScreen *s) {
    return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue];
}

/// Cocoa global (bottom-left of the primary screen) <-> CoreGraphics global (top-left).
static NSRect cg_to_cocoa(CGRect r) {
    double h = NSScreen.screens.firstObject.frame.size.height;
    return NSMakeRect(r.origin.x, h - r.origin.y - r.size.height, r.size.width, r.size.height);
}

static NSArray<SCRunningApplication *> *own_apps(SCShareableContent *content) {
    pid_t me = NSProcessInfo.processInfo.processIdentifier;
    NSMutableArray *out = [NSMutableArray array];
    for (SCRunningApplication *a in content.applications) if (a.processID == me) [out addObject:a];
    return out;
}

static void with_content(void (^body)(SCShareableContent *content)) {
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES
        completionHandler:^(SCShareableContent *content, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!content) {
                    MSShowError(@"MyScreen needs permission to record the screen", error);
                    body(nil);
                    return;
                }
                body(content);
            });
        }];
}

static SCDisplay *sc_display(SCShareableContent *content, NSScreen *screen) {
    CGDirectDisplayID want = display_id(screen);
    for (SCDisplay *d in content.displays) if (d.displayID == want) return d;
    return content.displays.firstObject;
}

/// The normal windows of other apps, front to back (the window server's order; SCShareableContent's isn't).
static NSArray<SCWindow *> *windows_front_to_back(SCShareableContent *content) {
    NSMutableDictionary<NSNumber *, SCWindow *> *byID = [NSMutableDictionary dictionary];
    pid_t me = NSProcessInfo.processInfo.processIdentifier;
    for (SCWindow *w in content.windows) {
        if (w.windowLayer != 0 || w.owningApplication.processID == me) continue;
        if (w.frame.size.width < 40 || w.frame.size.height < 40) continue;
        byID[@(w.windowID)] = w;
    }
    NSMutableArray *out = [NSMutableArray array];
    CFArrayRef info = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    for (NSDictionary *d in (__bridge NSArray *)info) {
        SCWindow *w = byID[d[(id)kCGWindowNumber]];
        if (w && [d[(id)kCGWindowAlpha] doubleValue] > 0.01) [out addObject:w];
    }
    if (info) CFRelease(info);
    return out;
}

static MSTarget *window_target(SCWindow *w) {
    MSTarget *t = [MSTarget new];
    t.filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:w];
    t.sourceRect = CGRectNull;
    t.globalRect = cg_to_cocoa(w.frame);
    t.scale = t.filter.pointPixelScale > 0 ? t.filter.pointPixelScale : 2.0;
    return t;
}

// ---- The picker overlay: hover-highlight a window, or drag out an area. ----

@class MSPickerView;
@interface MSPicker : NSObject
@property MSTargetKind kind;
@property (strong) SCShareableContent *content;
@property (strong) NSMutableArray<NSWindow *> *windows;
@property (copy) void (^done)(MSTarget *);
@property NSRect selection;   // Cocoa global
@property (strong) SCWindow *hovered;
@property (strong) NSArray<SCWindow *> *stack;  // front to back
- (void)finish:(MSTarget *)target;
- (void)refresh;
@end

static MSPicker *g_picker;

@interface MSPickerView : NSView
@property (weak) MSPicker *picker;
@property NSPoint anchor;
@property BOOL dragging;
@end

@implementation MSPickerView
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor]; }
- (void)updateTrackingAreas {
    for (NSTrackingArea *t in self.trackingAreas) [self removeTrackingArea:t];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [super updateTrackingAreas];
}

- (NSRect)local:(NSRect)global {
    NSRect w = [self.window convertRectFromScreen:global];
    return [self convertRect:w fromView:nil];
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    MSPicker *p = self.picker;
    NSRect sel = NSIsEmptyRect(p.selection) ? NSZeroRect : [self local:p.selection];
    NSBezierPath *dim = [NSBezierPath bezierPathWithRect:self.bounds];
    if (!NSIsEmptyRect(sel)) {
        [dim appendBezierPathWithRoundedRect:sel xRadius:p.kind == MSTargetWindow ? 10 : 2 yRadius:p.kind == MSTargetWindow ? 10 : 2];
        dim.windingRule = NSWindingRuleEvenOdd;
    }
    [[NSColor colorWithWhite:0 alpha:0.32] setFill];
    [dim fill];
    if (NSIsEmptyRect(sel)) {
        [self drawHint:p.kind == MSTargetWindow ? @"Click a window to capture it  ·  Esc to cancel"
                                                 : @"Drag to select an area  ·  Esc to cancel"];
        return;
    }
    NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(sel, -1, -1)
        xRadius:p.kind == MSTargetWindow ? 11 : 3 yRadius:p.kind == MSTargetWindow ? 11 : 3];
    ring.lineWidth = 2;
    [NSColor.controlAccentColor setStroke];
    [ring stroke];
    if (p.kind == MSTargetArea) {
        NSString *dims = [NSString stringWithFormat:@"%.0f × %.0f", p.selection.size.width, p.selection.size.height];
        [self drawPill:dims at:NSMakePoint(NSMidX(sel), NSMinY(sel) - 22)];
    }
}

- (void)drawHint:(NSString *)text {
    if (!NSPointInRect([self.window convertPointFromScreen:NSEvent.mouseLocation], self.bounds)) return;
    [self drawPill:text at:NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds))];
}

- (void)drawPill:(NSString *)text at:(NSPoint)c {
    NSDictionary *a = @{NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightMedium],
                        NSForegroundColorAttributeName: NSColor.whiteColor};
    NSSize ts = [text sizeWithAttributes:a];
    NSRect r = NSMakeRect(c.x - ts.width / 2 - 12, c.y - ts.height / 2 - 6, ts.width + 24, ts.height + 12);
    [[NSColor colorWithWhite:0 alpha:0.6] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:r.size.height / 2 yRadius:r.size.height / 2] fill];
    [text drawAtPoint:NSMakePoint(r.origin.x + 12, r.origin.y + 6) withAttributes:a];
}

- (void)mouseMoved:(NSEvent *)e { (void)e; [self.picker refresh]; }

- (void)mouseDown:(NSEvent *)e {
    (void)e;
    MSPicker *p = self.picker;
    if (p.kind == MSTargetWindow) {
        [p refresh];
        SCWindow *w = p.hovered;
        if (!w) return;
        [p finish:window_target(w)];
        return;
    }
    self.anchor = NSEvent.mouseLocation;
    self.dragging = YES;
}

- (void)mouseDragged:(NSEvent *)e {
    (void)e;
    if (!self.dragging) return;
    NSPoint a = self.anchor, b = NSEvent.mouseLocation;
    // Keep the area on the screen it started on.
    NSRect sf = self.window.screen.frame;
    b.x = fmin(fmax(b.x, NSMinX(sf)), NSMaxX(sf));
    b.y = fmin(fmax(b.y, NSMinY(sf)), NSMaxY(sf));
    self.picker.selection = NSMakeRect(fmin(a.x, b.x), fmin(a.y, b.y), fabs(a.x - b.x), fabs(a.y - b.y));
    for (NSWindow *w in self.picker.windows) w.contentView.needsDisplay = YES;
}

- (void)mouseUp:(NSEvent *)e {
    (void)e;
    if (!self.dragging) return;
    self.dragging = NO;
    MSPicker *p = self.picker;
    NSRect sel = NSIntegralRect(p.selection);
    if (sel.size.width < 24 || sel.size.height < 24) {
        p.selection = NSZeroRect;
        for (NSWindow *w in p.windows) w.contentView.needsDisplay = YES;
        return;
    }
    NSScreen *screen = self.window.screen;
    SCDisplay *d = sc_display(p.content, screen);
    MSTarget *t = [MSTarget new];
    t.filter = [[SCContentFilter alloc] initWithDisplay:d excludingApplications:own_apps(p.content) exceptingWindows:@[]];
    NSRect sf = screen.frame;
    t.sourceRect = CGRectMake(sel.origin.x - sf.origin.x, NSMaxY(sf) - NSMaxY(sel), sel.size.width, sel.size.height);
    t.globalRect = sel;
    t.scale = screen.backingScaleFactor;
    [p finish:t];
}

- (void)keyDown:(NSEvent *)e {
    if (e.keyCode == 53) [self.picker finish:nil];  // Esc
}
@end

@interface MSPickerWindow : NSWindow
@end
@implementation MSPickerWindow
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@implementation MSPicker
- (void)show {
    self.windows = [NSMutableArray array];
    for (NSScreen *s in NSScreen.screens) {
        MSPickerWindow *w = [[MSPickerWindow alloc] initWithContentRect:s.frame styleMask:NSWindowStyleMaskBorderless
                                                                backing:NSBackingStoreBuffered defer:NO];
        w.opaque = NO;
        w.backgroundColor = NSColor.clearColor;
        w.level = NSScreenSaverWindowLevel;
        w.acceptsMouseMovedEvents = YES;
        // Set explicitly: otherwise clicks on transparent pixels (the hole over the highlighted
        // window) fall through to the window underneath instead of reaching the picker.
        w.ignoresMouseEvents = NO;
        w.releasedWhenClosed = NO;
        w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        MSPickerView *v = [[MSPickerView alloc] initWithFrame:NSMakeRect(0, 0, s.frame.size.width, s.frame.size.height)];
        v.picker = self;
        w.contentView = v;
        [w setFrame:s.frame display:NO];
        [self.windows addObject:w];
        [w orderFrontRegardless];
        if (s == screen_with_mouse()) { [w makeKeyWindow]; [w makeFirstResponder:v]; }
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self refresh];
}

- (void)refresh {
    if (self.kind == MSTargetWindow) {
        NSPoint m = NSEvent.mouseLocation;
        SCWindow *hit = nil;
        for (SCWindow *w in self.stack) {
            if (NSPointInRect(m, cg_to_cocoa(w.frame))) { hit = w; break; }
        }
        self.hovered = hit;
        self.selection = hit ? cg_to_cocoa(hit.frame) : NSZeroRect;
    }
    for (NSWindow *w in self.windows) w.contentView.needsDisplay = YES;
}

- (void)finish:(MSTarget *)target {
    for (NSWindow *w in self.windows) [w orderOut:nil];
    self.windows = nil;
    void (^done)(MSTarget *) = self.done;
    self.done = nil;
    g_picker = nil;
    if (done) done(target);
}
@end

void MSPickTarget(MSTargetKind kind, void (^done)(MSTarget *)) {
    with_content(^(SCShareableContent *content) {
        if (!content) { done(nil); return; }
        if (kind == MSTargetDisplay) {
            NSScreen *s = screen_with_mouse();
            MSTarget *t = [MSTarget new];
            t.filter = [[SCContentFilter alloc] initWithDisplay:sc_display(content, s)
                                          excludingApplications:own_apps(content) exceptingWindows:@[]];
            t.sourceRect = CGRectNull;
            t.globalRect = s.frame;
            t.scale = s.backingScaleFactor;
            done(t);
            return;
        }
        MSPicker *p = [MSPicker new];
        p.kind = kind;
        p.content = content;
        p.stack = windows_front_to_back(content);  // before our overlay goes up
        p.done = done;
        p.selection = NSZeroRect;
        g_picker = p;
        [p show];
    });
}

static SCStreamConfiguration *config_for(MSTarget *t) {
    SCStreamConfiguration *c = [SCStreamConfiguration new];
    CGSize pts = t.globalRect.size;
    c.width = (size_t)llround(pts.width * t.scale);
    c.height = (size_t)llround(pts.height * t.scale);
    if (!CGRectIsNull(t.sourceRect)) c.sourceRect = t.sourceRect;
    c.showsCursor = NO;  // We draw our own, smoothed cursor.
    c.scalesToFit = NO;
    c.colorSpaceName = kCGColorSpaceSRGB;
    c.capturesAudio = NO;
    return c;
}

void MSTakeScreenshot(MSTarget *target, void (^done)(CGImageRef, NSError *)) {
    SCStreamConfiguration *c = config_for(target);
    [SCScreenshotManager captureImageWithFilter:target.filter configuration:c
        completionHandler:^(CGImageRef image, NSError *error) {
            CGImageRetain(image);
            dispatch_async(dispatch_get_main_queue(), ^{
                done(image, error);
                CGImageRelease(image);
            });
        }];
}

// ---- Recording ----

@interface MSRecorder () <SCStreamDelegate, SCRecordingOutputDelegate>
@property (strong) SCStream *stream;
@property (strong) SCRecordingOutput *output API_AVAILABLE(macos(15.0));
@property (strong) MSTarget *target;
@property (strong) NSURL *url;
@property (strong) NSMutableData *events;
@property (strong) NSTimer *sampler;
@property (strong) id globalMonitor;
@property (strong) id localMonitor;
@property double t0;
@property BOOL started;
@property BOOL delivered;
@property (copy) void (^onStarted)(NSError *);
@property (copy) void (^onFinished)(MSRecording *, NSError *);
@end

@implementation MSRecorder

- (BOOL)recording { return self.stream != nil; }
- (NSTimeInterval)elapsed { return self.started ? CACurrentMediaTime() - self.t0 : 0; }

- (void)startWithTarget:(MSTarget *)target started:(void (^)(NSError *))started
               finished:(void (^)(MSRecording *, NSError *))finished {
    if (@available(macOS 15.0, *)) {
        self.target = target;
        self.onStarted = started;
        self.onFinished = finished;
        self.events = [NSMutableData data];
        self.started = NO;
        self.delivered = NO;

        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
        NSString *name = [NSString stringWithFormat:@"Recording %@.mov", [f stringFromDate:NSDate.date]];
        self.url = [NSURL fileURLWithPath:[MSCaptureFolder() stringByAppendingPathComponent:name]];

        SCStreamConfiguration *c = config_for(target);
        c.minimumFrameInterval = CMTimeMake(1, (int32_t)MS_FPS);
        c.queueDepth = 6;
        c.pixelFormat = kCVPixelFormatType_32BGRA;

        SCRecordingOutputConfiguration *rc = [SCRecordingOutputConfiguration new];
        rc.outputURL = self.url;
        rc.outputFileType = AVFileTypeQuickTimeMovie;
        rc.videoCodecType = AVVideoCodecTypeHEVC;
        self.output = [[SCRecordingOutput alloc] initWithConfiguration:rc delegate:self];
        self.stream = [[SCStream alloc] initWithFilter:target.filter configuration:c delegate:self];
        NSError *err = nil;
        if (![self.stream addRecordingOutput:self.output error:&err]) {
            self.stream = nil;
            started(err);
            return;
        }
        [self.stream startCaptureWithCompletionHandler:^(NSError *error) {
            if (error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.stream = nil;
                    if (self.onStarted) self.onStarted(error);
                    self.onStarted = nil;
                });
            }
        }];
    } else {
        started([NSError errorWithDomain:@"myscreen" code:3
            userInfo:@{NSLocalizedDescriptionKey: @"Recording needs macOS 15 or later."}]);
    }
}

- (void)addEventAt:(NSPoint)p click:(BOOL)click {
    if (!self.started) return;
    NSRect r = self.target.globalRect;
    double ev[MS_EVENT_STRIDE] = {
        CACurrentMediaTime() - self.t0,
        (p.x - r.origin.x) / r.size.width,
        1.0 - (p.y - r.origin.y) / r.size.height,
        click ? 1.0 : 0.0,
    };
    [self.events appendBytes:ev length:sizeof ev];
}

- (void)beginTracking {
    self.t0 = CACurrentMediaTime();
    self.started = YES;
    [self addEventAt:NSEvent.mouseLocation click:NO];
    __weak MSRecorder *weak = self;
    self.sampler = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer *t) {
        (void)t;
        [weak addEventAt:NSEvent.mouseLocation click:NO];
    }];
    NSEventMask clicks = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
    self.globalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:clicks handler:^(NSEvent *e) {
        (void)e;
        [weak addEventAt:NSEvent.mouseLocation click:YES];
    }];
    self.localMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:clicks handler:^NSEvent *(NSEvent *e) {
        [weak addEventAt:NSEvent.mouseLocation click:YES];
        return e;
    }];
}

- (void)endTracking {
    [self.sampler invalidate];
    self.sampler = nil;
    if (self.globalMonitor) [NSEvent removeMonitor:self.globalMonitor];
    if (self.localMonitor) [NSEvent removeMonitor:self.localMonitor];
    self.globalMonitor = nil;
    self.localMonitor = nil;
}

- (void)stop {
    if (!self.stream) return;
    [self endTracking];
    SCStream *s = self.stream;
    [s stopCaptureWithCompletionHandler:^(NSError *error) {
        (void)error;
        // recordingOutputDidFinishRecording delivers the file; this is the fallback.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self deliver:nil];
        });
    }];
}

- (void)deliver:(NSError *)error {
    if (self.delivered) return;
    self.delivered = YES;
    self.stream = nil;
    void (^finished)(MSRecording *, NSError *) = self.onFinished;
    self.onFinished = nil;
    if (!finished) return;
    if (error || ![NSFileManager.defaultManager fileExistsAtPath:self.url.path]) {
        finished(nil, error ?: [NSError errorWithDomain:@"myscreen" code:4
            userInfo:@{NSLocalizedDescriptionKey: @"The recording didn't produce a movie file."}]);
        return;
    }
    MSRecording *rec = [MSRecording new];
    rec.movieURL = self.url;
    rec.events = self.events;
    rec.pixelScale = self.target.scale;
    [rec saveSidecar:nil];
    finished(rec, nil);
}

// SCRecordingOutputDelegate
- (void)recordingOutputDidStartRecording:(SCRecordingOutput *)o API_AVAILABLE(macos(15.0)) {
    (void)o;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self beginTracking];
        if (self.onStarted) self.onStarted(nil);
        self.onStarted = nil;
    });
}
- (void)recordingOutput:(SCRecordingOutput *)o didFailWithError:(NSError *)error API_AVAILABLE(macos(15.0)) {
    (void)o;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self endTracking];
        if (self.onStarted) { self.onStarted(error); self.onStarted = nil; self.stream = nil; return; }
        [self deliver:error];
    });
}
- (void)recordingOutputDidFinishRecording:(SCRecordingOutput *)o API_AVAILABLE(macos(15.0)) {
    (void)o;
    dispatch_async(dispatch_get_main_queue(), ^{ [self deliver:nil]; });
}

// SCStreamDelegate
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self endTracking];
        [self deliver:error];
    });
}
@end

// ---- Test hook: screenshot the frontmost window of another app, the way the picker does. ----

void MSTestWindowCapture(void (^done)(CGImageRef _Nullable image, NSString *description)) {
    with_content(^(SCShareableContent *content) {
        NSArray *stack = content ? windows_front_to_back(content) : @[];
        SCWindow *w = stack.firstObject;
        if (!w) { done(NULL, [NSString stringWithFormat:@"no window (%lu shareable)", (unsigned long)content.windows.count]); return; }
        MSTarget *t = window_target(w);
        NSString *desc = [NSString stringWithFormat:@"%@ \"%@\" %.0fx%.0f @%.1fx", w.owningApplication.applicationName, w.title,
                          w.frame.size.width, w.frame.size.height, t.scale];
        MSTakeScreenshot(t, ^(CGImageRef image, NSError *error) {
            done(image, image ? desc : [desc stringByAppendingFormat:@" FAILED: %@", error]);
        });
    });
}
