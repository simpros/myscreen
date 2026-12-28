// Preferences, global hotkeys and small app helpers shared by the engine and the SwiftUI layer.
#import "ms.h"
#import <Carbon/Carbon.h>

NSNotificationName const MSSettingsChanged = @"MSSettingsChanged";

static NSUserDefaults *prefs(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"afterScreenshot": @(MSAfterOpenEditor), @"countdown": @3, @"playSound": @YES}];
    });
    return NSUserDefaults.standardUserDefaults;
}

MSAfterScreenshot MSPrefAfterScreenshot(void) { return (MSAfterScreenshot)[prefs() integerForKey:@"afterScreenshot"]; }
NSInteger MSPrefCountdown(void) { return [prefs() integerForKey:@"countdown"]; }
BOOL MSPrefPlaySound(void) { return [prefs() boolForKey:@"playSound"]; }

NSString *MSCaptureFolder(void) {
    NSString *dir = [prefs() stringForKey:@"captureFolder"];
    if (dir.length == 0) {
        NSString *movies = NSSearchPathForDirectoriesInDomains(NSMoviesDirectory, NSUserDomainMask, YES).firstObject;
        dir = [movies stringByAppendingPathComponent:@"MyScreen"];
    }
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

NSString *MSScreenshotName(void) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
    return [NSString stringWithFormat:@"Screenshot %@", [f stringFromDate:NSDate.date]];
}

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

// ---- Global hotkeys ----

static EventHotKeyRef g_hotkeys[MS_ACTION_COUNT + 1];
static void (^g_handler)(MSAction);

static OSStatus on_hotkey(EventHandlerCallRef next, EventRef event, void *data) {
    (void)next; (void)data;
    EventHotKeyID hid;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof hid, NULL, &hid) != noErr) return noErr;
    MSAction action = (MSAction)hid.id;
    dispatch_async(dispatch_get_main_queue(), ^{ if (g_handler) g_handler(action); });
    return noErr;
}

void MSHotkeysInstall(void (^handler)(MSAction)) {
    static BOOL installed;
    g_handler = [handler copy];
    if (!installed) {
        EventTypeSpec spec = {kEventClassKeyboard, kEventHotKeyPressed};
        InstallApplicationEventHandler(&on_hotkey, 1, &spec, NULL, NULL);
        installed = YES;
    }
    MSHotkeysRegister();
}

void MSHotkeysPause(void) {
    for (int i = 0; i <= MS_ACTION_COUNT; i++) {
        if (g_hotkeys[i]) UnregisterEventHotKey(g_hotkeys[i]);
        g_hotkeys[i] = NULL;
    }
}

void MSHotkeysRegister(void) {
    MSHotkeysPause();
    for (MSAction a = 1; a <= MS_ACTION_COUNT; a++) {
        MSShortcut s = MSShortcutFor(a);
        if (!MSShortcutIsSet(s)) continue;
        EventHotKeyID hid = {'mscr', (UInt32)a};
        RegisterEventHotKey(s.keyCode, s.modifiers, hid, GetApplicationEventTarget(), 0, &g_hotkeys[a]);
    }
}
