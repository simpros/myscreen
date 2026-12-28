// The app shell: menu bar item, the Liquid Glass capture bar, countdown, recording HUD, hotkey.
#import "ms.h"
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

NSUInteger MSEditorCount(void);
BOOL MSSettingsOpen(void);

// ---- Helpers ----

void MSShowError(NSString *title, NSError *error) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = error.localizedDescription ?: @"";
    a.alertStyle = NSAlertStyleWarning;
    BOOL permission = [title containsString:@"permission"];
    if (permission) {
        a.informativeText = @"Allow MyScreen under System Settings › Privacy & Security › Screen & System Audio Recording, then try again.";
        [a addButtonWithTitle:@"Open System Settings"];
        [a addButtonWithTitle:@"Cancel"];
    }
    [NSApp activateIgnoringOtherApps:YES];
    if ([a runModal] == NSAlertFirstButtonReturn && permission) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
            @"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
    }
}

void MSEditorsChanged(void) {
    // A menu bar app while capturing; a regular app (Dock icon, ⌘-Tab) while an editor is open.
    NSApplicationActivationPolicy want = (MSEditorCount() > 0 || MSSettingsOpen()) ? NSApplicationActivationPolicyRegular
                                                             : NSApplicationActivationPolicyAccessory;
    if (NSApp.activationPolicy != want) NSApp.activationPolicy = want;
}

/// Liquid Glass on macOS 26+, a vibrant material before that.
static NSView *glass_view(NSRect frame, CGFloat radius, NSView *content) {
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *g = [[NSGlassEffectView alloc] initWithFrame:frame];
        g.cornerRadius = radius;
        g.contentView = content;
        return g;
    }
    NSVisualEffectView *v = [[NSVisualEffectView alloc] initWithFrame:frame];
    v.material = NSVisualEffectMaterialHUDWindow;
    v.state = NSVisualEffectStateActive;
    v.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    v.wantsLayer = YES;
    v.layer.cornerRadius = radius;
    v.layer.masksToBounds = YES;
    content.frame = v.bounds;
    content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [v addSubview:content];
    return v;
}

static NSButton *symbol_button(NSString *symbol, NSString *title, NSString *tip, id target, SEL action) {
    NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium];
    NSImage *img = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:tip] imageWithSymbolConfiguration:cfg];
    NSButton *b = title ? [NSButton buttonWithTitle:title image:img target:target action:action]
                        : [NSButton buttonWithImage:img target:target action:action];
    b.toolTip = tip;
    b.imagePosition = title ? NSImageLeading : NSImageOnly;
    b.controlSize = NSControlSizeLarge;
    if (@available(macOS 26.0, *)) {
        b.bezelStyle = NSBezelStyleGlass;
    } else {
        b.bezelStyle = NSBezelStyleRounded;
    }
    return b;
}

@interface MSPanel : NSPanel
@end
@implementation MSPanel
- (BOOL)canBecomeKeyWindow { return YES; }
@end

static MSPanel *floating_panel(NSSize size) {
    MSPanel *p = [[MSPanel alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
          backing:NSBackingStoreBuffered defer:NO];
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.hasShadow = YES;
    p.level = NSStatusWindowLevel;
    p.movableByWindowBackground = YES;
    p.releasedWhenClosed = NO;
    p.hidesOnDeactivate = NO;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    return p;
}

static NSScreen *mouse_screen(void) {
    NSPoint p = NSEvent.mouseLocation;
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(p, s.frame)) return s;
    return NSScreen.mainScreen;
}

// ---- The app ----

@interface MSApp : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) NSStatusItem *status;
@property (strong) MSPanel *bar;
@property (strong) NSSegmentedControl *mode;
@property (strong) MSPanel *hud;
@property (strong) NSTextField *clock;
@property (strong) NSTimer *clockTimer;
@property (strong) MSRecorder *recorder;
@property (strong) MSPanel *countdown;
- (void)hotkey:(MSAction)action;
@end

static MSApp *g_app;

static OSStatus on_hotkey(EventHandlerCallRef next, EventRef event, void *data) {
    (void)next; (void)data;
    EventHotKeyID hid;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof hid, NULL, &hid) != noErr) return noErr;
    MSAction action = (MSAction)hid.id;
    dispatch_async(dispatch_get_main_queue(), ^{ [g_app hotkey:action]; });
    return noErr;
}

@implementation MSApp

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    (void)n;
    [self buildMainMenu];
    [self buildStatusItem];
    [self registerHotkey];
    [self showBar];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { (void)app; return NO; }

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    (void)app;
    if (!visible) [self showBar];
    return YES;
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    (void)app;
    for (NSURL *u in urls) MSOpenRecordingEditor([MSRecording loadMovie:u]);
}

// ---- Menus ----

- (void)buildMainMenu {
    NSMenu *main = [NSMenu new];
    NSMenuItem *appItem = [main addItemWithTitle:@"" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [NSMenu new];
    [appMenu addItemWithTitle:@"About MyScreen" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:@"Settings…" action:@selector(showSettings) keyEquivalent:@","].target = self;
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:@"Hide MyScreen" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItem:NSMenuItem.separatorItem];
    [appMenu addItemWithTitle:@"Quit MyScreen" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    NSMenuItem *fileItem = [main addItemWithTitle:@"File" action:nil keyEquivalent:@""];
    NSMenu *file = [[NSMenu alloc] initWithTitle:@"File"];
    [file addItemWithTitle:@"New Capture" action:@selector(showBar) keyEquivalent:@"n"].target = self;
    [file addItemWithTitle:@"Open Recording…" action:@selector(openRecording:) keyEquivalent:@"o"].target = self;
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];
    fileItem.submenu = file;

    NSMenuItem *editItem = [main addItemWithTitle:@"Edit" action:nil keyEquivalent:@""];
    NSMenu *edit = [[NSMenu alloc] initWithTitle:@"Edit"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    editItem.submenu = edit;

    NSMenuItem *winItem = [main addItemWithTitle:@"Window" action:nil keyEquivalent:@""];
    NSMenu *win = [[NSMenu alloc] initWithTitle:@"Window"];
    [win addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [win addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    winItem.submenu = win;
    NSApp.windowsMenu = win;
    NSApp.mainMenu = main;
}

- (void)buildStatusItem {
    self.status = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    [self setStatusRecording:NO];
}

- (void)setStatusRecording:(BOOL)recording {
    NSStatusBarButton *b = self.status.button;
    if (recording) {
        b.image = [NSImage imageWithSystemSymbolName:@"stop.circle.fill" accessibilityDescription:@"Stop recording"];
        b.contentTintColor = NSColor.systemRedColor;
        self.status.menu = nil;
        b.target = self;
        b.action = @selector(stopRecording);
        return;
    }
    b.image = [NSImage imageWithSystemSymbolName:@"record.circle" accessibilityDescription:@"MyScreen"];
    b.contentTintColor = nil;
    NSMenu *m = [NSMenu new];
    NSEventModifierFlags flags;
    NSString *key = MSShortcutMenuKey(MSShortcutFor(MSActionCaptureBar), &flags);
    NSMenuItem *cap = [m addItemWithTitle:@"New Capture" action:@selector(showBar) keyEquivalent:key];
    cap.keyEquivalentModifierMask = flags;
    cap.target = self;
    [m addItemWithTitle:@"Open Recording…" action:@selector(openRecording:) keyEquivalent:@""].target = self;
    [m addItemWithTitle:@"Show Captures Folder" action:@selector(showFolder) keyEquivalent:@""].target = self;
    [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:@"Settings…" action:@selector(showSettings) keyEquivalent:@","].target = self;
    [m addItem:NSMenuItem.separatorItem];
    [m addItemWithTitle:@"Quit MyScreen" action:@selector(terminate:) keyEquivalent:@"q"];
    self.status.menu = m;
}

- (void)showSettings { MSShowSettings(); }

- (void)showFolder { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:MSCaptureFolder()]]; }

- (void)openRecording:(id)sender {
    (void)sender;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowedContentTypes = @[UTTypeMovie];
    p.directoryURL = [NSURL fileURLWithPath:MSCaptureFolder()];
    [NSApp activateIgnoringOtherApps:YES];
    if ([p runModal] == NSModalResponseOK) MSOpenRecordingEditor([MSRecording loadMovie:p.URL]);
}

// ---- Global shortcuts (Settings › Keyboard Shortcuts) ----

static EventHotKeyRef g_hotkeys[MS_ACTION_COUNT + 1];

- (void)unregisterHotkeys {
    for (int i = 0; i <= MS_ACTION_COUNT; i++) {
        if (g_hotkeys[i]) UnregisterEventHotKey(g_hotkeys[i]);
        g_hotkeys[i] = NULL;
    }
}

- (void)registerHotkey {
    static BOOL installed;
    if (!installed) {
        EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
        InstallApplicationEventHandler(&on_hotkey, 1, &spec, NULL, NULL);
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(settingsChanged)
                                                   name:MSSettingsChanged object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(shortcutRecording:)
                                                   name:MSShortcutRecording object:nil];
        installed = YES;
    }
    [self unregisterHotkeys];
    for (MSAction a = 1; a <= MS_ACTION_COUNT; a++) {
        MSShortcut s = MSShortcutFor(a);
        if (!MSShortcutIsSet(s)) continue;
        EventHotKeyID hid = {'mscr', (UInt32)a};
        RegisterEventHotKey(s.keyCode, s.modifiers, hid, GetApplicationEventTarget(), 0, &g_hotkeys[a]);
    }
}

- (void)shortcutRecording:(NSNotification *)n {
    // While a shortcut field listens, the old combination must reach it instead of firing.
    if ([n.object boolValue]) [self unregisterHotkeys]; else [self registerHotkey];
}

- (void)settingsChanged {
    [self registerHotkey];
    if (!self.recorder.recording) [self setStatusRecording:NO];
}

- (void)hotkey:(MSAction)action {
    if (self.recorder.recording) {
        if (action == MSActionCaptureBar || action >= MSActionRecordArea) [self stopRecording];
        return;
    }
    switch (action) {
        case MSActionCaptureBar: if (self.bar.visible) [self hideBar]; else [self showBar]; break;
        case MSActionShotArea: [self screenshotOf:MSTargetArea]; break;
        case MSActionShotWindow: [self screenshotOf:MSTargetWindow]; break;
        case MSActionShotScreen: [self screenshotOf:MSTargetDisplay]; break;
        case MSActionRecordArea: [self recordOf:MSTargetArea]; break;
        case MSActionRecordScreen: [self recordOf:MSTargetDisplay]; break;
    }
}

// ---- The capture bar ----

- (void)buildBar {
    NSImage *display = [NSImage imageWithSystemSymbolName:@"display" accessibilityDescription:@"Entire screen"];
    NSImage *window = [NSImage imageWithSystemSymbolName:@"macwindow" accessibilityDescription:@"Window"];
    NSImage *area = [NSImage imageWithSystemSymbolName:@"rectangle.dashed" accessibilityDescription:@"Area"];
    self.mode = [NSSegmentedControl segmentedControlWithImages:@[display, window, area]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:nil];
    [self.mode setToolTip:@"Entire screen" forSegment:0];
    [self.mode setToolTip:@"A window" forSegment:1];
    [self.mode setToolTip:@"An area" forSegment:2];
    self.mode.selectedSegment = [NSUserDefaults.standardUserDefaults integerForKey:@"mode"];
    self.mode.controlSize = NSControlSizeLarge;

    NSButton *shot = symbol_button(@"camera.viewfinder", @"Screenshot", @"Take a screenshot", self, @selector(screenshot));
    NSButton *rec = symbol_button(@"record.circle.fill", @"Record", @"Start recording", self, @selector(record));
    rec.contentTintColor = NSColor.systemRedColor;
    NSButton *close = symbol_button(@"xmark", nil, @"Close", self, @selector(hideBar));
    close.keyEquivalent = @"\e";

    NSBox *sep = [NSBox new];
    sep.boxType = NSBoxSeparator;
    NSStackView *row = [NSStackView stackViewWithViews:@[self.mode, sep, shot, rec, close]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.spacing = 10;
    row.edgeInsets = NSEdgeInsetsMake(10, 14, 10, 12);
    [row setCustomSpacing:14 afterView:self.mode];
    [row setCustomSpacing:14 afterView:sep];
    [sep.heightAnchor constraintEqualToConstant:24].active = YES;
    NSSize size = row.fittingSize;

    self.bar = floating_panel(size);
    self.bar.contentView = glass_view(NSMakeRect(0, 0, size.width, size.height), size.height / 2, row);
}

- (void)place:(NSPanel *)p bottomOf:(NSScreen *)s {
    NSRect v = s.visibleFrame;
    NSSize z = p.frame.size;
    [p setFrameOrigin:NSMakePoint(NSMidX(v) - z.width / 2, NSMinY(v) + 72)];
}

- (void)showBar {
    if (self.recorder.recording) return;
    if (!self.bar) [self buildBar];
    [self place:self.bar bottomOf:mouse_screen()];
    self.bar.alphaValue = 0;
    [self.bar makeKeyAndOrderFront:nil];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.18;
        self.bar.animator.alphaValue = 1;
    }];
}

- (void)hideBar {
    if (!self.bar.visible) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.12;
        self.bar.animator.alphaValue = 0;
    } completionHandler:^{
        [self.bar orderOut:nil];
    }];
}

- (MSTargetKind)kind {
    [NSUserDefaults.standardUserDefaults setInteger:self.mode.selectedSegment forKey:@"mode"];
    return (MSTargetKind)self.mode.selectedSegment;
}

- (void)screenshot { [self screenshotOf:[self kind]]; }

- (void)screenshotOf:(MSTargetKind)kind {
    [self.bar orderOut:nil];
    // Let the bar's fade finish before the capture.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MSPickTarget(kind, ^(MSTarget *t) {
            if (!t) { [self showBar]; return; }
            MSTakeScreenshot(t, ^(CGImageRef image, NSError *error) {
                if (!image) { MSShowError(@"Couldn't take the screenshot", error); return; }
                if (MSPrefPlaySound()) [([NSSound soundNamed:@"Grab"] ?: [NSSound soundNamed:@"Tink"]) play];
                [self deliverScreenshot:image scale:t.scale];
            });
        });
    });
}

- (void)deliverScreenshot:(CGImageRef)image scale:(double)scale {
    MSAfterScreenshot after = MSPrefAfterScreenshot();
    if (after == MSAfterOpenEditor) { MSOpenImageEditor(image, scale); return; }
    NSData *png = MSStyledPNG(image, scale, [MSStyle savedDefault]);
    if (after == MSAfterCopy) {
        NSPasteboard *pb = NSPasteboard.generalPasteboard;
        [pb clearContents];
        [pb setData:png forType:NSPasteboardTypePNG];
        return;
    }
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
    NSString *name = [NSString stringWithFormat:@"Screenshot %@.png", [f stringFromDate:NSDate.date]];
    NSError *err = nil;
    if (![png writeToFile:[MSCaptureFolder() stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:&err]) {
        MSShowError(@"Couldn't save the screenshot", err);
    }
}

- (void)record { [self recordOf:[self kind]]; }

- (void)recordOf:(MSTargetKind)kind {
    [self.bar orderOut:nil];
    MSPickTarget(kind, ^(MSTarget *t) {
        if (!t) { [self showBar]; return; }
        [self countdownOn:t then:^{ [self startRecording:t]; }];
    });
}

// ---- Countdown ----

- (void)countdownOn:(MSTarget *)t then:(void (^)(void))go {
    NSInteger secs = MSPrefCountdown();
    if (secs <= 0) { go(); return; }
    NSScreen *screen = mouse_screen();
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(NSMakePoint(NSMidX(t.globalRect), NSMidY(t.globalRect)), s.frame)) screen = s;
    }
    NSTextField *num = [NSTextField labelWithString:[NSString stringWithFormat:@"%ld", (long)secs]];
    num.font = [NSFont monospacedDigitSystemFontOfSize:64 weight:NSFontWeightSemibold];
    num.alignment = NSTextAlignmentCenter;
    NSView *holder = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 140, 140)];
    num.frame = NSMakeRect(0, 30, 140, 80);
    [holder addSubview:num];
    self.countdown = floating_panel(NSMakeSize(140, 140));
    self.countdown.ignoresMouseEvents = YES;
    self.countdown.contentView = glass_view(NSMakeRect(0, 0, 140, 140), 70, holder);
    NSRect f = screen.frame;
    [self.countdown setFrameOrigin:NSMakePoint(NSMidX(f) - 70, NSMidY(f) - 70)];
    [self.countdown orderFrontRegardless];
    __block NSInteger n = secs;
    [NSTimer scheduledTimerWithTimeInterval:0.75 repeats:YES block:^(NSTimer *timer) {
        n -= 1;
        if (n > 0) { num.stringValue = [NSString stringWithFormat:@"%ld", (long)n]; return; }
        [timer invalidate];
        [self.countdown orderOut:nil];
        self.countdown = nil;
        go();
    }];
}

// ---- Recording ----

- (void)startRecording:(MSTarget *)t {
    self.recorder = [MSRecorder new];
    [self.recorder startWithTarget:t started:^(NSError *error) {
        if (error) {
            self.recorder = nil;
            MSShowError(@"Couldn't start recording", error);
            [self showBar];
            return;
        }
        [self setStatusRecording:YES];
        [self showHud:t];
    } finished:^(MSRecording *rec, NSError *error) {
        [self hideHud];
        [self setStatusRecording:NO];
        self.recorder = nil;
        if (!rec) { MSShowError(@"The recording failed", error); return; }
        MSOpenRecordingEditor(rec);
    }];
}

- (void)stopRecording {
    if (!self.recorder.recording) return;
    [self.recorder stop];
    [self hideHud];
}

- (void)showHud:(MSTarget *)t {
    NSView *dot = [NSView new];
    dot.wantsLayer = YES;
    dot.layer.backgroundColor = NSColor.systemRedColor.CGColor;
    dot.layer.cornerRadius = 5;
    [dot.widthAnchor constraintEqualToConstant:10].active = YES;
    [dot.heightAnchor constraintEqualToConstant:10].active = YES;
    CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
    pulse.fromValue = @1;
    pulse.toValue = @0.25;
    pulse.duration = 0.8;
    pulse.autoreverses = YES;
    pulse.repeatCount = HUGE_VALF;
    [dot.layer addAnimation:pulse forKey:@"pulse"];

    self.clock = [NSTextField labelWithString:@"0:00"];
    self.clock.font = [NSFont monospacedDigitSystemFontOfSize:14 weight:NSFontWeightMedium];
    NSButton *stop = symbol_button(@"stop.fill", @"Stop", [NSString stringWithFormat:@"Stop recording (%@)", MSShortcutLabel(MSShortcutFor(MSActionCaptureBar))], self, @selector(stopRecording));

    NSStackView *row = [NSStackView stackViewWithViews:@[dot, self.clock, stop]];
    row.spacing = 10;
    row.edgeInsets = NSEdgeInsetsMake(8, 16, 8, 8);
    NSSize size = row.fittingSize;
    self.hud = floating_panel(size);
    self.hud.contentView = glass_view(NSMakeRect(0, 0, size.width, size.height), size.height / 2, row);
    NSScreen *screen = mouse_screen();
    for (NSScreen *s in NSScreen.screens) {
        if (NSPointInRect(NSMakePoint(NSMidX(t.globalRect), NSMidY(t.globalRect)), s.frame)) screen = s;
    }
    [self place:self.hud bottomOf:screen];
    [self.hud orderFrontRegardless];

    __weak MSApp *weak = self;
    self.clockTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer) {
        (void)timer;
        NSTimeInterval s = weak.recorder.elapsed;
        weak.clock.stringValue = [NSString stringWithFormat:@"%d:%02d", (int)s / 60, (int)s % 60];
    }];
}

- (void)hideHud {
    [self.clockTimer invalidate];
    self.clockTimer = nil;
    [self.hud orderOut:nil];
    self.hud = nil;
}
@end

// ---- Entry point, called from Blood's main ----

void ms_app_run(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        g_app = [MSApp new];
        NSApp.delegate = g_app;
        [NSApp run];
    }
}
