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
        _backgroundKind = 0; _backgroundRGB = 0xF2F2F7; _windowFrame = NO;
        _autoZoom = YES; _typeZoom = YES; _hideIdleCursor = YES; _zoom = 1.8; _cameraSpeed = 5.0; _hold = 1.6; _smoothCursor = YES; _showCursor = YES; _cursorScale = 1.4; _ripple = YES;
        _motionBlur = 0.5; _showKeys = YES; _cameraBubble = YES; _cameraCorner = 0; _cameraSize = 0.22;
    }
    return self;
}
- (id)copyWithZone:(NSZone *)zone {
    MSStyle *s = [[MSStyle allocWithZone:zone] init];
    s.backgroundEnabled = _backgroundEnabled; s.background = _background; s.padding = _padding; s.radius = _radius; s.shadow = _shadow; s.aspect = _aspect;
    s.backgroundKind = _backgroundKind; s.backgroundRGB = _backgroundRGB; s.windowFrame = _windowFrame;
    s.autoZoom = _autoZoom; s.zoom = _zoom; s.cameraSpeed = _cameraSpeed; s.hold = _hold; s.smoothCursor = _smoothCursor; s.showCursor = _showCursor;
    s.cursorScale = _cursorScale; s.ripple = _ripple; s.typeZoom = _typeZoom; s.hideIdleCursor = _hideIdleCursor;
    s.motionBlur = _motionBlur; s.showKeys = _showKeys; s.cameraBubble = _cameraBubble; s.cameraCorner = _cameraCorner; s.cameraSize = _cameraSize;
    return s;
}

static NSString *const kStyleKey = @"defaultStyle";
static NSArray<NSString *> *style_keys(void) {
    return @[@"backgroundKind", @"backgroundRGB", @"windowFrame",
             @"backgroundEnabled", @"background", @"padding", @"radius", @"shadow", @"aspect", @"autoZoom", @"zoom", @"cameraSpeed", @"hold",
             @"smoothCursor", @"showCursor", @"cursorScale", @"ripple", @"typeZoom", @"hideIdleCursor",
             @"motionBlur", @"showKeys", @"cameraBubble", @"cameraCorner", @"cameraSize"];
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
    // Mesh: a gradient with two soft glows.
    {@"Aurora",   0.09, 0.10, 0.30, 0.24, 0.10, 0.45, YES, 0.17, 0.82, 0.78, 0.08, 0.05, 0.85, 0.28, 0.93, 0.95, 0.95},
    {@"Bloom",    0.98, 0.66, 0.83, 0.49, 0.23, 0.93, YES, 0.99, 0.73, 0.45, 0.92, 0.05, 0.38, 0.65, 0.98, 0.05, 0.98},
    {@"Lagoon",   0.06, 0.46, 0.43, 0.12, 0.23, 0.54, YES, 0.37, 0.92, 0.83, 0.10, 0.08, 0.23, 0.51, 0.96, 0.92, 0.95},
    {@"Ember",    0.27, 0.08, 0.03, 0.60, 0.20, 0.07, YES, 0.98, 0.57, 0.24, 0.88, 0.10, 0.88, 0.11, 0.28, 0.10, 0.95},
    {@"Midnight", 0.04, 0.05, 0.11, 0.07, 0.09, 0.15, YES, 0.23, 0.36, 0.86, 0.50, -0.15, 0.49, 0.23, 0.93, 1.05, 1.10},
    {@"Pastel",   0.88, 0.91, 1.00, 0.99, 0.91, 0.95, YES, 0.73, 0.90, 0.99, 0.05, 0.05, 0.87, 0.84, 1.00, 0.95, 0.95},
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
- (instancetype)init {
    if ((self = [super init])) { _keys = @[]; }
    return self;
}

- (NSURL *)sidecarURL { return [self.movieURL.URLByDeletingPathExtension URLByAppendingPathExtension:@"myscreen.json"]; }

static double round4(double v) { return round(v * 10000.0) / 10000.0; }

- (BOOL)saveSidecar:(NSError **)error {
    const double *ev = self.events.bytes;
    NSUInteger n = self.events.length / sizeof(double);
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:n];
    for (NSUInteger i = 0; i < n; i++) [arr addObject:@(round4(ev[i]))];
    NSMutableArray *keys = [NSMutableArray arrayWithCapacity:self.keys.count];
    for (NSArray *k in self.keys) [keys addObject:@[@(round4([k[0] doubleValue])), k[1]]];
    NSMutableDictionary *doc = [@{@"version": @2, @"pixelScale": @(self.pixelScale), @"events": arr, @"keys": keys} mutableCopy];
    if (self.cameraURL) {
        // Next to the movie, so the pair survives being moved together.
        doc[@"camera"] = self.cameraURL.lastPathComponent;
        doc[@"cameraOffset"] = @(round4(self.cameraOffset));
    }
    if (self.edits && [NSJSONSerialization isValidJSONObject:self.edits]) doc[@"edits"] = self.edits;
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
            // Version 2: key presses, the webcam movie, the editor's state.
            NSArray *keys = doc[@"keys"];
            if ([keys isKindOfClass:NSArray.class]) {
                NSMutableArray *ks = [NSMutableArray arrayWithCapacity:keys.count];
                for (NSArray *k in keys) {
                    if (![k isKindOfClass:NSArray.class] || k.count < 2) continue;
                    if (![k[0] isKindOfClass:NSNumber.class] || ![k[1] isKindOfClass:NSString.class]) continue;
                    [ks addObject:@[k[0], k[1]]];
                }
                r.keys = ks;
            }
            NSString *camera = doc[@"camera"];
            if ([camera isKindOfClass:NSString.class] && camera.length > 0) {
                NSURL *cu = [url.URLByDeletingLastPathComponent URLByAppendingPathComponent:camera.lastPathComponent];
                if ([NSFileManager.defaultManager fileExistsAtPath:cu.path]) {
                    r.cameraURL = cu;
                    r.cameraOffset = [doc[@"cameraOffset"] doubleValue];
                }
            }
            NSDictionary *edits = doc[@"edits"];
            if ([edits isKindOfClass:NSDictionary.class]) r.edits = edits;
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

/// `img` at `alpha` opacity (premultiplied, so every channel scales).
static CIImage *fade(CIImage *img, double alpha) {
    if (alpha >= 0.999) return img;
    return [img imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:alpha Y:0 Z:0 W:0], @"inputGVector": [CIVector vectorWithX:0 Y:alpha Z:0 W:0],
        @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:alpha W:0], @"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:alpha]}];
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

    // Video frames fade the cursor (and its shadow and ripple) out when it rests or while typing.
    double cursor_alpha = frame ? fmin(fmax(frame[6], 0.0), 1.0) : 1.0;
    if (frame && style.showCursor && cursor_alpha > 0.004) {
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
            body = [fade([g.outputImage imageByCroppingToRect:CGRectInset(CGRectMake(pos.x, pos.y, 0, 0), -r, -r)], cursor_alpha)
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
        // Faded as one layer, so the shadow doesn't show through a half-faded cursor.
        body = [fade([placed imageByCompositingOverImage:shade], cursor_alpha) imageByCompositingOverImage:body];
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

    CIImage *out = MSBackgroundImage(style, canvas, src);  // still.m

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

@implementation MSFrameExtras
@end

// MSRenderVideoFrame: effects.m.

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
//
// Preview and export play the same thing: a composition of the kept pieces of the recording (each
// at its speed) through MSCompositor, which maps composition time back to recording time to find
// the camera plan and the webcam frame.

@interface MSInstruction : NSObject <AVVideoCompositionInstruction>
@property (nonatomic) CMTimeRange timeRange;
@property (nonatomic) BOOL enablePostProcessing;
@property (nonatomic) BOOL containsTweening;
@property (nonatomic, nullable) NSArray<NSValue *> *requiredSourceTrackIDs;
@property (nonatomic) CMPersistentTrackID passthroughTrackID;
@property (nonatomic) CMPersistentTrackID track;
@property (nonatomic) CMPersistentTrackID cameraTrack;  // kCMPersistentTrackID_Invalid without a webcam
@property (nonatomic, strong) MSStyle *style;
@property (nonatomic, strong) NSData *frames;           // the plan over the whole raw recording
@property (nonatomic, strong, nullable) NSData *map;    // stride 3: comp start, source start, speed; nil = identity
@property (nonatomic) MSLayout layout;
@property (nonatomic) double pixelScale;
@property (nonatomic, strong) MSRecording *recording;
@end
@implementation MSInstruction
@end

/// Composition seconds -> recording seconds through a section map (stride 3: comp start, source start, speed).
static double map_to_source(NSData *map, double t) {
    if (!map) return t;
    const double *m = map.bytes;
    NSUInteger n = map.length / (3 * sizeof(double));
    if (n == 0) return t;
    NSUInteger i = 0;
    while (i + 1 < n && m[(i + 1) * 3] <= t) i++;
    return m[i * 3 + 1] + fmax(0, t - m[i * 3]) * m[i * 3 + 2];
}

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
        double source = map_to_source(ins.map, CMTimeGetSeconds(req.compositionTime));
        const double *frame = NULL, *previous = NULL;
        NSUInteger n = ins.frames.length / (MS_FRAME_STRIDE * sizeof(double));
        if (n > 0) {
            NSUInteger i = (NSUInteger)fmax(0, llround(source * MS_FPS));
            if (i >= n) i = n - 1;
            frame = (const double *)ins.frames.bytes + i * MS_FRAME_STRIDE;
            if (i > 0) previous = frame - MS_FRAME_STRIDE;  // one plan step earlier, for motion blur's direction
        }
        MSFrameExtras *extras = [MSFrameExtras new];
        extras.previousFrame = previous;
        extras.sourceTime = source;
        extras.recording = ins.recording;
        if (ins.cameraTrack != kCMPersistentTrackID_Invalid) {
            CVPixelBufferRef cam = [req sourceFrameByTrackID:ins.cameraTrack];
            if (cam) extras.camera = [CIImage imageWithCVPixelBuffer:cam];
        }
        CIImage *out = MSRenderVideoFrame(img, ins.style, ins.layout, frame, ins.pixelScale, extras);
        // The render context may be smaller than the layout (preview, GIF); scale to fit.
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

static AVVideoComposition *make_video_composition(MSInstruction *ins, CMTime duration, CGSize natural, MSStyle *style,
                                                  double out_w, double fps, double render_w) {
    ins.timeRange = CMTimeRangeMake(kCMTimeZero, duration);
    ins.enablePostProcessing = NO;
    ins.containsTweening = YES;
    ins.passthroughTrackID = kCMPersistentTrackID_Invalid;
    ins.style = [style copy];
    ins.layout = MSComputeLayout(natural, style, out_w);
    NSMutableArray *ids = [NSMutableArray arrayWithObject:@(ins.track)];
    if (ins.cameraTrack != kCMPersistentTrackID_Invalid) [ids addObject:@(ins.cameraTrack)];
    ins.requiredSourceTrackIDs = ids;

    AVMutableVideoComposition *vc = [AVMutableVideoComposition videoComposition];
    vc.customVideoCompositorClass = MSCompositor.class;
    vc.frameDuration = CMTimeMake(1000, (int32_t)llround(fps * 1000));
    double f = render_w > 0 ? render_w / ins.layout.out_w : 1;
    // Even sizes: H.264 and the GIF palette code both like them.
    vc.renderSize = CGSizeMake(2 * round(ins.layout.out_w * f / 2), 2 * round(ins.layout.out_h * f / 2));
    vc.instructions = @[ins];
    return vc;
}

static CGSize natural_size(AVAssetTrack *track) {
    CGSize s = CGSizeApplyAffineTransform(track.naturalSize, track.preferredTransform);
    return CGSizeMake(fabs(s.width), fabs(s.height));
}

AVVideoComposition *MSMakeComposition(AVAsset *asset, AVAssetTrack *track, MSRecording *rec, MSStyle *style, double out_w) {
    MSInstruction *ins = [MSInstruction new];
    ins.track = track.trackID;
    ins.cameraTrack = kCMPersistentTrackID_Invalid;
    ins.frames = MSPlanFrames(rec, style, CMTimeGetSeconds(asset.duration));
    ins.pixelScale = rec.pixelScale;
    ins.recording = rec;
    return make_video_composition(ins, asset.duration, natural_size(track), style, out_w, MS_FPS, 0);
}

// ---- Edited movies ----

@implementation MSEditedMovie {
    NSData *_map;                      // stride 3: comp start, source start, speed
    NSData *_sections;                 // stride 3: source start, source end, speed
    CMPersistentTrackID _video, _camera;
    CGSize _natural;
    MSRecording *_rec;
}

static const int32_t kScale = 60000;
static CMTime T(double s) { return CMTimeMakeWithSeconds(s, kScale); }

- (double)duration { return CMTimeGetSeconds(self.composition.duration); }
- (NSData *)sections { return _sections; }

- (double)sourceTimeAt:(double)t { return map_to_source(_map, t); }

- (double)compositionTimeAt:(double)source {
    const double *m = _map.bytes, *s = _sections.bytes;
    NSUInteger n = _map.length / (3 * sizeof(double));
    double best = 0, dist = INFINITY;
    for (NSUInteger i = 0; i < n; i++) {
        double s0 = s[i * 3], s1 = s[i * 3 + 1], sp = m[i * 3 + 2];
        double c = m[i * 3] + (fmin(fmax(source, s0), s1) - s0) / sp;
        double d = source < s0 ? s0 - source : (source > s1 ? source - s1 : 0);
        if (d < dist) { dist = d; best = c; }
        if (d == 0) break;
    }
    return best;
}

- (AVVideoComposition *)videoCompositionWithFrames:(NSData *)frames style:(MSStyle *)style width:(double)width
                                        renderWidth:(double)renderWidth fps:(double)fps {
    MSInstruction *ins = [MSInstruction new];
    ins.track = _video;
    ins.cameraTrack = _camera;
    ins.frames = frames;
    ins.map = _map;
    ins.pixelScale = _rec.pixelScale;
    ins.recording = _rec;
    return make_video_composition(ins, self.composition.duration, _natural, style, width, fps, renderWidth);
}

- (instancetype)initWithRecording:(MSRecording *)rec video:(AVAssetTrack *)video audio:(NSArray<AVAssetTrack *> *)audio
                           camera:(AVAssetTrack *)camera sections:(NSData *)sections error:(NSError **)error {
    if (!(self = [super init])) return nil;
    _rec = rec;
    _natural = natural_size(video);
    AVMutableComposition *comp = [AVMutableComposition composition];
    AVMutableCompositionTrack *v = [comp addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
    v.preferredTransform = video.preferredTransform;
    NSMutableArray<AVMutableCompositionTrack *> *as = [NSMutableArray array];
    for (NSUInteger i = 0; i < audio.count; i++)
        [as addObject:[comp addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid]];
    AVMutableCompositionTrack *cam = camera ? [comp addMutableTrackWithMediaType:AVMediaTypeVideo
                                                                preferredTrackID:kCMPersistentTrackID_Invalid] : nil;

    // Clamp the sections to the movie and drop slivers.
    CMTimeRange vr = video.timeRange;
    double v0 = CMTimeGetSeconds(vr.start), v1 = CMTimeGetSeconds(CMTimeRangeGetEnd(vr));
    const double *in = sections.bytes;
    NSUInteger n = sections.length / (3 * sizeof(double));
    NSMutableData *kept = [NSMutableData data];
    for (NSUInteger i = 0; i < n; i++) {
        double s[3] = {fmax(in[i * 3], v0), fmin(in[i * 3 + 1], v1), fmin(fmax(in[i * 3 + 2], 0.1), 32)};
        if (s[1] - s[0] >= 1.0 / MS_FPS) [kept appendBytes:s length:sizeof s];
    }
    if (kept.length == 0) {
        if (error) *error = [NSError errorWithDomain:@"myscreen" code:3 userInfo:@{NSLocalizedDescriptionKey: @"Nothing is left of the clip"}];
        return nil;
    }
    _sections = kept;
    n = kept.length / (3 * sizeof(double));
    const double *k = kept.bytes;

    // Lay every piece down at normal speed, then scale from the end backwards so earlier positions hold.
    CMTime cursor = kCMTimeZero;
    CMTime starts[n], durs[n];
    for (NSUInteger i = 0; i < n; i++) {
        CMTimeRange r = CMTimeRangeFromTimeToTime(T(k[i * 3]), T(k[i * 3 + 1]));
        if (![v insertTimeRange:r ofTrack:video atTime:cursor error:error]) return nil;
        for (NSUInteger a = 0; a < audio.count; a++) {
            CMTimeRange ar = CMTimeRangeGetIntersection(r, audio[a].timeRange);
            if (CMTIMERANGE_IS_EMPTY(ar)) continue;
            [as[a] insertTimeRange:ar ofTrack:audio[a] atTime:CMTimeAdd(cursor, CMTimeSubtract(ar.start, r.start)) error:nil];
        }
        if (cam) {
            // Camera movie time 0 == screen time cameraOffset.
            CMTime off = T(rec.cameraOffset);
            CMTimeRange cr = CMTimeRangeGetIntersection(CMTimeRangeMake(CMTimeSubtract(r.start, off), r.duration), camera.timeRange);
            if (!CMTIMERANGE_IS_EMPTY(cr) && CMTimeGetSeconds(cr.duration) > 0.001) {
                CMTime at = CMTimeAdd(cursor, CMTimeSubtract(CMTimeAdd(cr.start, off), r.start));
                CMTime end = CMTimeRangeGetEnd(cam.timeRange);
                if (CMTIME_IS_INVALID(end) || cam.segments.count == 0) end = kCMTimeZero;
                if (CMTimeCompare(at, end) > 0) [cam insertEmptyTimeRange:CMTimeRangeFromTimeToTime(end, at)];
                [cam insertTimeRange:cr ofTrack:camera atTime:at error:nil];
            }
        }
        starts[i] = cursor;
        durs[i] = r.duration;
        cursor = CMTimeAdd(cursor, r.duration);
    }
    CMTime scaled[n];
    for (NSUInteger i = 0; i < n; i++) {
        scaled[i] = k[i * 3 + 2] == 1 ? durs[i] : CMTimeMake((int64_t)llround((double)durs[i].value / k[i * 3 + 2]), durs[i].timescale);
    }
    for (NSUInteger j = n; j-- > 0;) {
        if (CMTimeCompare(scaled[j], durs[j]) != 0) [comp scaleTimeRange:CMTimeRangeMake(starts[j], durs[j]) toDuration:scaled[j]];
    }
    // Nothing may outlast the picture (the compositor needs a screen frame for every moment).
    CMTime vend = CMTimeRangeGetEnd(v.timeRange);
    NSMutableArray<AVMutableCompositionTrack *> *others = [as mutableCopy];
    if (cam) [others addObject:cam];
    for (AVMutableCompositionTrack *t in others) {
        if (t.segments.count && CMTimeCompare(CMTimeRangeGetEnd(t.timeRange), vend) > 0)
            [t removeTimeRange:CMTimeRangeFromTimeToTime(vend, CMTimeRangeGetEnd(t.timeRange))];
    }
    if (cam && cam.segments.count == 0) { [comp removeTrack:cam]; cam = nil; }
    _video = v.trackID;
    _camera = cam ? cam.trackID : kCMPersistentTrackID_Invalid;

    NSMutableData *map = [NSMutableData dataWithLength:n * 3 * sizeof(double)];
    double *m = map.mutableBytes;
    CMTime c = kCMTimeZero;
    for (NSUInteger i = 0; i < n; i++) {
        m[i * 3] = CMTimeGetSeconds(c);
        m[i * 3 + 1] = k[i * 3];
        m[i * 3 + 2] = k[i * 3 + 2];
        c = CMTimeAdd(c, scaled[i]);
    }
    _map = map;

    // Sped-up stretches: faster than 2x, speech turns to chipmunks, so fade the sound out there.
    if (as.count > 0) {
        NSMutableArray *params = [NSMutableArray array];
        for (AVMutableCompositionTrack *t in as) {
            AVMutableAudioMixInputParameters *p = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:t];
            CMTime fade = CMTimeMake(kScale / 12, kScale);
            CMTime last = kCMTimeZero;
            for (NSUInteger i = 0; i < n;) {
                if (k[i * 3 + 2] <= 2.0) { i++; continue; }
                NSUInteger j = i;
                while (j + 1 < n && k[(j + 1) * 3 + 2] > 2.0) j++;
                CMTime a = T(m[i * 3]), b = CMTimeAdd(T(m[j * 3]), scaled[j]);
                CMTime a0 = CMTimeMaximum(last, CMTimeSubtract(a, fade));
                if (CMTimeCompare(a, a0) > 0) [p setVolumeRampFromStartVolume:1 toEndVolume:0 timeRange:CMTimeRangeFromTimeToTime(a0, a)];
                [p setVolume:0 atTime:a];
                [p setVolumeRampFromStartVolume:0 toEndVolume:1 timeRange:CMTimeRangeMake(b, fade)];
                last = CMTimeAdd(b, fade);
                i = j + 1;
            }
            [params addObject:p];
        }
        AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
        mix.inputParameters = params;
        _audioMix = mix;
    }
    _composition = comp;
    return self;
}
@end

MSEditedMovie *MSMakeEditedMovie(MSRecording *rec, AVAssetTrack *video, NSArray<AVAssetTrack *> *audio, AVAssetTrack *camera,
                                 NSData *sections, NSError **error) {
    return [[MSEditedMovie alloc] initWithRecording:rec video:video audio:audio camera:camera sections:sections error:error];
}
