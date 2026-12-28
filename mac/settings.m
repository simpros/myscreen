// Preferences and the Settings window (System Settings style: sidebar + grouped forms).
#import "ms.h"
#import <ServiceManagement/ServiceManagement.h>

NSNotificationName const MSSettingsChanged = @"MSSettingsChanged";

static NSString *const kAfter = @"afterScreenshot";
static NSString *const kCountdown = @"countdown";
static NSString *const kSound = @"playSound";
static NSString *const kFolder = @"captureFolder";

static NSUserDefaults *prefs(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSUserDefaults.standardUserDefaults registerDefaults:@{kAfter: @(MSAfterOpenEditor), kCountdown: @3, kSound: @YES}];
    });
    return NSUserDefaults.standardUserDefaults;
}

MSAfterScreenshot MSPrefAfterScreenshot(void) { return (MSAfterScreenshot)[prefs() integerForKey:kAfter]; }
NSInteger MSPrefCountdown(void) { return [prefs() integerForKey:kCountdown]; }
BOOL MSPrefPlaySound(void) { return [prefs() boolForKey:kSound]; }

NSString *MSCaptureFolder(void) {
    NSString *dir = [prefs() stringForKey:kFolder];
    if (dir.length == 0) {
        NSString *movies = NSSearchPathForDirectoriesInDomains(NSMoviesDirectory, NSUserDomainMask, YES).firstObject;
        dir = [movies stringByAppendingPathComponent:@"MyScreen"];
    }
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// ---- Panes ----

typedef struct { __unsafe_unretained NSString *title; __unsafe_unretained NSString *symbol; __unsafe_unretained NSString *build; } MSPane;

@interface MSSettings : NSWindowController <NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property (strong) NSTableView *sidebar;
@property (strong) NSViewController *content;
@property (strong) NSPathControl *folder;
@property (strong) NSSwitch *login;
@end

static MSSettings *g_settings;

static NSArray<NSColor *> *pane_colors(void) {
    return @[NSColor.systemGrayColor, NSColor.systemBlueColor, NSColor.systemPurpleColor, NSColor.systemRedColor,
             NSColor.systemGrayColor];
}

static const MSPane kPanes[] = {
    {@"General", @"gearshape.fill", @"generalPane"},
    {@"Keyboard Shortcuts", @"keyboard.fill", @"shortcutsPane"},
    {@"Screenshots", @"camera.viewfinder", @"screenshotsPane"},
    {@"Recording", @"record.circle", @"recordingPane"},
    {@"About", @"info.circle.fill", @"aboutPane"},
};
static const NSInteger kPaneCount = sizeof kPanes / sizeof kPanes[0];

@implementation MSSettings

- (instancetype)init {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 720, 540)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:NO];
    w.minSize = NSMakeSize(640, 420);
    w.releasedWhenClosed = NO;
    w.tabbingMode = NSWindowTabbingModeDisallowed;
    w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleAutomatic;
    if ((self = [super initWithWindow:w])) {
        w.delegate = self;
        [self build];
    }
    return self;
}

- (void)build {
    // Sidebar: a source list with colored icons.
    self.sidebar = [NSTableView new];
    self.sidebar.style = NSTableViewStyleSourceList;
    self.sidebar.headerView = nil;
    self.sidebar.rowHeight = 30;
    self.sidebar.intercellSpacing = NSMakeSize(0, 2);
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"pane"];
    [self.sidebar addTableColumn:col];
    self.sidebar.dataSource = self;
    self.sidebar.delegate = self;
    NSScrollView *sideScroll = [NSScrollView new];
    sideScroll.documentView = self.sidebar;
    sideScroll.drawsBackground = NO;
    sideScroll.hasVerticalScroller = YES;
    sideScroll.autohidesScrollers = YES;
    NSViewController *sideVC = [NSViewController new];
    sideVC.view = sideScroll;

    self.content = [NSViewController new];
    self.content.view = [NSView new];

    NSSplitViewController *split = [NSSplitViewController new];
    NSSplitViewItem *side = [NSSplitViewItem sidebarWithViewController:sideVC];
    side.minimumThickness = 200;
    side.maximumThickness = 260;
    side.canCollapse = NO;
    side.allowsFullHeightLayout = YES;
    [split addSplitViewItem:side];
    NSSplitViewItem *main = [NSSplitViewItem splitViewItemWithViewController:self.content];
    main.minimumThickness = 420;
    [split addSplitViewItem:main];
    self.window.contentViewController = split;
    [self.window setContentSize:NSMakeSize(720, 540)];

    NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:@"settings"];
    tb.displayMode = NSToolbarDisplayModeIconOnly;
    self.window.toolbar = tb;
    self.window.toolbarStyle = NSWindowToolbarStyleUnified;

    [self.sidebar reloadData];
    [self.sidebar selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self show:0];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { (void)t; return kPaneCount; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    (void)c;
    NSTableCellView *cell = [t makeViewWithIdentifier:@"cell" owner:self];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = @"cell";
        NSImageView *iv = [NSImageView new];
        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.font = [NSFont systemFontOfSize:13];
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
        iv.translatesAutoresizingMaskIntoConstraints = NO;
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:iv];
        [cell addSubview:tf];
        cell.imageView = iv;
        cell.textField = tf;
        [NSLayoutConstraint activateConstraints:@[
            [iv.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:4],
            [iv.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [iv.widthAnchor constraintEqualToConstant:22],
            [iv.heightAnchor constraintEqualToConstant:22],
            [tf.leadingAnchor constraintEqualToAnchor:iv.trailingAnchor constant:8],
            [tf.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    cell.imageView.image = MSSettingsIcon(kPanes[row].symbol, pane_colors()[row], 22);
    cell.textField.stringValue = kPanes[row].title;
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n {
    (void)n;
    NSInteger row = self.sidebar.selectedRow;
    if (row >= 0) [self show:row];
}

- (void)show:(NSInteger)row {
    self.window.title = kPanes[row].title;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    NSView *page = [self performSelector:NSSelectorFromString(kPanes[row].build)];
#pragma clang diagnostic pop
    // Swap the page inside the split item's fixed view; replacing the controller's view wouldn't show.
    NSView *host = self.content.view;
    for (NSView *old in host.subviews.copy) [old removeFromSuperview];
    page.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:page];
    [NSLayoutConstraint activateConstraints:@[
        [page.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [page.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [page.topAnchor constraintEqualToAnchor:host.topAnchor],
        [page.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
    ]];
}

// ---- Pane builders ----

- (NSSwitch *)switchOn:(BOOL)on action:(SEL)action {
    NSSwitch *s = [NSSwitch new];
    s.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    s.target = self;
    s.action = action;
    s.controlSize = NSControlSizeSmall;
    return s;
}

- (NSPopUpButton *)popup:(NSArray<NSString *> *)titles selected:(NSInteger)i action:(SEL)action {
    NSPopUpButton *p = [NSPopUpButton new];
    [p addItemsWithTitles:titles];
    [p selectItemAtIndex:i];
    p.target = self;
    p.action = action;
    p.controlSize = NSControlSizeSmall;
    return p;
}

- (NSView *)generalPane {
    self.login = [self switchOn:NO action:@selector(toggleLogin:)];
    [self syncLogin];
    self.folder = [NSPathControl new];
    self.folder.pathStyle = NSPathStyleStandard;
    self.folder.URL = [NSURL fileURLWithPath:MSCaptureFolder()];
    self.folder.editable = NO;
    self.folder.controlSize = NSControlSizeSmall;
    [self.folder.widthAnchor constraintLessThanOrEqualToConstant:220].active = YES;
    NSButton *choose = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(chooseFolder:)];
    choose.controlSize = NSControlSizeSmall;
    NSButton *reveal = [NSButton buttonWithTitle:@"Show in Finder" target:self action:@selector(revealFolder:)];
    reveal.controlSize = NSControlSizeSmall;

    return MSFormPage(@[
        MSFormSection(nil, nil, @[
            MSFormRow(@"Open at login", @"Keep MyScreen in the menu bar after you log in.", self.login),
            MSFormRow(@"Capture sound", nil, [self switchOn:MSPrefPlaySound() action:@selector(setSound:)]),
        ]),
        MSFormSection(@"Captures folder", @"Recordings, and screenshots you save directly, go here.", @[
            MSFormRow(@"Location", nil, self.folder),
            MSFormFullRow([NSStackView stackViewWithViews:@[choose, reveal]]),
        ]),
    ], 24);
}

- (NSView *)shortcutsPane {
    NSMutableArray *capture = [NSMutableArray array];
    NSMutableArray *shots = [NSMutableArray array];
    NSMutableArray *recs = [NSMutableArray array];
    for (MSAction a = 1; a <= MS_ACTION_COUNT; a++) {
        MSShortcutField *f = [MSShortcutField new];
        f.shortcutAction = a;
        NSView *row = MSFormRow(MSActionTitle(a), nil, f);
        if (a == MSActionCaptureBar) [capture addObject:row];
        else if (a <= MSActionShotScreen) [shots addObject:row];
        else [recs addObject:row];
    }
    return MSFormPage(@[
        MSFormSection(@"Capture", @"Click a shortcut, then press the new key combination. Delete clears it.", capture),
        MSFormSection(@"Screenshots", @"Skip the capture bar and go straight to a screenshot.", shots),
        MSFormSection(@"Recording", @"While recording, any of these stops the recording.", recs),
    ], 24);
}

- (NSView *)screenshotsPane {
    NSPopUpButton *after = [self popup:@[@"Open in Editor", @"Copy to Clipboard", @"Save to Folder"]
                              selected:MSPrefAfterScreenshot() action:@selector(setAfter:)];
    NSButton *reset = [NSButton buttonWithTitle:@"Reset" target:self action:@selector(resetStyle:)];
    reset.controlSize = NSControlSizeSmall;
    return MSFormPage(@[
        MSFormSection(nil, nil, @[
            MSFormRow(@"After taking a screenshot", @"Copy and Save use your default look.", after),
        ]),
        MSFormSection(@"Default look", @"Style a capture in the editor, then click Save as Default to start new captures that way.", @[
            MSFormRow(@"Reset to the plain capture", @"No background, padding or shadow.", reset),
        ]),
    ], 24);
}

- (NSView *)recordingPane {
    NSInteger cd = MSPrefCountdown();
    NSPopUpButton *countdown = [self popup:@[@"Off", @"3 seconds", @"5 seconds"]
                                  selected:cd >= 5 ? 2 : (cd >= 3 ? 1 : 0) action:@selector(setCountdown:)];
    return MSFormPage(@[
        MSFormSection(nil, nil, @[
            MSFormRow(@"Countdown", @"Time to get ready before recording starts.", countdown),
        ]),
    ], 24);
}

- (NSView *)aboutPane {
    NSImageView *icon = [NSImageView imageViewWithImage:NSApp.applicationIconImage ?: MSSettingsIcon(@"record.circle", NSColor.systemRedColor, 64)];
    [icon.widthAnchor constraintEqualToConstant:64].active = YES;
    [icon.heightAnchor constraintEqualToConstant:64].active = YES;
    NSString *v = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev";
    NSTextField *name = [NSTextField labelWithString:@"MyScreen"];
    name.font = [NSFont systemFontOfSize:20 weight:NSFontWeightSemibold];
    NSTextField *ver = [NSTextField labelWithString:[NSString stringWithFormat:@"Version %@", v]];
    ver.textColor = NSColor.secondaryLabelColor;
    NSStackView *head = [NSStackView stackViewWithViews:@[icon, name, ver]];
    head.orientation = NSUserInterfaceLayoutOrientationVertical;
    head.spacing = 6;
    return MSFormPage(@[MSFormSection(nil, nil, @[MSFormFullRow(head)])], 24);
}

// ---- Actions ----

- (void)syncLogin {
    self.login.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled ? NSControlStateValueOn
                                                                                       : NSControlStateValueOff;
}

- (void)toggleLogin:(NSSwitch *)s {
    NSError *err = nil;
    BOOL ok = s.state == NSControlStateValueOn ? [SMAppService.mainAppService registerAndReturnError:&err]
                                               : [SMAppService.mainAppService unregisterAndReturnError:&err];
    if (!ok) MSShowError(@"Couldn't change Open at Login", err);
    [self syncLogin];
}

- (void)setCountdown:(NSPopUpButton *)p {
    static const NSInteger secs[] = {0, 3, 5};
    [prefs() setInteger:secs[MAX(0, MIN(2, p.indexOfSelectedItem))] forKey:kCountdown];
}
- (void)setSound:(NSSwitch *)s { [prefs() setBool:s.state == NSControlStateValueOn forKey:kSound]; }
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

- (void)resetStyle:(NSButton *)b {
    [MSStyle resetDefault];
    b.title = @"Done";
    b.enabled = NO;
}

- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [self.window makeFirstResponder:nil];  // stop any shortcut recording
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
