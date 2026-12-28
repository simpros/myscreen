// Screenshot effects: liquid glass lenses, frosted panels, spotlights and highlighter marks.
// Every look is a parameter on the annotation, so the inspector can tune each one.
#import "ms.h"

static NSArray<NSString *> *param_keys(void) {
    return @[@"magnify", @"blur", @"radius", @"tint", @"rim", @"shadow", @"dim", @"feather", @"color"];
}

static NSDictionary *factory_defaults(MSAnnotationKind kind) {
    switch (kind) {
        case MSAnnotateGlass:
            return @{@"magnify": @1.08, @"blur": @0.4, @"radius": @0.4, @"tint": @0.035, @"rim": @0.95, @"shadow": @0.6};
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

const MSParam *MSAnnotationParams(MSAnnotationKind kind) {
    static const MSParam glass[] = {
        {@"magnify", @"Magnification", 1.0, 1.6}, {@"blur", @"Blur", 0, 12}, {@"tint", @"Brightness", -0.2, 0.3},
        {@"radius", @"Roundness", 0, 1}, {@"rim", @"Edge light", 0, 1}, {@"shadow", @"Shadow", 0, 1}, {nil, nil, 0, 0}};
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

static CGAffineTransform scale_about(CGPoint c, double s) {
    return CGAffineTransformTranslate(CGAffineTransformScale(CGAffineTransformMakeTranslation(c.x, c.y), s, s), -c.x, -c.y);
}

// ---- Effects ----

static CIImage *glass(CIImage *base, MSAnnotation *a, CGRect r, double k, CGRect canvas) {
    double radius = corner(r, a.radius);
    CGPoint c = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    CIImage *src = [base imageByClampingToExtent];
    // The lens: what's underneath, magnified and brightened.
    CIImage *lens = blurred([src imageByApplyingTransform:scale_about(c, a.magnify)], a.blur * k);
    lens = [lens imageByApplyingFilter:@"CIColorControls" withInputParameters:@{
        kCIInputSaturationKey: @1.15, kCIInputBrightnessKey: @(a.tint), kCIInputContrastKey: @1.03}];
    lens = masked([lens imageByCroppingToRect:r], rounded(r, radius, col(1, 1, 1, 1)));
    // Edge refraction: a thin band along the edge, bent further outward.
    double bend = 1.0 + (a.magnify - 1.0) * 2.0 + 0.02;
    CIImage *edge = blurred([src imageByApplyingTransform:scale_about(c, bend)], (a.blur + 0.8) * k);
    edge = masked([edge imageByCroppingToRect:r], ring(r, radius, 5 * k));
    CIImage *mask = rounded(r, radius, col(1, 1, 1, 1));
    CIImage *sheen = masked(gradient(CGPointMake(0, CGRectGetMaxY(r)), CGPointMake(0, CGRectGetMaxY(r) - r.size.height * 0.5),
                                     col(1, 1, 1, 0.21 * a.rim), col(1, 1, 1, 0), r), mask);
    CIImage *shade = masked(gradient(CGPointMake(0, CGRectGetMinY(r)), CGPointMake(0, CGRectGetMinY(r) + 10 * k),
                                     col(0, 0, 0, 0.10), col(0, 0, 0, 0), r), mask);
    CIImage *out = base;
    if (a.shadow > 0.01) out = [soft_shadow(r, radius, 0.5 * a.shadow, 14 * k, 6 * k, canvas) imageByCompositingOverImage:out];
    out = [lens imageByCompositingOverImage:out];
    out = [edge imageByCompositingOverImage:out];
    out = [sheen imageByCompositingOverImage:out];
    out = [shade imageByCompositingOverImage:out];
    if (a.rim > 0.01) out = [rim(r, radius, 1.3 * k, a.rim, 0.19 * a.rim) imageByCompositingOverImage:out];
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
