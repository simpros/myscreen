// Grouped form sections in the System Settings style: rounded groups of rows, label left, control right.
#import "ms.h"

@interface MSGroupView : NSView
@end

@implementation MSGroupView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    self.layer.cornerRadius = 10;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        BOOL dark = [self.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
                    == NSAppearanceNameDarkAqua;
        self.layer.backgroundColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.05 : 0.035].CGColor;
        self.layer.borderColor = [NSColor colorWithWhite:dark ? 1 : 0 alpha:dark ? 0.06 : 0.05].CGColor;
        self.layer.borderWidth = 0.5;
    }];
}
@end

@interface MSFlippedView : NSView
@end
@implementation MSFlippedView
- (BOOL)isFlipped { return YES; }
@end

static NSTextField *text(NSString *s, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *l = [NSTextField wrappingLabelWithString:s];
    l.font = [NSFont systemFontOfSize:size weight:weight];
    l.textColor = color;
    l.selectable = NO;
    return l;
}

NSView *MSFormRow(NSString *label, NSString *detail, NSView *control) {
    NSMutableArray *texts = [NSMutableArray arrayWithObject:text(label, 13, NSFontWeightRegular, NSColor.labelColor)];
    if (detail.length) [texts addObject:text(detail, 11, NSFontWeightRegular, NSColor.secondaryLabelColor)];
    NSStackView *left = [NSStackView stackViewWithViews:texts];
    left.orientation = NSUserInterfaceLayoutOrientationVertical;
    left.alignment = NSLayoutAttributeLeading;
    left.spacing = 2;
    [left setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray *views = [NSMutableArray arrayWithObject:left];
    if (control) {
        [control setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [control setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
        [views addObject:control];
    }
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.distribution = NSStackViewDistributionFill;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 16;
    row.edgeInsets = NSEdgeInsetsMake(9, 12, 9, 12);
    [row.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    return row;
}

NSView *MSFormFullRow(NSView *content) {
    NSStackView *row = [NSStackView stackViewWithViews:@[content]];
    row.edgeInsets = NSEdgeInsetsMake(10, 12, 10, 12);
    row.alignment = NSLayoutAttributeCenterY;
    return row;
}

static NSView *separator(void) {
    NSBox *b = [NSBox new];
    b.boxType = NSBoxSeparator;
    return b;
}

NSView *MSFormSection(NSString *title, NSString *footnote, NSArray<NSView *> *rows) {
    NSMutableArray *parts = [NSMutableArray array];
    if (title.length) {
        NSTextField *t = text(title, 13, NSFontWeightSemibold, NSColor.labelColor);
        [parts addObject:t];
    }
    if (footnote.length) [parts addObject:text(footnote, 11, NSFontWeightRegular, NSColor.secondaryLabelColor)];

    MSGroupView *group = [MSGroupView new];
    group.wantsLayer = YES;
    NSStackView *inner = [NSStackView new];
    inner.orientation = NSUserInterfaceLayoutOrientationVertical;
    inner.spacing = 0;
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSUInteger i = 0; i < rows.count; i++) {
        if (i > 0) {
            NSView *sep = separator();
            [inner addArrangedSubview:sep];
            [sep.leadingAnchor constraintEqualToAnchor:inner.leadingAnchor constant:12].active = YES;
            [sep.trailingAnchor constraintEqualToAnchor:inner.trailingAnchor constant:-12].active = YES;
        }
        [inner addArrangedSubview:rows[i]];
        [rows[i].leadingAnchor constraintEqualToAnchor:inner.leadingAnchor].active = YES;
        [rows[i].trailingAnchor constraintEqualToAnchor:inner.trailingAnchor].active = YES;
    }
    [group addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.leadingAnchor constraintEqualToAnchor:group.leadingAnchor],
        [inner.trailingAnchor constraintEqualToAnchor:group.trailingAnchor],
        [inner.topAnchor constraintEqualToAnchor:group.topAnchor],
        [inner.bottomAnchor constraintEqualToAnchor:group.bottomAnchor],
    ]];
    [parts addObject:group];

    NSStackView *section = [NSStackView stackViewWithViews:parts];
    section.orientation = NSUserInterfaceLayoutOrientationVertical;
    section.alignment = NSLayoutAttributeLeading;
    section.spacing = 6;
    [section setCustomSpacing:10 afterView:parts.count > 1 ? parts[parts.count - 2] : group];
    [group.leadingAnchor constraintEqualToAnchor:section.leadingAnchor].active = YES;
    [group.trailingAnchor constraintEqualToAnchor:section.trailingAnchor].active = YES;
    for (NSView *p in parts) {
        if (p != group) {
            [p.leadingAnchor constraintEqualToAnchor:section.leadingAnchor constant:10].active = YES;
            [p.trailingAnchor constraintLessThanOrEqualToAnchor:section.trailingAnchor constant:-10].active = YES;
        }
    }
    return section;
}

NSScrollView *MSFormPage(NSArray<NSView *> *sections, CGFloat inset) {
    NSStackView *stack = [NSStackView stackViewWithViews:sections];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 22;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSView *s in sections) {
        [s.leadingAnchor constraintEqualToAnchor:stack.leadingAnchor].active = YES;
        [s.trailingAnchor constraintEqualToAnchor:stack.trailingAnchor].active = YES;
    }
    MSFlippedView *doc = [MSFlippedView new];
    doc.translatesAutoresizingMaskIntoConstraints = NO;
    [doc addSubview:stack];
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.autohidesScrollers = YES;
    scroll.automaticallyAdjustsContentInsets = YES;
    scroll.documentView = doc;
    NSClipView *clip = scroll.contentView;
    [NSLayoutConstraint activateConstraints:@[
        [doc.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor],
        [doc.trailingAnchor constraintEqualToAnchor:clip.trailingAnchor],
        [doc.topAnchor constraintEqualToAnchor:clip.topAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:doc.leadingAnchor constant:inset],
        [stack.trailingAnchor constraintEqualToAnchor:doc.trailingAnchor constant:-inset],
        [stack.topAnchor constraintEqualToAnchor:doc.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:doc.bottomAnchor constant:-24],
    ]];
    return scroll;
}

NSImage *MSSettingsIcon(NSString *symbol, NSColor *color, CGFloat size) {
    return [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO drawingHandler:^BOOL(NSRect r) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:size * 0.24 yRadius:size * 0.24];
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[color blendedColorWithFraction:0.18 ofColor:NSColor.whiteColor]
                                                      endingColor:color];
        [g drawInBezierPath:bg angle:-90];
        NSImageSymbolConfiguration *cfg = [[NSImageSymbolConfiguration configurationWithPointSize:size * 0.56
                                                                                           weight:NSFontWeightMedium]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.whiteColor]];
        NSImage *sym = [[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] imageWithSymbolConfiguration:cfg];
        NSSize s = sym.size;
        [sym drawInRect:NSMakeRect((size - s.width) / 2, (size - s.height) / 2, s.width, s.height)];
        return YES;
    }];
}
