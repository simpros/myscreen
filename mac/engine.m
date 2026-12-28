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

CGImageRef MSRenderStill(CGImageRef image, double pixel_scale, NSArray<MSAnnotation *> *annotations, MSStyle *style,
                         double out_w, BOOL skip_glass, MSLayout *layout) {
    CGSize size;
    double scale;
    CIImage *work = MSWorkImage(image, pixel_scale, &size, &scale);
    NSArray *anns = skip_glass ? [annotations filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:
        ^BOOL(MSAnnotation *a, NSDictionary *b) { (void)b; return a.kind != MSAnnotateGlass; }]] : annotations;
    MSLayout L = MSComputeLayout(size, style, out_w);
    if (layout) *layout = L;
    CIImage *out = MSRender(MSApplyAnnotations(work, anns, scale), style, L, NULL, scale);
    return [MSSharedContext() createCGImage:out fromRect:out.extent];
}

NSData *MSPNGData(CGImageRef image) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:image];
    return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

NSData *MSStyledPNG(CGImageRef image, double pixel_scale, MSStyle *style) {
    CGImageRef out = MSRenderStill(image, pixel_scale, @[], style, MSStillExportWidth(image, pixel_scale, style), NO, NULL);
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

AVAssetExportSession *MSExportMovie(MSRecording *rec, AVAsset *asset, AVAssetTrack *track, MSStyle *style, double width,
                                    NSURL *url, void (^done)(NSError *, BOOL)) {
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    AVAssetExportSession *ex = [[AVAssetExportSession alloc] initWithAsset:asset presetName:AVAssetExportPresetHighestQuality];
    ex.outputURL = url;
    ex.outputFileType = AVFileTypeMPEG4;
    ex.videoComposition = MSMakeComposition(asset, track, rec, style, width);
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
