// `MyScreen --selftest DIR`: push synthetic captures through the real render and export pipeline,
// with no screen-recording permission needed. Writes still.png, source.mov and export.mp4 to DIR.
#import "ms.h"

/// In the Swift layer: open Settings and an editor on `shot`, snapshot them into `dir`.
extern void MSUISelftestWindows(NSString *dir, CGImageRef shot) __attribute__((weak_import));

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

static BOOL write_movie(NSURL *url, size_t w, size_t h, double seconds) {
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
    }
    [in markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [wr finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return wr.status == AVAssetWriterStatusCompleted;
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
        for (int i = 0; i <= 8 * 60; i++) {
            double t = i / 60.0;
            double x = 0.3 + 0.4 * sin(t * 0.7), y = 0.4 + 0.25 * cos(t * 0.9);
            double e[4] = {t, x, y, 0};
            if (i == 90 || i == 150 || i == 330) e[3] = 1;  // clicks at 1.5s, 2.5s, 5.5s
            [ev appendBytes:e length:sizeof e];
            if (i >= 400 && i <= 440 && i % 8 == 0) {  // typing from 6.7s, caret creeping along a line
                double k[4] = {t, 0.6 + (i - 400) * 0.001, 0.3, 2};
                [ev appendBytes:k length:sizeof k];
            }
        }
        MSRecording *rec = [MSRecording new];
        rec.movieURL = movie;
        rec.events = ev;
        rec.pixelScale = 1.0;
        if (![rec saveSidecar:nil]) return 3;
        MSRecording *loaded = [MSRecording loadMovie:movie];
        if (loaded.events.length != ev.length) return 4;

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
        if (![with isEqualToData:frames]) return 7;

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
        return 0;
    }
}
