// Still rendering and export: what the editor's Copy/Export and quick captures produce.
#import "ms.h"

CIImage *MSWorkImage(CGImageRef image, double pixel_scale, CGSize *size, double *work_scale) {
    double ps = pixel_scale > 0 ? pixel_scale : 1;
    double f = ps >= 2 ? 1 : 2.0 / ps;
    CIImage *img = [CIImage imageWithCGImage:image];
    CGSize s = CGSizeMake(CGImageGetWidth(image), CGImageGetHeight(image));
    if (f > 1.001) {
        img = [img imageByApplyingFilter:@"CILanczosScaleTransform" withInputParameters:@{
            kCIInputScaleKey: @(f), kCIInputAspectRatioKey: @1.0}];
        s = CGSizeMake(round(s.width * f), round(s.height * f));
        img = [img imageByCroppingToRect:CGRectMake(0, 0, s.width, s.height)];  // whole pixels
    }
    if (size) *size = s;
    if (work_scale) *work_scale = ps * f;
    return img;
}

double MSStillExportWidth(CGImageRef image, double pixel_scale, MSStyle *style) {
    CGSize s;
    MSWorkImage(image, pixel_scale, &s, NULL);
    double pad = style.backgroundEnabled ? style.padding : 0;
    return 2.0 * round(s.width * (1.0 + 2.0 * pad) / 2.0);
}

CGImageRef MSRenderStill(CGImageRef image, double pixel_scale, MSStyle *style, double out_w, MSLayout *layout) {
    return MSRenderStillMarked(image, pixel_scale, style, out_w, nil, layout);  // still.m
}

NSData *MSPNGData(CGImageRef image) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

NSData *MSStyledPNG(CGImageRef image, double pixel_scale, MSStyle *style) {
    CGImageRef out = MSRenderStill(image, pixel_scale, style, MSStillExportWidth(image, pixel_scale, style), NULL);
    NSData *png = out ? MSPNGData(out) : [NSData data];
    if (out) CGImageRelease(out);
    return png;
}

void MSOpenRecordingAsset(MSRecording *rec, void (^done)(AVURLAsset *, AVAssetTrack *, NSError *)) {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:rec.movieURL options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
        [asset loadValuesAsynchronouslyForKeys:@[@"duration"] completionHandler:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                AVAssetTrack *track = tracks.firstObject;
                done(track ? asset : nil, track, error);
            });
        }];
    }];
}

AVAssetExportSession *MSExportMovie(MSEditedMovie *movie, AVVideoComposition *vc, NSURL *url, void (^done)(NSError *, BOOL)) {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    AVAssetExportSession *ex = [[AVAssetExportSession alloc] initWithAsset:movie.composition presetName:AVAssetExportPresetHighestQuality];
    ex.outputURL = url;
    ex.outputFileType = AVFileTypeMPEG4;
    ex.videoComposition = vc;
    ex.audioMix = movie.audioMix;
    ex.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;
    // The time-pitch tail would run the sound a few AAC packets past the picture.
    ex.timeRange = CMTimeRangeMake(kCMTimeZero, movie.composition.duration);
    ex.shouldOptimizeForNetworkUse = YES;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [ex exportAsynchronouslyWithCompletionHandler:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            done(ex.status == AVAssetExportSessionStatusFailed ? ex.error : nil, ex.status == AVAssetExportSessionStatusCancelled);
        });
    }];
#pragma clang diagnostic pop
    return ex;
}

// ---- Animated GIF ----
//
// ImageIO quantizes every frame on its own and never writes partial frames, which makes screen
// recordings big and their colors flicker. So: one palette for the whole movie (median cut over a
// quick low-fps pass), a fixed ordered dither (static areas stay identical from frame to frame),
// and each frame only as the rectangle that changed, unchanged pixels transparent. Frames that
// don't change at all just lengthen the previous one.

#define GIF_TRANSPARENT 255

/// Read the composited frames of `comp` in `vc`; `each` gets BGRA pixel buffers and their times.
static BOOL read_frames(AVComposition *comp, AVVideoComposition *vc, NSProgress *progress, NSError **error,
                        void (^each)(CVPixelBufferRef pb, double t)) {
    AVAssetReader *r = [AVAssetReader assetReaderWithAsset:comp error:error];
    if (!r) return NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray *tracks = [comp tracksWithMediaType:AVMediaTypeVideo];
#pragma clang diagnostic pop
    AVAssetReaderVideoCompositionOutput *out = [AVAssetReaderVideoCompositionOutput
        assetReaderVideoCompositionOutputWithVideoTracks:tracks
                                           videoSettings:@{(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA)}];
    out.videoComposition = vc;
    out.alwaysCopiesSampleData = NO;
    [r addOutput:out];
    if (![r startReading]) { if (error) *error = r.error; return NO; }
    while (!progress.cancelled) {
        @autoreleasepool {
            CMSampleBufferRef sb = [out copyNextSampleBuffer];
            if (!sb) break;
            CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
            if (pb) each(pb, CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sb)));
            CFRelease(sb);
        }
    }
    if (progress.cancelled) { [r cancelReading]; return NO; }
    if (r.status == AVAssetReaderStatusFailed) { if (error) *error = r.error; return NO; }
    return YES;
}

typedef struct { uint64_t n, r, g, b; } Bin;  // a 5-bit-per-channel histogram cell with exact color sums
typedef struct { uint32_t *cells; size_t count; } Box;

static int bin_axis_value(const Bin *bins, uint32_t cell, int axis) {
    (void)bins;
    return axis == 0 ? (int)(cell >> 10) : axis == 1 ? (int)((cell >> 5) & 31) : (int)(cell & 31);
}

/// Median cut over the histogram: up to 255 colors, more of them where many pixels are.
static int median_cut(const Bin *bins, uint8_t palette[256][3]) {
    uint32_t *cells = malloc(32768 * sizeof(uint32_t));
    size_t nc = 0;
    for (uint32_t i = 0; i < 32768; i++) if (bins[i].n) cells[nc++] = i;
    if (nc == 0) { free(cells); palette[0][0] = palette[0][1] = palette[0][2] = 0; return 1; }
    Box boxes[255];
    int nb = 1;
    boxes[0] = (Box){cells, nc};
    while (nb < 255) {
        // Split the box with the most pixels times the widest spread.
        int best = -1, axis = 0;
        double score = 0;
        for (int b = 0; b < nb; b++) {
            if (boxes[b].count < 2) continue;
            int lo[3] = {31, 31, 31}, hi[3] = {0, 0, 0};
            uint64_t n = 0;
            for (size_t i = 0; i < boxes[b].count; i++) {
                uint32_t c = boxes[b].cells[i];
                n += bins[c].n;
                for (int a = 0; a < 3; a++) {
                    int v = bin_axis_value(bins, c, a);
                    lo[a] = v < lo[a] ? v : lo[a];
                    hi[a] = v > hi[a] ? v : hi[a];
                }
            }
            int ax = 0;
            for (int a = 1; a < 3; a++) if (hi[a] - lo[a] > hi[ax] - lo[ax]) ax = a;
            double s = sqrt((double)n) * (hi[ax] - lo[ax] + 1);
            if (hi[ax] > lo[ax] && s > score) { score = s; best = b; axis = ax; }
        }
        if (best < 0) break;
        Box *bx = &boxes[best];
        // Sort the box's cells along the axis (counting sort over 32 values), split at the pixel median.
        uint32_t *tmp = malloc(bx->count * sizeof(uint32_t));
        size_t start[33] = {0};
        uint64_t per[32] = {0}, total = 0;
        for (size_t i = 0; i < bx->count; i++) {
            int v = bin_axis_value(bins, bx->cells[i], axis);
            start[v + 1]++;
            per[v] += bins[bx->cells[i]].n;
            total += bins[bx->cells[i]].n;
        }
        for (int v = 0; v < 32; v++) start[v + 1] += start[v];
        size_t fill[32];
        memcpy(fill, start, sizeof fill);
        for (size_t i = 0; i < bx->count; i++) tmp[fill[bin_axis_value(bins, bx->cells[i], axis)]++] = bx->cells[i];
        memcpy(bx->cells, tmp, bx->count * sizeof(uint32_t));
        free(tmp);
        uint64_t acc = 0;
        int cut = 0;
        for (int v = 0; v < 32; v++) {
            acc += per[v];
            if (acc * 2 >= total) { cut = v; break; }
        }
        size_t split = start[cut + 1];
        if (split == 0 || split >= bx->count) split = start[cut] ? start[cut] : 1;
        if (split == 0 || split >= bx->count) split = bx->count / 2;
        boxes[nb++] = (Box){bx->cells + split, bx->count - split};
        bx->count = split;
    }
    for (int b = 0; b < nb; b++) {
        uint64_t n = 0, r = 0, g = 0, bl = 0;
        for (size_t i = 0; i < boxes[b].count; i++) {
            const Bin *x = &bins[boxes[b].cells[i]];
            n += x->n; r += x->r; g += x->g; bl += x->b;
        }
        n = n ? n : 1;
        palette[b][0] = (uint8_t)(r / n); palette[b][1] = (uint8_t)(g / n); palette[b][2] = (uint8_t)(bl / n);
    }
    free(cells);
    return nb;
}

// LZW in GIF's flavor: codes LSB-first, packed into sub-blocks of at most 255 bytes.
typedef struct { NSMutableData *out; uint8_t block[255]; int len; uint32_t acc; int bits; } Bits;
static void bits_flush(Bits *b) {
    if (!b->len) return;
    uint8_t n = (uint8_t)b->len;
    [b->out appendBytes:&n length:1];
    [b->out appendBytes:b->block length:b->len];
    b->len = 0;
}
static void bits_put(Bits *b, uint32_t code, int size) {
    b->acc |= code << b->bits;
    b->bits += size;
    while (b->bits >= 8) {
        b->block[b->len++] = (uint8_t)(b->acc & 0xff);
        b->acc >>= 8;
        b->bits -= 8;
        if (b->len == 255) bits_flush(b);
    }
}
static void lzw(NSMutableData *out, const uint8_t *px, size_t n, uint16_t *dict /* 4096*256 */) {
    const int min = 8;
    const uint32_t clear = 1u << min;
    uint8_t m = min;
    [out appendBytes:&m length:1];
    Bits b = {out, {0}, 0, 0, 0};
    int size = min + 1;
    uint32_t max = clear + 1;
    memset(dict, 0, 4096 * 256 * sizeof(uint16_t));
    bits_put(&b, clear, size);
    uint32_t cur = px[0];
    for (size_t i = 1; i < n; i++) {
        uint8_t c = px[i];
        uint16_t nx = dict[cur * 256 + c];
        if (nx) { cur = nx; continue; }
        bits_put(&b, cur, size);
        dict[cur * 256 + c] = (uint16_t)++max;
        if (max >= (1u << size)) size++;
        if (max == 4095) {
            bits_put(&b, clear, size);
            memset(dict, 0, 4096 * 256 * sizeof(uint16_t));
            size = min + 1;
            max = clear + 1;
        }
        cur = c;
    }
    bits_put(&b, cur, size);
    bits_put(&b, clear, size);
    bits_put(&b, clear + 1, min + 1);
    if (b.bits > 0) bits_put(&b, 0, 8 - b.bits);
    bits_flush(&b);
    uint8_t z = 0;
    [out appendBytes:&z length:1];
}

static void put16(NSMutableData *d, int v) { uint8_t b[2] = {(uint8_t)(v & 0xff), (uint8_t)(v >> 8)}; [d appendBytes:b length:2]; }

NSProgress *MSExportGIF(MSEditedMovie *movie, AVVideoComposition *vc, NSURL *url, void (^done)(NSError *, BOOL, NSInteger)) {
    double fps = 1.0 / CMTimeGetSeconds(vc.frameDuration);
    double duration = movie.duration;
    int64_t frames_expected = (int64_t)ceil(duration * fps);
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:frames_expected + frames_expected / 8 + 1];
    progress.cancellable = YES;
    AVComposition *comp = [movie.composition copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        __block NSInteger written = 0;
        BOOL ok = NO;
        int W = (int)vc.renderSize.width, H = (int)vc.renderSize.height;
        Bin *bins = calloc(32768, sizeof(Bin));
        uint8_t *prev = malloc((size_t)W * H), *idx = malloc((size_t)W * H), *sub = malloc((size_t)W * H);
        uint16_t *dict = malloc(4096 * 256 * sizeof(uint16_t));
        __block NSMutableData *gif = [NSMutableData data];
        @autoreleasepool {
            // Pass 1: the palette, from about two frames a second.
            AVMutableVideoComposition *pvc = [vc mutableCopy];
            pvc.frameDuration = CMTimeMake(1, 2);
            BOOL read = read_frames(comp, pvc, progress, &error, ^(CVPixelBufferRef pb, double t) {
                CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                const uint8_t *base = CVPixelBufferGetBaseAddress(pb);
                size_t row = CVPixelBufferGetBytesPerRow(pb);
                int w = (int)CVPixelBufferGetWidth(pb), h = (int)CVPixelBufferGetHeight(pb);
                for (int y = 0; y < h; y += 2) {
                    const uint8_t *p = base + (size_t)y * row;
                    for (int x = 0; x < w; x += 2) {
                        uint8_t B = p[x * 4], G = p[x * 4 + 1], R = p[x * 4 + 2];
                        Bin *c = &bins[(R >> 3) << 10 | (G >> 3) << 5 | (B >> 3)];
                        c->n++; c->r += R; c->g += G; c->b += B;
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                progress.completedUnitCount = MIN(progress.completedUnitCount + MAX(1, (int64_t)(fps / 2 / 8)), frames_expected / 8);
            });
            if (!read) goto finish;
            uint8_t palette[256][3] = {{0}};
            int ncolors = median_cut(bins, palette);
            // Nearest palette entry for every histogram cell.
            uint8_t *lut = malloc(32768);
            for (int c = 0; c < 32768; c++) {
                int r = ((c >> 10) << 3) + 4, g = (((c >> 5) & 31) << 3) + 4, b = ((c & 31) << 3) + 4;
                if (bins[c].n) { r = (int)(bins[c].r / bins[c].n); g = (int)(bins[c].g / bins[c].n); b = (int)(bins[c].b / bins[c].n); }
                int best = 0, bd = INT_MAX;
                for (int i = 0; i < ncolors; i++) {
                    int dr = r - palette[i][0], dg = g - palette[i][1], db = b - palette[i][2];
                    int d = 3 * dr * dr + 4 * dg * dg + 2 * db * db;
                    if (d < bd) { bd = d; best = i; }
                }
                lut[c] = (uint8_t)best;
            }

            // Header, the global palette, loop forever.
            [gif appendBytes:"GIF89a" length:6];
            put16(gif, W); put16(gif, H);
            uint8_t lsd[3] = {0xF7, 0, 0};
            [gif appendBytes:lsd length:3];
            [gif appendBytes:palette length:768];
            uint8_t loop[19] = {0x21, 0xFF, 0x0B, 'N', 'E', 'T', 'S', 'C', 'A', 'P', 'E', '2', '.', '0', 0x03, 0x01, 0x00, 0x00, 0x00};
            [gif appendBytes:loop length:19];

            // Pass 2: every frame, written one behind so its delay is known.
            static const int bayer[4][4] = {{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}};
            __block BOOL first = YES, pending = NO;
            __block CGRect pr = CGRectZero;
            __block double pt = 0;
            __block NSMutableData *pdata = nil;
            void (^emit)(double) = ^(double until) {
                int delay = (int)llround(until * 100) - (int)llround(pt * 100);
                uint8_t gce[8] = {0x21, 0xF9, 0x04, (1 << 2) | 1, (uint8_t)(MAX(delay, 2) & 0xff), (uint8_t)(MAX(delay, 2) >> 8), GIF_TRANSPARENT, 0};
                [gif appendBytes:gce length:8];
                uint8_t sep = 0x2C;
                [gif appendBytes:&sep length:1];
                put16(gif, (int)pr.origin.x); put16(gif, (int)pr.origin.y);
                put16(gif, (int)pr.size.width); put16(gif, (int)pr.size.height);
                uint8_t packed = 0;
                [gif appendBytes:&packed length:1];
                [gif appendData:pdata];
                written++;
            };
            read = read_frames(comp, vc, progress, &error, ^(CVPixelBufferRef pb, double t) {
                CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                const uint8_t *base = CVPixelBufferGetBaseAddress(pb);
                size_t row = CVPixelBufferGetBytesPerRow(pb);
                int w = MIN(W, (int)CVPixelBufferGetWidth(pb)), h = MIN(H, (int)CVPixelBufferGetHeight(pb));
                if (w < W || h < H) memset(idx, 0, (size_t)W * H);
                int x0 = W, y0 = H, x1 = -1, y1 = -1;
                for (int y = 0; y < h; y++) {
                    const uint8_t *p = base + (size_t)y * row;
                    uint8_t *o = idx + (size_t)y * W, *q = prev + (size_t)y * W;
                    for (int x = 0; x < w; x++) {
                        int d = bayer[y & 3][x & 3] - 8;  // -8..7, about half a histogram cell
                        int B = p[x * 4] + d / 2, G = p[x * 4 + 1] + d / 2, R = p[x * 4 + 2] + d / 2;
                        B = B < 0 ? 0 : B > 255 ? 255 : B; G = G < 0 ? 0 : G > 255 ? 255 : G; R = R < 0 ? 0 : R > 255 ? 255 : R;
                        uint8_t v = lut[(R >> 3) << 10 | (G >> 3) << 5 | (B >> 3)];
                        o[x] = v;
                        if (first || v != q[x]) {
                            if (x < x0) x0 = x;
                            if (x > x1) x1 = x;
                            if (y < y0) y0 = y;
                            if (y > y1) y1 = y;
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
                progress.completedUnitCount = MIN(progress.completedUnitCount + 1, progress.totalUnitCount - 1);
                if (x1 < 0) return;  // nothing changed: the previous frame just shows longer
                if (pending) emit(t);
                int rw = x1 - x0 + 1, rh = y1 - y0 + 1;
                for (int y = 0; y < rh; y++) {
                    uint8_t *o = idx + (size_t)(y0 + y) * W + x0, *q = prev + (size_t)(y0 + y) * W + x0, *s = sub + (size_t)y * rw;
                    for (int x = 0; x < rw; x++) {
                        s[x] = (!first && o[x] == q[x]) ? GIF_TRANSPARENT : o[x];
                        q[x] = o[x];
                    }
                }
                pdata = [NSMutableData data];
                lzw(pdata, sub, (size_t)rw * rh, dict);
                pr = CGRectMake(x0, y0, rw, rh);
                pt = first ? 0 : t;
                pending = YES;
                first = NO;
            });
            free(lut);
            if (!read) goto finish;
            if (pending) emit(duration);
            uint8_t trailer = 0x3B;
            [gif appendBytes:&trailer length:1];
            ok = [gif writeToURL:url options:NSDataWritingAtomic error:&error];
        }
    finish:
        free(bins); free(prev); free(idx); free(sub); free(dict);
        BOOL cancelled = progress.cancelled;
        if (!ok && !error && !cancelled)
            error = [NSError errorWithDomain:@"myscreen" code:4 userInfo:@{NSLocalizedDescriptionKey: @"Couldn't render the GIF"}];
        progress.completedUnitCount = progress.totalUnitCount;
        NSInteger n = written;
        dispatch_async(dispatch_get_main_queue(), ^{ done(ok ? nil : error, cancelled, n); });
    });
    return progress;
}
