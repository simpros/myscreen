// Shared declarations for the native macOS layer of myscreen.
#pragma once

#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <CoreImage/CoreImage.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

// ---- Blood exports (main.blood). Weak defaults live in render.m so test binaries link. ----
uint64_t ms_plan_frame_count(double duration, double fps);
int32_t ms_plan(const double *events, size_t n_events, const double *settings, size_t n_settings,
                double *out, size_t n_out);
int32_t ms_layout(double src_w, double src_h, double padding, double aspect, double out_w,
                  double *out, size_t n_out);

#define MS_EVENT_STRIDE 4
#define MS_FRAME_STRIDE 6
#define MS_FPS 60.0

// ---- Style: everything the inspector edits. ----
@interface MSStyle : NSObject <NSCopying>
@property BOOL backgroundEnabled; // off: the plain capture, no padding/gradient/shadow/corners
@property NSInteger background;   // index into MSBackgrounds
@property double padding;         // 0..0.25 of the canvas's short side
@property double radius;          // corner radius as a share of the content's short side
@property double shadow;          // 0..1
@property double aspect;          // width/height, 0 = auto
@property BOOL autoZoom;
@property double zoom;            // 1.2..3
@property double cameraSpeed;     // spring stiffness, 1.5..14
@property double hold;            // seconds zoomed after the last click
@property BOOL smoothCursor;
@property BOOL showCursor;
@property double cursorScale;     // 0.5..3
@property BOOL ripple;
/// The style new captures start with (saved in user defaults).
+ (MSStyle *)savedDefault;
- (void)saveAsDefault;
+ (void)resetDefault;
@end

typedef struct { NSString *name; double r0, g0, b0, r1, g1, b1; } MSBackground;
NSInteger MSBackgroundCount(void);
MSBackground MSBackgroundAt(NSInteger i);

// ---- A finished recording: the movie plus the cursor track. ----
@interface MSRecording : NSObject
@property (strong) NSURL *movieURL;
@property (strong) NSData *events;  // doubles, MS_EVENT_STRIDE per event
@property double pixelScale;        // source pixels per point
- (BOOL)saveSidecar:(NSError **)error;
+ (nullable instancetype)loadMovie:(NSURL *)url;
@end

// ---- Rendering. ----
typedef struct { double out_w, out_h, x, y, w, h; } MSLayout;
MSLayout MSComputeLayout(CGSize src, MSStyle *style, double out_w);
/// Compose one output frame. `frame` is MS_FRAME_STRIDE camera values, or NULL for a still.
CIImage *MSRender(CIImage *src, MSStyle *style, MSLayout layout, const double *frame, double pixel_scale);
/// The plan for a recording (MS_FRAME_STRIDE doubles per frame at MS_FPS).
NSData *MSPlanFrames(MSRecording *rec, MSStyle *style, double duration);
AVVideoComposition *MSMakeComposition(AVAsset *asset, AVAssetTrack *track, MSRecording *rec,
                                      MSStyle *style, double out_w);
CIContext *MSSharedContext(void);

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
void MSTakeScreenshot(MSTarget *target, void (^done)(CGImageRef _Nullable image, NSError *_Nullable error));

@interface MSRecorder : NSObject
@property (readonly) BOOL recording;
@property (readonly) NSTimeInterval elapsed;
- (void)startWithTarget:(MSTarget *)target
                started:(void (^)(NSError *_Nullable error))started
               finished:(void (^)(MSRecording *_Nullable rec, NSError *_Nullable error))finished;
- (void)stop;
@end

// ---- Editor. ----
void MSOpenImageEditor(CGImageRef image, double pixel_scale);
void MSOpenRecordingEditor(MSRecording *rec);

/// A screenshot as the editor works on it: at least Retina density, so effects stay crisp.
/// Low-density captures are upscaled (Lanczos); returns the image, its size and its pixels per point.
CIImage *MSWorkImage(CGImageRef image, double pixel_scale, CGSize *size, double *work_scale);
/// The styled PNG for a screenshot, as the editor would export it.
NSData *MSStyledPNG(CGImageRef image, double pixel_scale, MSStyle *style);

// ---- Settings (settings.m). ----
typedef NS_ENUM(NSInteger, MSAfterScreenshot) { MSAfterOpenEditor, MSAfterCopy, MSAfterSave };
MSAfterScreenshot MSPrefAfterScreenshot(void);
NSInteger MSPrefCountdown(void);  // seconds, 0 = off
BOOL MSPrefPlaySound(void);
void MSShowSettings(void);
/// Posted when a setting that the app shell reflects (shortcuts) changes.
extern NSNotificationName const MSSettingsChanged;
/// Posted with @YES while a shortcut field is recording (global hotkeys pause), @NO after.
extern NSNotificationName const MSShortcutRecording;

// ---- Shortcuts (shortcut.m). ----
typedef NS_ENUM(NSInteger, MSAction) {
    MSActionCaptureBar = 1,
    MSActionShotArea,
    MSActionShotWindow,
    MSActionShotScreen,
    MSActionRecordArea,
    MSActionRecordScreen,
};
#define MS_ACTION_COUNT 6
typedef struct { uint32_t keyCode; uint32_t modifiers; } MSShortcut;  // Carbon modifiers; keyCode UINT32_MAX = none
static const MSShortcut MSShortcutNone = {UINT32_MAX, 0};
static inline BOOL MSShortcutIsSet(MSShortcut s) { return s.keyCode != UINT32_MAX; }
MSShortcut MSShortcutFor(MSAction action);
void MSSetShortcut(MSAction action, MSShortcut s);
NSString *MSActionTitle(MSAction action);
NSString *MSShortcutLabel(MSShortcut s);
/// For NSMenuItem: the key equivalent ("" if it has none) and its modifier flags.
NSString *MSShortcutMenuKey(MSShortcut s, NSEventModifierFlags *flags);
/// A click-to-record shortcut field, like System Settings' keyboard shortcuts.
@interface MSShortcutField : NSControl
@property (nonatomic) MSAction shortcutAction;
@end

// ---- Native form building blocks (form.m), in the System Settings style. ----
NSView *MSFormSection(NSString *_Nullable title, NSString *_Nullable footnote, NSArray<NSView *> *rows);
NSView *MSFormRow(NSString *label, NSString *_Nullable detail, NSView *_Nullable control);
NSView *MSFormFullRow(NSView *content);
NSScrollView *MSFormPage(NSArray<NSView *> *sections, CGFloat inset);
NSImage *MSSettingsIcon(NSString *symbol, NSColor *color, CGFloat size);

// ---- Annotations (annotate.m). ----
typedef NS_ENUM(NSInteger, MSAnnotationKind) { MSAnnotateGlass = 1, MSAnnotateFrost, MSAnnotateSpotlight, MSAnnotateHighlight };
@interface MSAnnotation : NSObject <NSCopying>
@property MSAnnotationKind kind;
@property CGRect rect;  // normalized to the source image, top-left origin
// Look. Which ones an effect uses: see MSAnnotationParams.
@property double liquid;    // glass: how far the liquid refraction reaches in from the edge, 0..1
@property double magnify;   // (unused; kept so older saved looks still load)
@property double blur;      // glass/frost: blur; spotlight: background blur (points)
@property double radius;    // corner roundness, 0 (square) .. 1 (pill)
@property double tint;      // glass: brightness; frost: whiteness; highlight: opacity
@property double rim;       // edge light, 0..1
@property double shadow;    // 0..1
@property double dim;       // spotlight: how dark the rest gets
@property double feather;   // spotlight: edge softness (points)
@property NSInteger color;  // highlight: index into MSHighlightColors
/// A new effect with the last look used for its kind.
+ (instancetype)annotation:(MSAnnotationKind)kind rect:(CGRect)rect;
/// Remember this look for the next effect of the same kind.
- (void)saveAsKindDefault;
@end

typedef struct { __unsafe_unretained NSString *key; __unsafe_unretained NSString *label; double min, max; } MSParam;
/// The sliders an effect kind exposes, terminated by a {nil} entry.
const MSParam *MSAnnotationParams(MSAnnotationKind kind);
NSArray<NSString *> *MSHighlightColorNames(void);
/// Draw annotations onto a source image. `scale` is source pixels per point (sizes rims, blurs, radii).
CIImage *MSApplyAnnotations(CIImage *src, NSArray<MSAnnotation *> *annotations, double scale);
NSString *MSAnnotationName(MSAnnotationKind kind);

// ---- App helpers. ----
void MSEditorsChanged(void);
NSString *MSCaptureFolder(void);
void MSShowError(NSString *title, NSError *_Nullable error);

NS_ASSUME_NONNULL_END
