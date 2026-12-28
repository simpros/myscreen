// Freely configurable global shortcuts, and a click-to-record field for them.
#import "ms.h"
#import <Carbon/Carbon.h>

NSNotificationName const MSShortcutRecording = @"MSShortcutRecording";

static NSString *pref_key(MSAction a) { return [NSString stringWithFormat:@"shortcut.%ld", (long)a]; }

NSString *MSActionTitle(MSAction a) {
    switch (a) {
        case MSActionCaptureBar: return @"Show capture bar";
        case MSActionShotArea: return @"Screenshot an area";
        case MSActionShotWindow: return @"Screenshot a window";
        case MSActionShotScreen: return @"Screenshot the entire screen";
        case MSActionRecordArea: return @"Record an area";
        case MSActionRecordScreen: return @"Record the entire screen";
    }
    return @"";
}

MSShortcut MSShortcutFor(MSAction a) {
    NSDictionary *d = [NSUserDefaults.standardUserDefaults dictionaryForKey:pref_key(a)];
    if (d) {
        if ([d[@"none"] boolValue]) return MSShortcutNone;
        return (MSShortcut){(uint32_t)[d[@"code"] unsignedIntValue], (uint32_t)[d[@"mods"] unsignedIntValue]};
    }
    if (a == MSActionCaptureBar) return (MSShortcut){kVK_ANSI_6, cmdKey | shiftKey};
    return MSShortcutNone;
}

void MSSetShortcut(MSAction a, MSShortcut s) {
    NSDictionary *d = MSShortcutIsSet(s) ? @{@"code": @(s.keyCode), @"mods": @(s.modifiers)} : @{@"none": @YES};
    [NSUserDefaults.standardUserDefaults setObject:d forKey:pref_key(a)];
    // One combination, one action.
    if (MSShortcutIsSet(s)) {
        for (MSAction o = 1; o <= MS_ACTION_COUNT; o++) {
            MSShortcut x = MSShortcutFor(o);
            if (o != a && x.keyCode == s.keyCode && x.modifiers == s.modifiers) {
                [NSUserDefaults.standardUserDefaults setObject:@{@"none": @YES} forKey:pref_key(o)];
            }
        }
    }
    [NSNotificationCenter.defaultCenter postNotificationName:MSSettingsChanged object:nil];
}

static NSString *special_key(uint32_t code) {
    switch (code) {
        case kVK_Return: return @"↩";
        case kVK_Tab: return @"⇥";
        case kVK_Space: return @"Space";
        case kVK_Delete: return @"⌫";
        case kVK_ForwardDelete: return @"⌦";
        case kVK_Escape: return @"⎋";
        case kVK_LeftArrow: return @"←";
        case kVK_RightArrow: return @"→";
        case kVK_UpArrow: return @"↑";
        case kVK_DownArrow: return @"↓";
        case kVK_Home: return @"↖";
        case kVK_End: return @"↘";
        case kVK_PageUp: return @"⇞";
        case kVK_PageDown: return @"⇟";
        case kVK_F1: return @"F1"; case kVK_F2: return @"F2"; case kVK_F3: return @"F3"; case kVK_F4: return @"F4";
        case kVK_F5: return @"F5"; case kVK_F6: return @"F6"; case kVK_F7: return @"F7"; case kVK_F8: return @"F8";
        case kVK_F9: return @"F9"; case kVK_F10: return @"F10"; case kVK_F11: return @"F11"; case kVK_F12: return @"F12";
        case kVK_F13: return @"F13"; case kVK_F14: return @"F14"; case kVK_F15: return @"F15"; case kVK_F16: return @"F16";
        case kVK_F17: return @"F17"; case kVK_F18: return @"F18"; case kVK_F19: return @"F19"; case kVK_F20: return @"F20";
    }
    return nil;
}

static BOOL is_function_key(uint32_t code) {
    NSString *s = special_key(code);
    return s.length >= 2 && [s hasPrefix:@"F"];
}

/// The character the key types on the current keyboard layout, without modifiers.
static NSString *key_char(uint32_t code) {
    TISInputSourceRef src = TISCopyCurrentKeyboardLayoutInputSource();
    if (!src) return nil;
    CFDataRef data = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData);
    NSString *out = nil;
    if (data) {
        const UCKeyboardLayout *layout = (const UCKeyboardLayout *)CFDataGetBytePtr(data);
        UInt32 dead = 0;
        UniChar chars[4];
        UniCharCount len = 0;
        if (UCKeyTranslate(layout, (UInt16)code, kUCKeyActionDisplay, 0, LMGetKbdType(), kUCKeyTranslateNoDeadKeysBit,
                           &dead, 4, &len, chars) == noErr && len > 0) {
            out = [NSString stringWithCharacters:chars length:len];
        }
    }
    CFRelease(src);
    return out;
}

static NSString *key_name(uint32_t code) { return special_key(code) ?: key_char(code).uppercaseString ?: @"?"; }

NSString *MSShortcutLabel(MSShortcut s) {
    if (!MSShortcutIsSet(s)) return @"";
    NSMutableString *m = [NSMutableString string];
    if (s.modifiers & controlKey) [m appendString:@"⌃"];
    if (s.modifiers & optionKey) [m appendString:@"⌥"];
    if (s.modifiers & shiftKey) [m appendString:@"⇧"];
    if (s.modifiers & cmdKey) [m appendString:@"⌘"];
    [m appendString:key_name(s.keyCode)];
    return m;
}

NSString *MSShortcutMenuKey(MSShortcut s, NSEventModifierFlags *flags) {
    *flags = 0;
    if (!MSShortcutIsSet(s) || special_key(s.keyCode)) return @"";
    if (s.modifiers & controlKey) *flags |= NSEventModifierFlagControl;
    if (s.modifiers & optionKey) *flags |= NSEventModifierFlagOption;
    if (s.modifiers & shiftKey) *flags |= NSEventModifierFlagShift;
    if (s.modifiers & cmdKey) *flags |= NSEventModifierFlagCommand;
    return key_char(s.keyCode).lowercaseString ?: @"";
}

static uint32_t carbon_mods(NSEventModifierFlags f) {
    uint32_t m = 0;
    if (f & NSEventModifierFlagCommand) m |= cmdKey;
    if (f & NSEventModifierFlagShift) m |= shiftKey;
    if (f & NSEventModifierFlagOption) m |= optionKey;
    if (f & NSEventModifierFlagControl) m |= controlKey;
    return m;
}

// ---- The field ----

@interface MSShortcutField ()
@property (nonatomic) BOOL recording;
@property (strong) NSButton *clear;
@property (strong) id monitor;
@end

@implementation MSShortcutField

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.wantsLayer = YES;
        NSImage *x = [NSImage imageWithSystemSymbolName:@"xmark.circle.fill" accessibilityDescription:@"Clear shortcut"];
        self.clear = [NSButton buttonWithImage:x target:self action:@selector(clearShortcut:)];
        self.clear.bordered = NO;
        self.clear.contentTintColor = NSColor.tertiaryLabelColor;
        self.clear.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:self.clear];
        [NSLayoutConstraint activateConstraints:@[
            [self.clear.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
            [self.clear.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:MSSettingsChanged object:nil];
        self.toolTip = @"Click, then press the new shortcut. Delete clears it, Esc cancels.";
    }
    return self;
}

- (NSSize)intrinsicContentSize { return NSMakeSize(132, 24); }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)setShortcutAction:(MSAction)a {
    _shortcutAction = a;
    [self refresh];
}

- (void)refresh {
    self.clear.hidden = self.recording || !MSShortcutIsSet(MSShortcutFor(self.shortcutAction));
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty {
    (void)dirty;
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6];
    [(self.recording ? [NSColor.controlAccentColor colorWithAlphaComponent:0.12] : NSColor.controlBackgroundColor) setFill];
    [p fill];
    [(self.recording ? NSColor.controlAccentColor : NSColor.separatorColor) setStroke];
    p.lineWidth = self.recording ? 1.5 : 1;
    [p stroke];

    MSShortcut s = MSShortcutFor(self.shortcutAction);
    NSString *t;
    NSColor *c = NSColor.labelColor;
    if (self.recording) { t = @"Type shortcut…"; c = NSColor.controlAccentColor; }
    else if (MSShortcutIsSet(s)) t = MSShortcutLabel(s);
    else { t = @"Record Shortcut"; c = NSColor.secondaryLabelColor; }
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = NSTextAlignmentCenter;
    NSDictionary *a = @{NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium],
                        NSForegroundColorAttributeName: c, NSParagraphStyleAttributeName: ps};
    NSSize ts = [t sizeWithAttributes:a];
    CGFloat right = self.clear.hidden ? 0 : 18;
    [t drawInRect:NSMakeRect(4, (self.bounds.size.height - ts.height) / 2, self.bounds.size.width - 8 - right, ts.height)
        withAttributes:a];
}

- (void)setRecording:(BOOL)on {
    if (_recording == on) return;
    _recording = on;
    [NSNotificationCenter.defaultCenter postNotificationName:MSShortcutRecording object:@(on)];
    if (on) {
        // Catch ⌘-combinations before the menu does.
        __weak MSShortcutField *weak = self;
        self.monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
            return [weak handle:e] ? nil : e;
        }];
    } else if (self.monitor) {
        [NSEvent removeMonitor:self.monitor];
        self.monitor = nil;
    }
    [self refresh];
}

- (void)mouseDown:(NSEvent *)e {
    (void)e;
    [self.window makeFirstResponder:self];
    self.recording = !self.recording;
}

- (BOOL)resignFirstResponder {
    self.recording = NO;
    return YES;
}

- (BOOL)handle:(NSEvent *)e {
    if (!self.recording) return NO;
    uint32_t code = e.keyCode;
    NSEventModifierFlags f = e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask;
    uint32_t mods = carbon_mods(f);
    if (code == kVK_Escape && mods == 0) { self.recording = NO; return YES; }
    if ((code == kVK_Delete || code == kVK_ForwardDelete) && mods == 0) {
        MSSetShortcut(self.shortcutAction, MSShortcutNone);
        self.recording = NO;
        return YES;
    }
    BOOL needs_mod = !is_function_key(code);
    if (needs_mod && !(mods & (cmdKey | controlKey | optionKey))) {
        NSBeep();  // Shift alone would steal ordinary typing.
        return YES;
    }
    MSSetShortcut(self.shortcutAction, (MSShortcut){code, mods});
    self.recording = NO;
    return YES;
}

- (void)clearShortcut:(id)sender {
    (void)sender;
    MSSetShortcut(self.shortcutAction, MSShortcutNone);
    [self refresh];
}
@end
