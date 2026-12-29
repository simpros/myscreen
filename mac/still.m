// Screenshot-only rendering: canvas backgrounds, the window frame, and redaction.
// Redaction happens on the pixels before anything else, so the export (and the blurred-capture
// background) never contain what was covered.
#import "ms.h"

static CIColor *srgb(double r, double g, double b, double a) {
    static CGColorSpaceRef cs;
    if (!cs) cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    return [CIColor colorWithRed:r green:g blue:b alpha:a colorSpace:cs];
}

/// `img` scaled to cover `r` (aspect fill), centered.
static CIImage *cover(CIImage *img, CGRect r) {
    CGRect e = img.extent;
    double k = fmax(r.size.width / e.size.width, r.size.height / e.size.height);
    CGAffineTransform t = CGAffineTransformMakeTranslation(-e.origin.x, -e.origin.y);
    t = CGAffineTransformConcat(t, CGAffineTransformMakeScale(k, k));
    t = CGAffineTransformConcat(t, CGAffineTransformMakeTranslation(
        r.origin.x + (r.size.width - e.size.width * k) / 2, r.origin.y + (r.size.height - e.size.height * k) / 2));
    return [img imageByApplyingTransform:t];
}

/// Blurred without dark edges.
static CIImage *soft(CIImage *img, double sigma, CGRect crop) {
    return [[[img imageByClampingToExtent] imageByApplyingGaussianBlurWithSigma:sigma] imageByCroppingToRect:crop];
}

static CIImage *gradient(MSBackground bg, CGRect canvas) {
    double w = canvas.size.width, h = canvas.size.height;
    CIFilter *lg = [CIFilter filterWithName:@"CILinearGradient"];
    [lg setValue:[CIVector vectorWithX:0 Y:h] forKey:@"inputPoint0"];
    [lg setValue:[CIVector vectorWithX:w Y:0] forKey:@"inputPoint1"];
    [lg setValue:srgb(bg.r0, bg.g0, bg.b0, 1) forKey:@"inputColor0"];
    [lg setValue:srgb(bg.r1, bg.g1, bg.b1, 1) forKey:@"inputColor1"];
    CIImage *out = [lg.outputImage imageByCroppingToRect:canvas];
    if (bg.mesh) {
        const double glows[2][5] = {{bg.r2, bg.g2, bg.b2, bg.x2, bg.y2}, {bg.r3, bg.g3, bg.b3, bg.x3, bg.y3}};
        for (int i = 0; i < 2; i++) {
            const double *c = glows[i];
            CIFilter *rg = [CIFilter filterWithName:@"CIRadialGradient"];
            [rg setValue:[CIVector vectorWithX:c[3] * w Y:(1 - c[4]) * h] forKey:@"inputCenter"];
            [rg setValue:@0 forKey:@"inputRadius0"];
            [rg setValue:@(0.85 * fmax(w, h)) forKey:@"inputRadius1"];
            [rg setValue:srgb(c[0], c[1], c[2], 0.95) forKey:@"inputColor0"];
            [rg setValue:srgb(c[0], c[1], c[2], 0) forKey:@"inputColor1"];
            out = [[rg.outputImage imageByCroppingToRect:canvas] imageByCompositingOverImage:out];
        }
    }
    // Gradients band in 8-bit; a touch of noise hides it.
    return [[out imageByApplyingFilter:@"CIDither" withInputParameters:@{@"inputIntensity": @0.035}] imageByCroppingToRect:canvas];
}

// ---- Desktop wallpaper ----

static NSLock *wallLock;
static NSURL *wallURL;
static CIImage *wallImage;

void MSRefreshWallpaper(void) {
    if (!wallLock) wallLock = [NSLock new];
    NSScreen *screen = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    NSURL *url = screen ? [NSWorkspace.sharedWorkspace desktopImageURLForScreen:screen] : nil;
    if (!url || [url isEqual:wallURL]) return;
    // A 2560 px thumbnail is plenty for a slightly blurred backdrop and keeps memory down.
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    CGImageRef cg = src ? CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @2560,
        (id)kCGImageSourceCreateThumbnailWithTransform: @YES}) : NULL;
    if (src) CFRelease(src);
    CIImage *img = cg ? [CIImage imageWithCGImage:cg] : nil;
    if (cg) CGImageRelease(cg);
    [wallLock lock];
    wallURL = url;
    wallImage = img;
    [wallLock unlock];
}

static CIImage *wallpaper(void) {
    if (!wallLock && NSThread.isMainThread) MSRefreshWallpaper();
    [wallLock lock];
    CIImage *img = wallImage;
    [wallLock unlock];
    return img;
}

BOOL MSHasWallpaper(void) { return wallpaper() != nil; }

CIImage *MSBackgroundImage(MSStyle *style, CGRect canvas, CIImage *capture) {
    double w = canvas.size.width, h = canvas.size.height, big = fmax(w, h);
    switch (style.backgroundKind) {
    case 1: {
        NSInteger c = style.backgroundRGB;
        return [[CIImage imageWithColor:srgb(((c >> 16) & 255) / 255.0, ((c >> 8) & 255) / 255.0, (c & 255) / 255.0, 1)]
                imageByCroppingToRect:canvas];
    }
    case 2: {
        CIImage *wall = wallpaper();
        if (!wall) break;
        return soft(cover(wall, canvas), 0.004 * big, canvas);
    }
    case 3: {
        if (!capture || CGRectIsInfinite(capture.extent)) break;
        // Blur small, then scale up: as smooth as a huge blur, at a fraction of the cost.
        const double f = 16;
        CGRect small = CGRectMake(0, 0, ceil(w / f), ceil(h / f));
        CIImage *b = soft(cover(capture, CGRectInset(small, -small.size.width * 0.08, -small.size.height * 0.08)), 0.04 * fmax(small.size.width, small.size.height), small);
        b = [b imageByApplyingFilter:@"CIColorControls" withInputParameters:@{
            kCIInputSaturationKey: @1.35, kCIInputBrightnessKey: @-0.04, kCIInputContrastKey: @0.95}];
        b = [[[b imageByClampingToExtent] imageByApplyingTransform:CGAffineTransformMakeScale(f, f)] imageByCroppingToRect:canvas];
        return [[b imageByApplyingFilter:@"CIDither" withInputParameters:@{@"inputIntensity": @0.035}] imageByCroppingToRect:canvas];
    }
    default:
        break;
    }
    return gradient(MSBackgroundAt(style.backgroundKind == 0 ? style.background : 0), canvas);
}

CGImageRef MSBackgroundSwatch(NSInteger kind, NSInteger preset, CGImageRef capture, double px) {
    MSStyle *s = [MSStyle new];
    s.backgroundKind = kind;
    s.background = preset;
    CGRect r = CGRectMake(0, 0, round(px), round(px));
    CIImage *img = MSBackgroundImage(s, r, capture ? [CIImage imageWithCGImage:capture] : nil);
    return [MSSharedContext() createCGImage:img fromRect:r];
}

// ---- Redaction ----

static CIImage *redact(CIImage *img, NSData *boxes, double scale) {
    CGRect ext = img.extent;
    double W = ext.size.width, H = ext.size.height;
    // Blocks big enough that no glyph survives, aligned to the image so preview and export agree.
    double block = fmax(10.0 * scale, 0.008 * fmax(W, H));
    CIImage *clamped = [img imageByClampingToExtent];
    CIImage *pix = nil, *blur = nil;
    const double *b = boxes.bytes;
    NSUInteger n = boxes.length / (MS_REDACT_STRIDE * sizeof(double));
    for (NSUInteger i = 0; i < n; i++, b += MS_REDACT_STRIDE) {
        CGRect r = CGRectIntegral(CGRectMake(ext.origin.x + b[0] * W, ext.origin.y + (1 - b[1] - b[3]) * H, b[2] * W, b[3] * H));
        r = CGRectIntersection(r, ext);
        if (CGRectIsEmpty(r)) continue;
        CIImage *layer;
        if (b[4] < 0.5) {
            // Average first, then block: calm colors instead of stray glyph pixels.
            if (!pix) pix = [[clamped imageByApplyingGaussianBlurWithSigma:block * 0.35] imageByApplyingFilter:@"CIPixellate"
                withInputParameters:@{kCIInputCenterKey: [CIVector vectorWithX:ext.origin.x Y:ext.origin.y + H], kCIInputScaleKey: @(block)}];
            layer = pix;
        } else {
            // Frosted: blocks destroy the detail, the blur hides the blocks.
            if (!blur) blur = [[clamped imageByApplyingFilter:@"CIPixellate" withInputParameters:@{
                kCIInputCenterKey: [CIVector vectorWithX:ext.origin.x Y:ext.origin.y + H], kCIInputScaleKey: @(block * 0.6)}]
                imageByApplyingGaussianBlurWithSigma:block * 0.7];
            layer = blur;
        }
        img = [[layer imageByCroppingToRect:r] imageByCompositingOverImage:img];
    }
    return [img imageByCroppingToRect:ext];
}

// ---- Window frame ----

/// A light or dark macOS title bar with traffic lights, `bar` pixels tall, stacked above the capture.
static CIImage *window_frame(CIImage *work, CGSize *size, double scale, double *bar_out) {
    double W = size->width, H = size->height;
    double bar = round(28.0 * scale);
    // Match the capture: a dark bar over dark content.
    CIImage *top = [work imageByCroppingToRect:CGRectMake(0, H - fmin(H, 40 * scale), W, fmin(H, 40 * scale))];
    CIImage *avg = [top imageByApplyingFilter:@"CIAreaAverage" withInputParameters:@{kCIInputExtentKey: [CIVector vectorWithCGRect:top.extent]}];
    uint8_t px[4] = {255, 255, 255, 255};
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [MSSharedContext() render:avg toBitmap:px rowBytes:4 bounds:CGRectMake(0, 0, 1, 1) format:kCIFormatRGBA8 colorSpace:cs];
    BOOL dark = (0.2126 * px[0] + 0.7152 * px[1] + 0.0722 * px[2]) / 255.0 < 0.42;

    size_t pw = (size_t)W, ph = (size_t)bar;
    CGContextRef c = CGBitmapContextCreate(NULL, pw, ph, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    double g = dark ? 0.17 : 0.955;
    CGContextSetRGBFillColor(c, g, g, g, 1);
    CGContextFillRect(c, CGRectMake(0, 0, W, bar));
    double line = dark ? 0.05 : 0.83;  // hairline between bar and content
    CGContextSetRGBFillColor(c, line, line, line, 1);
    CGContextFillRect(c, CGRectMake(0, 0, W, fmax(1, round(scale * 0.5))));
    const double lights[3][3] = {{1.00, 0.37, 0.34}, {1.00, 0.74, 0.18}, {0.16, 0.78, 0.25}};
    double d = 12 * scale, cy = bar / 2;
    for (int i = 0; i < 3; i++) {
        double cx = (14 + 6 + 20 * i) * scale;
        CGRect r = CGRectMake(cx - d / 2, cy - d / 2, d, d);
        CGContextSetRGBFillColor(c, lights[i][0], lights[i][1], lights[i][2], 1);
        CGContextFillEllipseInRect(c, r);
        CGContextSetRGBStrokeColor(c, 0, 0, 0, dark ? 0.25 : 0.12);
        CGContextSetLineWidth(c, 0.5 * scale);
        CGContextStrokeEllipseInRect(c, CGRectInset(r, 0.25 * scale, 0.25 * scale));
    }
    CGImageRef cg = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CIImage *barImg = [[CIImage imageWithCGImage:cg] imageByApplyingTransform:CGAffineTransformMakeTranslation(0, H)];
    CGImageRelease(cg);
    size->height = H + bar;
    *bar_out = bar;
    return [barImg imageByCompositingOverImage:work];
}

CGImageRef MSRenderStillMarked(CGImageRef image, double pixel_scale, MSStyle *style, double out_w, NSData *redactions,
                               MSLayout *layout) {
    CGSize size;
    double scale, bar = 0;
    CIImage *work = MSWorkImage(image, pixel_scale, &size, &scale);
    if (redactions.length) work = redact(work, redactions, scale);
    if (style.backgroundEnabled && style.windowFrame) work = window_frame(work, &size, scale, &bar);
    MSLayout L = MSComputeLayout(size, style, out_w);
    CIImage *out = MSRender(work, style, L, NULL, scale);
    if (layout) {
        double f = L.h / size.height;
        L.y += bar * f;
        L.h -= bar * f;
        *layout = L;
    }
    return [MSSharedContext() createCGImage:out fromRect:out.extent];
}
