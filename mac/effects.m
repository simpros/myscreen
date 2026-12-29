// Video-only effects layered on MSRender: motion blur, the keystroke overlay and the webcam bubble.
// (The cursor fade lives in MSRender's cursor block, since it needs the cursor on its own.)
#import "ms.h"

#import <CoreText/CoreText.h>
#import <objc/runtime.h>
#import <os/lock.h>

static CIColor *color(double r, double g, double b, double a) {
    static CGColorSpaceRef cs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    return [CIColor colorWithRed:r green:g blue:b alpha:a colorSpace:cs];
}

static double clamp01(double v) { return fmin(fmax(v, 0.0), 1.0); }
static double ease_out(double p) { p = clamp01(p); return 1.0 - pow(1.0 - p, 3.0); }
static double ease_in_out(double p) { p = clamp01(p); return p * p * (3.0 - 2.0 * p); }
/// Ease out with a small overshoot, for things that pop in.
static double ease_back(double p) {
    p = clamp01(p);
    const double c = 1.4;
    return 1.0 + (c + 1.0) * pow(p - 1.0, 3.0) + c * pow(p - 1.0, 2.0);
}

/// `img` at `alpha` opacity (premultiplied).
static CIImage *faded(CIImage *img, double alpha) {
    if (alpha >= 0.999) return img;
    return [img imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:alpha Y:0 Z:0 W:0], @"inputGVector": [CIVector vectorWithX:0 Y:alpha Z:0 W:0],
        @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:alpha W:0], @"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:alpha]}];
}

static CIImage *rounded_rect(CGRect r, double radius, CIColor *c) {
    CIFilter *f = [CIFilter filterWithName:@"CIRoundedRectangleGenerator"];
    [f setValue:[CIVector vectorWithCGRect:r] forKey:@"inputExtent"];
    [f setValue:@(fmax(radius, 0.5)) forKey:@"inputRadius"];
    [f setValue:c forKey:@"inputColor"];
    return f.outputImage;
}

static CIImage *rounded_stroke(CGRect r, double radius, double width, CIColor *c) {
    CIFilter *f = [CIFilter filterWithName:@"CIRoundedRectangleStrokeGenerator"];
    if (!f) return [CIImage emptyImage];
    [f setValue:[CIVector vectorWithCGRect:r] forKey:@"inputExtent"];
    [f setValue:@(fmax(radius, 0.5)) forKey:@"inputRadius"];
    [f setValue:@(width) forKey:@"inputWidth"];
    [f setValue:c forKey:@"inputColor"];
    return f.outputImage;
}

/// `img` where `mask` is opaque.
static CIImage *masked(CIImage *img, CIImage *mask) {
    return [img imageByApplyingFilter:@"CIBlendWithAlphaMask" withInputParameters:@{
        kCIInputBackgroundImageKey: [CIImage emptyImage], kCIInputMaskImageKey: mask}];
}

/// A soft shadow for a shape (its alpha), `blur` wide, dropped `drop` down.
static CIImage *soft_shadow(CIImage *shape, double blur, double drop, double alpha, CGRect canvas) {
    CIImage *dark = [shape imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0], @"inputGVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0],
        @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:0 W:0], @"inputAVector": [CIVector vectorWithX:0 Y:0 Z:0 W:alpha]}];
    return [[[dark imageByApplyingGaussianBlurWithSigma:blur] imageByApplyingTransform:CGAffineTransformMakeTranslation(0, -drop)]
            imageByCroppingToRect:canvas];
}

// ---- Motion blur ----

// Seconds of motion one frame's blur covers at full strength (a 180° shutter at 60 fps).
#define SHUTTER (0.5 / 60.0)

/// Blur the screen image along the camera's motion, in source pixels, before MSRender scales it.
/// Zooming streaks toward the view's center; panning smears along the pan.
static CIImage *motion_blur(CIImage *src, MSStyle *style, MSLayout L, const double *frame, const double *prev) {
    double motion = frame[7];
    if (motion <= 0.0 || style.motionBlur < 0.01) return src;
    CGRect ext = src.extent;
    double zoom = fmax(frame[2], 1.0);
    double k = L.w / (ext.size.width / zoom);  // output pixels per source pixel
    // How far the picture travels while the shutter is open, in output pixels, capped so it stays a hint.
    double travel = fmin(fmin(style.motionBlur, 1.0) * motion * SHUTTER * L.w, 0.015 * L.w);
    if (travel < 0.75) return src;

    // Split into zoom and pan by the step since the previous frame; without it, call it all zoom.
    double zoom_share = 1.0, pan_angle = 0.0;
    if (prev) {
        double dz = fabs(log(zoom) - log(fmax(prev[2], 1.0)));
        double dx = (frame[0] - prev[0]) * zoom, dy = (frame[1] - prev[1]) * zoom;  // viewport widths
        double dp = hypot(dx, dy);
        zoom_share = dz + dp > 1e-9 ? dz / (dz + dp) : 1.0;
        pan_angle = atan2(-dy * ext.size.height, dx * ext.size.width);  // Core Image is bottom-up
    }
    double zoom_travel = travel * zoom_share / k, pan_travel = travel * (1.0 - zoom_share) / k;  // source pixels
    // Clamp so the edges don't darken, but to a finite margin: blurs can't bound an infinite input.
    double margin = ceil(pan_travel + zoom_travel) + 4;
    CIImage *img = [[src imageByClampingToExtent] imageByCroppingToRect:CGRectInset(ext, -margin, -margin)];
    if (pan_travel > 0.5 / k) {
        img = [img imageByApplyingFilter:@"CIMotionBlur" withInputParameters:@{
            kCIInputRadiusKey: @(pan_travel * 0.5), kCIInputAngleKey: @(pan_angle)}];  // streaks ≈ 2 × radius
    }
    if (zoom_travel > 0.5 / k) {
        // CIZoomBlur streaks grow with distance d from the center, about 0.0215 × amount × d (measured):
        // make the streak at the view's side edge zoom_travel long.
        CGPoint c = CGPointMake(ext.origin.x + frame[0] * ext.size.width, ext.origin.y + (1.0 - frame[1]) * ext.size.height);
        double half = ext.size.width / zoom / 2.0;
        img = [img imageByApplyingFilter:@"CIZoomBlur" withInputParameters:@{
            kCIInputCenterKey: [CIVector vectorWithCGPoint:c], kCIInputAmountKey: @(zoom_travel / (0.0215 * half))}];
    }
    return [img imageByCroppingToRect:ext];
}

// ---- Keystroke overlay ----

// Timing (seconds): pop in, stay after the last key, fade out. Keys closer than CHAIN share one pill.
#define KEY_IN 0.15
#define KEY_HOLD 1.2
#define KEY_OUT 0.3
#define KEY_CHAIN (KEY_IN + KEY_HOLD)
#define KEY_REPEAT 1.0   // the same shortcut again within this counts up ("⌘Z ×3")
#define KEY_TYPING 1.5   // editing keys this soon after typing are part of the typing, not shown
#define KEY_SLOTS 3      // shortcuts visible at once

@interface MSKeyShow : NSObject
@property double t;
@property (copy) NSString *label;  // display text
@property NSInteger count;         // > 1: a repeat of the previous show, which it replaces
@end
@implementation MSKeyShow
@end

static BOOL has_command_modifier(NSString *s) {
    return [s rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"⌃⌥⌘"]].location != NSNotFound;
}

/// The key without its modifier glyphs.
static NSString *bare_key(NSString *label) {
    NSUInteger i = 0;
    while (i < label.length && [@"⌃⌥⇧⌘" rangeOfString:[label substringWithRange:NSMakeRange(i, 1)]].location != NSNotFound) i++;
    return [label substringFromIndex:i];
}

/// How a key reads on screen: glyphs for the keys Apple writes as glyphs.
static NSString *display_label(NSString *label) {
    NSString *key = bare_key(label), *mods = [label substringToIndex:label.length - key.length];
    NSDictionary *names = @{@"Return": @"↩", @"Tab": @"⇥", @"Esc": @"esc", @"Space": @"Space", @"Page Up": @"⇞",
                            @"Page Down": @"⇟", @"Home": @"↖", @"End": @"↘"};
    NSString *shown = names[key] ?: key;
    // A lone ↩ or ⇥ is too small to read: spell it with the word.
    if (mods.length == 0 && ([key isEqualToString:@"Return"] || [key isEqualToString:@"Tab"])) shown = [NSString stringWithFormat:@"%@ %@", key, shown];
    return [mods stringByAppendingString:shown];
}

/// The shortcuts worth showing, in time order: anything with ⌃⌥⌘, plus Return, Esc, Tab, function keys,
/// and editing keys (arrows, Space, ⌫) unless they're part of typing. Typed text and "•" (password
/// fields) never show.
static NSArray<MSKeyShow *> *key_shows(NSArray<NSArray *> *keys) {
    NSSet *editing = [NSSet setWithArray:@[@"Space", @"⌫", @"⌦", @"←", @"→", @"↑", @"↓", @"Home", @"End", @"Page Up", @"Page Down"]];
    NSSet *special = [NSSet setWithArray:@[@"Return", @"Tab", @"Esc"]];
    NSArray *sorted = [keys sortedArrayUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [a[0] compare:b[0]];
    }];
    NSMutableArray<MSKeyShow *> *out = [NSMutableArray array];
    double last_typed = -INFINITY;
    for (NSArray *k in sorted) {
        double t = [k[0] doubleValue];
        NSString *label = k[1];
        NSString *key = bare_key(label);
        BOOL show;
        if (has_command_modifier(label)) show = YES;
        else if ([special containsObject:key] || ([key hasPrefix:@"F"] && key.length > 1 && key.length <= 3)) show = YES;
        else if ([editing containsObject:key]) show = t - last_typed > KEY_TYPING;
        else show = NO;  // typed text, "•"
        if (!show) {
            if (![editing containsObject:key] || t - last_typed <= KEY_TYPING) last_typed = t;
            continue;
        }
        MSKeyShow *s = [MSKeyShow new];
        s.t = t; s.label = display_label(label); s.count = 1;
        MSKeyShow *prev = out.lastObject;
        if (prev && [prev.label isEqualToString:s.label] && t - prev.t < KEY_REPEAT) s.count = prev.count + 1;
        [out addObject:s];
    }
    return out;
}

static os_unfair_lock key_lock = OS_UNFAIR_LOCK_INIT;
static const void *kShowsKey = &kShowsKey;

/// key_shows for a recording, computed once per keys array.
static NSArray<MSKeyShow *> *shows_for(MSRecording *rec) {
    NSArray *keys = rec.keys;
    os_unfair_lock_lock(&key_lock);
    NSArray *cached = objc_getAssociatedObject(rec, kShowsKey);
    os_unfair_lock_unlock(&key_lock);
    if (cached && cached[0] == keys) return cached[1];
    NSArray *shows = key_shows(keys);
    os_unfair_lock_lock(&key_lock);
    objc_setAssociatedObject(rec, kShowsKey, @[keys, shows], OBJC_ASSOCIATION_RETAIN);
    os_unfair_lock_unlock(&key_lock);
    return shows;
}

/// White text in SF Pro, `size` pixels, as a CIImage with its origin at 0,0 (tight width, line height).
static CIImage *text_image(NSString *text, NSString *suffix, double size) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 128; });
    NSString *key = [NSString stringWithFormat:@"%@|%@|%.1f", text, suffix ?: @"", size];
    CIImage *hit = [cache objectForKey:key];
    if (hit) return hit;

    NSFont *font = [NSFont systemFontOfSize:size weight:NSFontWeightSemibold];
    NSMutableAttributedString *s = [[NSMutableAttributedString alloc] initWithString:text attributes:@{
        (id)kCTFontAttributeName: font, (id)kCTForegroundColorAttributeName: (id)[NSColor colorWithWhite:1 alpha:1].CGColor,
        (id)kCTKernAttributeName: @(size * 0.06)}];
    if (suffix.length) {
        NSFont *small = [NSFont monospacedDigitSystemFontOfSize:size * 0.78 weight:NSFontWeightMedium];
        [s appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:suffix] attributes:@{
            (id)kCTFontAttributeName: small, (id)kCTForegroundColorAttributeName: (id)[NSColor colorWithWhite:1 alpha:0.6].CGColor}]];
    }
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s);
    CGFloat ascent, descent, leading;
    double width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
    // Trailing kern adds space after the last glyph; trim it so the text centers.
    width -= size * 0.06 * (suffix.length ? 0 : 1);
    size_t pw = (size_t)ceil(width) + 2, ph = (size_t)ceil(ascent + descent) + 2;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, pw, ph, 8, 0, cs, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextSetShouldSmoothFonts(c, false);
    CGContextSetTextPosition(c, 1, 1 + descent);
    CTLineDraw(line, c);
    CFRelease(line);
    CGImageRef cg = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CIImage *img = [CIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    [cache setObject:img forKey:key];
    return img;
}

/// One shortcut in the pill: a run of shows of the same key (repeats count up).
typedef struct { NSInteger first, last; } Slot;

/// Draw the keystroke pill over `out` for `t` seconds into the recording.
static CIImage *draw_keys(CIImage *out, MSLayout L, NSArray<MSKeyShow *> *shows, double t) {
    // The last show at or before t.
    NSInteger lo = 0, hi = (NSInteger)shows.count;
    while (lo < hi) {
        NSInteger mid = (lo + hi) / 2;
        if (shows[(NSUInteger)mid].t <= t) lo = mid + 1; else hi = mid;
    }
    NSInteger idx = lo - 1;
    if (idx < 0) return out;
    double end = shows[(NSUInteger)idx].t + KEY_CHAIN;
    if (t > end + KEY_OUT) return out;
    // The chain: shows each arriving while the one before was still up.
    NSInteger first = idx;
    while (first > 0 && shows[(NSUInteger)first].t - shows[(NSUInteger)first - 1].t < KEY_CHAIN) first--;

    // Slots, newest last; repeats update the slot they repeat.
    Slot slots[KEY_SLOTS + 1];
    NSInteger n = 0;
    for (NSInteger i = idx; i >= first && n <= KEY_SLOTS; ) {
        Slot s = {i, i};
        while (s.first > first && shows[(NSUInteger)s.first].count > 1) s.first--;
        memmove(slots + 1, slots, sizeof(Slot) * (size_t)n);
        slots[0] = s;
        n++;
        i = s.first - 1;
    }

    CGRect content = CGRectMake(L.x, L.out_h - L.y - L.h, L.w, L.h);
    double font = fmax(10.0, 0.036 * fmin(content.size.height, content.size.width * 0.75));
    double height = font * 2.15, pad = font * 0.95, gap = font * 0.9;

    double appear = ease_out((t - shows[(NSUInteger)first].t) / KEY_IN);               // the pill itself
    double newest = ease_out((t - shows[(NSUInteger)slots[n - 1].first].t) / KEY_IN);  // the latest slot
    BOOL pushing = n > 1;                                                             // a slot joining the pill
    double leave = clamp01((t - end) / KEY_OUT);
    double opacity = ease_out(appear * 1.6) * (1.0 - ease_in_out(leave));
    if (opacity <= 0.002) return out;

    // Lay the slots out: the newest grows in, and the one beyond KEY_SLOTS shrinks away.
    CIImage *texts[KEY_SLOTS + 1];
    double widths[KEY_SLOTS + 1], grow[KEY_SLOTS + 1], alpha[KEY_SLOTS + 1];
    double total = 0;
    for (NSInteger i = 0; i < n; i++) {
        MSKeyShow *s = shows[(NSUInteger)slots[i].last];
        NSString *count = s.count > 1 ? [NSString stringWithFormat:@"×%ld", (long)s.count] : nil;
        texts[i] = text_image(s.label, count, font);
        widths[i] = texts[i].extent.size.width;
        BOOL newest_slot = i == n - 1, dropping = n > KEY_SLOTS && i == 0;
        grow[i] = newest_slot && pushing ? newest : dropping ? 1.0 - newest : 1.0;
        alpha[i] = newest_slot ? (pushing ? newest : 1.0) : 0.55 + 0.45 * (i == n - 2 ? 1.0 - newest : 0.0);
        if (dropping) alpha[i] *= 1.0 - newest;
        total += widths[i] * grow[i] + (i > 0 ? gap * fmin(grow[i], grow[i - 1]) : 0);
    }
    double width = total + 2 * pad;

    // Pop in from slightly below and smaller; ease back a touch on the way out.
    double scale = (0.86 + 0.14 * ease_back(appear)) * (1.0 - 0.04 * leave);
    double cx = CGRectGetMidX(content);
    double cy = content.origin.y + fmax(content.size.height * 0.07, font * 1.2) + height / 2 - (1.0 - appear) * height * 0.35;
    CGRect pill = CGRectMake(cx - width * scale / 2, cy - height * scale / 2, width * scale, height * scale);
    double radius = pill.size.height / 2;
    CGRect canvas = CGRectMake(0, 0, L.out_w, L.out_h);

    // Glass: the frame behind it, blurred and tinted dark, with a bright rim that fades down.
    CIImage *shape = rounded_rect(pill, radius, color(1, 1, 1, 1));
    CIImage *backdrop = [[[[out imageByClampingToExtent] imageByCroppingToRect:CGRectInset(pill, -font * 2, -font * 2)]
        imageByApplyingGaussianBlurWithSigma:font * 0.7]
        imageByApplyingFilter:@"CIColorControls" withInputParameters:@{kCIInputSaturationKey: @1.5, kCIInputBrightnessKey: @0.0}];
    CIImage *tint = [rounded_rect(pill, radius, color(0.05, 0.05, 0.07, 0.74)) imageByCompositingOverImage:masked(backdrop, shape)];
    CIFilter *sheen = [CIFilter filterWithName:@"CILinearGradient"];
    [sheen setValue:[CIVector vectorWithX:0 Y:CGRectGetMaxY(pill)] forKey:@"inputPoint0"];
    [sheen setValue:[CIVector vectorWithX:0 Y:CGRectGetMinY(pill)] forKey:@"inputPoint1"];
    [sheen setValue:color(1, 1, 1, 0.10) forKey:@"inputColor0"];
    [sheen setValue:color(1, 1, 1, 0.0) forKey:@"inputColor1"];
    CIImage *glass = [masked([sheen.outputImage imageByCroppingToRect:pill], shape) imageByCompositingOverImage:tint];
    double hair = fmax(1.0, font * 0.045);
    CIFilter *rim = [CIFilter filterWithName:@"CILinearGradient"];
    [rim setValue:[CIVector vectorWithX:0 Y:CGRectGetMaxY(pill)] forKey:@"inputPoint0"];
    [rim setValue:[CIVector vectorWithX:0 Y:CGRectGetMinY(pill)] forKey:@"inputPoint1"];
    [rim setValue:color(1, 1, 1, 0.42) forKey:@"inputColor0"];
    [rim setValue:color(1, 1, 1, 0.10) forKey:@"inputColor1"];
    glass = [masked([rim.outputImage imageByCroppingToRect:pill], rounded_stroke(CGRectInset(pill, hair / 2, hair / 2), radius - hair / 2, hair, color(1, 1, 1, 1)))
             imageByCompositingOverImage:glass];

    // The labels, centered, each placed at its animated slot.
    double x = cx - total * scale / 2;
    for (NSInteger i = 0; i < n; i++) {
        if (i > 0) x += gap * fmin(grow[i], grow[i - 1]) * scale;
        double w = widths[i] * grow[i] * scale;
        double ts = scale * (0.9 + 0.1 * grow[i]);
        // A repeat ("×2") gives its slot a little bump.
        if (i == n - 1 && slots[i].last != slots[i].first) {
            ts *= 1.0 + 0.1 * (1.0 - ease_out((t - shows[(NSUInteger)slots[i].last].t) / 0.25));
        }
        CIImage *txt = texts[i];
        // A slot that's growing in is revealed from its left edge, one shrinking away hides to its right,
        // so neither overlaps its neighbor.
        double tw = txt.extent.size.width * ts;
        double tx = grow[i] >= 0.999 ? x + w / 2 - tw / 2 : (i == 0 && n > KEY_SLOTS) ? x + w - tw : x;
        CGAffineTransform tr = CGAffineTransformMakeTranslation(tx, cy - txt.extent.size.height * ts / 2 - font * 0.02 * ts);
        tr = CGAffineTransformScale(tr, ts, ts);
        txt = [[txt imageByApplyingTransform:tr] imageByCroppingToRect:pill];
        if (grow[i] < 0.999) {
            // A soft wipe: the text fades out over a short feather at the slot's open edge.
            BOOL dropping = i == 0 && n > KEY_SLOTS;
            double feather = font * 0.8, edge = dropping ? x : x + w;
            CIFilter *wipe = [CIFilter filterWithName:@"CILinearGradient"];
            [wipe setValue:[CIVector vectorWithX:dropping ? edge + feather : edge - feather Y:0] forKey:@"inputPoint0"];
            [wipe setValue:[CIVector vectorWithX:edge Y:0] forKey:@"inputPoint1"];
            [wipe setValue:color(1, 1, 1, 1) forKey:@"inputColor0"];
            [wipe setValue:color(1, 1, 1, 0) forKey:@"inputColor1"];
            txt = masked(txt, [wipe.outputImage imageByCroppingToRect:pill]);
        }
        glass = [faded(txt, alpha[i] * grow[i] * grow[i]) imageByCompositingOverImage:glass];
        x += w;
    }

    CIImage *shadow = soft_shadow(shape, font * 0.6, font * 0.25, 0.28, canvas);
    CIImage *layer = [glass imageByCompositingOverImage:shadow];
    return [[faded(layer, opacity) imageByCompositingOverImage:out] imageByCroppingToRect:canvas];
}

// ---- Webcam bubble ----

static CIImage *draw_camera(CIImage *out, CIImage *camera, MSStyle *style, MSLayout L) {
    CGRect canvas = CGRectMake(0, 0, L.out_w, L.out_h);
    double d = round(fmin(fmax(style.cameraSize, 0.1), 0.35) * L.out_h);
    double margin = round(0.035 * fmin(L.out_w, L.out_h));
    BOOL left = style.cameraCorner == 1 || style.cameraCorner == 3;
    BOOL top = style.cameraCorner == 2 || style.cameraCorner == 3;
    // Inside the padding when there's a background; otherwise over the content's corner (it is the canvas).
    CGRect frame = CGRectMake(left ? margin : L.out_w - margin - d, top ? L.out_h - margin - d : margin, d, d);

    // Aspect-fill the camera into the square, mirrored like a selfie.
    CGRect ce = camera.extent;
    if (CGRectIsEmpty(ce) || CGRectIsInfinite(ce)) return out;
    double f = d / fmin(ce.size.width, ce.size.height);
    CGAffineTransform t = CGAffineTransformMakeTranslation(CGRectGetMidX(frame), CGRectGetMidY(frame));
    t = CGAffineTransformScale(t, -f, f);
    t = CGAffineTransformTranslate(t, -CGRectGetMidX(ce), -CGRectGetMidY(ce));
    CIImage *face = [[[camera imageByClampingToExtent] imageByApplyingTransform:t] imageByCroppingToRect:frame];

    CIImage *circle = rounded_rect(frame, d / 2, color(1, 1, 1, 1));
    CIImage *bubble = masked(face, circle);
    // A thin light rim, brighter on top, and a faint dark edge to separate it from light backgrounds.
    double hair = fmax(1.0, d * 0.008);
    CIFilter *rim = [CIFilter filterWithName:@"CILinearGradient"];
    [rim setValue:[CIVector vectorWithX:0 Y:CGRectGetMaxY(frame)] forKey:@"inputPoint0"];
    [rim setValue:[CIVector vectorWithX:0 Y:CGRectGetMinY(frame)] forKey:@"inputPoint1"];
    [rim setValue:color(1, 1, 1, 0.55) forKey:@"inputColor0"];
    [rim setValue:color(1, 1, 1, 0.18) forKey:@"inputColor1"];
    CIImage *ring = masked([rim.outputImage imageByCroppingToRect:frame],
                           rounded_stroke(CGRectInset(frame, hair / 2, hair / 2), d / 2 - hair / 2, hair, color(1, 1, 1, 1)));
    CIImage *edge = rounded_stroke(CGRectInset(frame, -hair / 2, -hair / 2), d / 2 + hair / 2, hair, color(0, 0, 0, 0.18));
    bubble = [ring imageByCompositingOverImage:[edge imageByCompositingOverImage:bubble]];

    CIImage *shadow = [soft_shadow(circle, d * 0.05, d * 0.025, 0.38, canvas)
                       imageByCompositingOverImage:soft_shadow(circle, d * 0.012, d * 0.006, 0.2, canvas)];
    return [[bubble imageByCompositingOverImage:[shadow imageByCompositingOverImage:out]] imageByCroppingToRect:canvas];
}

// ---- The video frame ----

CIImage *MSRenderVideoFrame(CIImage *src, MSStyle *style, MSLayout L, const double *frame, double pixel_scale,
                            MSFrameExtras *extras) {
    if (frame) src = motion_blur(src, style, L, frame, extras.previousFrame);
    CIImage *out = MSRender(src, style, L, frame, pixel_scale);
    if (style.showKeys && extras.recording.keys.count > 0) {
        out = draw_keys(out, L, shows_for(extras.recording), extras.sourceTime);
    }
    if (style.cameraBubble && extras.camera) out = draw_camera(out, extras.camera, style, L);
    return out;
}
