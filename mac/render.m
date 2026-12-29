// Style, recordings, and the one rendering pipeline shared by preview and export.
#import "ms.h"

#import <dlfcn.h>

// ---- The Blood core (main.blood exports), found in the main executable at runtime. ----
static void *blood(const char *name) { return dlsym(RTLD_MAIN_ONLY, name); }

uint64_t MSCorePlanFrameCount(double duration, double fps) {
    static uint64_t (*f)(double, double);
    if (!f) f = (uint64_t (*)(double, double))blood("ms_plan_frame_count");
    return f ? f(duration, fps) : 0;
}
int32_t MSCorePlan(const double *e, size_t ne, const double *s, size_t ns, double *o, size_t no) {
    static int32_t (*f)(const double *, size_t, const double *, size_t, double *, size_t);
    if (!f) f = (int32_t (*)(const double *, size_t, const double *, size_t, double *, size_t))blood("ms_plan");
    return f ? f(e, ne, s, ns, o, no) : 1;
}
uint64_t MSCorePlanSegments(const double *e, size_t ne, const double *s, size_t ns, double *o, size_t no) {
    static uint64_t (*f)(const double *, size_t, const double *, size_t, double *, size_t);
    if (!f) f = (uint64_t (*)(const double *, size_t, const double *, size_t, double *, size_t))blood("ms_plan_segments");
    return f ? f(e, ne, s, ns, o, no) : 0;
}
int32_t MSCorePlanWith(const double *e, size_t ne, const double *s, size_t ns, const double *g, size_t ng, double *o, size_t no) {
    static int32_t (*f)(const double *, size_t, const double *, size_t, const double *, size_t, double *, size_t);
    if (!f) f = (int32_t (*)(const double *, size_t, const double *, size_t, const double *, size_t, double *, size_t))blood("ms_plan_with");
    return f ? f(e, ne, s, ns, g, ng, o, no) : 1;
}
uint64_t MSCoreIdleRanges(const double *e, size_t ne, double d, double m, double *o, size_t no) {
    static uint64_t (*f)(const double *, size_t, double, double, double *, size_t);
    if (!f) f = (uint64_t (*)(const double *, size_t, double, double, double *, size_t))blood("ms_idle_ranges");
    return f ? f(e, ne, d, m, o, no) : 0;
}
int32_t MSCoreLayout(double sw, double sh, double p, double a, double ow, double *o, size_t no) {
    static int32_t (*f)(double, double, double, double, double, double *, size_t);
    if (!f) f = (int32_t (*)(double, double, double, double, double, double *, size_t))blood("ms_layout");
    return f ? f(sw, sh, p, a, ow, o, no) : 1;
}

// ---- Style ----

@implementation MSStyle
- (instancetype)init {
    if ((self = [super init])) {
        _backgroundEnabled = NO; _background = 0; _padding = 0.08; _radius = 0.025; _shadow = 0.6; _aspect = 0;
        _autoZoom = YES; _typeZoom = YES; _hideIdleCursor = YES; _zoom = 1.8; _cameraSpeed = 5.0; _hold = 1.6; _smoothCursor = YES; _showCursor = YES; _cursorScale = 1.4; _ripple = YES;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    MSStyle *s = [[MSStyle allocWithZone:zone] init];
    s.backgroundEnabled = _backgroundEnabled; s.background = _background; s.padding = _padding; s.radius = _radius; s.shadow = _shadow; s.aspect = _aspect;
    s.autoZoom = _autoZoom; s.zoom = _zoom; s.cameraSpeed = _cameraSpeed; s.hold = _hold; s.smoothCursor = _smoothCursor; s.showCursor = _showCursor;
    s.cursorScale = _cursorScale; s.ripple = _ripple; s.typeZoom = _typeZoom; s.hideIdleCursor = _hideIdleCursor;
    return s;
}

static NSString *const kStyleKey = @"defaultStyle";
static NSArray<NSString *> *style_keys(void) {
    return @[@"backgroundEnabled", @"background", @"padding", @"radius", @"shadow", @"aspect", @"autoZoom", @"zoom", @"cameraSpeed", @"hold",
             @"smoothCursor", @"showCursor", @"cursorScale", @"ripple", @"typeZoom", @"hideIdleCursor"];
}

+ (MSStyle *)savedDefault {
    MSStyle *s = [MSStyle new];
    NSDictionary *d = [NSUserDefaults.standardUserDefaults dictionaryForKey:kStyleKey];
    for (NSString *k in style_keys()) {
        id v = d[k];
        if ([v isKindOfClass:NSNumber.class]) [s setValue:v forKey:k];
    }
    if (s.background < 0 || s.background >= MSBackgroundCount()) s.background = 0;
    return s;
}

- (void)saveAsDefault {
    [NSUserDefaults.standardUserDefaults setObject:[self dictionaryWithValuesForKeys:style_keys()] forKey:kStyleKey];
}

+ (void)resetDefault { [NSUserDefaults.standardUserDefaults removeObjectForKey:kStyleKey]; }
@end

static const MSBackground kBackgrounds[] = {
    {@"Dusk",     0.29, 0.23, 0.85, 0.93, 0.29, 0.60},
    {@"Ocean",    0.02, 0.40, 0.85, 0.13, 0.83, 0.93},
    {@"Sunset",   0.98, 0.42, 0.25, 0.97, 0.75, 0.26},
    {@"Mint",     0.05, 0.62, 0.48, 0.60, 0.90, 0.62},
    {@"Graphite", 0.10, 0.11, 0.14, 0.32, 0.34, 0.40},
    {@"Cloud",    0.94, 0.95, 0.97, 0.78, 0.82, 0.88},
};
NSString *MSBackgroundName(NSInteger i) { return MSBackgroundAt(i).name; }
void MSBackgroundColors(NSInteger i, double out[6]) {
    MSBackground b = MSBackgroundAt(i);
    double v[6] = {b.r0, b.g0, b.b0, b.r1, b.g1, b.b1};
    memcpy(out, v, sizeof v);
}
NSInteger MSBackgroundCount(void) { return (NSInteger)(sizeof kBackgrounds / sizeof kBackgrounds[0]); }
MSBackground MSBackgroundAt(NSInteger i) {
    if (i < 0 || i >= MSBackgroundCount()) i = 0;
    return kBackgrounds[i];
}

// ---- Recording + sidecar ----

@implementation MSRecording
- (NSURL *)sidecarURL { return [self.movieURL.URLByDeletingPathExtension URLByAppendingPathExtension:@"myscreen.json"]; }

- (BOOL)saveSidecar:(NSError **)error {
    const double *ev = self.events.bytes;
    NSUInteger n = self.events.length / sizeof(double);
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:n];
    for (NSUInteger i = 0; i < n; i++) [arr addObject:@(round(ev[i] * 10000.0) / 10000.0)];
    NSDictionary *doc = @{@"version": @1, @"pixelScale": @(self.pixelScale), @"events": arr};
    NSData *json = [NSJSONSerialization dataWithJSONObject:doc options:0 error:error];
    return json && [json writeToURL:[self sidecarURL] options:NSDataWritingAtomic error:error];
}

+ (instancetype)loadMovie:(NSURL *)url {
    MSRecording *r = [MSRecording new];
    r.movieURL = url; r.pixelScale = 2.0; r.events = [NSData data];
    NSData *json = [NSData dataWithContentsOfURL:[r sidecarURL]];
    if (json) {
        NSDictionary *doc = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        if ([doc isKindOfClass:NSDictionary.class]) {
            r.pixelScale = [doc[@"pixelScale"] doubleValue] ?: 2.0;
            NSArray *arr = doc[@"events"];
            if ([arr isKindOfClass:NSArray.class]) {
                NSMutableData *d = [NSMutableData dataWithLength:arr.count * sizeof(double)];
                double *p = d.mutableBytes;
                for (NSUInteger i = 0; i < arr.count; i++) p[i] = [arr[i] doubleValue];
                r.events = d;
            }
        }
    }
    return r;
}
@end

// ---- Layout + render ----

CIContext *MSSharedContext(void) {
    static CIContext *ctx;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        ctx = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace: (__bridge id)cs, kCIContextCacheIntermediates: @NO}];
        CGColorSpaceRelease(cs);
    });
    return ctx;
}

MSLayout MSComputeLayout(CGSize src, MSStyle *style, double out_w) {
    double o[6] = {0};
    MSLayout l;
    double padding = style.backgroundEnabled ? style.padding : 0;
    double aspect = style.backgroundEnabled ? style.aspect : 0;
    if (MSCoreLayout(src.width, src.height, padding, aspect, out_w, o, 6) != 0) {
        // Only reached when the Blood core isn't linked (tests); fill the canvas.
        l = (MSLayout){out_w, round(out_w * src.height / src.width), 0, 0, out_w, round(out_w * src.height / src.width)};
        return l;
    }
    l = (MSLayout){o[0], o[1], o[2], o[3], o[4], o[5]};
    return l;
}

static CIImage *cursor_image(CGPoint *hotspot_points, CGSize *size_points) {
    static CIImage *img;
    static CGPoint hot;
    static CGSize size;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // A vector pointer (black with a white rim), rasterized at 8x so it stays crisp when zoomed.
        const double S = 8.0;
        size = CGSizeMake(16, 24);
        hot = CGPointMake(2, 2);  // top-left origin, like NSCursor.hotSpot
        size_t pw = (size_t)(size.width * S), ph = (size_t)(size.height * S);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(NULL, pw, ph, 8, 0, cs, kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(cs);
        CGContextScaleCTM(c, S, S);
        // Flip to top-left so the outline reads like the pointer it is.
        CGContextTranslateCTM(c, 0, size.height);
        CGContextScaleCTM(c, 1, -1);
        CGMutablePathRef p = CGPathCreateMutable();
        const CGPoint pts[] = {{2, 2}, {2, 19}, {6.2, 15}, {9, 21.3}, {11.8, 20.1}, {9.1, 14}, {14.6, 14}};
        CGPathAddLines(p, NULL, pts, sizeof pts / sizeof pts[0]);
        CGPathCloseSubpath(p);
        CGContextSetLineJoin(c, kCGLineJoinRound);
        CGContextSetRGBStrokeColor(c, 1, 1, 1, 1);
        CGContextSetLineWidth(c, 2.4);
        CGContextAddPath(c, p);
        CGContextStrokePath(c);
        CGContextSetRGBFillColor(c, 0, 0, 0, 1);
        CGContextAddPath(c, p);
        CGContextFillPath(c);
        CGPathRelease(p);
        CGImageRef cg = CGBitmapContextCreateImage(c);
        CGContextRelease(c);
        // Scale so one unit of extent is one point.
        img = [[CIImage imageWithCGImage:cg] imageByApplyingTransform:CGAffineTransformMakeScale(1.0 / S, 1.0 / S)];
        CGImageRelease(cg);
    });
    *hotspot_points = hot;
    *size_points = size;
    return img;
}

static CIColor *rgba(double r, double g, double b, double a) {
    static CGColorSpaceRef cs;
    if (!cs) cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return [CIColor colorWithRed:r green:g blue:b alpha:a colorSpace:cs];
}

CIImage *MSRender(CIImage *src, MSStyle *style, MSLayout L, const double *frame, double pixel_scale) {
    CGRect canvas = CGRectMake(0, 0, L.out_w, L.out_h);
    // Core Image is bottom-left; the layout is top-left.
    CGRect content = CGRectMake(L.x, L.out_h - L.y - L.h, L.w, L.h);
    CGSize s = src.extent.size;
    CGPoint so = src.extent.origin;

    double cx = 0.5, cy = 0.5, zoom = 1.0;
    if (frame) { cx = frame[0]; cy = frame[1]; zoom = fmax(frame[2], 1.0); }
    double vw = s.width / zoom, vh = s.height / zoom;
    double vx = so.x + cx * s.width - vw / 2.0;
    double vy = so.y + (1.0 - cy) * s.height - vh / 2.0;
    double k = content.size.width / vw;
    CGAffineTransform t = CGAffineTransformTranslate(
        CGAffineTransformScale(CGAffineTransformMakeTranslation(content.origin.x, content.origin.y), k, k), -vx, -vy);

    CIImage *body = [[src imageByClampingToExtent] imageByApplyingTransform:t];

    if (frame && style.showCursor) {
        CGPoint pos = CGPointApplyAffineTransform(
            CGPointMake(so.x + frame[3] * s.width, so.y + (1.0 - frame[4]) * s.height), t);
        double unit = style.cursorScale * pixel_scale * k;  // output pixels per cursor point
        if (style.ripple && frame[5] > 0.0) {
            double p = frame[5];
            double r = (10.0 + 22.0 * (1.0 - p)) * unit;
            CIFilter *g = [CIFilter filterWithName:@"CIRadialGradient"];
            [g setValue:[CIVector vectorWithX:pos.x Y:pos.y] forKey:@"inputCenter"];
            [g setValue:@(r * 0.55) forKey:@"inputRadius0"];
            [g setValue:@(r) forKey:@"inputRadius1"];
            [g setValue:rgba(1, 1, 1, 0.55 * p) forKey:@"inputColor0"];
            [g setValue:rgba(1, 1, 1, 0) forKey:@"inputColor1"];
            body = [[g.outputImage imageByCroppingToRect:CGRectInset(CGRectMake(pos.x, pos.y, 0, 0), -r, -r)]
                    imageByCompositingOverImage:body];
        }
        CGPoint hot; CGSize csize;
        CIImage *cur = cursor_image(&hot, &csize);
        if (!cur) goto no_cursor;
        CGAffineTransform ct = CGAffineTransformMakeTranslation(pos.x - hot.x * unit, pos.y - (csize.height - hot.y) * unit);
        ct = CGAffineTransformScale(ct, unit, unit);
        CIImage *placed = [cur imageByApplyingTransform:ct];
        // A soft shadow under the cursor, like the real one.
        CIImage *shade = [[[[placed imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
            @"inputRVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0],
            @"inputGVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0],
            @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0],
            @"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0.35]}]
            imageByApplyingGaussianBlurWithSigma:1.2 * unit]
            imageByApplyingTransform:CGAffineTransformMakeTranslation(0, -1.0 * unit)] imageByCroppingToRect:canvas];
        body = [placed imageByCompositingOverImage:[shade imageByCompositingOverImage:body]];
    }
no_cursor:
    body = [body imageByCroppingToRect:content];

    if (!style.backgroundEnabled) return [body imageByCroppingToRect:canvas];

    double radius = style.radius * fmin(content.size.width, content.size.height);
    if (radius > 0.5) {
        CIFilter *rr = [CIFilter filterWithName:@"CIRoundedRectangleGenerator"];
        [rr setValue:[CIVector vectorWithCGRect:content] forKey:@"inputExtent"];
        [rr setValue:@(radius) forKey:@"inputRadius"];
        [rr setValue:rgba(1, 1, 1, 1) forKey:@"inputColor"];
        body = [body imageByApplyingFilter:@"CIBlendWithAlphaMask" withInputParameters:@{
            kCIInputBackgroundImageKey: [CIImage emptyImage], kCIInputMaskImageKey: rr.outputImage}];
    }

    MSBackground bg = MSBackgroundAt(style.background);
    CIFilter *lg = [CIFilter filterWithName:@"CILinearGradient"];
    [lg setValue:[CIVector vectorWithX:0 Y:L.out_h] forKey:@"inputPoint0"];
    [lg setValue:[CIVector vectorWithX:L.out_w Y:0] forKey:@"inputPoint1"];
    [lg setValue:rgba(bg.r0, bg.g0, bg.b0, 1) forKey:@"inputColor0"];
    [lg setValue:rgba(bg.r1, bg.g1, bg.b1, 1) forKey:@"inputColor1"];
    CIImage *out = [lg.outputImage imageByCroppingToRect:canvas];

    if (style.shadow > 0.01 && style.padding > 0.001) {
        double blur = 0.025 * fmin(L.out_w, L.out_h) * style.shadow + 2.0;
        CIFilter *sh = [CIFilter filterWithName:@"CIRoundedRectangleGenerator"];
        [sh setValue:[CIVector vectorWithCGRect:content] forKey:@"inputExtent"];
        [sh setValue:@(fmax(radius, 1.0)) forKey:@"inputRadius"];
        [sh setValue:rgba(0, 0, 0, 0.55 * style.shadow + 0.1) forKey:@"inputColor"];
        CIImage *shadow = [[[sh.outputImage imageByApplyingGaussianBlurWithSigma:blur]
            imageByApplyingTransform:CGAffineTransformMakeTranslation(0, -blur * 0.45)] imageByCroppingToRect:canvas];
        out = [shadow imageByCompositingOverImage:out];
    }
    return [[body imageByCompositingOverImage:out] imageByCroppingToRect:canvas];
}

// The settings array every plan call takes (see main.blood).
#define MS_SETTINGS_COUNT 10
static void plan_settings(MSStyle *style, double duration, double out[MS_SETTINGS_COUNT]) {
    double v[MS_SETTINGS_COUNT] = {duration, MS_FPS, style.zoom, style.autoZoom ? 1 : 0, style.smoothCursor ? 1 : 0,
                                   style.cameraSpeed, style.hold, style.typeZoom ? 1 : 0, style.hideIdleCursor ? 1 : 0, 2.0};
    memcpy(out, v, sizeof v);
}

NSData *MSPlanFrames(MSRecording *rec, MSStyle *style, double duration) {
    return MSPlanFramesWith(rec, style, duration, nil);
}

NSData *MSPlanFramesWith(MSRecording *rec, MSStyle *style, double duration, NSData *segments) {
    uint64_t n = MSCorePlanFrameCount(duration, MS_FPS);
    NSMutableData *out = [NSMutableData dataWithLength:(NSUInteger)n * MS_FRAME_STRIDE * sizeof(double)];
    double settings[MS_SETTINGS_COUNT];
    plan_settings(style, duration, settings);
    if (n == 0) return out;
    const double *ev = rec.events.bytes;
    size_t nev = rec.events.length / sizeof(double);
    if (segments) {
        MSCorePlanWith(ev, nev, settings, MS_SETTINGS_COUNT, segments.bytes, segments.length / sizeof(double),
                       out.mutableBytes, (size_t)n * MS_FRAME_STRIDE);
    } else {
        MSCorePlan(ev, nev, settings, MS_SETTINGS_COUNT, out.mutableBytes, (size_t)n * MS_FRAME_STRIDE);
    }
    return out;
}

NSData *MSAutoSegments(MSRecording *rec, MSStyle *style, double duration) {
    double settings[MS_SETTINGS_COUNT];
    plan_settings(style, duration, settings);
    // At most one segment per event, plus one.
    size_t cap = rec.events.length / sizeof(double) / MS_EVENT_STRIDE + 1;
    NSMutableData *out = [NSMutableData dataWithLength:cap * MS_SEGMENT_STRIDE * sizeof(double)];
    uint64_t n = MSCorePlanSegments(rec.events.bytes, rec.events.length / sizeof(double), settings, MS_SETTINGS_COUNT,
                                    out.mutableBytes, cap * MS_SEGMENT_STRIDE);
    out.length = (NSUInteger)n * MS_SEGMENT_STRIDE * sizeof(double);
    return out;
}

NSData *MSIdleRanges(MSRecording *rec, double duration, double min_seconds) {
    size_t cap = rec.events.length / sizeof(double) / MS_EVENT_STRIDE + 1;
    NSMutableData *out = [NSMutableData dataWithLength:cap * 2 * sizeof(double)];
    uint64_t n = MSCoreIdleRanges(rec.events.bytes, rec.events.length / sizeof(double), duration, min_seconds,
                                  out.mutableBytes, cap * 2);
    out.length = (NSUInteger)n * 2 * sizeof(double);
    return out;
}

// ---- Video composition ----

@interface MSInstruction : NSObject <AVVideoCompositionInstruction>
@property (nonatomic) CMTimeRange timeRange;
@property (nonatomic) BOOL enablePostProcessing;
@property (nonatomic) BOOL containsTweening;
@property (nonatomic, nullable) NSArray<NSValue *> *requiredSourceTrackIDs;
@property (nonatomic) CMPersistentTrackID passthroughTrackID;
@property (nonatomic) CMPersistentTrackID track;
@property (nonatomic, strong) MSStyle *style;
@property (nonatomic, strong) NSData *frames;
@property (nonatomic) MSLayout layout;
@property (nonatomic) double pixelScale;
@end
@implementation MSInstruction
@end

@interface MSCompositor : NSObject <AVVideoCompositing>
@end

@implementation MSCompositor
- (NSDictionary *)sourcePixelBufferAttributes {
    return @{(id)kCVPixelBufferPixelFormatTypeKey: @[@(kCVPixelFormatType_32BGRA)],
             (id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
}
- (NSDictionary *)requiredPixelBufferAttributesForRenderContext {
    return [self sourcePixelBufferAttributes];
}
- (void)renderContextChanged:(AVVideoCompositionRenderContext *)newRenderContext { (void)newRenderContext; }

- (void)startVideoCompositionRequest:(AVAsynchronousVideoCompositionRequest *)req {
    @autoreleasepool {
        MSInstruction *ins = (MSInstruction *)req.videoCompositionInstruction;
        CVPixelBufferRef src = [req sourceFrameByTrackID:ins.track];
        if (!src) {
            [req finishWithError:[NSError errorWithDomain:@"myscreen" code:1
                userInfo:@{NSLocalizedDescriptionKey: @"Missing source frame"}]];
            return;
        }
        CIImage *img = [CIImage imageWithCVPixelBuffer:src];
        const double *frame = NULL;
        NSUInteger n = ins.frames.length / (MS_FRAME_STRIDE * sizeof(double));
        if (n > 0) {
            double t = CMTimeGetSeconds(req.compositionTime);
            NSUInteger i = (NSUInteger)fmax(0, llround(t * MS_FPS));
            if (i >= n) i = n - 1;
            frame = (const double *)ins.frames.bytes + i * MS_FRAME_STRIDE;
        }
        // The render context may be smaller than the layout (preview); scale to fit.
        CIImage *out = MSRender(img, ins.style, ins.layout, frame, ins.pixelScale);
        CGSize rs = req.renderContext.size;
        if (fabs(rs.width - ins.layout.out_w) > 0.5) {
            double f = rs.width / ins.layout.out_w;
            out = [out imageByApplyingTransform:CGAffineTransformMakeScale(f, f)];
        }
        CVPixelBufferRef dst = [req.renderContext newPixelBuffer];
        if (!dst) {
            [req finishWithError:[NSError errorWithDomain:@"myscreen" code:2
                userInfo:@{NSLocalizedDescriptionKey: @"No output buffer"}]];
            return;
        }
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        [MSSharedContext() render:out toCVPixelBuffer:dst bounds:CGRectMake(0, 0, rs.width, rs.height) colorSpace:cs];
        CGColorSpaceRelease(cs);
        [req finishWithComposedVideoFrame:dst];
        CVPixelBufferRelease(dst);
    }
}
@end

AVVideoComposition *MSMakeComposition(AVAsset *asset, AVAssetTrack *track, MSRecording *rec, MSStyle *style, double out_w) {
    CGSize natural = CGSizeApplyAffineTransform(track.naturalSize, track.preferredTransform);
    natural = CGSizeMake(fabs(natural.width), fabs(natural.height));
    double duration = CMTimeGetSeconds(asset.duration);

    MSInstruction *ins = [MSInstruction new];
    ins.timeRange = CMTimeRangeMake(kCMTimeZero, asset.duration);
    ins.enablePostProcessing = NO;
    ins.containsTweening = YES;
    ins.requiredSourceTrackIDs = @[@(track.trackID)];
    ins.passthroughTrackID = kCMPersistentTrackID_Invalid;
    ins.track = track.trackID;
    ins.style = [style copy];
    ins.frames = MSPlanFrames(rec, style, duration);
    ins.layout = MSComputeLayout(natural, style, out_w);
    ins.pixelScale = rec.pixelScale;

    AVMutableVideoComposition *vc = [AVMutableVideoComposition videoComposition];
    vc.customVideoCompositorClass = MSCompositor.class;
    vc.frameDuration = CMTimeMake(1, (int32_t)MS_FPS);
    vc.renderSize = CGSizeMake(ins.layout.out_w, ins.layout.out_h);
    vc.instructions = @[ins];
    return vc;
}
