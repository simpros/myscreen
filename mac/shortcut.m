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
        case MSActionCaptureText: return @"Copy text from an area";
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
    if (a == MSActionCaptureText) return (MSShortcut){kVK_ANSI_2, cmdKey | shiftKey};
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

MSShortcut MSShortcutFromEvent(NSEvent *e, BOOL *valid) {
    uint32_t code = e.keyCode;
    uint32_t mods = carbon_mods(e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask);
    // Shift alone (or nothing) would steal ordinary typing; function keys are fine bare.
    if (valid) *valid = is_function_key(code) || (mods & (cmdKey | controlKey | optionKey));
    return (MSShortcut){code, mods};
}
