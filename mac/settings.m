// Preferences and the Settings window.
#import "ms.h"
#import <Carbon/Carbon.h>
#import <ServiceManagement/ServiceManagement.h>

NSNotificationName const MSSettingsChanged = @"MSSettingsChanged";

static NSString *const kAfter = @"afterScreenshot";
static NSString *const kCountdown = @"countdown";
static NSString *const kSound = @"playSound";
static NSString *const kHotkey = @"hotkey";
static NSString *const kFolder = @"captureFolder";

static void register_defaults(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSUserDefaults.standardUserDefaults registerDefaults:@{
            kAfter: @(MSAfterOpenEditor), kCountdown: @3, kSound: @YES, kHotkey: @0}];
    });
}

static NSUserDefaults *prefs(void) {
    register_defaults();
    return NSUserDefaults.standardUserDefaults;
}

MSAfterScreenshot MSPrefAfterScreenshot(void) { return (MSAfterScreenshot)[prefs() integerForKey:kAfter]; }
NSInteger MSPrefCountdown(void) { return [prefs() integerForKey:kCountdown]; }
BOOL MSPrefPlaySound(void) { return [prefs() boolForKey:kSound]; }

static const MSHotkey kHotkeys[] = {
    {kVK_ANSI_6, cmdKey | shiftKey, @"6", NSEventModifierFlagCommand | NSEventModifierFlagShift, @"⇧⌘6"},
    {kVK_ANSI_7, cmdKey | shiftKey, @"7", NSEventModifierFlagCommand | NSEventModifierFlagShift, @"⇧⌘7"},
    {kVK_ANSI_8, cmdKey | shiftKey, @"8", NSEventModifierFlagCommand | NSEventModifierFlagShift, @"⇧⌘8"},
    {kVK_ANSI_R, cmdKey | shiftKey | optionKey, @"r",
     NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption, @"⌥⇧⌘R"},
    {kVK_ANSI_S, cmdKey | controlKey | shiftKey, @"s",
     NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagControl, @"⌃⇧⌘S"},
};
static const NSInteger kHotkeyCount = sizeof kHotkeys / sizeof kHotkeys[0];

MSHotkey MSPrefHotkey(void) {
    NSInteger i = [prefs() integerForKey:kHotkey];
    if (i < 0 || i >= kHotkeyCount) i = 0;
    return kHotkeys[i];
}

NSString *MSCaptureFolder(void) {
    NSString *dir = [prefs() stringForKey:kFolder];
    if (dir.length == 0) {
        NSString *movies = NSSearchPathForDirectoriesInDomains(NSMoviesDirectory, NSUserDomainMask, YES).firstObject;
        dir = [movies stringByAppendingPathComponent:@"MyScreen"];
    }
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// ---- The window ----

@interface MSSettings : NSWindowController <NSWindowDelegate>
@property (strong) NSPathControl *folder;
@property (strong) NSSwitch *login;
@end

static MSSettings *g_settings;

@implementation MSSettings

- (NSTextField *)label:(NSString *)s {
    NSTextField *l = [NSTextField labelWithString:s];
    l.alignment = NSTextAlignmentRight;
    return l;
}

- (NSTextField *)note:(NSString *)s {
    NSTextField *l = [NSTextField wrappingLabelWithString:s];
    l.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    l.textColor = NSColor.secondaryLabelColor;
    [l.widthAnchor constraintLessThanOrEqualToConstant:300].active = YES;
    return l;
}

- (NSPopUpButton *)popup:(NSArray<NSString *> *)titles selected:(NSInteger)i action:(SEL)action {
    NSPopUpButton *p = [NSPopUpButton new];
    [p addItemsWithTitles:titles];
    [p selectItemAtIndex:i];
    p.target = self;
    p.action = action;
    return p;
}

- (NSGridView *)grid:(NSArray<NSArray<NSView *> *> *)rows {
    NSGridView *g = [NSGridView gridViewWithViews:rows];
    g.rowSpacing = 12;
    g.columnSpacing = 10;
    g.rowAlignment = NSGridRowAlignmentFirstBaseline;
    [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    return g;
}

- (NSViewController *)page:(NSString *)title symbol:(NSString *)symbol grid:(NSGridView *)grid {
    NSView *root = [NSView new];
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:grid];
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:root.topAnchor constant:24],
        [grid.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-24],
        [grid.leadingAnchor constraintGreaterThanOrEqualToAnchor:root.leadingAnchor constant:40],
        [grid.centerXAnchor constraintEqualToAnchor:root.centerXAnchor],
        [root.widthAnchor constraintGreaterThanOrEqualToConstant:520],
    ]];
    NSViewController *vc = [NSViewController new];
    vc.view = root;
    vc.title = title;
    vc.representedObject = symbol;
    return vc;
}

- (NSViewController *)generalPage {
    self.login = [NSSwitch new];
    self.login.target = self;
    self.login.action = @selector(toggleLogin:);
    [self syncLogin];

    NSMutableArray *labels = [NSMutableArray array];
    for (NSInteger i = 0; i < kHotkeyCount; i++) [labels addObject:kHotkeys[i].label];
    NSPopUpButton *hotkey = [self popup:labels selected:[prefs() integerForKey:kHotkey] action:@selector(setHotkey:)];

    NSInteger cd = MSPrefCountdown();
    NSPopUpButton *countdown = [self popup:@[@"Off", @"3 seconds", @"5 seconds"]
                                  selected:cd >= 5 ? 2 : (cd >= 3 ? 1 : 0) action:@selector(setCountdown:)];

    NSButton *sound = [NSButton checkboxWithTitle:@"Play a sound when capturing" target:self action:@selector(setSound:)];
    sound.state = MSPrefPlaySound() ? NSControlStateValueOn : NSControlStateValueOff;

    NSGridView *g = [self grid:@[
        @[[self label:@"Launch at login:"], self.login],
        @[[self label:@"Capture shortcut:"], hotkey],
        @[NSGridCell.emptyContentView, [self note:@"Opens the capture bar, or stops a running recording."]],
        @[[self label:@"Recording countdown:"], countdown],
        @[NSGridCell.emptyContentView, sound],
    ]];
    return [self page:@"General" symbol:@"gearshape" grid:g];
}

- (NSViewController *)capturesPage {
    NSPopUpButton *after = [self popup:@[@"Open in the editor", @"Copy to the clipboard", @"Save to the captures folder"]
                              selected:MSPrefAfterScreenshot() action:@selector(setAfter:)];
    self.folder = [NSPathControl new];
    self.folder.pathStyle = NSPathStyleStandard;
    self.folder.URL = [NSURL fileURLWithPath:MSCaptureFolder()];
    self.folder.editable = NO;
    [self.folder.widthAnchor constraintEqualToConstant:260].active = YES;
    NSButton *choose = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(chooseFolder:)];
    NSButton *reveal = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(revealFolder:)];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[choose, reveal]];
    NSButton *reset = [NSButton buttonWithTitle:@"Reset to Standard Look" target:self action:@selector(resetStyle:)];

    NSGridView *g = [self grid:@[
        @[[self label:@"After a screenshot:"], after],
        @[NSGridCell.emptyContentView, [self note:@"Copy and save use your default look."]],
        @[[self label:@"Captures folder:"], self.folder],
        @[NSGridCell.emptyContentView, buttons],
        @[[self label:@"Default look:"], reset],
        @[NSGridCell.emptyContentView, [self note:@"To change it, adjust a capture in the editor and click Save as Default."]],
    ]];
    return [self page:@"Captures" symbol:@"photo.on.rectangle" grid:g];
}

- (instancetype)init {
    NSTabViewController *tabs = [NSTabViewController new];
    tabs.tabStyle = NSTabViewControllerTabStyleToolbar;
    NSWindow *w = [NSWindow windowWithContentViewController:tabs];
    w.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
    w.releasedWhenClosed = NO;
    w.toolbarStyle = NSWindowToolbarStylePreference;
    if ((self = [super initWithWindow:w])) {
        w.delegate = self;
        for (NSViewController *vc in @[[self generalPage], [self capturesPage]]) {
            NSTabViewItem *it = [NSTabViewItem tabViewItemWithViewController:vc];
            it.label = vc.title;
            it.image = [NSImage imageWithSystemSymbolName:vc.representedObject accessibilityDescription:vc.title];
            [tabs addTabViewItem:it];
        }
        w.title = @"General";
    }
    return self;
}

// ---- Actions ----

- (void)syncLogin {
    if (@available(macOS 13.0, *)) {
        self.login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? NSControlStateValueOn
                                                                                           : NSControlStateValueOff;
    }
}

- (void)toggleLogin:(NSSwitch *)s {
    if (@available(macOS 13.0, *)) {
        NSError *err = nil;
        BOOL ok = s.state == NSControlStateValueOn ? [SMAppService.mainAppService registerAndReturnError:&err]
                                                   : [SMAppService.mainAppService unregisterAndReturnError:&err];
        if (!ok) MSShowError(@"Couldn't change Launch at Login", err);
        [self syncLogin];
    }
}

- (void)setHotkey:(NSPopUpButton *)p {
    [prefs() setInteger:p.indexOfSelectedItem forKey:kHotkey];
    [NSNotificationCenter.defaultCenter postNotificationName:MSSettingsChanged object:nil];
}

- (void)setCountdown:(NSPopUpButton *)p {
    static const NSInteger secs[] = {0, 3, 5};
    [prefs() setInteger:secs[MAX(0, MIN(2, p.indexOfSelectedItem))] forKey:kCountdown];
}

- (void)setSound:(NSButton *)b { [prefs() setBool:b.state == NSControlStateValueOn forKey:kSound]; }
- (void)setAfter:(NSPopUpButton *)p { [prefs() setInteger:p.indexOfSelectedItem forKey:kAfter]; }

- (void)chooseFolder:(id)sender {
    (void)sender;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.canChooseDirectories = YES;
    p.canChooseFiles = NO;
    p.canCreateDirectories = YES;
    p.prompt = @"Choose";
    p.directoryURL = [NSURL fileURLWithPath:MSCaptureFolder()];
    [p beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        [prefs() setObject:p.URL.path forKey:kFolder];
        self.folder.URL = p.URL;
    }];
}

- (void)revealFolder:(id)sender {
    (void)sender;
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:MSCaptureFolder()]];
}

- (void)resetStyle:(id)sender {
    (void)sender;
    [MSStyle resetDefault];
}

- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    dispatch_async(dispatch_get_main_queue(), ^{
        g_settings = nil;
        MSEditorsChanged();
    });
}
@end

BOOL MSSettingsOpen(void) { return g_settings != nil; }

void MSShowSettings(void) {
    if (!g_settings) {
        g_settings = [MSSettings new];
        [g_settings.window center];
    }
    MSEditorsChanged();
    [g_settings showWindow:nil];
    [g_settings.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}
