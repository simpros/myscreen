// `MyScreen --selftest DIR`: push synthetic captures through the real render and export pipeline,
// with no screen-recording permission needed. Writes still.png, source.mov, export.mp4 and effects-*.png to DIR
// (MS_EFFECTS_ONLY=1: just the still and the effects).
#import "ms.h"

/// In the Swift layer: open Settings and an editor on `shot`, snapshot them into `dir`.
extern void MSUISelftestWindows(NSString *dir, CGImageRef shot) __attribute__((weak_import));
/// In the Swift layer: open the video editor on `movie` (edits from its sidecar), snapshot it into `dir`.
extern int32_t MSUISelftestVideoWindow(NSString *dir, NSURL *movie) __attribute__((weak_import));

static CGImageRef synthetic_frame(size_t w, size_t h, double t) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    // A fake app window: light background, a sidebar, a grid of cards, and a moving highlight.
    CGContextSetRGBFillColor(c, 0.97, 0.97, 0.98, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w, h));
    CGContextSetRGBFillColor(c, 0.90, 0.91, 0.93, 1);
    CGContextFillRect(c, CGRectMake(0, 0, w * 0.2, h));
    CGContextSetRGBFillColor(c, 0.85, 0.86, 0.89, 1);
    CGContextFillRect(c, CGRectMake(0, h - h * 0.07, w, h * 0.07));
    for (int r = 0; r < 3; r++) {
        for (int col = 0; col < 4; col++) {
            CGRect card = CGRectMake(w * 0.24 + col * w * 0.19, h * 0.1 + r * h * 0.27, w * 0.17, h * 0.22);
            CGContextSetRGBFillColor(c, 1, 1, 1, 1);
            CGContextFillRect(c, card);
            CGContextSetRGBFillColor(c, 0.29 + 0.1 * col, 0.4, 0.85 - 0.15 * r, 1);
            CGContextFillRect(c, CGRectMake(card.origin.x + 12, card.origin.y + 12, card.size.width * 0.5, 14));
            CGContextSetRGBFillColor(c, 0.2, 0.22, 0.26, 1);
            for (int l = 0; l < 5; l++) {
                CGContextFillRect(c, CGRectMake(card.origin.x + 12, card.origin.y + card.size.height - 24 - l * 16,
                                                card.size.width * (0.85 - 0.12 * (l % 3)), 5));
            }
        }
    }
    CGContextSetRGBFillColor(c, 0.95, 0.3, 0.4, 0.85);
    double x = w * (0.25 + 0.5 * fmod(t / 4.0, 1.0));
    CGContextFillEllipseInRect(c, CGRectMake(x, h * 0.5, 40, 40));
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}

/// Append a quiet 440 Hz tone up to `until` seconds (16-bit mono PCM; the writer encodes AAC).
static void append_tone(AVAssetWriterInput *in, int64_t *written, double until) {
    const int rate = 44100;
    static CMAudioFormatDescriptionRef fmt;
    if (!fmt) {
        AudioStreamBasicDescription d = {.mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
            .mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked, .mBytesPerPacket = 2,
            .mFramesPerPacket = 1, .mBytesPerFrame = 2, .mChannelsPerFrame = 1, .mBitsPerChannel = 16};
        CMAudioFormatDescriptionCreate(NULL, &d, 0, NULL, 0, NULL, NULL, &fmt);
    }
    int64_t end = (int64_t)(until * rate);
    while (*written < end) {
        int64_t n = MIN(end - *written, 4410);
        int16_t buf[4410];
        for (int64_t i = 0; i < n; i++) buf[i] = (int16_t)(3000 * sin(2 * M_PI * 440 * (double)(*written + i) / rate));
        CMBlockBufferRef bb = NULL;
        CMBlockBufferCreateWithMemoryBlock(NULL, NULL, (size_t)n * 2, NULL, NULL, 0, (size_t)n * 2, 0, &bb);
        CMBlockBufferReplaceDataBytes(buf, bb, 0, (size_t)n * 2);
        CMSampleBufferRef sb = NULL;
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, bb, fmt, (CMItemCount)n, CMTimeMake(*written, rate), NULL, &sb);
        while (!in.readyForMoreMediaData) [NSThread sleepForTimeInterval:0.002];
        [in appendSampleBuffer:sb];
        CFRelease(sb);
        CFRelease(bb);
        *written += n;
    }
}

static BOOL write_movie_audio(NSURL *url, size_t w, size_t h, double seconds, BOOL audio);
static BOOL write_movie(NSURL *url, size_t w, size_t h, double seconds) { return write_movie_audio(url, w, h, seconds, NO); }

static BOOL write_movie_audio(NSURL *url, size_t w, size_t h, double seconds, BOOL audio) {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    NSError *err = nil;
    AVAssetWriter *wr = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:&err];
    if (!wr) { NSLog(@"writer: %@", err); return NO; }
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey: AVVideoCodecTypeH264, AVVideoWidthKey: @(w), AVVideoHeightKey: @(h)}];
    AVAssetWriterInputPixelBufferAdaptor *ad = [AVAssetWriterInputPixelBufferAdaptor
        assetWriterInputPixelBufferAdaptorWithAssetWriterInput:in sourcePixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferWidthKey: @(w), (id)kCVPixelBufferHeightKey: @(h)}];
    [wr addInput:in];
    AVAssetWriterInput *ain = nil;
    int64_t samples = 0;
    if (audio) {
        ain = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:@{
            AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @44100, AVNumberOfChannelsKey: @1, AVEncoderBitRateKey: @64000}];
        [wr addInput:ain];
    }
    [wr startWriting];
    [wr startSessionAtSourceTime:kCMTimeZero];
    int frames = (int)(seconds * 30);
    for (int f = 0; f < frames; f++) {
        while (!in.readyForMoreMediaData) [NSThread sleepForTimeInterval:0.005];
        CVPixelBufferRef pb = NULL;
        CVPixelBufferPoolCreatePixelBuffer(NULL, ad.pixelBufferPool, &pb);
        CVPixelBufferLockBaseAddress(pb, 0);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb), w, h, 8, CVPixelBufferGetBytesPerRow(pb), cs,
                                               kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
        CGImageRef img = synthetic_frame(w, h, f / 30.0);
        CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
        CGImageRelease(img);
        CGContextRelease(c);
        CGColorSpaceRelease(cs);
        CVPixelBufferUnlockBaseAddress(pb, 0);
        [ad appendPixelBuffer:pb withPresentationTime:CMTimeMake(f, 30)];
        CVPixelBufferRelease(pb);
        if (ain) append_tone(ain, &samples, (f + 1) / 30.0);
    }
    [in markAsFinished];
    [ain markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [wr finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return wr.status == AVAssetWriterStatusCompleted;
}

/// A stand-in webcam frame: a soft-lit person-ish silhouette on a warm room background.
static CIImage *synthetic_camera(void) {
    size_t w = 1280, h = 720;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, kCGImageAlphaPremultipliedLast);
    CGFloat bg[] = {0.36, 0.30, 0.27, 1, 0.16, 0.14, 0.15, 1};
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, bg, NULL, 2);
    CGContextDrawLinearGradient(c, g, CGPointMake(0, h), CGPointMake(w, 0), 0);
    CGGradientRelease(g);
    CGContextSetRGBFillColor(c, 0.85, 0.55, 0.25, 0.5);  // a lamp, off to the left (mirrors to the right)
    CGContextFillEllipseInRect(c, CGRectMake(160, 420, 120, 120));
    CGContextSetRGBFillColor(c, 0.20, 0.32, 0.55, 1);    // shoulders
    CGContextFillEllipseInRect(c, CGRectMake(w / 2.0 - 330, -260, 660, 520));
    CGContextSetRGBFillColor(c, 0.93, 0.74, 0.62, 1);    // head
    CGContextFillEllipseInRect(c, CGRectMake(w / 2.0 - 130, 250, 260, 330));
    CGContextSetRGBFillColor(c, 0.25, 0.17, 0.12, 1);    // hair
    CGContextFillEllipseInRect(c, CGRectMake(w / 2.0 - 140, 450, 280, 160));
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    CGColorSpaceRelease(cs);
    CIImage *ci = [CIImage imageWithCGImage:img];
    CGImageRelease(img);
    return ci;
}

static BOOL write_png(CIImage *img, NSString *path) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    NSData *png = [MSSharedContext() PNGRepresentationOfImage:img format:kCIFormatRGBA8 colorSpace:cs options:@{}];
    CGColorSpaceRelease(cs);
    return [png writeToFile:path atomically:YES];
}

/// Video effects as stills (effects-*.png): cursor fade, motion blur, the keystroke pill, the webcam bubble.
static int effects_selftest(NSString *dir) {
    CGImageRef cg = synthetic_frame(2880, 1800, 1.0);
    CIImage *src = [CIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    MSStyle *bg = [MSStyle new];
    bg.backgroundEnabled = YES;
    MSStyle *plain = [MSStyle new];
    MSRecording *rec = [MSRecording new];
    rec.pixelScale = 2.0;
    rec.keys = @[@[@1.0, @"h"], @[@1.1, @"i"], @[@1.2, @"⌫"], @[@3.0, @"⇧⌘P"],
                 @[@10.0, @"⌘C"], @[@10.5, @"⌘V"], @[@11.0, @"⌘Z"], @[@11.3, @"⌘Z"], @[@11.55, @"⌘Z"],
                 @[@20.0, @"•"], @[@20.2, @"•"], @[@20.4, @"Return"]];
    struct { const char *name; MSStyle *style; double frame[8], prev[8]; BOOL has_prev; double t; BOOL camera; NSInteger corner; } cases[] = {
        {"cursor-fade", bg, {0.45, 0.45, 1.6, 0.42, 0.40, 0, 0.5, 0}, {0}, NO, 0, NO, 0},
        {"motion-zoom", bg, {0.45, 0.45, 1.5, 0.42, 0.40, 0, 1, 2.2}, {0.45, 0.45, 1.45}, YES, 0, NO, 0},
        {"motion-pan", plain, {0.55, 0.45, 2.0, 0.58, 0.40, 0, 1, 2.5}, {0.53, 0.45, 2.0}, YES, 0, NO, 0},
        {"keys", bg, {0.5, 0.5, 1, 0.6, 0.55, 0, 0, 0}, {0}, NO, 3.5, NO, 0},
        {"keys-in", bg, {0.5, 0.5, 1, 0.6, 0.55, 0, 0, 0}, {0}, NO, 3.06, NO, 0},
        {"keys-push", plain, {0.5, 0.5, 1, 0.6, 0.55, 0, 0, 0}, {0}, NO, 10.56, NO, 0},
        {"keys-stack", plain, {0.5, 0.5, 1, 0.6, 0.55, 0, 0, 0}, {0}, NO, 11.7, NO, 0},
        {"keys-return", plain, {0.5, 0.5, 1, 0.6, 0.55, 0, 0, 0}, {0}, NO, 20.8, NO, 0},
        {"camera", bg, {0.5, 0.5, 1, 0.6, 0.55, 0, 1, 0}, {0}, NO, 3.5, YES, 0},
        {"camera-plain", plain, {0.5, 0.5, 1, 0.6, 0.55, 0, 1, 0}, {0}, NO, 0, YES, 3},
    };
    CIImage *camera = synthetic_camera();
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        MSStyle *style = [cases[i].style copy];
        style.cameraCorner = cases[i].corner;
        MSLayout L = MSComputeLayout(CGSizeMake(2880, 1800), style, 1920);
        MSFrameExtras *x = [MSFrameExtras new];
        x.recording = rec;
        x.sourceTime = cases[i].t;
        x.camera = cases[i].camera ? camera : nil;
        x.previousFrame = cases[i].has_prev ? cases[i].prev : NULL;
        CIImage *out = MSRenderVideoFrame(src, style, L, cases[i].frame, 2.0, x);
        NSString *name = [NSString stringWithFormat:@"effects-%s.png", cases[i].name];
        if (!write_png(out, [dir stringByAppendingPathComponent:name])) return 10;
    }
    printf("effects: %zu stills\n", sizeof cases / sizeof cases[0]);
    return 0;
}

static BOOL near(double a, double b, double tol, const char *what) {
    if (fabs(a - b) <= tol) return YES;
    printf("timeline: %s is %.3f, expected %.3f\n", what, a, b);
    return NO;
}

static int timeline_selftest(NSString *dir, MSStyle *style) {
    // 10 s: moving and clicking for 2.5 s, still until 7 s, a click at 7.5 s, still to the end.
    NSURL *movie = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"timeline.mov"]];
    NSURL *camera = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"timeline.camera.mov"]];
    if (!write_movie_audio(movie, 1440, 900, 10.0, YES) || !write_movie(camera, 320, 240, 3.0)) return 20;
    NSMutableData *ev = [NSMutableData data];
    for (int i = 0; i <= 10 * 60; i++) {
        double t = i / 60.0, x = 0.6, y = 0.5;
        if (t < 2.5) { x = 0.3 + 0.12 * t; y = 0.3 + 0.08 * t; }
        else if (t >= 7.0 && t < 8.0) { x = 0.6 - 0.2 * (t - 7.0); y = 0.5 + 0.1 * (t - 7.0); }
        else if (t >= 8.0) { x = 0.4; y = 0.6; }
        double e[4] = {t, x, y, (i == 60 || i == 120 || i == 450) ? 1 : 0};
        [ev appendBytes:e length:sizeof e];
    }
    MSRecording *rec = [MSRecording new];
    rec.movieURL = movie;
    rec.events = ev;
    rec.pixelScale = 1.0;
    rec.cameraURL = camera;
    rec.cameraOffset = 0.25;
    // What the editor would have saved: trimmed ends, 5..6 s cut out, idle stretches at 4x.
    rec.edits = @{@"v": @1, @"trim": @[@0.3, @9.7], @"splits": @[@5.0, @6.0], @"removed": @[@[@5.0, @6.0]],
                  @"speedIdle": @YES, @"speedFactor": @4, @"idleOff": @[]};
    if (![rec saveSidecar:nil]) return 21;

    NSData *idle = MSIdleRanges(rec, 10.0, 1.5);
    const double *ir = idle.bytes;
    NSUInteger nidle = idle.length / (2 * sizeof(double));
    printf("timeline: %lu idle stretches:", (unsigned long)nidle);
    for (NSUInteger i = 0; i < nidle; i++) printf(" %.2f-%.2f", ir[i * 2], ir[i * 2 + 1]);
    printf("\n");

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:movie options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    AVURLAsset *camAsset = [AVURLAsset URLAssetWithURL:camera options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *video = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    NSArray *audio = [asset tracksWithMediaType:AVMediaTypeAudio];
    AVAssetTrack *cam = [camAsset tracksWithMediaType:AVMediaTypeVideo].firstObject;
#pragma clang diagnostic pop
    if (!video || audio.count != 1 || !cam) return 22;

    // Kept: 0.5-3.0 at 1x, 3.0-5.0 at 4x, (5-6 cut), 6.0-9.5 at 1x: 2.5 + 0.5 + 3.5 = 6.5 s.
    double sections[] = {0.5, 3.0, 1, 3.0, 5.0, 4, 6.0, 9.5, 1};
    NSError *err = nil;
    MSEditedMovie *m = MSMakeEditedMovie(rec, video, audio, cam, [NSData dataWithBytes:sections length:sizeof sections], &err);
    if (!m) { printf("timeline: %s\n", err.description.UTF8String); return 23; }
    BOOL ok = near(m.duration, 6.5, 0.02, "composition duration")
        && near([m sourceTimeAt:1.0], 1.5, 0.001, "source at 1.0")
        && near([m sourceTimeAt:2.75], 4.0, 0.002, "source at 2.75 (4x)")
        && near([m sourceTimeAt:3.5], 6.5, 0.002, "source at 3.5 (after the cut)")
        && near([m compositionTimeAt:7.0], 4.0, 0.002, "composition at 7.0")
        && near([m compositionTimeAt:5.5], 3.0, 0.002, "composition at 5.5 (cut, snaps)");
    if (!ok) return 24;

    NSData *frames = MSPlanFramesWith(rec, style, 10.0, nil);
    NSURL *mp4 = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"timeline.mp4"]];
    __block BOOL finished = NO;
    __block NSError *xerr = nil;
    AVVideoComposition *vc = [m videoCompositionWithFrames:frames style:style width:1280 renderWidth:0 fps:MS_FPS];
    MSExportMovie(m, vc, mp4, ^(NSError *e, BOOL cancelled) { xerr = e; finished = YES; });
    while (!finished) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if (xerr) { printf("timeline: mp4 export failed: %s\n", xerr.description.UTF8String); return 25; }
    AVURLAsset *out = [AVURLAsset URLAssetWithURL:mp4 options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *ov = [out tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVAssetTrack *oa = [out tracksWithMediaType:AVMediaTypeAudio].firstObject;
    printf("timeline: mp4 %.0fx%.0f, %.3fs, audio %.3fs\n", ov.naturalSize.width, ov.naturalSize.height,
           CMTimeGetSeconds(out.duration), oa ? CMTimeGetSeconds(oa.timeRange.duration) : -1.0);
    if (!oa || !near(CMTimeGetSeconds(ov.timeRange.duration), 6.5, 0.05, "mp4 video duration")
        || !near(CMTimeGetSeconds(oa.timeRange.duration), 6.5, 0.1, "mp4 audio duration")) return 26;
#pragma clang diagnostic pop
    // A frame in the sped-up part and one after the cut, to look at.
    AVAssetImageGenerator *gen = [AVAssetImageGenerator assetImageGeneratorWithAsset:out];
    gen.requestedTimeToleranceBefore = gen.requestedTimeToleranceAfter = kCMTimeZero;
    for (NSNumber *sec in @[@1.0, @2.75, @4.0]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        CGImageRef img = [gen copyCGImageAtTime:CMTimeMakeWithSeconds(sec.doubleValue, 600) actualTime:NULL error:nil];
#pragma clang diagnostic pop
        if (!img) continue;
        [MSPNGData(img) writeToFile:[dir stringByAppendingPathComponent:[NSString stringWithFormat:@"timeline-%.2fs.png", sec.doubleValue]] atomically:YES];
        CGImageRelease(img);
    }

    NSURL *gif = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"timeline.gif"]];
    finished = NO;
    __block NSInteger written = 0;
    NSDate *t0 = [NSDate date];
    AVVideoComposition *gvc = [m videoCompositionWithFrames:frames style:style width:640 renderWidth:0 fps:15];
    MSExportGIF(m, gvc, gif, ^(NSError *e, BOOL cancelled, NSInteger n) { xerr = e; written = n; finished = YES; });
    while (!finished) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    if (xerr) { printf("timeline: gif export failed: %s\n", xerr.description.UTF8String); return 27; }
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)gif, NULL);
    size_t count = src ? CGImageSourceGetCount(src) : 0;
    double total = 0;
    for (size_t i = 0; i < count; i++) {
        NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, i, NULL));
        total += [p[(id)kCGImagePropertyGIFDictionary][(id)kCGImagePropertyGIFUnclampedDelayTime] doubleValue];
    }
    CGImageRef first = src && count ? CGImageSourceCreateImageAtIndex(src, count / 2, NULL) : NULL;
    if (first) {
        [MSPNGData(first) writeToFile:[dir stringByAppendingPathComponent:@"timeline-gif-frame.png"] atomically:YES];
        printf("timeline: gif %zux%zu, ", CGImageGetWidth(first), CGImageGetHeight(first));
        CGImageRelease(first);
    }
    if (src) CFRelease(src);
    NSNumber *bytes = [gif resourceValuesForKeys:@[NSURLFileSizeKey] error:nil][NSURLFileSizeKey];
    printf("%zu frames (%ld written of %d), %.2fs, %.0f KB, %.1fs to make\n", count, (long)written, (int)ceil(6.5 * 15),
           total, bytes.doubleValue / 1024, -t0.timeIntervalSinceNow);
    if (count == 0 || (NSInteger)count != written || written > (NSInteger)ceil(6.5 * 15) || !near(total, 6.5, 0.1, "gif length")) return 28;

    // The editor itself, opened on this recording.
    return MSUISelftestVideoWindow ? MSUISelftestVideoWindow(dir, movie) : 0;
}

int32_t ms_dev_selftest_impl(const uint8_t *dir_bytes, size_t len) {
    @autoreleasepool {
        NSString *dir = [[NSString alloc] initWithBytes:dir_bytes length:len encoding:NSUTF8StringEncoding];
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        MSStyle *style = [MSStyle new];

        // 1. A still through the screenshot path.
        CGImageRef still = synthetic_frame(2880, 1800, 1.0);
        CIImage *src = [CIImage imageWithCGImage:still];
        MSLayout L = MSComputeLayout(CGSizeMake(2880, 1800), style, 2880 * 1.16);
        printf("still layout: %.0fx%.0f content %.0f,%.0f %.0fx%.0f\n", L.out_w, L.out_h, L.x, L.y, L.w, L.h);
        CIImage *out = MSRender(src, style, L, NULL, 2.0);
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        NSData *png = [MSSharedContext() PNGRepresentationOfImage:out format:kCIFormatRGBA8 colorSpace:cs options:@{}];
        CGColorSpaceRelease(cs);
        CGImageRelease(still);
        if (![png writeToFile:[dir stringByAppendingPathComponent:@"still.png"] atomically:YES]) return 1;
        if (getenv("MS_EFFECTS_ONLY")) return effects_selftest(dir);

        if (getenv("MS_WINDOW_TEST")) {
            __block BOOL finished = NO;
            __block int rc = 0;
            [NSApplication sharedApplication];
            MSTestWindowCapture(^(CGImageRef image, NSString *desc) {
                printf("window capture: %s\n", desc.UTF8String);
                if (image) [MSPNGData(image) writeToFile:[dir stringByAppendingPathComponent:@"window-capture.png"] atomically:YES];
                else rc = 9;
                finished = YES;
            });
            while (!finished) [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            return rc;
        }

        // 1b. The SwiftUI windows and a marked-up export.
        {
            CGImageRef shot = synthetic_frame(1440, 900, 1.0);
            if (MSUISelftestWindows) MSUISelftestWindows(dir, shot);
            CGImageRelease(shot);
        }

        // 2. A movie with a cursor track through the recording path.
        NSURL *movie = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"source.mov"]];
        if (!write_movie(movie, 1440, 900, 8.0)) return 2;
        NSMutableData *ev = [NSMutableData data];
        NSMutableArray *keys = [NSMutableArray array];
        NSArray *typed = @[@"⌘K", @"h", @"i", @"Space", @"⇧⌘P", @"Return"];
        for (int i = 0; i <= 8 * 60; i++) {
            double t = i / 60.0;
            double x = 0.3 + 0.4 * sin(t * 0.7), y = 0.4 + 0.25 * cos(t * 0.9);
            double e[4] = {t, x, y, 0};
            if (i == 90 || i == 150 || i == 330) e[3] = 1;  // clicks at 1.5s, 2.5s, 5.5s
            [ev appendBytes:e length:sizeof e];
            // Typing at 6.5s..7.3s: the first key with the caret unknown, the rest at a caret.
            int k = i - 390;
            if (k >= 0 && k % 10 == 0 && k / 10 < (int)typed.count) {
                double key[4] = {t, k ? 0.42 + 0.01 * k / 10 : x, k ? 0.3 : y, k ? 2 : 3};
                [ev appendBytes:key length:sizeof key];
                [keys addObject:@[@(t), typed[(NSUInteger)(k / 10)]]];
            }
        }
        // A stand-in webcam movie next to the recording, 0.25 s behind it.
        NSURL *camera = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"source.camera.mov"]];
        if (!write_movie(camera, 320, 240, 2.0)) return 2;
        MSRecording *rec = [MSRecording new];
        rec.movieURL = movie;
        rec.events = ev;
        rec.pixelScale = 1.0;
        rec.keys = keys;
        rec.cameraURL = camera;
        rec.cameraOffset = 0.25;
        rec.edits = @{@"trim": @[@0.5, @7.5], @"note": @"round-trip"};
        if (![rec saveSidecar:nil]) return 3;
        MSRecording *loaded = [MSRecording loadMovie:movie];
        if (loaded.events.length != ev.length) return 4;
        // Sidecar v2: keys, camera and edits come back as saved (times to 0.1 ms).
        BOOL keys_ok = loaded.keys.count == keys.count;
        for (NSUInteger i = 0; keys_ok && i < keys.count; i++) {
            keys_ok = fabs([loaded.keys[i][0] doubleValue] - [keys[i][0] doubleValue]) < 1e-4
                && [loaded.keys[i][1] isEqualToString:keys[i][1]];
        }
        if (!keys_ok || ![loaded.cameraURL.lastPathComponent isEqualToString:camera.lastPathComponent]
            || fabs(loaded.cameraOffset - 0.25) > 1e-9 || ![loaded.edits isEqualToDictionary:rec.edits]) {
            printf("sidecar v2 didn't round-trip: %s\n", loaded.keys.description.UTF8String);
            return 7;
        }
        // Version 1 files still load (no keys, camera or edits).
        {
            NSURL *v1 = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"v1.mov"]];
            NSData *json = [@"{\"version\":1,\"pixelScale\":2,\"events\":[0,0.5,0.5,0,0.1,0.6,0.5,1]}" dataUsingEncoding:NSUTF8StringEncoding];
            [json writeToURL:[NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"v1.myscreen.json"]] atomically:YES];
            MSRecording *old = [MSRecording loadMovie:v1];
            if (old.events.length != 8 * sizeof(double) || old.keys.count != 0 || old.cameraURL || old.edits || old.pixelScale != 2) {
                printf("sidecar v1 didn't load\n");
                return 8;
            }
        }
        printf("sidecar v2: %lu keys, camera %s at %+.2fs, edits round-trip\n", (unsigned long)loaded.keys.count,
               loaded.cameraURL.lastPathComponent.UTF8String, loaded.cameraOffset);

        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:movie options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        if (!track) return 5;
        NSData *frames = MSPlanFrames(loaded, style, CMTimeGetSeconds(asset.duration));
        const double *f = frames.bytes;
        NSUInteger n = frames.length / (MS_FRAME_STRIDE * sizeof(double));
        double max_zoom = 1;
        for (NSUInteger i = 0; i < n; i++) max_zoom = fmax(max_zoom, f[i * MS_FRAME_STRIDE + 2]);
        printf("plan: %lu frames, max zoom %.2f\n", (unsigned long)n, max_zoom);
        NSData *segs = MSAutoSegments(loaded, style, CMTimeGetSeconds(asset.duration));
        NSData *with = MSPlanFramesWith(loaded, style, CMTimeGetSeconds(asset.duration), segs);
        NSData *idle = MSIdleRanges(loaded, CMTimeGetSeconds(asset.duration), 1.0);
        printf("segments: %lu, idle ranges: %lu\n", (unsigned long)(segs.length / (MS_SEGMENT_STRIDE * sizeof(double))),
               (unsigned long)(idle.length / (2 * sizeof(double))));
        if (![with isEqualToData:frames]) return 9;

        NSURL *mp4 = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"export.mp4"]];
        [NSFileManager.defaultManager removeItemAtURL:mp4 error:nil];
        AVAssetExportSession *ex = [[AVAssetExportSession alloc] initWithAsset:asset presetName:AVAssetExportPresetHighestQuality];
        ex.outputURL = mp4;
        ex.outputFileType = AVFileTypeMPEG4;
        ex.videoComposition = MSMakeComposition(asset, track, loaded, style, 1920);
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [ex exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (ex.status != AVAssetExportSessionStatusCompleted) {
            printf("export failed: %s\n", ex.error.description.UTF8String);
            return 6;
        }
        AVURLAsset *result = [AVURLAsset assetWithURL:mp4];
        AVAssetTrack *rt = [result tracksWithMediaType:AVMediaTypeVideo].firstObject;
#pragma clang diagnostic pop
        printf("export: %.0fx%.0f, %.2fs\n", rt.naturalSize.width, rt.naturalSize.height, CMTimeGetSeconds(result.duration));

        // 3. Frames from the export, to eyeball the zoom.
        AVAssetImageGenerator *gen = [AVAssetImageGenerator assetImageGeneratorWithAsset:result];
        gen.requestedTimeToleranceBefore = kCMTimeZero;
        gen.requestedTimeToleranceAfter = kCMTimeZero;
        for (NSNumber *sec in @[@0.5, @2.0, @4.0]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            CGImageRef img = [gen copyCGImageAtTime:CMTimeMakeWithSeconds(sec.doubleValue, 600) actualTime:NULL error:nil];
#pragma clang diagnostic pop
            if (!img) continue;
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
            NSString *name = [NSString stringWithFormat:@"frame-%.1fs.png", sec.doubleValue];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                writeToFile:[dir stringByAppendingPathComponent:name] atomically:YES];
            CGImageRelease(img);
        }
        int rc = effects_selftest(dir);
        if (rc) return rc;

        // 4. The video editor's timeline: a cut, a sped-up stretch, the webcam, audio; MP4 and GIF.
        return timeline_selftest(dir, style);
    }
}
