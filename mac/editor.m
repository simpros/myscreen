// The editor: a canvas with annotation tools on a floating glass palette, a grouped inspector, and export.
#import "ms.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSMutableSet *g_editors;

typedef NS_ENUM(NSInteger, MSTool) { MSToolSelect = 0, MSToolGlass, MSToolFrost, MSToolSpotlight, MSToolHighlight };

static MSAnnotationKind kind_for_tool(MSTool t) {
    switch (t) {
        case MSToolGlass: return MSAnnotateGlass;
        case MSToolFrost: return MSAnnotateFrost;
        case MSToolSpotlight: return MSAnnotateSpotlight;
        case MSToolHighlight: return MSAnnotateHighlight;
        default: return 0;
    }
}

static NSView *glass_panel(NSView *content, CGFloat radius) {
    if (@available(macOS 26.0, *)) {
        NSGlassEffectView *g = [NSGlassEffectView new];
        g.cornerRadius = radius;
        g.contentView = content;
        return g;
    }
    NSVisualEffectView *v = [NSVisualEffectView new];
    v.material = NSVisualEffectMaterialHUDWindow;
    v.state = NSVisualEffectStateActive;
    v.wantsLayer = YES;
    v.layer.cornerRadius = radius;
    v.layer.masksToBounds = YES;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [v addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:v.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:v.bottomAnchor],
    ]];
    return v;
}

// ---- A round gradient swatch for the background picker. ----

@interface MSSwatch : NSButton
@property NSInteger index;
@property BOOL chosen;
@end

@implementation MSSwatch
- (NSSize)intrinsicContentSize { return NSMakeSize(32, 32); }
- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    MSBackground b = MSBackgroundAt(self.index);
    NSRect r = NSInsetRect(self.bounds, 5, 5);
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[NSColor colorWithSRGBRed:b.r0 green:b.g0 blue:b.b0 alpha:1]
                                                  endingColor:[NSColor colorWithSRGBRed:b.r1 green:b.g1 blue:b.b1 alpha:1]];
    [g drawInBezierPath:[NSBezierPath bezierPathWithOvalInRect:r] angle:-45];
    [[NSColor colorWithWhite:0 alpha:0.12] setStroke];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 0.5, 0.5)] stroke];
    if (self.chosen) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(self.bounds, 1.5, 1.5)];
        ring.lineWidth = 2.5;
        [NSColor.controlAccentColor setStroke];
        [ring stroke];
    }
}
@end

// ---- Canvas ----

@class MSEditor;

@interface MSCanvas : NSView
@property (weak) MSEditor *editor;
@property (strong) NSImage *image;
@property MSLayout outLayout;
@property NSPoint anchor;
@property NSRect draft;          // view coords while creating
@property NSInteger dragMode;    // 0 none, 1 create, 2 move, 3 resize
@property CGRect dragStart;      // normalized rect at drag start
@property NSPoint dragOrigin;    // view point at drag start
@property NSInteger corner;      // resize handle 0..3
@end

@interface MSEditor : NSWindowController <NSToolbarDelegate, NSWindowDelegate>
@property (strong) MSStyle *style;
@property (nonatomic) CGImageRef image;
@property double pixelScale;
@property (strong) MSRecording *recording;
@property (strong) AVURLAsset *asset;
@property (strong) AVAssetTrack *track;
@property (strong) AVPlayer *player;
@property (strong) MSCanvas *canvas;
@property (strong) AVPlayerView *playerView;
@property (strong) NSMutableArray<MSSwatch *> *swatches;
@property (strong) NSMutableArray<MSAnnotation *> *annotations;
@property (strong) MSAnnotation *selected;
@property (nonatomic) MSTool tool;
@property (strong) NSSegmentedControl *tools;
@property (strong) NSButton *trash;
@property (strong) NSView *frameSection;
@property (strong) NSStackView *effectHost;
@property (strong) MSAnnotation *toolTemplate;   // what new effects of the current tool look like
@property (weak) MSAnnotation *shownEffect;
@property BOOL pending;
- (void)annotationsChanged;
- (void)setTool:(MSTool)tool;
- (void)deleteSelected;
@end

@implementation MSCanvas

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (NSRect)imageRect {
    if (!self.image) return NSZeroRect;
    NSSize s = NSMakeSize(self.outLayout.out_w, self.outLayout.out_h);
    // Clear of the transparent titlebar above and the floating palette below.
    CGFloat top = self.safeAreaInsets.top;
    NSRect area = NSMakeRect(36, top + 24, self.bounds.size.width - 72, self.bounds.size.height - top - 24 - 92);
    CGFloat f = fmin(area.size.width / s.width, area.size.height / s.height);
    if (f <= 0) return NSZeroRect;
    NSSize z = NSMakeSize(round(s.width * f), round(s.height * f));
    return NSMakeRect(round(NSMidX(area) - z.width / 2), round(NSMidY(area) - z.height / 2), z.width, z.height);
}

- (NSRect)viewRectFor:(CGRect)n {
    NSRect ir = self.imageRect;
    MSLayout L = self.outLayout;
    double f = ir.size.width / L.out_w;
    return NSMakeRect(ir.origin.x + (L.x + n.origin.x * L.w) * f, ir.origin.y + (L.y + n.origin.y * L.h) * f,
                      n.size.width * L.w * f, n.size.height * L.h * f);
}

- (CGPoint)normFor:(NSPoint)p {
    NSRect ir = self.imageRect;
    MSLayout L = self.outLayout;
    double f = ir.size.width / L.out_w;
    return CGPointMake(((p.x - ir.origin.x) / f - L.x) / L.w, ((p.y - ir.origin.y) / f - L.y) / L.h);
}

- (CGRect)normRectFor:(NSRect)v {
    CGPoint a = [self normFor:v.origin];
    CGPoint b = [self normFor:NSMakePoint(NSMaxX(v), NSMaxY(v))];
    CGRect r = CGRectMake(fmin(a.x, b.x), fmin(a.y, b.y), fabs(b.x - a.x), fabs(b.y - a.y));
    return CGRectIntersection(r, CGRectMake(0, 0, 1, 1));
}

- (void)drawRect:(NSRect)dirty {
    [NSColor.underPageBackgroundColor setFill];
    NSRectFill(dirty);
    NSRect ir = self.imageRect;
    if (NSIsEmptyRect(ir)) return;
    BOOL plain = !self.editor.style.backgroundEnabled;
    [NSGraphicsContext saveGraphicsState];
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:plain ? 0.28 : 0.18];
    sh.shadowBlurRadius = plain ? 22 : 14;
    sh.shadowOffset = NSMakeSize(0, -6);
    [sh set];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:ir xRadius:plain ? 8 : 4 yRadius:plain ? 8 : 4];
    [NSColor.blackColor setFill];
    [clip fill];
    [NSGraphicsContext restoreGraphicsState];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    [self.image drawInRect:ir fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
            respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
    [NSGraphicsContext restoreGraphicsState];

    if (self.dragMode == 1 && !NSIsEmptyRect(self.draft)) {
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:self.draft xRadius:6 yRadius:6];
        CGFloat dash[] = {5, 4};
        [p setLineDash:dash count:2 phase:0];
        p.lineWidth = 1.5;
        [NSColor.controlAccentColor setStroke];
        [p stroke];
    }
    MSAnnotation *sel = self.editor.selected;
    if (sel) {
        NSRect r = [self viewRectFor:sel.rect];
        NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSInsetRect(r, -1.5, -1.5)];
        p.lineWidth = 1.5;
        [NSColor.controlAccentColor setStroke];
        [p stroke];
        for (NSInteger i = 0; i < 4; i++) {
            NSRect h = [self handle:i of:r];
            NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:h];
            [NSColor.whiteColor setFill];
            [dot fill];
            dot.lineWidth = 1.5;
            [dot stroke];
        }
    }
}

- (NSRect)handle:(NSInteger)i of:(NSRect)r {
    NSPoint c = NSMakePoint(i % 2 ? NSMaxX(r) : NSMinX(r), i / 2 ? NSMaxY(r) : NSMinY(r));
    return NSMakeRect(c.x - 5, c.y - 5, 10, 10);
}

- (void)resetCursorRects {
    if (self.editor.tool != MSToolSelect) [self addCursorRect:self.imageRect cursor:NSCursor.crosshairCursor];
}

- (void)mouseDown:(NSEvent *)e {
    [self.window makeFirstResponder:self];
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    MSEditor *ed = self.editor;
    self.dragOrigin = p;
    if (ed.tool != MSToolSelect) {
        if (!NSPointInRect(p, self.imageRect)) return;
        self.dragMode = 1;
        self.anchor = p;
        self.draft = NSZeroRect;
        return;
    }
    if (ed.selected) {
        NSRect r = [self viewRectFor:ed.selected.rect];
        for (NSInteger i = 0; i < 4; i++) {
            if (NSPointInRect(p, NSInsetRect([self handle:i of:r], -4, -4))) {
                self.dragMode = 3;
                self.corner = i;
                self.dragStart = ed.selected.rect;
                return;
            }
        }
    }
    for (MSAnnotation *a in ed.annotations.reverseObjectEnumerator) {
        if (NSPointInRect(p, NSInsetRect([self viewRectFor:a.rect], -3, -3))) {
            ed.selected = a;
            self.dragMode = 2;
            self.dragStart = a.rect;
            [ed annotationsChanged];
            return;
        }
    }
    ed.selected = nil;
    self.dragMode = 0;
    [ed annotationsChanged];
}

- (void)mouseDragged:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    MSEditor *ed = self.editor;
    NSRect ir = self.imageRect;
    p.x = fmin(fmax(p.x, NSMinX(ir)), NSMaxX(ir));
    p.y = fmin(fmax(p.y, NSMinY(ir)), NSMaxY(ir));
    if (self.dragMode == 1) {
        self.draft = NSMakeRect(fmin(self.anchor.x, p.x), fmin(self.anchor.y, p.y), fabs(p.x - self.anchor.x), fabs(p.y - self.anchor.y));
        self.needsDisplay = YES;
    } else if (self.dragMode == 2 && ed.selected) {
        CGPoint a = [self normFor:self.dragOrigin], b = [self normFor:p];
        CGRect r = self.dragStart;
        r.origin.x = fmin(fmax(r.origin.x + b.x - a.x, 0), 1 - r.size.width);
        r.origin.y = fmin(fmax(r.origin.y + b.y - a.y, 0), 1 - r.size.height);
        ed.selected.rect = r;
        [ed annotationsChanged];
    } else if (self.dragMode == 3 && ed.selected) {
        CGRect s = self.dragStart;
        CGPoint fixed = CGPointMake(self.corner % 2 ? CGRectGetMinX(s) : CGRectGetMaxX(s),
                                    self.corner / 2 ? CGRectGetMinY(s) : CGRectGetMaxY(s));
        CGPoint m = [self normFor:p];
        CGRect r = CGRectMake(fmin(fixed.x, m.x), fmin(fixed.y, m.y), fabs(m.x - fixed.x), fabs(m.y - fixed.y));
        if (r.size.width > 0.01 && r.size.height > 0.01) {
            ed.selected.rect = CGRectIntersection(r, CGRectMake(0, 0, 1, 1));
            [ed annotationsChanged];
        }
    }
}

- (void)mouseUp:(NSEvent *)e {
    (void)e;
    MSEditor *ed = self.editor;
    if (self.dragMode == 1 && self.draft.size.width > 8 && self.draft.size.height > 8) {
        MSAnnotation *a = [MSAnnotation annotation:kind_for_tool(ed.tool) rect:[self normRectFor:self.draft]];
        [ed.annotations addObject:a];
        ed.selected = a;
        [ed setTool:MSToolSelect];
        [ed annotationsChanged];
    }
    self.dragMode = 0;
    self.draft = NSZeroRect;
    self.needsDisplay = YES;
}

- (void)keyDown:(NSEvent *)e {
    NSString *c = e.charactersIgnoringModifiers.lowercaseString;
    if (e.keyCode == 51 || e.keyCode == 117) { [self.editor deleteSelected]; return; }
    if (e.keyCode == 53) { [self.editor setTool:MSToolSelect]; self.editor.selected = nil; [self.editor annotationsChanged]; return; }
    NSDictionary *keys = @{@"v": @(MSToolSelect), @"g": @(MSToolGlass), @"f": @(MSToolFrost), @"s": @(MSToolSpotlight),
                           @"h": @(MSToolHighlight)};
    if (keys[c] && !(e.modifierFlags & NSEventModifierFlagCommand)) { [self.editor setTool:[keys[c] integerValue]]; return; }
    [super keyDown:e];
}

- (void)setFrameSize:(NSSize)s {
    [super setFrameSize:s];
    [self.window invalidateCursorRectsForView:self];
}
@end

// ---- Editor ----

static NSToolbarItemIdentifier const kCopy = @"copy";
static NSToolbarItemIdentifier const kExport = @"export";
static NSToolbarItemIdentifier const kReveal = @"reveal";

@implementation MSEditor

- (void)dealloc { CGImageRelease(_image); }

- (instancetype)initWithTitle:(NSString *)title {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 800)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                  NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:NO];
    w.title = title;
    w.minSize = NSMakeSize(760, 480);
    w.releasedWhenClosed = NO;
    w.tabbingMode = NSWindowTabbingModeDisallowed;
    if ((self = [super initWithWindow:w])) {
        _style = [MSStyle savedDefault];
        _swatches = [NSMutableArray array];
        _annotations = [NSMutableArray array];
        w.delegate = self;
    }
    return self;
}

- (BOOL)isVideo { return self.recording != nil; }

// ---- Building the window ----

- (void)build {
    NSViewController *preview = [NSViewController new];
    NSView *stage;
    if (self.isVideo) {
        NSView *pv = [NSView new];
        pv.wantsLayer = YES;
        self.playerView = [AVPlayerView new];
        self.playerView.controlsStyle = AVPlayerViewControlsStyleFloating;
        self.playerView.showsFullScreenToggleButton = YES;
        self.playerView.videoGravity = AVLayerVideoGravityResizeAspect;
        self.playerView.player = self.player;
        self.playerView.translatesAutoresizingMaskIntoConstraints = NO;
        [pv addSubview:self.playerView];
        NSLayoutGuide *safe = pv.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [self.playerView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:28],
            [self.playerView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-28],
            [self.playerView.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
            [self.playerView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-28],
        ]];
        stage = pv;
    } else {
        self.canvas = [MSCanvas new];
        self.canvas.editor = self;
        self.canvas.wantsLayer = YES;
        stage = self.canvas;
        [self buildPalette];
    }
    preview.view = stage;

    NSViewController *inspector = [NSViewController new];
    inspector.view = [self buildInspector];

    NSSplitViewController *split = [NSSplitViewController new];
    NSSplitViewItem *main = [NSSplitViewItem splitViewItemWithViewController:preview];
    main.minimumThickness = 420;
    NSSplitViewItem *side = [NSSplitViewItem inspectorWithViewController:inspector];
    side.minimumThickness = 300;
    side.maximumThickness = 360;
    side.canCollapse = YES;
    [split addSplitViewItem:main];
    [split addSplitViewItem:side];
    self.window.contentViewController = split;
    [self.window setContentSize:NSMakeSize(1240, 800)];

    NSToolbar *tb = [[NSToolbar alloc] initWithIdentifier:@"editor"];
    tb.delegate = self;
    tb.displayMode = NSToolbarDisplayModeIconOnly;
    tb.allowsUserCustomization = NO;
    self.window.toolbar = tb;
    self.window.toolbarStyle = NSWindowToolbarStyleUnified;
    if (!self.isVideo) {
        self.window.subtitle = [NSString stringWithFormat:@"%zu × %zu", CGImageGetWidth(self.image), CGImageGetHeight(self.image)];
    }
}

- (void)buildPalette {
    NSArray *specs = @[@[@"cursorarrow", @"Select (V)"], @[@"plus.magnifyingglass", @"Glass (G)"],
                       @[@"snowflake", @"Frost (F)"], @[@"flashlight.on.fill", @"Spotlight (S)"],
                       @[@"highlighter", @"Highlight (H)"]];
    NSMutableArray *images = [NSMutableArray array];
    NSImageSymbolConfiguration *cfg = [NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium];
    for (NSArray *s in specs) {
        [images addObject:[[NSImage imageWithSystemSymbolName:s[0] accessibilityDescription:s[1]] imageWithSymbolConfiguration:cfg]];
    }
    self.tools = [NSSegmentedControl segmentedControlWithImages:images trackingMode:NSSegmentSwitchTrackingSelectOne
                                                         target:self action:@selector(pickTool:)];
    for (NSUInteger i = 0; i < specs.count; i++) {
        [self.tools setToolTip:specs[i][1] forSegment:(NSInteger)i];
        [self.tools setWidth:38 forSegment:(NSInteger)i];
    }
    self.tools.selectedSegment = 0;
    self.tools.controlSize = NSControlSizeLarge;
    self.tools.segmentStyle = NSSegmentStyleAutomatic;

    NSImage *bin = [[NSImage imageWithSystemSymbolName:@"trash" accessibilityDescription:@"Delete"] imageWithSymbolConfiguration:cfg];
    self.trash = [NSButton buttonWithImage:bin target:self action:@selector(deleteSelected)];
    self.trash.toolTip = @"Delete the selected effect (⌫)";
    self.trash.controlSize = NSControlSizeLarge;
    if (@available(macOS 26.0, *)) self.trash.bezelStyle = NSBezelStyleGlass;
    self.trash.enabled = NO;

    NSStackView *row = [NSStackView stackViewWithViews:@[self.tools, self.trash]];
    row.spacing = 10;
    row.edgeInsets = NSEdgeInsetsMake(8, 10, 8, 10);
    NSView *pill = glass_panel(row, 26);
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    [self.canvas addSubview:pill];
    [NSLayoutConstraint activateConstraints:@[
        [pill.centerXAnchor constraintEqualToAnchor:self.canvas.centerXAnchor],
        [pill.bottomAnchor constraintEqualToAnchor:self.canvas.bottomAnchor constant:-18],
    ]];
}

- (NSSlider *)slider:(double)value min:(double)lo max:(double)hi action:(SEL)action {
    NSSlider *s = [NSSlider sliderWithValue:value minValue:lo maxValue:hi target:self action:action];
    s.continuous = YES;
    s.controlSize = NSControlSizeSmall;
    [s.widthAnchor constraintEqualToConstant:130].active = YES;
    return s;
}

- (NSSwitch *)toggle:(BOOL)on action:(SEL)action {
    NSSwitch *s = [NSSwitch new];
    s.state = on ? NSControlStateValueOn : NSControlStateValueOff;
    s.target = self;
    s.action = action;
    s.controlSize = NSControlSizeMini;
    return s;
}

- (NSView *)buildInspector {
    NSMutableArray *sections = [NSMutableArray array];

    [sections addObject:MSFormSection(nil, nil, @[
        MSFormRow(@"Background", @"Gradient, padding and shadow", [self toggle:self.style.backgroundEnabled action:@selector(setBackgroundOn:)]),
    ])];

    NSStackView *sw = [NSStackView new];
    sw.spacing = 2;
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
    NSPopUpButton *aspect = [NSPopUpButton new];
    [aspect addItemsWithTitles:@[@"Auto", @"16:9", @"4:3", @"1:1", @"9:16"]];
    aspect.target = self;
    aspect.action = @selector(setAspect:);
    aspect.controlSize = NSControlSizeSmall;
    [aspect selectItemAtIndex:[self aspectIndex]];
    self.frameSection = MSFormSection(@"Frame", nil, @[
        MSFormFullRow(sw),
        MSFormRow(@"Padding", nil, [self slider:self.style.padding min:0.02 max:0.25 action:@selector(setPadding:)]),
        MSFormRow(@"Corners", nil, [self slider:self.style.radius min:0 max:0.08 action:@selector(setRadius:)]),
        MSFormRow(@"Shadow", nil, [self slider:self.style.shadow min:0 max:1 action:@selector(setShadow:)]),
        MSFormRow(@"Aspect ratio", nil, aspect),
    ]);
    self.frameSection.hidden = !self.style.backgroundEnabled;
    [sections addObject:self.frameSection];

    if (self.isVideo) {
        [sections addObject:MSFormSection(@"Camera", @"Zooms toward your clicks and follows the cursor.", @[
            MSFormRow(@"Auto zoom", nil, [self toggle:self.style.autoZoom action:@selector(setAutoZoom:)]),
            MSFormRow(@"Zoom", nil, [self slider:self.style.zoom min:1.2 max:3 action:@selector(setZoom:)]),
            MSFormRow(@"Zoom speed", nil, [self slider:self.style.cameraSpeed min:1.5 max:14 action:@selector(setCameraSpeed:)]),
            MSFormRow(@"Linger", @"How long it stays zoomed after a click", [self slider:self.style.hold min:0.3 max:5 action:@selector(setHold:)]),
        ])];
        [sections addObject:MSFormSection(@"Cursor", nil, @[
            MSFormRow(@"Show cursor", nil, [self toggle:self.style.showCursor action:@selector(setShowCursor:)]),
            MSFormRow(@"Smooth movement", nil, [self toggle:self.style.smoothCursor action:@selector(setSmooth:)]),
            MSFormRow(@"Click ripple", nil, [self toggle:self.style.ripple action:@selector(setRipple:)]),
            MSFormRow(@"Size", nil, [self slider:self.style.cursorScale min:0.6 max:3 action:@selector(setCursorScale:)]),
        ])];
    } else {
        self.effectHost = [NSStackView new];
        self.effectHost.orientation = NSUserInterfaceLayoutOrientationVertical;
        self.effectHost.alignment = NSLayoutAttributeLeading;
        [sections addObject:self.effectHost];
        [self rebuildEffectSection];
    }

    NSButton *save = [NSButton buttonWithTitle:@"Save as Default" target:self action:@selector(saveDefault:)];
    save.controlSize = NSControlSizeSmall;
    [sections addObject:MSFormSection(nil, nil, @[
        MSFormRow(@"Use this look for new captures", nil, save),
    ])];
    return MSFormPage(sections, 14);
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

- (void)setBackgroundOn:(NSSwitch *)s {
    self.style.backgroundEnabled = s.state == NSControlStateValueOn;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.2;
        c.allowsImplicitAnimation = YES;
        self.frameSection.hidden = !self.style.backgroundEnabled;
        [self.frameSection.superview layoutSubtreeIfNeeded];
    }];
    [self restyle];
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
- (void)setCameraSpeed:(NSSlider *)s { self.style.cameraSpeed = s.doubleValue; [self restyle]; }
- (void)setHold:(NSSlider *)s { self.style.hold = s.doubleValue; [self restyle]; }
- (void)setShowCursor:(NSSwitch *)s { self.style.showCursor = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setSmooth:(NSSwitch *)s { self.style.smoothCursor = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setRipple:(NSSwitch *)s { self.style.ripple = s.state == NSControlStateValueOn; [self restyle]; }
- (void)setCursorScale:(NSSlider *)s { self.style.cursorScale = s.doubleValue; [self restyle]; }

// ---- Tools / annotations ----

- (void)pickTool:(NSSegmentedControl *)c { [self setTool:c.selectedSegment]; }

// ---- Effect inspector: the selected effect, or the look of new ones for the active tool. ----

- (MSAnnotation *)effectTarget {
    if (self.selected) return self.selected;
    if (self.tool == MSToolSelect) return nil;
    MSAnnotationKind kind = kind_for_tool(self.tool);
    if (self.toolTemplate.kind != kind) self.toolTemplate = [MSAnnotation annotation:kind rect:CGRectZero];
    return self.toolTemplate;
}

- (void)rebuildEffectSection {
    if (!self.effectHost) return;
    MSAnnotation *target = [self effectTarget];
    self.shownEffect = target;
    for (NSView *v in self.effectHost.arrangedSubviews.copy) [v removeFromSuperview];
    NSView *section;
    if (!target) {
        NSButton *clear = [NSButton buttonWithTitle:@"Remove All" target:self action:@selector(clearAnnotations:)];
        clear.controlSize = NSControlSizeSmall;
        clear.enabled = self.annotations.count > 0;
        section = MSFormSection(@"Effects",
            @"Pick Glass, Frost, Spotlight or Highlight in the bar under the image, then drag over what you want to show off. Select an effect to tune it.", @[
            MSFormRow(@"Effects on this image", [NSString stringWithFormat:@"%lu", (unsigned long)self.annotations.count], clear),
        ]);
    } else {
        NSMutableArray *rows = [NSMutableArray array];
        if (target.kind == MSAnnotateHighlight) {
            NSPopUpButton *c = [NSPopUpButton new];
            [c addItemsWithTitles:MSHighlightColorNames()];
            [c selectItemAtIndex:target.color];
            c.controlSize = NSControlSizeSmall;
            c.target = self;
            c.action = @selector(effectColor:);
            [rows addObject:MSFormRow(@"Color", nil, c)];
        }
        for (const MSParam *p = MSAnnotationParams(target.kind); p->key; p++) {
            NSSlider *s = [self slider:[[target valueForKey:p->key] doubleValue] min:p->min max:p->max action:@selector(effectParam:)];
            s.identifier = p->key;
            [rows addObject:MSFormRow(p->label, nil, s)];
        }
        NSButton *reset = [NSButton buttonWithTitle:@"Reset" target:self action:@selector(resetEffect:)];
        reset.controlSize = NSControlSizeSmall;
        [rows addObject:MSFormRow(@"Standard look", nil, reset)];
        NSString *note = target == self.selected
            ? @"Changes apply to the selected effect and to new ones of this kind."
            : @"Drag over the image to add one with this look.";
        section = MSFormSection(MSAnnotationName(target.kind), note, rows);
    }
    [self.effectHost addArrangedSubview:section];
    [section.leadingAnchor constraintEqualToAnchor:self.effectHost.leadingAnchor].active = YES;
    [section.trailingAnchor constraintEqualToAnchor:self.effectHost.trailingAnchor].active = YES;
}

- (void)effectParam:(NSSlider *)s {
    MSAnnotation *t = [self effectTarget];
    [t setValue:@(s.doubleValue) forKey:s.identifier];
    [t saveAsKindDefault];
    [self annotationsChanged];
}

- (void)effectColor:(NSPopUpButton *)p {
    MSAnnotation *t = [self effectTarget];
    t.color = p.indexOfSelectedItem;
    [t saveAsKindDefault];
    [self annotationsChanged];
}

- (void)resetEffect:(id)sender {
    (void)sender;
    MSAnnotation *t = [self effectTarget];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:[NSString stringWithFormat:@"effect.%ld", (long)t.kind]];
    MSAnnotation *fresh = [MSAnnotation annotation:t.kind rect:t.rect];
    if (t == self.selected) {
        NSUInteger i = [self.annotations indexOfObject:t];
        self.annotations[i] = fresh;
        self.selected = fresh;
    } else {
        self.toolTemplate = fresh;
    }
    [self rebuildEffectSection];
    [self annotationsChanged];
}

- (void)setTool:(MSTool)tool {
    _tool = tool;
    self.tools.selectedSegment = tool;
    if (tool != MSToolSelect) self.selected = nil;
    [self.window invalidateCursorRectsForView:self.canvas];
    [self.window makeFirstResponder:self.canvas];
    [self annotationsChanged];
}

- (void)deleteSelected {
    if (!self.selected) return;
    [self.annotations removeObject:self.selected];
    self.selected = nil;
    [self annotationsChanged];
}

- (void)clearAnnotations:(id)sender {
    (void)sender;
    [self.annotations removeAllObjects];
    self.selected = nil;
    [self annotationsChanged];
}

- (void)annotationsChanged {
    self.trash.enabled = self.selected != nil;
    if ([self effectTarget] != self.shownEffect || (!self.shownEffect && self.effectHost)) [self rebuildEffectSection];
    self.canvas.needsDisplay = YES;
    [self restyle];
}

/// Coalesce slider drags and annotation edits into at most one re-render per runloop turn.
- (void)restyle {
    if (self.pending) return;
    self.pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.pending = NO;
        [self render];
    });
}

// ---- Rendering ----

- (CGSize)imagePixels {
    CGSize s;
    MSWorkImage(self.image, self.pixelScale, &s, NULL);
    return s;
}

- (double)stillExportWidth {
    double pad = self.style.backgroundEnabled ? self.style.padding : 0;
    return 2.0 * round(self.imagePixels.width * (1.0 + 2.0 * pad) / 2.0);
}

- (CIImage *)stillOutputWidth:(double)out_w layout:(MSLayout *)layout {
    CGSize size;
    double scale;
    CIImage *work = MSWorkImage(self.image, self.pixelScale, &size, &scale);
    CIImage *src = MSApplyAnnotations(work, self.annotations, scale);
    MSLayout L = MSComputeLayout(size, self.style, out_w);
    if (layout) *layout = L;
    return MSRender(src, self.style, L, NULL, self.pixelScale);
}

- (void)render {
    if (self.isVideo) {
        AVPlayerItem *item = self.player.currentItem;
        item.videoComposition = MSMakeComposition(self.asset, self.track, self.recording, self.style, 1920);
        if (self.player.rate == 0) {
            [self.player seekToTime:self.player.currentTime toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        }
        return;
    }
    // Preview at about the canvas's pixel size; export renders at full size.
    double screen = self.canvas.bounds.size.width * (self.window.backingScaleFactor ?: 2);
    double w = fmin(self.stillExportWidth, fmax(1200, screen));
    MSLayout L;
    CIImage *out = [self stillOutputWidth:w layout:&L];
    CGImageRef cg = [MSSharedContext() createCGImage:out fromRect:out.extent];
    if (!cg) return;
    self.canvas.image = [[NSImage alloc] initWithCGImage:cg size:NSMakeSize(L.out_w, L.out_h)];
    self.canvas.outLayout = L;
    self.canvas.needsDisplay = YES;
    CGImageRelease(cg);
}

// ---- Toolbar ----

- (NSArray<NSToolbarItemIdentifier> *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    (void)toolbar;
    NSMutableArray *ids = [NSMutableArray arrayWithObject:NSToolbarFlexibleSpaceItemIdentifier];
    [ids addObject:self.isVideo ? kReveal : kCopy];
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
        it.toolTip = @"Copy the image (⌘C)";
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

- (NSData *)pngData {
    CIImage *out = [self stillOutputWidth:self.stillExportWidth layout:NULL];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSData *png = [MSSharedContext() PNGRepresentationOfImage:out format:kCIFormatRGBA8 colorSpace:cs options:@{}];
    CGColorSpaceRelease(cs);
    return png;
}

- (void)copy:(id)sender {
    (void)sender;
    if (self.isVideo) return;
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    [pb setData:self.pngData forType:NSPasteboardTypePNG];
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
            if (![self.pngData writeToURL:panel.URL options:NSDataWritingAtomic error:&err]) MSShowError(@"Couldn't save the image", err);
            return;
        }
        static const double widths[] = {1920, 2560, 3840};
        [self exportMovieTo:panel.URL width:widths[MAX(0, MIN(2, quality.indexOfSelectedItem))]];
    }];
}

- (void)exportMovieTo:(NSURL *)url width:(double)width {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    AVAssetExportSession *ex = [[AVAssetExportSession alloc] initWithAsset:self.asset presetName:AVAssetExportPresetHighestQuality];
    ex.outputURL = url;
    ex.outputFileType = AVFileTypeMPEG4;
    ex.videoComposition = MSMakeComposition(self.asset, self.track, self.recording, self.style, width);
    ex.shouldOptimizeForNetworkUse = YES;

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
    [self.window center];
    MSEditorsChanged();
    [self showWindow:nil];
    [self.window makeKeyAndOrderFront:nil];
    [self render];
    if (self.canvas) [self.window makeFirstResponder:self.canvas];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)windowDidResize:(NSNotification *)n {
    (void)n;
    if (!self.isVideo) [self restyle];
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
    CGSize px;
    double scale;
    CIImage *work = MSWorkImage(image, pixel_scale, &px, &scale);
    double pad = style.backgroundEnabled ? style.padding : 0;
    double out_w = 2.0 * round(px.width * (1.0 + 2.0 * pad) / 2.0);
    CIImage *out = MSRender(work, style, MSComputeLayout(px, style, out_w), NULL, scale);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSData *png = [MSSharedContext() PNGRepresentationOfImage:out format:kCIFormatRGBA8 colorSpace:cs options:@{}];
    CGColorSpaceRelease(cs);
    return png;
}

CIImage *MSWorkImage(CGImageRef image, double pixel_scale, CGSize *size, double *work_scale) {
    double ps = pixel_scale > 0 ? pixel_scale : 1;
    double f = ps >= 2 ? 1 : 2.0 / ps;
    CIImage *img = [CIImage imageWithCGImage:image];
    CGSize s = CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image));
    if (f > 1.001) {
        img = [img imageByApplyingFilter:@"CILanczosScaleTransform" withInputParameters:@{
            kCIInputScaleKey: @(f), kCIInputAspectRatioKey: @1.0}];
        s = CGSizeMake(round(s.width * f), round(s.height * f));
        // Snap to whole pixels so effects line up exactly.
        img = [img imageByCroppingToRect:CGRectMake(0, 0, s.width, s.height)];
    }
    if (size) *size = s;
    if (work_scale) *work_scale = ps * f;
    return img;
}
