// Reads an edit that was made for Bloodshot (`bloodshot project`) and says what it is in Bloodline's words: seconds
// instead of frames, places from the middle instead of rectangles. `app/import.blood` makes a project of the answer.
// Whatever Bloodline has nothing for goes into `notes`, so that nobody has to find out by looking.
// It only reads. Nothing in the edit is run, and media that are programs are refused.
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <sys/stat.h>

typedef NSDictionary<NSString *, id> Obj;
static Obj *obj(id x) { return [x isKindOfClass:NSDictionary.class] ? x : nil; }
static NSArray *arr(id x) { return [x isKindOfClass:NSArray.class] ? x : nil; }
static NSString *str(id x) { return [x isKindOfClass:NSString.class] ? x : nil; }
static bool numeric(id x) { return [x isKindOfClass:NSNumber.class] && isfinite([x doubleValue]); }
static double num(id x, double usual) { return numeric(x) ? [x doubleValue] : usual; }
static bool yes(id x, bool usual) { return [x isKindOfClass:NSNumber.class] ? [x boolValue] : usual; }
/// 1.5, "1.5" or "209/250". NAN if it's none of them.
static double ratio(id x) {
    if (numeric(x)) return [x doubleValue];
    NSArray<NSString *> *two = [str(x) componentsSeparatedByString:@"/"];
    if (two.count < 1 || two.count > 2) return NAN;
    double v[2] = {1, 1};
    for (NSUInteger i = 0; i < two.count; i++) {
        NSScanner *s = [NSScanner scannerWithString:two[i]]; s.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        if (![s scanDouble:&v[i]] || !s.atEnd) return NAN;
    }
    return v[1] != 0 ? v[0] / v[1] : NAN;
}

/// How large a video or a picture is, the way up it's meant to be seen. Nothing for sound.
static CGSize size_of(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:url options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *t = [a tracksWithMediaType:AVMediaTypeVideo].firstObject;
#pragma clang diagnostic pop
    if (t) { CGRect r = CGRectApplyAffineTransform((CGRect){.size = t.naturalSize}, t.preferredTransform); return CGSizeMake(fabs(r.size.width), fabs(r.size.height)); }
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL); if (!s) return CGSizeZero;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(s, 0, NULL)); CFRelease(s);
    double w = [p[(id)kCGImagePropertyPixelWidth] doubleValue], h = [p[(id)kCGImagePropertyPixelHeight] doubleValue];
    return [p[(id)kCGImagePropertyOrientation] intValue] >= 5 ? CGSizeMake(h, w) : CGSizeMake(w, h);
}

/// Does its sound have only one channel?
static bool mono(NSString *path) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *t = [[AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil] tracksWithMediaType:AVMediaTypeAudio].firstObject;
#pragma clang diagnostic pop
    CMFormatDescriptionRef f = (__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject;
    const AudioStreamBasicDescription *d = f ? CMAudioFormatDescriptionGetStreamBasicDescription(f) : NULL;
    return d && d->mChannelsPerFrame == 1;
}

/// A value that may have keys. If it doesn't change, that's all there is to it: `*v` has it.
static int steady(id x, double usual, double *v) {
    NSArray *keys = arr(x);
    if (!keys.count) { *v = num(x, usual); return true; }
    *v = num(obj(keys.lastObject)[@"value"], usual);
    for (id k in keys) if (num(obj(k)[@"value"], usual) != *v) return false;
    return true;
}

/// How far along it is at `u` of the way from this key to the next.
static double eased(Obj *key, double u) {
    NSString *ease = str(key[@"ease"]) ?: @"linear"; NSArray *b = arr(key[@"bezier"]);
    if ([ease isEqual:@"hold"]) return 0;
    if ([ease isEqual:@"smooth"]) return u * u * (3 - 2 * u);
    if (![ease isEqual:@"bezier"] || b.count != 4) return u;
    double x1 = num(b[0], 0), y1 = num(b[1], 0), x2 = num(b[2], 1), y2 = num(b[3], 1), lo = 0, hi = 1, t = u;
    for (int i = 0; i < 50; i++) { t = (lo + hi) / 2; double r = 1 - t, x = 3 * r * r * t * x1 + 3 * r * t * t * x2 + t * t * t; if (x < u) lo = t; else hi = t; }
    double r = 1 - t; return 3 * r * r * t * y1 + 3 * r * t * t * y2 + t * t * t;
}

static NSString *plan(NSString *path, NSMutableDictionary *out) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return [NSString stringWithFormat:@"%@ can't be read.", path];
    Obj *doc = obj([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
    NSArray *size = arr(doc[@"size"]), *clips = arr(doc[@"clips"]); Obj *media = obj(doc[@"media"]);
    if (num(doc[@"version"], 0) != 1 || size.count != 2 || !clips || !media || !doc[@"rate"])
        return [NSString stringWithFormat:@"%@ isn't an edit that Bloodline can read. It takes the edit files of `bloodshot project`, with version, rate, size, media and clips.", path.lastPathComponent];
    double fps = ratio(doc[@"rate"]), W = num(size[0], 0), H = num(size[1], 0);
    if (!(fps == 24 || fps == 25 || fps == 30 || fps == 50 || fps == 60)) return [NSString stringWithFormat:@"The edit has %@ frames a second. Bloodline has 24, 25, 30, 50 and 60.", doc[@"rate"]];
    if (!(W >= 16 && W <= 7680 && H >= 16 && H <= 7680)) return @"The edit's size has to be from 16 to 7680.";

    NSString *base = path.stringByDeletingLastPathComponent;
    NSMutableArray<NSString *> *notes = [NSMutableArray array]; NSMutableArray<NSDictionary *> *all = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSValue *> *sizes = [NSMutableDictionary dictionary];
    NSMutableSet<NSNumber *> *pictures = [NSMutableSet set], *sounds = [NSMutableSet set];
    void (^note)(NSString *, NSString *) = ^(NSString *who, NSString *what) { [notes addObject:[NSString stringWithFormat:@"%@: %@", who, what]]; };

    if (obj(doc[@"markers"]).count) {
        NSMutableArray *m = [NSMutableArray array];
        for (NSString *k in [obj(doc[@"markers"]).allKeys sortedArrayUsingSelector:@selector(compare:)])
            [m addObject:numeric(obj(doc[@"markers"])[k]) ? [NSString stringWithFormat:@"%@ at %.4g s", k, num(obj(doc[@"markers"])[k], 0) / fps] : k];
        note(@"markers", [NSString stringWithFormat:@"Bloodline has none. The edit has %@", [m componentsJoinedByString:@", "]]);
    }
    if (num(doc[@"shutter_deg"], 0) > 0) note(@"whole video", @"motion blur is left out");
    if ([doc[@"groups"] respondsToSelector:@selector(count)] && [doc[@"groups"] count]) note(@"whole video", @"groups are left out, with what they do to their clips");
    if (doc[@"optical_glow"]) note(@"whole video", @"the optical glow is left out");

    for (id each in clips) {
        Obj *c = obj(each); NSString *id_ = str(c[@"id"]), *src = str(c[@"src"]);
        if (!id_.length || !src.length || !numeric(c[@"at"]) || !numeric(c[@"in"]) || !numeric(c[@"duration"]) || !numeric(c[@"track"])) return [NSString stringWithFormat:@"A clip in the edit is incomplete: %@.", id_ ?: @"it has no name"];
        NSString *file = str(media[src]);
        if (!file) { note(id_, media[src] ? @"the whole clip is left out: it's drawn by Bloodshot (text, a shape or another edit), and not a file" : @"the whole clip is left out: the edit doesn't say what it shows"); continue; }
        file = [(file.isAbsolutePath ? file : [base stringByAppendingPathComponent:file]) stringByResolvingSymlinksInPath];
        BOOL folder = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:file isDirectory:&folder] || folder) return [NSString stringWithFormat:@"%@ needs %@, which isn't there.", id_, file];
        double speed = c[@"speed"] ? ratio(c[@"speed"]) : 1;
        if (!(speed >= 0.1 && speed <= 10)) { note(id_, [NSString stringWithFormat:@"the whole clip is left out: its speed is %@, and Bloodline goes from 0.1 to 10", c[@"speed"]]); continue; }
        if (!sizes[file]) sizes[file] = [NSValue valueWithSize:size_of(file)];
        CGSize s = sizes[file].sizeValue; bool seen = s.width > 0 && s.height > 0;

        for (NSString *k in @[@"ramp", @"pin", @"parent", @"matte", @"effects", @"curve_handles"]) {
            id v = c[k]; if (!v || v == NSNull.null || ([v respondsToSelector:@selector(count)] && ![v count])) continue;
            note(id_, [NSString stringWithFormat:@"its %@ %@ left out", [k isEqual:@"curve_handles"] ? @"curve handles" : k, [k isEqual:@"effects"] || [k isEqual:@"curve_handles"] ? @"are" : @"is"]);
        }
        if (str(c[@"blend"]) && ![c[@"blend"] isEqual:@"normal"]) note(id_, [NSString stringWithFormat:@"it isn't blended (%@)", c[@"blend"]]);
        if ([c[@"clock"] isEqual:@"pictures"]) note(id_, @"it counts pictures of its file, and here its times are seconds");
        if (num(c[@"audio_offset_samples"], 0) != 0) note(id_, @"its sound isn't shifted against its picture");

        NSMutableDictionary *q = [@{@"id": id_, @"track": c[@"track"], @"file": file, @"speed": @(speed), @"start": @(num(c[@"at"], 0) / fps), @"length": @(num(c[@"duration"], 0) / fps), @"from": @(num(c[@"in"], 0) / fps),
            @"fade_in": @(num(c[@"fade_in"], 0) / fps), @"fade_out": @(num(c[@"fade_out"], 0) / fps), @"muted": yes(c[@"audio"], true) ? @NO : @YES} mutableCopy];
        double gain = num(c[@"gain_db"], 0);
        // Bloodshot spreads one channel over two and keeps its power. Here both get all of it, which is 3 dB more.
        if (yes(c[@"audio"], true) && mono(file)) gain -= 10 * log10(2);
        double can = fmin(fmax(gain, -60), 24);
        if (gain != can) note(id_, [NSString stringWithFormat:@"its volume is %.1f dB, and Bloodline goes from -60 to 24", gain]);
        q[@"volume"] = @(can);
        [seen ? pictures : sounds addObject:c[@"track"]];
        if (!seen) { [all addObject:q]; continue; }

        // Where its picture lies. Bloodline fits footage into the whole video and moves it from there.
        NSArray *r = arr(c[@"rect"]); double x = 0, y = 0, w = W, h = H;
        if (r.count == 4) { x = num(r[0], 0); y = num(r[1], 0); w = num(r[2], W); h = num(r[3], H); }
        NSString *fit = str(c[@"fit"]) ?: @"contain"; double across = w / s.width, down = h / s.height;
        double by = [fit isEqual:@"cover"] ? fmax(across, down) : fmin(across, down);
        if ([fit isEqual:@"stretch"] && fabs(across / down - 1) > 0.01) note(id_, @"it isn't stretched, and keeps its proportions");
        if ([fit isEqual:@"cover"]) {
            // What the edit cuts off at the edge of the rectangle shows here, unless it's outside the video anyway.
            double sx = (s.width * by - w) / 2, sy = (s.height * by - h) / 2;
            double more = fmax(fmax(fmin(sx, x), fmin(sx, W - x - w)), fmax(fmin(sy, y), fmin(sy, H - y - h)));
            if (more > 1.5) note(id_, [NSString stringWithFormat:@"it isn't cut off at its frame, and shows up to %.0f pixels more at an edge", more]);
        }
        if (c[@"fit_align"]) note(id_, @"it lies in the middle of its frame");
        Obj *t = obj(c[@"transform"]);
        double ax = 0, ay = 0, tx = 0, ty = 0, sx = 1, sy = 1, turn = 0, seen_by = num(c[@"opacity"], 1), alpha = 1;
        int still = steady(t[@"anchor_x"], x + w / 2, &ax) & steady(t[@"anchor_y"], y + h / 2, &ay) & steady(t[@"tx"], 0, &tx) & steady(t[@"ty"], 0, &ty) & steady(t[@"rotation"], 0, &turn) & steady(t[@"opacity"], 1, &alpha);
        if (!still) note(id_, @"it doesn't move, turn or fade by keys, and stands where the last key puts it");
        int same = steady(t[@"scale_x"], 1, &sx) & steady(t[@"scale_y"], 1, &sy);
        if (!same) {
            // A punch-in goes from one size to another, and both directions agree.
            NSArray *k = arr(t[@"scale_x"]), *k2 = arr(t[@"scale_y"]); double from = num(obj(k.firstObject)[@"value"], 0), lasts = num(obj(k.lastObject)[@"at"], 0) / fps;
            double amount = sx > 0 ? from / sx - 1 : 0;
            if (k.count == 2 && [k isEqual:k2] && num(obj(k[0])[@"at"], -1) == 0 && sx > 0 && amount >= -0.9 && amount <= 4 && lasts >= 0.01 && lasts <= 10) {
                q[@"punch"] = @(amount); q[@"punch_seconds"] = @(lasts); q[@"punch_x"] = @(ax + tx - W / 2); q[@"punch_y"] = @(ay + ty - H / 2);
                double off = 0; for (double u = 0.1; u < 0.95; u += 0.1) off = fmax(off, fabs(eased(k[0], u) - (1 - (1 - u) * (1 - u))));
                if (off > 0.02) note(id_, @"its punch-in slows down a little differently");
            } else note(id_, @"it doesn't grow or shrink by keys, and has the size of the last key");
        }
        if (fabs(sx - sy) > 0.001) note(id_, @"it's as wide as it should be, and keeps its proportions");
        double a = turn * M_PI / 180, dx = (x + w / 2 - ax) * sx, dy = (y + h / 2 - ay) * sx;
        q[@"x"] = @(ax + tx + dx * cos(a) - dy * sin(a) - W / 2); q[@"y"] = @(ay + ty + dx * sin(a) + dy * cos(a) - H / 2);
        q[@"scale"] = @(by * sx / fmin(W / s.width, H / s.height)); q[@"turn"] = @(turn);
        q[@"opacity"] = @(yes(c[@"video"], true) ? fmin(fmax(seen_by * alpha, 0), 1) : 0);
        [all addObject:q];
    }
    // In front is what has the highest number. Tracks with nothing but sound come after all that can be seen.
    [sounds minusSet:pictures];
    NSMutableArray *tracks = [[[pictures.allObjects sortedArrayUsingSelector:@selector(compare:)] reverseObjectEnumerator].allObjects mutableCopy];
    [tracks addObjectsFromArray:[sounds.allObjects sortedArrayUsingSelector:@selector(compare:)]];
    [out addEntriesFromDictionary:@{@"fps": @((int)fps), @"width": @((int)W), @"height": @((int)H), @"tracks": tracks, @"clips": all, @"notes": notes}];
    return nil;
}

/// The edit in `path`, as JSON that `import.blood` knows. Below 0: that many bytes of why not. 0: it doesn't fit.
int64_t bl_read_edit(const uint8_t *p, size_t n, uint8_t *out, size_t cap) { @autoreleasepool {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSString *why = plan([[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding], d);
    NSData *a = why ? [why dataUsingEncoding:NSUTF8StringEncoding] : [NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingWithoutEscapingSlashes error:nil];
    if (!a.length || a.length > cap) return 0;
    memcpy(out, a.bytes, a.length);
    return why ? -(int64_t)a.length : (int64_t)a.length;
} }

static NSString *named(const uint8_t *p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding]; }
/// Copies a file, as a clone if the disk can do that. 1 if it's there now.
int32_t bl_clone(const uint8_t *p, size_t n, const uint8_t *q, size_t m) { @autoreleasepool { return [NSFileManager.defaultManager copyItemAtPath:named(p, n) toPath:named(q, m) error:nil]; } }
/// A finished folder gets its real name, unless something has it already. 1 if it worked.
int32_t bl_place(const uint8_t *p, size_t n, const uint8_t *q, size_t m) { @autoreleasepool { return renamex_np(named(p, n).fileSystemRepresentation, named(q, m).fileSystemRepresentation, RENAME_EXCL) == 0; } }
/// Takes away a folder that didn't get finished. Those are called `.….part`, and nothing else is ever removed.
void bl_discard(const uint8_t *p, size_t n) { @autoreleasepool {
    NSString *path = named(p, n), *name = path.lastPathComponent;
    if ([name hasPrefix:@"."] && [name hasSuffix:@".part"]) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
} }
