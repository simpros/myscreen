// The editor: a preview with a native inspector and toolbar, and export.
#import "ms.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSMutableSet *g_editors;

// ---- A round gradient swatch for the background picker. ----

@interface MSSwatch : NSButton
@property NSInteger index;
@property BOOL chosen;
@end

@implementation MSSwatch
- (NSSize)intrinsicContentSize { return NSMakeSize(30, 30); }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    MSBackground b = MSBackgroundAt(self.index);
    NSRect r = NSInsetRect(self.bounds, 4, 4);
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:b.r0 green:b.g0 blue:b.b0 alpha:1]
                                                  endingColor:[NSColor colorWithSRGBRed:b.r1 green:b.g1 blue:b.b1 alpha:1]];
    [g drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:r] angle:-45];
    [[NSColor colorWithWhite:0 alpha:0.15] setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 0.5, 0.5)] stroke];
    if (self.chosen) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(self.bounds, 1.5, 1.5)];
        ring.lineWidth = 2.5;
        [NSColor.controlAccentColor setStroke];
        [ring stroke];
    }
}
@end

// ---- Editor ----

static NSToolbarItemIdentifier const kCopy = @"copy";
static NSToolbarItemIdentifier const kExport = @"export";
static NSToolbarItemIdentifier const kReveal = @"reveal";

@interface MSEditor : NSWindowController <NSToolbarDelegate, NSWindowDelegate>
@property (strong) MSStyle *style;
@property (nonatomic) CGImageRef image;
@property double pixelScale;
@property (strong) MSRecording *recording;
@property (strong) AVURLAsset *asset;
@property (strong) AVAssetTrack *track;
@property (strong) AVPlayer *player;
@property (strong) NSImageView *imageView;
@property (strong) AVPlayerView *playerView;
@property (strong) NSMutableArray<MSSwatch *> *swatches;
@property BOOL pending;
@end

@implementation MSEditor

- (void)dealloc { CGImageRelease(_image); }

- (instancetype)initWithTitle:(NSString *)title {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1180, 760)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:NO];
    w.title = title;
    w.minSize = NSMakeSize(820, 520);
    w.releasedWhenClosed = NO;
    w.tabbingMode = NSWindowTabbingModeDisallowed;
    if ((self = [super initWithWindow:w])) {
        _style = [MSStyle savedDefault];
        _swatches = [NSMutableArray array];
        w.delegate = self;
    }
    return self;
}

- (BOOL)isVideo { return self.recording != nil; }

// ---- Building the window ----

- (void)build {
    NSViewController *preview = [NSViewController new];
    NSView *pv = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 860, 760)];
    preview.view = pv;
    NSView *stage;
    if (self.isVideo) {
        self.playerView = [AVPlayerView new];
        self.playerView.controlsStyle = AVPlayerViewControlsStyleFloating;
        self.playerView.showsFullScreenToggleButton = YES;
        self.playerView.videoGravity = AVLayerVideoGravityResizeAspect;
        self.playerView.player = self.player;
        stage = self.playerView;
    } else {
        self.imageView = [NSImageView new];
        self.imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
        self.imageView.imageFrameStyle = NSImageFrameNone;
        // Otherwise its intrinsic size (the full image) becomes the window's minimum size.
        for (NSNumber *o in @[@(NSLayoutConstraintOrientationHorizontal), @(NSLayoutConstraintOrientationVertical)]) {
            [self.imageView setContentCompressionResistancePriority:NSLayoutPriorityFittingSizeCompression - 1
                                                     forOrientation:o.integerValue];
            [self.imageView setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:o.integerValue];
        }
        stage = self.imageView;
    }
    stage.translatesAutoresizingMaskIntoConstraints = NO;
    [pv addSubview:stage];
    NSLayoutGuide *safe = pv.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stage.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:28],
        [stage.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-28],
        [stage.topAnchor constraintEqualToAnchor:safe.topAnchor constant:20],
        [stage.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-28],
    ]];

    NSViewController *inspector = [NSViewController new];
    inspector.view = [self buildInspector];

    NSSplitViewController *split = [NSSplitViewController new];
    NSSplitViewItem *main = [NSSplitViewItem splitViewItemWithViewController:preview];
    NSSplitViewItem *side = [NSSplitViewItem inspectorWithViewController:inspector];
    side.minimumThickness = 280;
    side.maximumThickness = 340;
    side.canCollapse = YES;
    [split addSplitViewItem:main];
    [split addSplitViewItem:side];
    self.window.contentViewController = split;
    [self.window setContentSize:NSMakeSize(1180, 760)];

    NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:@"editor"];
    tb.delegate = self;
    tb.displayMode = NSToolbarDisplayModeIconOnly;
    tb.allowsUserCustomization = NO;
    self.window.toolbar = tb;
    self.window.toolbarStyle = NSWindowToolbarStyleUnified;
}

- (NSTextField *)header:(NSString *)text {
    NSTextField *l = [NSTextField labelWithString:text];
    l.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
    l.textColor = NSColor.secondaryLabelColor;
    return l;
}

- (NSView *)row:(NSString *)label control:(NSView *)control {
    NSTextField *l = [NSTextField labelWithString:label];
    l.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
    [l setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *row = [NSStackView stackViewWithViews:@[l, control]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.distribution = NSStackViewDistributionFill;
    row.spacing = 12;
    [l.widthAnchor constraintEqualToConstant:96].active = YES;
    return row;
}

- (NSSlider *)slider:(double)value min:(double)lo max:(double)hi action:(SEL)action {
    NSSlider *s = [NSSlider sliderWithValue:value minValue:lo maxValue:hi target:self action:action];
    s.continuous = YES;
    s.controlSize = NSControlSizeSmall;
    return s;
}

- (NSSwitch *)toggle:(BOOL)on action:(SEL)action {
    NSSwitch *s = [NSSwitch new];
    s.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    s.target = self;
    s.action = action;
    s.controlSize = NSControlSizeSmall;
    return s;
}

- (NSView *)spacer {
    NSView *v = [NSView new];
    [v.heightAnchor constraintEqualToConstant:6].active = YES;
    return v;
}

- (NSView *)buildInspector {
    NSMutableArray *items = [NSMutableArray array];

    [items addObject:[self header:@"BACKGROUND"]];
    NSStackView *sw = [NSStackView new];
    sw.spacing = 4;
    for (NSInteger i = 0; i < MSBackgroundCount(); i++) {
        MSSwatch *s = [MSSwatch new];
        s.index = i;
        s.bordered = NO;
        s.title = @"";
        s.toolTip = MSBackgroundAt(i).name;
        s.chosen = i == self.style.background;
        s.target = self;
        s.action = @selector(pickBackground:);
        [self.swatches addObject:s];
        [sw addArrangedSubview:s];
    }
    [items addObject:sw];
    [items addObject:[self spacer]];

    [items addObject:[self header:@"FRAME"]];
    [items addObject:[self row:@"Padding" control:[self slider:self.style.padding min:0 max:0.25 action:@selector(setPadding:)]]];
    [items addObject:[self row:@"Corners" control:[self slider:self.style.radius min:0 max:0.08 action:@selector(setRadius:)]]];
    [items addObject:[self row:@"Shadow" control:[self slider:self.style.shadow min:0 max:1 action:@selector(setShadow:)]]];
    NSPopUpButton *aspect = [NSPopUpButton new];
    [aspect addItemsWithTitles:@[@"Auto", @"16:9", @"4:3", @"1:1", @"9:16"]];
    aspect.target = self;
    aspect.action = @selector(setAspect:);
    [aspect selectItemAtIndex:[self aspectIndex]];
    aspect.controlSize = NSControlSizeSmall;
    [items addObject:[self row:@"Aspect" control:aspect]];

    if (self.isVideo) {
        [items addObject:[self spacer]];
        [items addObject:[self header:@"CAMERA"]];
        [items addObject:[self row:@"Auto zoom" control:[self toggle:self.style.autoZoom action:@selector(setAutoZoom:)]]];
        [items addObject:[self row:@"Zoom" control:[self slider:self.style.zoom min:1.2 max:3 action:@selector(setZoom:)]]];
        [items addObject:[self spacer]];
        [items addObject:[self header:@"CURSOR"]];
        [items addObject:[self row:@"Show" control:[self toggle:self.style.showCursor action:@selector(setShowCursor:)]]];
        [items addObject:[self row:@"Smooth" control:[self toggle:self.style.smoothCursor action:@selector(setSmooth:)]]];
        [items addObject:[self row:@"Click ripple" control:[self toggle:self.style.ripple action:@selector(setRipple:)]]];
        [items addObject:[self row:@"Size" control:[self slider:self.style.cursorScale min:0.6 max:3 action:@selector(setCursorScale:)]]];
    }

    [items addObject:[self spacer]];
    NSButton *save = [NSButton buttonWithTitle:@"Save as Default" target:self action:@selector(saveDefault:)];
    save.toolTip = @"Start new captures with this look";
    save.controlSize = NSControlSizeSmall;
    [items addObject:save];

    NSStackView *stack = [NSStackView stackViewWithViews:items];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSView *v in items) {
        if ([v isKindOfClass:NSStackView.class] && v != sw) {
            [v.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
        }
    }

    NSView *root = [NSView new];
    [root addSubview:stack];
    NSLayoutGuide *safe = root.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:18],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-18],
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:14],
    ]];
    return root;
}

// ---- Inspector actions ----

- (NSInteger)aspectIndex {
    static const double aspects[] = {0, 16.0 / 9.0, 4.0 / 3.0, 1.0, 9.0 / 16.0};
    for (NSInteger i = 0; i < 5; i++) if (fabs(self.style.aspect - aspects[i]) < 0.001) return i;
    return 0;
}

- (void)saveDefault:(NSButton *)b {
    [self.style saveAsDefault];
    b.title = @"Saved";
    b.enabled = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        b.title = @"Save as Default";
        b.enabled = YES;
    });
}

- (void)pickBackground:(MSSwatch *)s {
    self.style.background = s.index;
    for (MSSwatch *o in self.swatches) { o.chosen = o == s; o.needsDisplay = YES; }
    [self restyle];
}
- (void)setPadding:(NSSlider *)s { self.style.padding = s.doubleValue; [self restyle]; }
- (void)setRadius:(NSSlider *)s { self.style.radius = s.doubleValue; [self restyle]; }
- (void)setShadow:(NSSlider *)s { self.style.shadow = s.doubleValue; [self restyle]; }
- (void)setAspect:(NSPopUpButton *)p {
    static const double aspects[] = {0, 16.0 / 9.0, 4.0 / 3.0, 1.0, 9.0 / 16.0};
    self.style.aspect = aspects[MAX(0, MIN(4, p.indexOfSelectedItem))];
    [self restyle];
}
- (void)setAutoZoom:(NSSwitch *)s { self.style.autoZoom = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setZoom:(NSSlider *)s { self.style.zoom = s.doubleValue; [self restyle]; }
- (void)setShowCursor:(NSSwitch *)s { self.style.showCursor = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setSmooth:(NSSwitch *)s { self.style.smoothCursor = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setRipple:(NSSwitch *)s { self.style.ripple = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setCursorScale:(NSSlider *)s { self.style.cursorScale = s.doubleValue; [self restyle]; }

/// Coalesce slider drags into at most one re-render per runloop turn.
- (void)restyle {
    if (self.pending) return;
    self.pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.pending = NO;
        [self render];
    });
}

// ---- Rendering ----

- (CGSize)imagePixels { return CGSizeMake(CGImageGetWidth(self.image), CGImageGetHeight(self.image)); }

- (CIImage *)stillOutputWidth:(double)out_w {
    CIImage *src = [CIImage imageWithCGImage:self.image];
    MSLayout L = MSComputeLayout(self.imagePixels, self.style, out_w);
    return MSRender(src, self.style, L, NULL, self.pixelScale);
}

- (double)stillExportWidth {
    double w = self.imagePixels.width;
    return 2.0 * round(w * (1.0 + 2.0 * self.style.padding) / 2.0);
}

- (void)render {
    if (self.isVideo) {
        AVPlayerItem *item = self.player.currentItem;
        item.videoComposition = MSMakeComposition(self.asset, self.track, self.recording, self.style, 1920);
        if (self.player.rate == 0) {
            // Nudge the paused player so the new look shows right away.
            [self.player seekToTime:self.player.currentTime toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        }
        return;
    }
    CIImage *out = [self stillOutputWidth:fmin(2400, self.stillExportWidth)];
    CGImageRef cg = [MSSharedContext() createCGImage:out fromRect:out.extent];
    if (!cg) return;
    self.imageView.image = [[NSImage alloc] initWithCGImage:cg size:NSZeroSize];
    CGImageRelease(cg);
}

// ---- Toolbar ----

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    (void)toolbar;
    NSMutableArray *ids = [NSMutableArray arrayWithObject:NSToolbarFlexibleSpaceItemIdentifier];
    if (self.isVideo) [ids addObject:kReveal]; else [ids addObject:kCopy];
    [ids addObject:kExport];
    [ids addObject:NSToolbarInspectorTrackingSeparatorItemIdentifier];
    [ids addObject:NSToolbarFlexibleSpaceItemIdentifier];
    [ids addObject:NSToolbarToggleInspectorItemIdentifier];
    return ids;
}
- (NSArray<NSToolbarItemIdentifier> *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [self toolbarDefaultItemIdentifiers:toolbar];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSToolbarItemIdentifier)ident
    willBeInsertedIntoToolbar:(BOOL)flag {
    (void)toolbar; (void)flag;
    NSToolbarItem *it = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
    it.target = self;
    if ([ident isEqual:kCopy]) {
        it.label = @"Copy";
        it.toolTip = @"Copy the image";
        it.image = [NSImage imageWithSystemSymbolName:@"doc.on.doc" accessibilityDescription:@"Copy"];
        it.action = @selector(copy:);
    } else if ([ident isEqual:kReveal]) {
        it.label = @"Show in Finder";
        it.toolTip = @"Show the raw recording in Finder";
        it.image = [NSImage imageWithSystemSymbolName:@"folder" accessibilityDescription:@"Show in Finder"];
        it.action = @selector(reveal:);
    } else if ([ident isEqual:kExport]) {
        it.label = @"Export";
        it.toolTip = self.isVideo ? @"Export as MP4" : @"Export as PNG";
        it.image = [NSImage imageWithSystemSymbolName:@"square.and.arrow.up" accessibilityDescription:@"Export"];
        it.action = @selector(export:);
        if (@available(macOS 26.0, *)) it.style = NSToolbarItemStyleProminent;
    }
    return it;
}

// ---- Copy / export ----

- (NSData *)pngData { return MSStyledPNG(self.image, self.pixelScale, self.style); }

- (void)copy:(id)sender {
    (void)sender;
    if (self.isVideo) return;
    NSData *png = self.pngData;
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setData:png forType:NSPasteboardTypePNG];
}

- (void)reveal:(id)sender {
    (void)sender;
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[self.recording.movieURL]];
}

- (void)export:(id)sender {
    (void)sender;
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSString *base = self.window.title;
    NSPopUpButton *quality = nil;
    if (self.isVideo) {
        panel.allowedContentTypes = @[UTTypeMPEG4Movie];
        panel.nameFieldStringValue = [base stringByAppendingPathExtension:@"mp4"];
        quality = [NSPopUpButton new];
        [quality addItemsWithTitles:@[@"1080p", @"1440p", @"4K"]];
        NSStackView *acc = [NSStackView stackViewWithViews:@[[NSTextField labelWithString:@"Resolution:"], quality]];
        acc.edgeInsets = NSEdgeInsetsMake(10, 10, 10, 10);
        panel.accessoryView = acc;
    } else {
        panel.allowedContentTypes = @[UTTypePNG];
        panel.nameFieldStringValue = [base stringByAppendingPathExtension:@"png"];
    }
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        if (!self.isVideo) {
            NSError *err = nil;
            if (![self.pngData writeToURL:panel.URL options:NSDataWritingAtomic error:&err]) {
                MSShowError(@"Couldn't save the image", err);
            }
            return;
        }
        static const double widths[] = {1920, 2560, 3840};
        [self exportMovieTo:panel.URL width:widths[MAX(0, MIN(2, quality.indexOfSelectedItem))]];
    }];
}

- (void)exportMovieTo:(NSURL *)url width:(double)width {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    AVAssetExportSession *ex = [[AVAssetExportSession alloc] initWithAsset:self.asset
                                                                presetName:AVAssetExportPresetHighestQuality];
    ex.outputURL = url;
    ex.outputFileType = AVFileTypeMPEG4;
    ex.videoComposition = MSMakeComposition(self.asset, self.track, self.recording, self.style, width);
    ex.shouldOptimizeForNetworkUse = YES;

    // A small progress sheet.
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 340, 96)
                                                  styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    NSTextField *label = [NSTextField labelWithString:@"Exporting…"];
    label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    NSProgressIndicator *bar = [NSProgressIndicator new];
    bar.indeterminate = NO;
    bar.minValue = 0;
    bar.maxValue = 1;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:ex action:@selector(cancelExport)];
    NSStackView *st = [NSStackView stackViewWithViews:@[label, bar, cancel]];
    st.orientation = NSUserInterfaceLayoutOrientationVertical;
    st.alignment = NSLayoutAttributeLeading;
    st.edgeInsets = NSEdgeInsetsMake(18, 20, 16, 20);
    [bar.widthAnchor constraintEqualToConstant:300].active = YES;
    sheet.contentView = st;
    [self.window beginSheet:sheet completionHandler:nil];

    NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
        (void)t;
        bar.doubleValue = ex.progress;
    }];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [ex exportAsynchronouslyWithCompletionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [timer invalidate];
            [self.window endSheet:sheet];
            if (ex.status == AVAssetExportSessionStatusCompleted) {
                [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[url]];
            } else if (ex.status == AVAssetExportSessionStatusFailed) {
                MSShowError(@"Export failed", ex.error);
            }
        });
    }];
#pragma clang diagnostic pop
}

// ---- Window lifecycle ----

- (void)present {
    if (!g_editors) g_editors = [NSMutableSet set];
    [g_editors addObject:self];
    [self build];
    [self render];
    [self.window center];
    MSEditorsChanged();
    [self showWindow:nil];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)windowWillClose:(NSNotification *)n {
    (void)n;
    [self.player pause];
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_editors removeObject:self];
        MSEditorsChanged();
    });
}
@end

NSUInteger MSEditorCount(void) { return g_editors.count; }

void MSOpenImageEditor(CGImageRef image, double pixel_scale) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
    MSEditor *e = [[MSEditor alloc] initWithTitle:[NSString stringWithFormat:@"Screenshot %@", [f stringFromDate:NSDate.date]]];
    e.image = CGImageRetain(image);
    e.pixelScale = pixel_scale;
    [e present];
}

void MSOpenRecordingEditor(MSRecording *rec) {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:rec.movieURL options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        [asset loadValuesAsynchronouslyForKeys:@[@"duration"] completionHandler:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                AVAssetTrack *track = tracks.firstObject;
                if (!track) { MSShowError(@"Couldn't open the recording", error); return; }
                MSEditor *e = [[MSEditor alloc] initWithTitle:rec.movieURL.URLByDeletingPathExtension.lastPathComponent];
                e.recording = rec;
                e.asset = asset;
                e.track = track;
                e.player = [AVPlayer playerWithPlayerItem:[AVPlayerItem playerItemWithAsset:asset]];
                e.player.actionAtItemEnd = AVPlayerActionAtItemEndPause;
                [e present];
                [e.player play];
            });
        }];
    }];
}

NSData *MSStyledPNG(CGImageRef image, double pixel_scale, MSStyle *style) {
    CGSize px = CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image));
    double out_w = 2.0 * round(px.width * (1.0 + 2.0 * style.padding) / 2.0);
    CIImage *out = MSRender([CIImage imageWithCGImage:image], style, MSComputeLayout(px, style, out_w), NULL, pixel_scale);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSData *png = [MSSharedContext() PNGRepresentationOfImage:out format:kCIFormatRGBA8 colorSpace:cs options:@{}];
    CGColorSpaceRelease(cs);
    return png;
}
