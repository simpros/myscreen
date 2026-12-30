// Shared declarations for the native macOS layer of myscreen.
#pragma once

#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <CoreImage/CoreImage.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN


// ---- The Blood core (main.blood exports), resolved in the main executable at runtime. ----
uint64_t MSCorePlanFrameCount(double duration, double fps);
int32_t MSCorePlan(const double *events, size_t n_events, const double *settings, size_t n_settings,
                   double *out, size_t n_out);
uint64_t MSCorePlanSegments(const double *events, size_t n_events, const double *settings, size_t n_settings,
                           double *out, size_t n_out);
int32_t MSCorePlanWith(const double *events, size_t n_events, const double *settings, size_t n_settings,
                       const double *segments, size_t n_segments, double *out, size_t n_out);
uint64_t MSCoreIdleRanges(const double *events, size_t n_events, double duration, double min_seconds,
                          double *out, size_t n_out);
int32_t MSCoreLayout(double src_w, double src_h, double padding, double aspect, double out_w,
                     double *out, size_t n_out);

#define MS_EVENT_STRIDE 4
// Frame: cam_x, cam_y, zoom, cur_x, cur_y, click_pulse, cursor_alpha, motion (viewport widths/s).
#define MS_FRAME_STRIDE 8
// Zoom segment: start, end, zoom, fx, fy (fx >= 0: pinned focus, normalized; fx = -2: hold on the
// segment's first click/caret; other fx < 0: follow clicks/caret).
#define MS_SEGMENT_STRIDE 5
#define MS_FPS 60.0

// ---- Style: everything the inspector edits. ----
@interface MSStyle : NSObject <NSCopying>
@property BOOL backgroundEnabled; // off: the plain capture, no padding/gradient/shadow/corners
@property NSInteger background;   // index into MSBackgrounds
@property NSInteger backgroundKind; // 0 gradient (`background`), 1 solid (`backgroundRGB`), 2 desktop wallpaper, 3 blurred capture
@property NSInteger backgroundRGB;  // 0xRRGGBB, for the solid color
@property BOOL windowFrame;         // screenshots on a background: a macOS-style title bar around the capture
@property double padding;         // 0..0.25 of the canvas's short side
@property double radius;          // corner radius as a share of the content's short side
@property double shadow;          // 0..1
@property double aspect;          // width/height, 0 = auto
@property BOOL autoZoom;
@property BOOL typeZoom;          // zoom toward the caret while typing
@property double zoom;            // 1.2..3
@property double cameraSpeed;     // spring stiffness, 1.5..14
@property double hold;            // seconds zoomed after the last click
@property BOOL smoothCursor;
@property BOOL showCursor;
@property BOOL hideIdleCursor;    // fade the cursor out when it rests and while typing
@property double cursorScale;     // 0.5..3
@property BOOL ripple;
@property double motionBlur;       // 0..1, blur while the camera moves (video)
@property BOOL showKeys;          // keystroke overlay (video)
@property BOOL cameraBubble;      // the webcam in a bubble (video, when recorded)
@property NSInteger cameraCorner; // 0 bottom-right, 1 bottom-left, 2 top-right, 3 top-left
@property double cameraSize;      // bubble diameter, 0.1..0.35 of the output height
/// The style new captures start with (saved in user defaults).
+ (MSStyle *)savedDefault;
- (void)saveAsDefault;
+ (void)resetDefault;
@end

/// A diagonal gradient from color 0 to color 1; `mesh` adds two soft radial glows (colors 2 and 3 at x, y).
typedef struct {
    NSString *name; double r0, g0, b0, r1, g1, b1;
    BOOL mesh; double r2, g2, b2, x2, y2, r3, g3, b3, x3, y3;
} MSBackground;
NSInteger MSBackgroundCount(void);
MSBackground MSBackgroundAt(NSInteger i);
NSString *MSBackgroundName(NSInteger i);
/// The gradient: r0 g0 b0 r1 g1 b1.
void MSBackgroundColors(NSInteger i, double out[_Nonnull 6]);

// ---- A finished recording: the movie plus the cursor track. ----
@interface MSRecording : NSObject
@property (strong) NSURL *movieURL;
@property (strong) NSData *events;  // doubles, MS_EVENT_STRIDE per event
@property double pixelScale;        // source pixels per point
@property (copy) NSArray<NSArray *> *keys;          // @[@(t), label] per key press ("⌘K", "a", "Return")
@property (strong, nullable) NSURL *cameraURL;      // the webcam movie next to the movie, if recorded
@property double cameraOffset;                      // camera movie time 0 == screen time cameraOffset
@property (copy, nullable) NSDictionary *edits;     // the video editor's state, opaque here
- (BOOL)saveSidecar:(NSError **)error;
+ (nullable instancetype)loadMovie:(NSURL *)url;
@end

// ---- Rendering. ----
typedef struct { double out_w, out_h, x, y, w, h; } MSLayout;
MSLayout MSComputeLayout(CGSize src, MSStyle *style, double out_w);
/// Compose one output frame. `frame` is MS_FRAME_STRIDE camera values, or NULL for a still.
CIImage *MSRender(CIImage *src, MSStyle *style, MSLayout layout, const double *frame, double pixel_scale);
/// What a video frame needs besides the screen image (filled by the compositor).
@interface MSFrameExtras : NSObject
@property (strong, nullable) CIImage *camera;  // the webcam frame for this moment, or nil
@property double sourceTime;                   // seconds into the raw recording (after trims/speed-ups)
@property (strong, nullable) MSRecording *recording;
@property (nonatomic, assign, nullable) const double *previousFrame;  // the plan frame before `frame` (motion direction)
@end
/// Compose one video frame: MSRender plus video-only effects (cursor fade, motion blur, keys, camera).
CIImage *MSRenderVideoFrame(CIImage *src, MSStyle *style, MSLayout layout, const double *_Nullable frame,
                            double pixel_scale, MSFrameExtras *extras);
/// The plan for a recording (MS_FRAME_STRIDE doubles per frame at MS_FPS).
NSData *MSPlanFrames(MSRecording *rec, MSStyle *style, double duration);
/// The auto zoom segments (MS_SEGMENT_STRIDE doubles each, fx = -1).
NSData *MSAutoSegments(MSRecording *rec, MSStyle *style, double duration);
/// The plan zooming on `segments` (MS_SEGMENT_STRIDE doubles each); nil = the auto segments.
NSData *MSPlanFramesWith(MSRecording *rec, MSStyle *style, double duration, NSData *_Nullable segments);
/// Still stretches worth speeding up: doubles, stride 2 (start, end).
NSData *MSIdleRanges(MSRecording *rec, double duration, double min_seconds);
AVVideoComposition *MSMakeComposition(AVAsset *asset, AVAssetTrack *track, MSRecording *rec,
                                      MSStyle *style, double out_w);
CIContext *MSSharedContext(void);

// ---- Edited recordings (the video editor's timeline). ----
/// The kept pieces of a recording, each at its speed, as one composition with every audio track and
/// the webcam aligned. Preview and export both play it through the same compositor, which maps
/// composition time back to recording time for the camera plan and the extras.
@interface MSEditedMovie : NSObject
@property (readonly, strong) AVMutableComposition *composition;
@property (readonly, strong, nullable) AVAudioMix *audioMix;  // fades the sound out where it plays faster than 2x
@property (readonly) double duration;                         // composition seconds
@property (readonly, strong) NSData *sections;                // what it plays: stride 3 (source start, end, speed)
/// Composition seconds -> recording seconds, and back (a source time outside the kept pieces snaps to the nearest).
- (double)sourceTimeAt:(double)t;
- (double)compositionTimeAt:(double)source;
/// The styled look laid out `width` pixels wide and rendered `renderWidth` wide (0 = same) at `fps`.
/// `frames` is the plan over the whole raw recording (MSPlanFramesWith).
- (AVVideoComposition *)videoCompositionWithFrames:(NSData *)frames style:(MSStyle *)style width:(double)width
                                        renderWidth:(double)renderWidth fps:(double)fps;
@end
/// `sections`: doubles, stride 3 (source start, source end, speed), in order. Nil (with `error`) if nothing is kept.
MSEditedMovie *_Nullable MSMakeEditedMovie(MSRecording *rec, AVAssetTrack *video, NSArray<AVAssetTrack *> *audio,
                                           AVAssetTrack *_Nullable camera, NSData *sections, NSError **error);

// ---- Capture. ----
typedef NS_ENUM(NSInteger, MSTargetKind) { MSTargetDisplay, MSTargetWindow, MSTargetArea };

@interface MSTarget : NSObject
@property (strong) SCContentFilter *filter;
@property CGRect sourceRect;   // display-local points, top-left origin; CGRectNull for whole content
@property NSRect globalRect;   // what is captured, in Cocoa global points (for cursor mapping)
@property double scale;        // pixels per point
@end

/// Ask the person to pick what to capture. Calls back on the main thread with nil if cancelled.
void MSPickTarget(MSTargetKind kind, void (^done)(MSTarget *_Nullable target));
void MSTestWindowCapture(void (^done)(CGImageRef _Nullable image, NSString *description));
void MSTakeScreenshot(MSTarget *target, void (^done)(CGImageRef _Nullable image, NSError *_Nullable error));

@interface MSRecorder : NSObject
@property (readonly) BOOL recording;
@property (readonly) NSTimeInterval elapsed;
@property (readonly) BOOL microphone;                        // recording the microphone
@property (readonly, nullable) AVCaptureSession *cameraSession;  // running while the webcam records
- (void)startWithTarget:(MSTarget *)target
                started:(void (^)(NSError *_Nullable error))started
               finished:(void (^)(MSRecording *_Nullable rec, NSError *_Nullable error))finished;
- (void)stop;
@end

/// A screenshot as the editor works on it: at least Retina density, so effects stay crisp.
/// Low-density captures are upscaled (Lanczos); returns the image, its size and its pixels per point.
CIImage *MSWorkImage(CGImageRef image, double pixel_scale, CGSize *size, double *work_scale);
/// The styled PNG for a screenshot with the default look (no marks).
NSData *MSStyledPNG(CGImageRef image, double pixel_scale, MSStyle *style);
/// A screenshot rendered `out_w` pixels wide in this style. Fills `layout`. Safe off the main thread.
CGImageRef _Nullable MSRenderStill(CGImageRef image, double pixel_scale, MSStyle *style, double out_w,
                                   MSLayout *_Nullable layout) CF_RETURNS_RETAINED;
/// The full-size output width for a screenshot in this style.
double MSStillExportWidth(CGImageRef image, double pixel_scale, MSStyle *style);
NSData *MSPNGData(CGImageRef image);

// ---- Screenshots (still.m) ----
/// Redaction boxes: doubles, stride MS_REDACT_STRIDE: x, y, w, h (normalized to the image, top-left) and
/// mode (0 pixelate, 1 blur). Applied to the pixels before styling, so nothing of them survives the export.
#define MS_REDACT_STRIDE 5
/// Like MSRenderStill, plus redactions and the window frame. `layout` describes where the screenshot itself
/// lands (below any title bar), so marks can be placed on it.
CGImageRef _Nullable MSRenderStillMarked(CGImageRef image, double pixel_scale, MSStyle *style, double out_w,
                                         NSData *_Nullable redact, MSLayout *_Nullable layout) CF_RETURNS_RETAINED;
/// The canvas background for a style (gradient, solid, wallpaper, or the blurred `capture`).
CIImage *MSBackgroundImage(MSStyle *style, CGRect canvas, CIImage *_Nullable capture);
/// A square swatch of a background kind/preset, `px` pixels wide.
CGImageRef _Nullable MSBackgroundSwatch(NSInteger kind, NSInteger preset, CGImageRef _Nullable capture, double px) CF_RETURNS_RETAINED;
/// Reload the desktop picture of the main screen (main thread). Renders use the last loaded one.
void MSRefreshWallpaper(void);
BOOL MSHasWallpaper(void);
/// Export an edited recording as MP4 (with its sound) in the look `vc`. `done` runs on the main thread.
AVAssetExportSession *MSExportMovie(MSEditedMovie *movie, AVVideoComposition *vc, NSURL *url,
                                    void (^done)(NSError *_Nullable error, BOOL cancelled));
/// Export an edited recording as an animated GIF at `vc`'s render size and frame rate. Cancel through the
/// returned progress; `done` runs on the main thread. Returns the frame count through `done`.
NSProgress *MSExportGIF(MSEditedMovie *movie, AVVideoComposition *vc, NSURL *url,
                        void (^done)(NSError *_Nullable error, BOOL cancelled, NSInteger frames));
void MSOpenRecordingAsset(MSRecording *rec, void (^done)(AVURLAsset *_Nullable asset, AVAssetTrack *_Nullable track, NSError *_Nullable error));

// ---- Settings (prefs.m). ----
typedef NS_ENUM(NSInteger, MSAfterScreenshot) { MSAfterOpenEditor, MSAfterCopy, MSAfterSave, MSAfterPreview };
MSAfterScreenshot MSPrefAfterScreenshot(void);
NSInteger MSPrefCountdown(void);  // seconds, 0 = off
BOOL MSPrefPlaySound(void);
BOOL MSPrefRecordMicrophone(void);
NSString *_Nullable MSPrefMicrophoneID(void);  // nil = the system default
BOOL MSPrefRecordSystemAudio(void);
BOOL MSPrefRecordKeys(void);
BOOL MSPrefCamera(void);
NSString *_Nullable MSPrefCameraID(void);      // nil = the system default
/// Microphones or cameras (AVMediaTypeAudio / AVMediaTypeVideo): @[uniqueID, name] each.
NSArray<NSArray<NSString *> *> *MSCaptureDevices(AVMediaType type);
/// Ask for microphone or camera access. When it was denied before, offers System Settings instead.
/// `done` runs on the main thread.
void MSRequestCaptureAccess(AVMediaType type, void (^done)(BOOL granted));
/// Whether MyScreen may read keystrokes (Accessibility); `prompt` shows the system dialog if not.
BOOL MSAccessibilityTrusted(BOOL prompt);
/// Posted when a setting that the app shell reflects (shortcuts) changes.
extern NSNotificationName const MSSettingsChanged;


// ---- Shortcuts (shortcut.m). ----
typedef NS_ENUM(NSInteger, MSAction) {
    MSActionCaptureBar = 1,
    MSActionShotArea,
    MSActionShotWindow,
    MSActionShotScreen,
    MSActionRecordArea,
    MSActionRecordScreen,
    MSActionCaptureText,
};
#define MS_ACTION_COUNT 7
typedef struct { uint32_t keyCode; uint32_t modifiers; } MSShortcut;  // Carbon modifiers; keyCode UINT32_MAX = none
static const MSShortcut MSShortcutNone = {UINT32_MAX, 0};
static inline BOOL MSShortcutIsSet(MSShortcut s) { return s.keyCode != UINT32_MAX; }
MSShortcut MSShortcutFor(MSAction action);
void MSSetShortcut(MSAction action, MSShortcut s);
NSString *MSActionTitle(MSAction action);
NSString *MSShortcutLabel(MSShortcut s);
/// For NSMenuItem: the key equivalent ("" if it has none) and its modifier flags.
NSString *MSShortcutMenuKey(MSShortcut s, NSEventModifierFlags *flags);
/// The shortcut a key press means; `valid` is NO when it needs a modifier it lacks.
MSShortcut MSShortcutFromEvent(NSEvent *e, BOOL *valid);
/// Global hotkeys (Carbon). `handler` runs on the main thread. Register again after changes.
void MSHotkeysInstall(void (^handler)(MSAction action));
void MSHotkeysRegister(void);
void MSHotkeysPause(void);

// ---- App helpers (prefs.m). ----
NSString *MSScreenshotName(void);
NSString *MSCaptureFolder(void);
void MSShowError(NSString *title, NSError *_Nullable error);

NS_ASSUME_NONNULL_END
