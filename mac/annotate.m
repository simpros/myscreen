// Screenshot annotations: liquid glass lenses, frosted panels, spotlights and highlighter marks.
#import "ms.h"

@implementation MSAnnotation
+ (instancetype)annotation:(MSAnnotationKind)kind rect:(CGRect)rect {
    MSAnnotation *a = [MSAnnotation new];
    a.kind = kind;
    a.rect = rect;
    return a;
}
- (id)copyWithZone:(NSZone *)zone { return [MSAnnotation annotation:self.kind rect:self.rect]; }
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

static CIImage *soft_shadow(CGRect r, double radius, double alpha, double blur, double drop, CGRect canvas) {
    return [[[rounded(r, radius, col(0, 0, 0, alpha)) imageByApplyingGaussianBlurWithSigma:blur]
        imageByApplyingTransform:CGAffineTransformMakeTranslation(0, -drop)] imageByCroppingToRect:canvas];
}

/// A rim lit from the top left, the way glass catches light.
static CIImage *rim(CGRect r, double radius, double width, double bright, double dim) {
    CIImage *light = gradient(CGPointMake(CGRectGetMinX(r), CGRectGetMaxY(r)), CGPointMake(CGRectGetMaxX(r), CGRectGetMinY(r)),
                              col(1, 1, 1, bright), col(1, 1, 1, dim), r);
    return masked(light, ring(r, radius, width));
}

static double radius_for(CGRect r, double k) { return fmin(fmin(r.size.width, r.size.height) * 0.22, 22 * k); }

static CIImage *glass(CIImage *base, CIImage *source, CGRect r, double k, CGRect canvas) {
    double radius = radius_for(r, k);
    CGPoint c = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    // The lens: what's underneath, magnified a touch and brightened.
    CGAffineTransform mag = CGAffineTransformTranslate(CGAffineTransformScale(CGAffineTransformMakeTranslation(c.x, c.y), 1.08, 1.08), -c.x, -c.y);
    CIImage *lens = [[[source imageByClampingToExtent] imageByApplyingTransform:mag] imageByApplyingGaussianBlurWithSigma:0.4 * k];
    lens = [lens imageByApplyingFilter:@"CIColorControls" withInputParameters:@{
        kCIInputSaturationKey: @1.15, kCIInputBrightnessKey: @0.035, kCIInputContrastKey: @1.03}];
    lens = masked([lens imageByCroppingToRect:r], rounded(r, radius, col(1, 1, 1, 1)));
    // Edge refraction: a thin band along the edge, bent further outward.
    CGAffineTransform bend = CGAffineTransformTranslate(CGAffineTransformScale(CGAffineTransformMakeTranslation(c.x, c.y), 1.16, 1.16), -c.x, -c.y);
    CIImage *edge = [[[source imageByClampingToExtent] imageByApplyingTransform:bend] imageByApplyingGaussianBlurWithSigma:1.2 * k];
    edge = masked([edge imageByCroppingToRect:r], ring(r, radius, 5 * k));
    // A sheen across the top.
    CIImage *sheen = masked(gradient(CGPointMake(0, CGRectGetMaxY(r)), CGPointMake(0, CGRectGetMaxY(r) - r.size.height * 0.5),
                                     col(1, 1, 1, 0.20), col(1, 1, 1, 0), r),
                            rounded(r, radius, col(1, 1, 1, 1)));
    // A soft inner shade at the bottom edge gives it thickness.
    CIImage *shade = masked(gradient(CGPointMake(0, CGRectGetMinY(r)), CGPointMake(0, CGRectGetMinY(r) + 10 * k),
                                     col(0, 0, 0, 0.10), col(0, 0, 0, 0), r),
                            rounded(r, radius, col(1, 1, 1, 1)));
    CIImage *out = [soft_shadow(r, radius, 0.32, 14 * k, 6 * k, canvas) imageByCompositingOverImage:base];
    out = [lens imageByCompositingOverImage:out];
    out = [edge imageByCompositingOverImage:out];
    out = [sheen imageByCompositingOverImage:out];
    out = [shade imageByCompositingOverImage:out];
    out = [rim(r, radius, 1.3 * k, 0.95, 0.18) imageByCompositingOverImage:out];
    return out;
}

static CIImage *frost(CIImage *base, CIImage *source, CGRect r, double k, CGRect canvas) {
    double radius = radius_for(r, k);
    CIImage *blur = [[[source imageByClampingToExtent] imageByApplyingGaussianBlurWithSigma:24 * k]
        imageByApplyingFilter:@"CIColorControls" withInputParameters:@{kCIInputSaturationKey: @1.6, kCIInputBrightnessKey: @0.06}];
    CIImage *tint = [[CIImage imageWithColor:col(1, 1, 1, 0.22)] imageByCroppingToRect:r];
    CIImage *panel = masked([[tint imageByCompositingOverImage:blur] imageByCroppingToRect:r], rounded(r, radius, col(1, 1, 1, 1)));
    CIImage *out = [soft_shadow(r, radius, 0.22, 16 * k, 6 * k, canvas) imageByCompositingOverImage:base];
    out = [panel imageByCompositingOverImage:out];
    return [rim(r, radius, 1.0 * k, 0.7, 0.15) imageByCompositingOverImage:out];
}

static CIImage *highlight(CIImage *base, CGRect r, double k) {
    CIImage *mark = rounded(r, 4 * k, col(1.0, 0.86, 0.18, 1));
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

    // Spotlights first: everything outside them dims.
    CIImage *holes = nil;
    for (MSAnnotation *a in annotations) {
        if (a.kind != MSAnnotateSpotlight) continue;
        CGRect r = px(a);
        CIImage *hole = rounded(r, radius_for(r, k) * 0.6, col(1, 1, 1, 1));
        holes = holes ? [hole imageByCompositingOverImage:holes] : hole;
    }
    CIImage *out = src;
    if (holes) {
        CIImage *dim = [src imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
            @"inputRVector": [CIVector vectorWithX:0.38 Y:0 Z:0 W:0],
            @"inputGVector": [CIVector vectorWithX:0 Y:0.38 Z:0 W:0],
            @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:0.40 W:0]}];
        dim = [dim imageByApplyingGaussianBlurWithSigma:1.5 * k];
        CIImage *mask = [[holes imageByApplyingGaussianBlurWithSigma:1.2 * k] imageByCroppingToRect:canvas];
        out = [[src imageByApplyingFilter:@"CIBlendWithAlphaMask" withInputParameters:@{
            kCIInputBackgroundImageKey: [dim imageByCroppingToRect:canvas], kCIInputMaskImageKey: mask}] imageByCroppingToRect:canvas];
        for (MSAnnotation *a in annotations) {
            if (a.kind != MSAnnotateSpotlight) continue;
            CGRect r = px(a);
            out = [rim(r, radius_for(r, k) * 0.6, 1.2 * k, 0.75, 0.25) imageByCompositingOverImage:out];
        }
    }

    for (MSAnnotation *a in annotations) {
        CGRect r = px(a);
        if (r.size.width < 2 || r.size.height < 2) continue;
        switch (a.kind) {
            case MSAnnotateGlass: out = glass(out, out, r, k, canvas); break;
            case MSAnnotateFrost: out = frost(out, out, r, k, canvas); break;
            case MSAnnotateHighlight: out = highlight(out, r, k); break;
            case MSAnnotateSpotlight: break;
        }
    }
    return [out imageByCroppingToRect:canvas];
}
