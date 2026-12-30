// Picking what to capture, taking screenshots, and recording with a cursor track.
#import "ms.h"
#import <Carbon/Carbon.h>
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
    NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
    NSMutableArray *out = [NSMutableArray array];
    for (SCRunningApplication *a in content.applications) {
        if (a.processID == me || (bundle && [a.bundleIdentifier isEqualToString:bundle])) [out addObject:a];
    }
    return out;
}

/// MyScreen itself, to leave out of screen and area captures (the HUD, countdown, camera bubble).
/// `content` lists only apps with on-screen windows, so when none of ours is showing, look again
/// with off-screen windows included, then ask for this process's own content. Main thread.
static void with_own_apps(SCShareableContent *content, void (^body)(NSArray<SCRunningApplication *> *own)) {
    NSArray *own = own_apps(content);
    if (own.count) { body(own); return; }
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO
        completionHandler:^(SCShareableContent *all, NSError *error) {
            (void)error;
            NSArray *found = all ? own_apps(all) : @[];
            if (found.count) { dispatch_async(dispatch_get_main_queue(), ^{ body(found); }); return; }
            [SCShareableContent getCurrentProcessShareableContentWithCompletionHandler:^(SCShareableContent *mine, NSError *e) {
                (void)e;
                NSArray *last = mine ? own_apps(mine) : @[];
                dispatch_async(dispatch_get_main_queue(), ^{ body(last); });
            }];
        }];
}

/// MyScreen's normal windows (the editor, Settings) on screen now. Screen and area captures keep
/// these, so MyScreen can record itself; floating chrome (HUD, countdown, camera bubble, picker)
/// sits above layer 0 and stays out. sharingType = .none alone doesn't hide it from ScreenCaptureKit.
static NSArray<SCWindow *> *own_normal_windows(SCShareableContent *content) {
    pid_t me = NSProcessInfo.processInfo.processIdentifier;
    NSMutableArray *out = [NSMutableArray array];
    for (SCWindow *w in content.windows) {
        if (w.owningApplication.processID == me && w.windowLayer == 0 && w.onScreen) [out addObject:w];
    }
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
    for (SCWindow *w in content.windows) {
        if (w.windowLayer != 0) continue;  // MyScreen's own editor windows can be picked too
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
@property (strong) NSArray<SCRunningApplication *> *own;  // excluded from area captures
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
    t.filter = [[SCContentFilter alloc] initWithDisplay:d excludingApplications:p.own
                                     exceptingWindows:own_normal_windows(p.content)];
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
            with_own_apps(content, ^(NSArray<SCRunningApplication *> *own) {
                MSTarget *t = [MSTarget new];
                t.filter = [[SCContentFilter alloc] initWithDisplay:sc_display(content, s)
                                              excludingApplications:own
                                                   exceptingWindows:own_normal_windows(content)];
                t.sourceRect = CGRectNull;
                t.globalRect = s.frame;
                t.scale = s.backingScaleFactor;
                done(t);
            });
            return;
        }
        NSArray *stack = windows_front_to_back(content);  // before our overlay goes up
        void (^pick)(NSArray *) = ^(NSArray<SCRunningApplication *> *own) {
            MSPicker *p = [MSPicker new];
            p.kind = kind;
            p.content = content;
            p.own = own;
            p.stack = stack;
            p.done = done;
            p.selection = NSZeroRect;
            g_picker = p;
            [p show];
        };
        // A single window is captured on its own; only an area needs MyScreen excluded.
        if (kind == MSTargetArea) with_own_apps(content, pick); else pick(@[]);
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

// ---- Keystrokes ----

static NSString *special_key_name(unsigned short code) {
    switch (code) {
        case kVK_Return: case kVK_ANSI_KeypadEnter: return @"Return";
        case kVK_Tab: return @"Tab";
        case kVK_Space: return @"Space";
        case kVK_Delete: return @"⌫";
        case kVK_ForwardDelete: return @"⌦";
        case kVK_Escape: return @"Esc";
        case kVK_LeftArrow: return @"←";
        case kVK_RightArrow: return @"→";
        case kVK_UpArrow: return @"↑";
        case kVK_DownArrow: return @"↓";
        case kVK_Home: return @"Home";
        case kVK_End: return @"End";
        case kVK_PageUp: return @"Page Up";
        case kVK_PageDown: return @"Page Down";
        case kVK_F1: return @"F1"; case kVK_F2: return @"F2"; case kVK_F3: return @"F3"; case kVK_F4: return @"F4";
        case kVK_F5: return @"F5"; case kVK_F6: return @"F6"; case kVK_F7: return @"F7"; case kVK_F8: return @"F8";
        case kVK_F9: return @"F9"; case kVK_F10: return @"F10"; case kVK_F11: return @"F11"; case kVK_F12: return @"F12";
        case kVK_F13: return @"F13"; case kVK_F14: return @"F14"; case kVK_F15: return @"F15"; case kVK_F16: return @"F16";
        case kVK_F17: return @"F17"; case kVK_F18: return @"F18"; case kVK_F19: return @"F19"; case kVK_F20: return @"F20";
    }
    return nil;
}

static BOOL printable(NSString *s) {
    if (s.length == 0) return NO;
    for (NSUInteger i = 0; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c < 0x20 || c == 0x7f || (c >= 0xF700 && c <= 0xF8FF)) return NO;  // controls, function-key chars
    }
    return YES;
}

/// "⌘K", "⇧⌘P", "Return", "A", "?": modifier glyphs in macOS order, then the key. Typed text shows
/// as typed (Shift included); with ⌃⌥⌘ it reads like a shortcut, on the unshifted key.
static NSString *key_label(NSEvent *e) {
    NSEventModifierFlags f = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    BOOL shortcut = (f & (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand)) != 0;
    NSString *key = special_key_name(e.keyCode);
    BOOL special = key != nil;
    if (!key) {
        NSString *typed = shortcut ? nil : e.characters;
        NSString *bare = [e charactersByApplyingModifiers:0];
        key = printable(typed) ? typed : printable(bare) ? bare.uppercaseString : nil;
        if (!key) key = printable(e.charactersIgnoringModifiers) ? e.charactersIgnoringModifiers.uppercaseString : @"?";
    }
    NSMutableString *m = [NSMutableString string];
    if (f & NSEventModifierFlagControl) [m appendString:@"⌃"];
    if (f & NSEventModifierFlagOption) [m appendString:@"⌥"];
    if ((f & NSEventModifierFlagShift) && (shortcut || special)) [m appendString:@"⇧"];
    if (f & NSEventModifierFlagCommand) [m appendString:@"⌘"];
    [m appendString:key];
    return m;
}

static NSString *ax_string(AXUIElementRef el, CFStringRef attr) {
    CFTypeRef v = NULL;
    if (AXUIElementCopyAttributeValue(el, attr, &v) != kAXErrorSuccess || !v) return nil;
    NSString *s = CFGetTypeID(v) == CFStringGetTypeID() ? [(__bridge NSString *)v copy] : nil;
    CFRelease(v);
    return s;
}

static BOOL ax_bounds(AXUIElementRef el, CFRange range, CGRect *out) {
    AXValueRef r = AXValueCreate(kAXValueCFRangeType, &range);
    CFTypeRef v = NULL;
    AXError err = AXUIElementCopyParameterizedAttributeValue(el, kAXBoundsForRangeParameterizedAttribute, r, &v);
    CFRelease(r);
    if (err != kAXErrorSuccess || !v) return NO;
    BOOL ok = CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetValue((AXValueRef)v, kAXValueCGRectType, out);
    CFRelease(v);
    // Some apps answer with an empty or absurd rect instead of an error.
    return ok && out->size.height > 1 && out->size.height < 300;
}

/// Where the text caret is (Cocoa global points), via Accessibility, and whether the focused field
/// is a password field. Short timeouts: a busy app must not stall the recording.
static BOOL focused_caret(NSPoint *caret, BOOL *secure) {
    *secure = IsSecureEventInputEnabled();
    AXUIElementRef sys = AXUIElementCreateSystemWide();
    AXUIElementSetMessagingTimeout(sys, 0.05);
    CFTypeRef focused = NULL;
    AXError err = AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute, &focused);
    CFRelease(sys);
    if (err != kAXErrorSuccess || !focused) return NO;
    if (CFGetTypeID(focused) != AXUIElementGetTypeID()) { CFRelease(focused); return NO; }
    AXUIElementRef el = (AXUIElementRef)focused;
    AXUIElementSetMessagingTimeout(el, 0.05);
    NSString *role = ax_string(el, kAXRoleAttribute), *subrole = ax_string(el, kAXSubroleAttribute);
    if ([subrole isEqualToString:(__bridge NSString *)kAXSecureTextFieldSubrole] || [role isEqualToString:@"AXSecureTextField"]) {
        *secure = YES;
    }
    BOOL found = NO;
    CFTypeRef sel = NULL;
    if (!*secure && AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute, &sel) == kAXErrorSuccess && sel) {
        CFRange range;
        if (CFGetTypeID(sel) == AXValueGetTypeID() && AXValueGetValue((AXValueRef)sel, kAXValueCFRangeType, &range)) {
            CGRect r;
            double x = 0;
            // An insertion point has no width of its own: ask for it, else for the character before it.
            if (ax_bounds(el, CFRangeMake(range.location, range.length), &r)) { x = range.length ? CGRectGetMaxX(r) : CGRectGetMidX(r); found = YES; }
            else if (range.location > 0 && ax_bounds(el, CFRangeMake(range.location - 1, 1), &r)) { x = CGRectGetMaxX(r); found = YES; }
            if (found) {
                double h = NSScreen.screens.firstObject.frame.size.height;  // AX is top-left, like CoreGraphics
                *caret = NSMakePoint(x, h - CGRectGetMidY(r));
            }
        }
    }
    if (sel) CFRelease(sel);
    CFRelease(el);
    return found;
}

// ---- Recording ----

@interface MSRecorder () <SCStreamDelegate, SCRecordingOutputDelegate, AVCaptureFileOutputRecordingDelegate>
@property (strong) SCStream *stream;
@property (strong) SCRecordingOutput *output API_AVAILABLE(macos(15.0));
@property (strong) MSTarget *target;
@property (strong) NSURL *url;
@property (strong) NSMutableData *events;
@property (strong) NSMutableArray<NSArray *> *keys;
@property (strong) NSTimer *sampler;
@property (strong) id clickMonitor;
@property (strong) id keyMonitor;
@property double t0;
@property BOOL started;
@property BOOL delivered;
@property (readwrite) BOOL microphone;
@property (copy) void (^onStarted)(NSError *);
@property (copy) void (^onFinished)(MSRecording *, NSError *);
// The webcam, recorded to its own movie next to the screen's.
@property (readwrite, strong, nullable) AVCaptureSession *cameraSession;
@property (strong) AVCaptureMovieFileOutput *cameraOutput;
@property (strong) NSURL *cameraURL;
@property double cameraStart;      // host seconds of the camera movie's first frame, 0 = unknown
@property BOOL awaitingCamera;     // the screen movie is done; deliver once the camera's is
@property (strong) NSError *screenError;
@end

static dispatch_queue_t camera_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("myscreen.camera", DISPATCH_QUEUE_SERIAL); });
    return q;
}

static AVCaptureDevice *pref_device(AVMediaType type, NSString *uid) {
    AVCaptureDevice *d = uid ? [AVCaptureDevice deviceWithUniqueID:uid] : nil;
    return d ?: [AVCaptureDevice defaultDeviceWithMediaType:type];
}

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
        self.keys = [NSMutableArray array];
        self.started = NO;
        self.delivered = NO;

        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
        NSString *name = [NSString stringWithFormat:@"Recording %@", [f stringFromDate:NSDate.date]];
        NSString *folder = MSCaptureFolder();
        self.url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:[name stringByAppendingString:@".mov"]]];

        SCStreamConfiguration *c = config_for(target);
        c.minimumFrameInterval = CMTimeMake(1, (int32_t)MS_FPS);
        c.queueDepth = 6;
        c.pixelFormat = kCVPixelFormatType_32BGRA;
        // Audio goes into the movie's own tracks. Without permission, record without it rather than fail.
        if (MSPrefRecordSystemAudio()) {
            c.capturesAudio = YES;
            c.excludesCurrentProcessAudio = YES;  // not our own capture sounds
            c.sampleRate = 48000;
            c.channelCount = 2;
        }
        self.microphone = MSPrefRecordMicrophone()
            && [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] == AVAuthorizationStatusAuthorized;
        if (self.microphone) {
            c.captureMicrophone = YES;
            NSString *mic = MSPrefMicrophoneID();
            if (mic && [AVCaptureDevice deviceWithUniqueID:mic]) c.microphoneCaptureDeviceID = mic;
        }
        // Keystrokes need Accessibility; ask once, the first time it would matter.
        if (MSPrefRecordKeys() && !MSAccessibilityTrusted(NO)
            && ![NSUserDefaults.standardUserDefaults boolForKey:@"askedForAccessibility"]) {
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"askedForAccessibility"];
            MSAccessibilityTrusted(YES);
        }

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
        [self startCamera:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:
                                                     [name stringByAppendingString:@".camera.mov"]]]];
        [self.stream startCaptureWithCompletionHandler:^(NSError *error) {
            if (error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.stream = nil;
                    [self discardCamera];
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

// ---- The webcam ----

- (void)startCamera:(NSURL *)url {
    if (!MSPrefCamera()) return;
    if ([AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeVideo] != AVAuthorizationStatusAuthorized) return;
    AVCaptureDevice *dev = pref_device(AVMediaTypeVideo, MSPrefCameraID());
    if (!dev) return;
    NSError *err = nil;
    AVCaptureDeviceInput *in = [AVCaptureDeviceInput deviceInputWithDevice:dev error:&err];
    if (!in) { NSLog(@"myscreen: camera: %@", err); return; }
    AVCaptureSession *s = [AVCaptureSession new];
    [s beginConfiguration];
    if ([s canSetSessionPreset:AVCaptureSessionPreset1280x720]) s.sessionPreset = AVCaptureSessionPreset1280x720;
    AVCaptureMovieFileOutput *out = [AVCaptureMovieFileOutput new];
    if (![s canAddInput:in] || ![s canAddOutput:out]) { [s commitConfiguration]; return; }
    [s addInput:in];
    [s addOutput:out];
    [s commitConfiguration];
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    self.cameraSession = s;
    self.cameraOutput = out;
    self.cameraURL = url;
    self.cameraStart = 0;
    // startRunning blocks while the camera warms up; the screen recording doesn't wait for it.
    dispatch_async(camera_queue(), ^{
        [s startRunning];
        if (self.cameraOutput == out) [out startRecordingToOutputFileURL:url recordingDelegate:self];
    });
}

/// Finish the camera movie; `cameraFinished` runs when it's written (or after a timeout).
- (void)stopCamera {
    AVCaptureMovieFileOutput *out = self.cameraOutput;
    if (!out) return;
    dispatch_async(camera_queue(), ^{
        if (out.recording) [out stopRecording];
        else dispatch_async(dispatch_get_main_queue(), ^{ [self cameraFinished:out]; });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self cameraFinished:out];
    });
}

- (void)cameraFinished:(AVCaptureMovieFileOutput *)out {
    if (self.cameraOutput != out) return;
    self.cameraOutput = nil;
    AVCaptureSession *s = self.cameraSession;
    self.cameraSession = nil;  // nothing stays running between recordings
    dispatch_async(camera_queue(), ^{ [s stopRunning]; });
    if (self.awaitingCamera) {
        self.awaitingCamera = NO;
        [self deliver:self.screenError];
    }
}

- (void)discardCamera {
    NSURL *url = self.cameraURL;
    self.cameraURL = nil;
    [self stopCamera];
    if (url) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        });
    }
}

// AVCaptureFileOutputRecordingDelegate
- (void)captureOutput:(AVCaptureFileOutput *)output didStartRecordingToOutputFileAtURL:(NSURL *)url
             startPTS:(CMTime)startPTS fromConnections:(NSArray<AVCaptureConnection *> *)connections {
    (void)url; (void)connections;
    // startPTS is on the session's clock; the screen's t0 is host time (CACurrentMediaTime).
    double fallback = CACurrentMediaTime();
    CMClockRef clock = self.cameraSession.synchronizationClock;
    double start = fallback;
    if (CMTIME_IS_NUMERIC(startPTS)) {
        CMTime host = clock ? CMSyncConvertTime(startPTS, clock, CMClockGetHostTimeClock()) : startPTS;
        double s = CMTimeGetSeconds(host);
        if (isfinite(s) && fabs(s - fallback) < 5) start = s;
    }
    (void)output;
    dispatch_async(dispatch_get_main_queue(), ^{ self.cameraStart = start; });
}

- (void)captureOutput:(AVCaptureFileOutput *)output didFinishRecordingToOutputFileAtURL:(NSURL *)url
      fromConnections:(NSArray<AVCaptureConnection *> *)connections error:(NSError *)error {
    (void)url; (void)connections;
    if (error && ![error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] boolValue]) NSLog(@"myscreen: camera: %@", error);
    AVCaptureMovieFileOutput *out = (AVCaptureMovieFileOutput *)output;
    dispatch_async(dispatch_get_main_queue(), ^{ [self cameraFinished:out]; });
}

// ---- Cursor, clicks and keys ----

- (void)addEventAt:(NSPoint)p kind:(double)kind {
    if (!self.started) return;
    NSRect r = self.target.globalRect;
    double ev[MS_EVENT_STRIDE] = {
        CACurrentMediaTime() - self.t0,
        (p.x - r.origin.x) / r.size.width,
        1.0 - (p.y - r.origin.y) / r.size.height,
        kind,
    };
    [self.events appendBytes:ev length:sizeof ev];
}

- (void)addKey:(NSEvent *)e {
    if (!self.started) return;
    double t = CACurrentMediaTime() - self.t0;
    NSPoint caret;
    BOOL secure = NO;
    BOOL found = focused_caret(&caret, &secure);
    // In a password field nothing about the key is kept: no caret, no label.
    if (found && !secure) [self addEventAt:caret kind:2];
    else [self addEventAt:NSEvent.mouseLocation kind:3];
    [self.keys addObject:@[@(round(t * 10000.0) / 10000.0), secure ? @"•" : key_label(e)]];
}

- (void)beginTracking {
    self.t0 = CACurrentMediaTime();
    self.started = YES;
    [self addEventAt:NSEvent.mouseLocation kind:0];
    __weak MSRecorder *weak = self;
    self.sampler = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0 repeats:YES block:^(NSTimer *t) {
        (void)t;
        [weak addEventAt:NSEvent.mouseLocation kind:0];
    }];
    // A global monitor only sees other apps' events: clicks on the HUD (or anything of ours) aren't
    // in the recording, so they aren't recorded either.
    NSEventMask clicks = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
    self.clickMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:clicks handler:^(NSEvent *e) {
        (void)e;
        [weak addEventAt:NSEvent.mouseLocation kind:1];
    }];
    if (MSPrefRecordKeys() && MSAccessibilityTrusted(NO)) {
        self.keyMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^(NSEvent *e) {
            [weak addKey:e];
        }];
    }
}

- (void)endTracking {
    [self.sampler invalidate];
    self.sampler = nil;
    if (self.clickMonitor) [NSEvent removeMonitor:self.clickMonitor];
    if (self.keyMonitor) [NSEvent removeMonitor:self.keyMonitor];
    self.clickMonitor = nil;
    self.keyMonitor = nil;
}

- (void)stop {
    if (!self.stream) return;
    [self endTracking];
    [self stopCamera];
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
    if (self.delivered || self.awaitingCamera) return;
    if (self.cameraOutput) {
        // The camera movie is still being written; deliver both together.
        self.screenError = error;
        self.awaitingCamera = YES;
        [self stopCamera];
        return;
    }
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
    rec.keys = self.keys;
    rec.pixelScale = self.target.scale;
    if (self.cameraURL && [NSFileManager.defaultManager fileExistsAtPath:self.cameraURL.path]) {
        rec.cameraURL = self.cameraURL;
        rec.cameraOffset = self.cameraStart > 0 ? self.cameraStart - self.t0 : 0;
    }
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
        if (self.onStarted) {
            self.onStarted(error); self.onStarted = nil; self.stream = nil;
            [self discardCamera];
            return;
        }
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
