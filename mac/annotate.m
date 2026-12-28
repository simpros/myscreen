// Screenshot effects: liquid glass lenses, frosted panels, spotlights and highlighter marks.
// Every look is a parameter on the annotation, so the inspector can tune each one.
#import "ms.h"

static NSArray<NSString *> *param_keys(void) {
    return @[@"liquid", @"magnify", @"blur", @"radius", @"tint", @"rim", @"shadow", @"dim", @"feather", @"color", @"variant"];
}

static NSDictionary *factory_defaults(MSAnnotationKind kind) {
    switch (kind) {
        case MSAnnotateGlass:
            return @{@"liquid": @0.5, @"radius": @0.5, @"variant": @0};
        case MSAnnotateFrost:
            return @{@"blur": @24, @"radius": @0.4, @"tint": @0.22, @"rim": @0.7, @"shadow": @0.45};
        case MSAnnotateSpotlight:
            return @{@"blur": @1.5, @"radius": @0.25, @"rim": @0.75, @"dim": @0.62, @"feather": @1.2};
        case MSAnnotateHighlight:
            return @{@"radius": @0.15, @"tint": @1.0, @"color": @0};
    }
    return @{};
}

static NSString *defaults_key(MSAnnotationKind kind) { return [NSString stringWithFormat:@"effect.%ld", (long)kind]; }

@implementation MSAnnotation

+ (instancetype)annotation:(MSAnnotationKind)kind rect:(CGRect)rect {
    MSAnnotation *a = [MSAnnotation new];
    a.kind = kind;
    a.rect = rect;
    NSMutableDictionary *look = [factory_defaults(kind) mutableCopy];
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:defaults_key(kind)];
    for (NSString *k in saved) if (look[k] && [saved[k] isKindOfClass:NSNumber.class]) look[k] = saved[k];
    [a setValuesForKeysWithDictionary:look];
    return a;
}

- (void)saveAsKindDefault {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (NSString *k in factory_defaults(self.kind)) d[k] = [self valueForKey:k];
    [NSUserDefaults.standardUserDefaults setObject:d forKey:defaults_key(self.kind)];
}

- (id)copyWithZone:(NSZone *)zone {
    MSAnnotation *a = [[MSAnnotation allocWithZone:zone] init];
    a.kind = self.kind;
    a.rect = self.rect;
    [a setValuesForKeysWithDictionary:[self dictionaryWithValuesForKeys:param_keys()]];
    return a;
}
@end

NSString *MSAnnotationName(MSAnnotationKind kind) {
    switch (kind) {
        case MSAnnotateGlass: return @"Glass";
        case MSAnnotateFrost: return @"Frost";
        case MSAnnotateSpotlight: return @"Spotlight";
        case MSAnnotateHighlight: return @"Highlight";
    }
    return @"";
}

typedef struct { __unsafe_unretained NSString *key; __unsafe_unretained NSString *label; double min, max; } MSParam;

static const MSParam *params_for(MSAnnotationKind kind) {
    static const MSParam glass[] = {{@"radius", @"Roundness", 0, 1}, {nil, nil, 0, 0}};
    static const MSParam frost[] = {
        {@"blur", @"Blur", 4, 60}, {@"tint", @"Frost", 0, 0.6}, {@"radius", @"Roundness", 0, 1},
        {@"rim", @"Edge light", 0, 1}, {@"shadow", @"Shadow", 0, 1}, {nil, nil, 0, 0}};
    static const MSParam spot[] = {
        {@"dim", @"Dim", 0.1, 0.95}, {@"blur", @"Background blur", 0, 20}, {@"feather", @"Feather", 0, 30},
        {@"radius", @"Roundness", 0, 1}, {@"rim", @"Edge light", 0, 1}, {nil, nil, 0, 0}};
    static const MSParam mark[] = {
        {@"tint", @"Opacity", 0.2, 1}, {@"radius", @"Roundness", 0, 1}, {nil, nil, 0, 0}};
    switch (kind) {
        case MSAnnotateGlass: return glass;
        case MSAnnotateFrost: return frost;
        case MSAnnotateSpotlight: return spot;
        case MSAnnotateHighlight: return mark;
    }
    return mark;
}

NSArray<NSDictionary *> *MSAnnotationParamList(MSAnnotationKind kind) {
    NSMutableArray *out = [NSMutableArray array];
    for (const MSParam *p = params_for(kind); p->key; p++) {
        [out addObject:@{@"key": p->key, @"label": p->label, @"min": @(p->min), @"max": @(p->max)}];
    }
    return out;
}

NSArray<NSString *> *MSHighlightColorNames(void) { return @[@"Yellow", @"Green", @"Pink", @"Blue", @"Orange"]; }
static const double kMarkColors[][3] = {{1.0, 0.86, 0.18}, {0.55, 0.92, 0.45}, {1.0, 0.55, 0.78}, {0.45, 0.75, 1.0}, {1.0, 0.65, 0.25}};

// ---- Core Image helpers ----

static CIColor *col(double r, double g, double b, double a) {
    static CGColorSpaceRef cs;
    if (!cs) cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return [CIColor colorWithRed:r green:g blue:b alpha:a colorSpace:cs];
}

static CIImage *rounded(CGRect r, double radius, CIColor *c) {
    CIFilter *f = [CIFilter filterWithName:@"CIRoundedRectangleGenerator"];
    [f setValue:[CIVector vectorWithCGRect:r] forKey:@"inputExtent"];
    [f setValue:@(fmax(0, fmin(radius, fmin(r.size.width, r.size.height) / 2))) forKey:@"inputRadius"];
    [f setValue:c forKey:@"inputColor"];
    return f.outputImage;
}

/// An outline `width` wide just inside the rounded rect.
static CIImage *ring(CGRect r, double radius, double width) {
    CIImage *outer = rounded(r, radius, col(1, 1, 1, 1));
    CIImage *inner = rounded(CGRectInset(r, width, width), fmax(radius - width, 0), col(1, 1, 1, 1));
    return [outer imageByApplyingFilter:@"CISourceOutCompositing" withInputParameters:@{kCIInputBackgroundImageKey: inner}];
}

static CIImage *masked(CIImage *img, CIImage *mask) {
    return [img imageByApplyingFilter:@"CIBlendWithAlphaMask" withInputParameters:@{
        kCIInputBackgroundImageKey: [CIImage emptyImage], kCIInputMaskImageKey: mask}];
}

static CIImage *gradient(CGPoint p0, CGPoint p1, CIColor *a, CIColor *b, CGRect crop) {
    CIFilter *f = [CIFilter filterWithName:@"CILinearGradient"];
    [f setValue:[CIVector vectorWithX:p0.x Y:p0.y] forKey:@"inputPoint0"];
    [f setValue:[CIVector vectorWithX:p1.x Y:p1.y] forKey:@"inputPoint1"];
    [f setValue:a forKey:@"inputColor0"];
    [f setValue:b forKey:@"inputColor1"];
    return [f.outputImage imageByCroppingToRect:crop];
}

static CIImage *blurred(CIImage *img, double sigma) {
    return sigma > 0.05 ? [img imageByApplyingGaussianBlurWithSigma:sigma] : img;
}

static CIImage *soft_shadow(CGRect r, double radius, double alpha, double blur, double drop, CGRect canvas) {
    return [[blurred(rounded(r, radius, col(0, 0, 0, alpha)), blur)
        imageByApplyingTransform:CGAffineTransformMakeTranslation(0, -drop)] imageByCroppingToRect:canvas];
}

/// A rim lit from the top left, the way glass catches light.
static CIImage *rim(CGRect r, double radius, double width, double bright, double dim) {
    CIImage *light = gradient(CGPointMake(CGRectGetMinX(r), CGRectGetMaxY(r)), CGPointMake(CGRectGetMaxX(r), CGRectGetMinY(r)),
                              col(1, 1, 1, bright), col(1, 1, 1, dim), r);
    return masked(light, ring(r, radius, width));
}

static double corner(CGRect r, double roundness) { return roundness * fmin(r.size.width, r.size.height) / 2; }

// ---- Effects ----

// ---- Liquid glass ----
//
// Like Apple's: the middle is a sharp, 1:1 view of what's underneath. Only a band along the edge
// (the bezel) refracts, bending more the closer it gets to the rim, with a faint color fringe.
// The warp is per pixel on the CPU, so the center is never resampled.

typedef struct { uint8_t r, g, b, a; } Px;

static inline void sample(const Px *src, int w, int h, double x, double y, int ch, double *out) {
    x = fmin(fmax(x - 0.5, 0), w - 1.001);
    y = fmin(fmax(y - 0.5, 0), h - 1.001);
    int x0 = (int)x, y0 = (int)y;
    double fx = x - x0, fy = y - y0;
    const uint8_t *a = &src[y0 * w + x0].r, *b = &src[y0 * w + x0 + 1].r;
    const uint8_t *c = &src[(y0 + 1) * w + x0].r, *d = &src[(y0 + 1) * w + x0 + 1].r;
    for (int i = 0; i < 4; i++) {
        if (ch >= 0 && i != ch && i != 3) continue;
        out[i] = (a[i] * (1 - fx) + b[i] * fx) * (1 - fy) + (c[i] * (1 - fx) + d[i] * fx) * fy;
    }
}

static CIImage *liquid_lens(CIImage *base, CGRect r, double radius, double liquid, double k) {
    int w = (int)r.size.width, h = (int)r.size.height;
    CIImage *region = [base imageByCroppingToRect:r];
    if (w < 4 || h < 4 || liquid < 0.01) return region;
    size_t row = (size_t)w * 4;
    NSMutableData *in = [NSMutableData dataWithLength:row * h];
    NSMutableData *outData = [NSMutableData dataWithLength:row * h];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [MSSharedContext() render:base toBitmap:in.mutableBytes rowBytes:(ptrdiff_t)row bounds:r format:kCIFormatRGBA8 colorSpace:cs];
    const Px *src = in.bytes;
    Px *dst = outData.mutableBytes;

    // A narrow bezel, in points, never more than a fifth of the lens.
    double bezel = fmin(fmin(w, h) * 0.2, (5 + 30 * liquid) * k);
    double reach = bezel * (0.25 + 0.45 * liquid);  // how far in the rim pulls its content from
    double fringe = 0.012 * liquid;                 // a barely-there chromatic spread at the rim
    double hx = w / 2.0, hy = h / 2.0, rr = fmin(radius, fmin(hx, hy));
    for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
            double px = x + 0.5 - hx, py = y + 0.5 - hy;
            // Signed distance to the rounded rect (negative inside) and its outward normal.
            double qx = fabs(px) - (hx - rr), qy = fabs(py) - (hy - rr);
            double d, nx, ny;
            if (qx > 0 && qy > 0) {
                double l = hypot(qx, qy);
                d = l - rr;
                nx = qx / l; ny = qy / l;
            } else if (qx > qy) {
                d = qx - rr; nx = 1; ny = 0;
            } else {
                d = qy - rr; nx = 0; ny = 1;
            }
            nx = copysign(nx, px);
            ny = copysign(ny, py);
            double inside = -d;
            Px *o = &dst[y * w + x];
            if (inside >= bezel) { *o = src[y * w + x]; continue; }
            // 0 at the inner edge of the bezel, 1 at the rim; a convex profile, steepest at the rim.
            double t = 1.0 - fmax(inside, 0) / bezel;
            double m = reach * t * t * t;  // flat for most of the bezel, bending hard at the rim
            double v[4] = {0};
            if (fringe > 0.001 && t > 0.6) {
                double c[4];
                for (int ch = 0; ch < 3; ch++) {
                    double s = m * (1 + fringe * (ch - 1) * 2 * t);
                    sample(src, w, h, x + 0.5 - nx * s, y + 0.5 - ny * s, ch, c);
                    v[ch] = c[ch];
                    v[3] = c[3];
                }
            } else {
                sample(src, w, h, x + 0.5 - nx * m, y + 0.5 - ny * m, -1, v);
            }
            o->r = (uint8_t)fmin(255, v[0] + 0.5);
            o->g = (uint8_t)fmin(255, v[1] + 0.5);
            o->b = (uint8_t)fmin(255, v[2] + 0.5);
            o->a = (uint8_t)fmin(255, v[3] + 0.5);
        }
    }
    CIImage *lens = [CIImage imageWithBitmapData:outData bytesPerRow:row size:CGSizeMake(w, h)
                                          format:kCIFormatRGBA8 colorSpace:cs];
    CGColorSpaceRelease(cs);
    return [lens imageByApplyingTransform:CGAffineTransformMakeTranslation(r.origin.x, r.origin.y)];
}

static CIImage *glass(CIImage *base, MSAnnotation *a, CGRect r, double k, CGRect canvas) {
    double radius = corner(r, a.radius);
    double liquid = a.liquid;
    CIImage *mask = rounded(r, radius, col(1, 1, 1, 1));
    CIImage *lens = masked(liquid_lens(base, r, radius, liquid, k), mask);
    // A whisper of white so the glass reads as a surface.
    CIImage *body = masked([[CIImage imageWithColor:col(1, 1, 1, 0.035)] imageByCroppingToRect:r], mask);
    // Light catches the top-left and bottom-right rims, as on Apple's glass.
    CIImage *lit = gradient(CGPointMake(CGRectGetMinX(r), CGRectGetMaxY(r)), CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)),
                            col(1, 1, 1, 0.9), col(1, 1, 1, 0.12), r);
    CIImage *back = gradient(CGPointMake(CGRectGetMaxX(r), CGRectGetMinY(r)), CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)),
                             col(1, 1, 1, 0.45), col(1, 1, 1, 0), r);
    CIImage *rimLight = masked([back imageByCompositingOverImage:lit], ring(r, radius, 1.0 * k));
    // A soft inner glow along the bezel gives the glass its thickness.
    double bezel = fmin(fmin(r.size.width, r.size.height) * 0.2, (5 + 30 * liquid) * k);
    CIImage *glow = masked([blurred(ring(r, radius, fmax(1.5 * k, bezel * 0.25)), bezel * 0.25)
                               imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
                                   @"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0.10 + 0.10 * liquid]}],
                           mask);
    CIImage *out = [soft_shadow(r, radius, 0.22, 10 * k, 3 * k, canvas) imageByCompositingOverImage:base];
    out = [lens imageByCompositingOverImage:out];
    out = [body imageByCompositingOverImage:out];
    out = [glow imageByCompositingOverImage:out];
    out = [rimLight imageByCompositingOverImage:out];
    return out;
}

static CIImage *frost(CIImage *base, MSAnnotation *a, CGRect r, double k, CGRect canvas) {
    double radius = corner(r, a.radius);
    CIImage *blur = [blurred([base imageByClampingToExtent], a.blur * k)
        imageByApplyingFilter:@"CIColorControls" withInputParameters:@{kCIInputSaturationKey: @1.6, kCIInputBrightnessKey: @0.04}];
    CIImage *tint = [[CIImage imageWithColor:col(1, 1, 1, a.tint)] imageByCroppingToRect:r];
    CIImage *panel = masked([[tint imageByCompositingOverImage:blur] imageByCroppingToRect:r], rounded(r, radius, col(1, 1, 1, 1)));
    CIImage *out = base;
    if (a.shadow > 0.01) out = [soft_shadow(r, radius, 0.5 * a.shadow, 16 * k, 6 * k, canvas) imageByCompositingOverImage:out];
    out = [panel imageByCompositingOverImage:out];
    if (a.rim > 0.01) out = [rim(r, radius, 1.0 * k, a.rim, 0.2 * a.rim) imageByCompositingOverImage:out];
    return out;
}

static CIImage *highlight(CIImage *base, MSAnnotation *a, CGRect r) {
    NSInteger i = MAX(0, MIN((NSInteger)(sizeof kMarkColors / sizeof kMarkColors[0]) - 1, a.color));
    // Fade toward white, which multiplies to "no change".
    double t = a.tint;
    CIImage *mark = rounded(r, corner(r, a.radius), col(1 - t * (1 - kMarkColors[i][0]), 1 - t * (1 - kMarkColors[i][1]),
                                                        1 - t * (1 - kMarkColors[i][2]), 1));
    return [mark imageByApplyingFilter:@"CIMultiplyBlendMode" withInputParameters:@{kCIInputBackgroundImageKey: base}];
}

CIImage *MSApplyAnnotations(CIImage *src, NSArray<MSAnnotation *> *annotations, double scale) {
    if (annotations.count == 0) return src;
    CGRect canvas = src.extent;
    double W = canvas.size.width, H = canvas.size.height;
    double k = fmax(scale, 1.0);
    CGRect (^px)(MSAnnotation *) = ^CGRect(MSAnnotation *a) {
        CGRect n = a.rect;
        return CGRectIntegral(CGRectMake(canvas.origin.x + n.origin.x * W, canvas.origin.y + (1 - n.origin.y - n.size.height) * H,
                                         n.size.width * W, n.size.height * H));
    };

    // Spotlights first: everything outside them dims. The strongest settings win.
    CIImage *holes = nil;
    double dim = 0, bg_blur = 0;
    for (MSAnnotation *a in annotations) {
        if (a.kind != MSAnnotateSpotlight) continue;
        CGRect r = px(a);
        CIImage *hole = blurred(rounded(r, corner(r, a.radius), col(1, 1, 1, 1)), a.feather * k);
        holes = holes ? [hole imageByCompositingOverImage:holes] : hole;
        dim = fmax(dim, a.dim);
        bg_blur = fmax(bg_blur, a.blur);
    }
    CIImage *out = src;
    if (holes) {
        double keep = 1.0 - dim;
        CIImage *dark = [src imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
            @"inputRVector": [CIVector vectorWithX:keep Y:0 Z:0 W:0],
            @"inputGVector": [CIVector vectorWithX:0 Y:keep Z:0 W:0],
            @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:keep * 1.04 W:0]}];
        dark = [blurred([dark imageByClampingToExtent], bg_blur * k) imageByCroppingToRect:canvas];
        out = [[src imageByApplyingFilter:@"CIBlendWithAlphaMask" withInputParameters:@{
            kCIInputBackgroundImageKey: dark, kCIInputMaskImageKey: [holes imageByCroppingToRect:canvas]}] imageByCroppingToRect:canvas];
        for (MSAnnotation *a in annotations) {
            if (a.kind != MSAnnotateSpotlight || a.rim < 0.01) continue;
            CGRect r = px(a);
            out = [rim(r, corner(r, a.radius), 1.2 * k, a.rim, 0.3 * a.rim) imageByCompositingOverImage:out];
        }
    }

    for (MSAnnotation *a in annotations) {
        CGRect r = px(a);
        if (r.size.width < 2 || r.size.height < 2) continue;
        switch (a.kind) {
            case MSAnnotateGlass: out = glass(out, a, r, k, canvas); break;
            case MSAnnotateFrost: out = frost(out, a, r, k, canvas); break;
            case MSAnnotateHighlight: out = highlight(out, a, r); break;
            case MSAnnotateSpotlight: break;
        }
    }
    return [out imageByCroppingToRect:canvas];
}
