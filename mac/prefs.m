// Preferences, global hotkeys and small app helpers shared by the engine and the SwiftUI layer.
#import "ms.h"
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>

NSNotificationName const MSSettingsChanged = @"MSSettingsChanged";

static NSUserDefaults *prefs(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"afterScreenshot": @(MSAfterPreview), @"countdown": @3, @"playSound": @YES,
                                                                   @"recordMicrophone": @NO, @"recordSystemAudio": @NO,
                                                                   @"recordKeys": @YES, @"recordCamera": @NO}];
    });
    return NSUserDefaults.standardUserDefaults;
}

MSAfterScreenshot MSPrefAfterScreenshot(void) { return (MSAfterScreenshot)[prefs() integerForKey:@"afterScreenshot"]; }
NSInteger MSPrefCountdown(void) { return [prefs() integerForKey:@"countdown"]; }
BOOL MSPrefPlaySound(void) { return [prefs() boolForKey:@"playSound"]; }
BOOL MSPrefRecordMicrophone(void) { return [prefs() boolForKey:@"recordMicrophone"]; }
BOOL MSPrefRecordSystemAudio(void) { return [prefs() boolForKey:@"recordSystemAudio"]; }
BOOL MSPrefRecordKeys(void) { return [prefs() boolForKey:@"recordKeys"]; }
BOOL MSPrefCamera(void) { return [prefs() boolForKey:@"recordCamera"]; }
static NSString *device_pref(NSString *key) {
    NSString *s = [prefs() stringForKey:key];
    return s.length ? s : nil;
}
NSString *MSPrefMicrophoneID(void) { return device_pref(@"microphoneID"); }
NSString *MSPrefCameraID(void) { return device_pref(@"cameraID"); }

// ---- Microphone, camera and Accessibility access ----

NSArray<NSArray<NSString *> *> *MSCaptureDevices(AVMediaType type) {
    NSArray *kinds = [type isEqual:AVMediaTypeAudio]
        ? @[AVCaptureDeviceTypeMicrophone, AVCaptureDeviceTypeExternal]
        : @[AVCaptureDeviceTypeBuiltInWideAngleCamera, AVCaptureDeviceTypeContinuityCamera, AVCaptureDeviceTypeExternal];
    AVCaptureDeviceDiscoverySession *ds = [AVCaptureDeviceDiscoverySession discoverySessionWithDeviceTypes:kinds
        mediaType:type position:AVCaptureDevicePositionUnspecified];
    NSMutableArray *out = [NSMutableArray array];
    for (AVCaptureDevice *d in ds.devices) [out addObject:@[d.uniqueID, d.localizedName]];
    return out;
}

void MSRequestCaptureAccess(AVMediaType type, void (^done)(BOOL)) {
    BOOL mic = [type isEqual:AVMediaTypeAudio];
    AVAuthorizationStatus status = [AVCaptureDevice authorizationStatusForMediaType:type];
    if (status == AVAuthorizationStatusAuthorized) { done(YES); return; }
    if (status == AVAuthorizationStatusNotDetermined) {
        [AVCaptureDevice requestAccessForMediaType:type completionHandler:^(BOOL granted) {
            dispatch_async(dispatch_get_main_queue(), ^{ done(granted); });
        }];
        return;
    }
    NSAlert *a = [NSAlert new];
    a.messageText = mic ? @"MyScreen can't use the microphone" : @"MyScreen can't use the camera";
    a.informativeText = [NSString stringWithFormat:@"Allow MyScreen under System Settings › Privacy & Security › %@, then try again.",
                         mic ? @"Microphone" : @"Camera"];
    [a addButtonWithTitle:@"Open System Settings"];
    [a addButtonWithTitle:@"Cancel"];
    [NSApp activateIgnoringOtherApps:YES];
    if ([a runModal] == NSAlertFirstButtonReturn) {
        NSString *pane = mic ? @"Privacy_Microphone" : @"Privacy_Camera";
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:
            [@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]]];
    }
    done(NO);
}

BOOL MSAccessibilityTrusted(BOOL prompt) {
    if (!prompt) return AXIsProcessTrusted();
    NSDictionary *opts = @{(__bridge NSString *)kAXTrustedCheckOptionPrompt: @YES};
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);
}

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
