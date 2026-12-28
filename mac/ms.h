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
@property NSInteger background;   // index into MSBackgrounds
@property double padding;         // 0..0.25 of the canvas's short side
@property double radius;          // corner radius as a share of the content's short side
@property double shadow;          // 0..1
@property double aspect;          // width/height, 0 = auto
@property BOOL autoZoom;
@property double zoom;            // 1.2..3
@property BOOL smoothCursor;
@property BOOL showCursor;
@property double cursorScale;     // 0.5..3
@property BOOL ripple;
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

// ---- App helpers. ----
void MSEditorsChanged(void);
NSString *MSCaptureFolder(void);
void MSShowError(NSString *title, NSError *_Nullable error);

NS_ASSUME_NONNULL_END
