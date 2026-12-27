// What the editor needs from macOS, and Blood's packages don't have: sound that plays live, sound out of any
// media file, small pictures of a video for the timeline, files dropped on the window, a socket for commands,
// and programs that run beside it. Everything here is called from the editor's one thread, and returns at once
// unless it says otherwise.
#import "seat.h"
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach/mach_time.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdatomic.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

typedef const uint8_t *Bytes;

int bl_at;
void bl_seat(uint32_t k) { bl_at = k < SEATS ? (int)k : 0; }
extern char **environ;

static NSString *text(Bytes p, size_t n) { return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @""; }

// Two commands may change a project that nobody has open. The second one waits until the first has written it down.
// The lock goes away with the process.
int32_t bl_hold(Bytes p, size_t n) {
    int fd = open(text(p, n).fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return 0;
    for (int i = 0; i < 3000; i++) { if (!flock(fd, LOCK_EX | LOCK_NB)) return 1; usleep(10000); }
    close(fd);
    return 0;
}

static double seconds(void) { static mach_timebase_info_data_t t; if (!t.denom) mach_timebase_info(&t); return (double)mach_absolute_time() * t.numer / t.denom / 1e9; }

// ── Files ────────────────────────────────────────────────────────────────────────────────────

/// A number that changes whenever the file is written. 0 if there is none.
int64_t bl_stamp(Bytes path, size_t n) {
    char p[2048]; struct stat st;
    if (n >= sizeof p) return 0;
    memcpy(p, path, n); p[n] = 0;
    if (stat(p, &st)) return 0;
    return ((int64_t)st.st_mtimespec.tv_sec * 1000000000 + st.st_mtimespec.tv_nsec) ^ (st.st_size << 1) ^ 1;
}

void bl_setenv(Bytes name, size_t n, Bytes value, size_t m) { @autoreleasepool { setenv(text(name, n).UTF8String, text(value, m).UTF8String, 1); } }

/// Where this program is, with links followed.
uint64_t bl_self(uint8_t *out, size_t cap) {
    char p[2048], q[PATH_MAX]; uint32_t n = sizeof p;
    if (_NSGetExecutablePath(p, &n) || !realpath(p, q)) return 0;
    size_t k = strlen(q); if (k > cap) return 0;
    memcpy(out, q, k); return k;
}
void bl_nap(uint32_t ms) { usleep(ms * 1000); }
/// The one true name of a file or a folder, from `/`. 0 if it isn't there.
uint64_t bl_real(Bytes path, size_t n, uint8_t *out, size_t cap) {
    char p[2048], q[PATH_MAX]; if (n >= sizeof p) return 0;
    memcpy(p, path, n); p[n] = 0;
    if (!realpath(p, q)) return 0;
    size_t k = strlen(q); if (k > cap) return 0;
    memcpy(out, q, k); return k;
}

// ── Programs that run beside the editor ──────────────────────────────────────────────────────

enum { JOBS = 8, SAID = 1 << 16 };
static struct { pid_t pid; int fd; size_t n; bool shut; uint8_t said[SAID]; } all_jobs[SEATS][JOBS];
#define jobs all_jobs[bl_at]

static pid_t start(NSArray<NSString *> *args, NSString *dir, int in, int out, int err) {
    posix_spawn_file_actions_t fa; posix_spawn_file_actions_init(&fa);
    if (dir.length) posix_spawn_file_actions_addchdir_np(&fa, dir.fileSystemRepresentation);
    if (in >= 0) posix_spawn_file_actions_adddup2(&fa, in, 0); else posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_adddup2(&fa, out, 1);
    if (err >= 0) posix_spawn_file_actions_adddup2(&fa, err, 2);
    posix_spawnattr_t at; posix_spawnattr_init(&at);
    posix_spawnattr_setflags(&at, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP);
    if (err < 0) posix_spawn_file_actions_addinherit_np(&fa, 2);
    char *argv[64]; int n = 0;
    for (NSString *a in args) if (n < 63) argv[n++] = (char *)a.UTF8String;
    argv[n] = NULL;
    pid_t pid = 0; int bad = n ? posix_spawnp(&pid, argv[0], &fa, &at, argv, environ) : EINVAL;
    posix_spawn_file_actions_destroy(&fa); posix_spawnattr_destroy(&at);
    return bad ? 0 : pid;
}

/// Starts a program. `args` has one argument in each line. What it says is kept until `bl_job_poll`.
int32_t bl_job_start(uint32_t k, Bytes dir, size_t dn, Bytes args, size_t an) { @autoreleasepool {
    if (k >= JOBS || jobs[k].pid) return 0;
    int p[2]; if (pipe(p)) return 0;
    pid_t pid = start([text(args, an) componentsSeparatedByString:@"\n"], text(dir, dn), -1, p[1], p[1]);
    close(p[1]);
    if (!pid) { close(p[0]); return 0; }
    fcntl(p[0], F_SETFL, O_NONBLOCK);
    jobs[k].pid = pid; jobs[k].fd = p[0]; jobs[k].n = 0; jobs[k].shut = false;
    return 1;
} }

/// -2: nothing runs there. -1: it still runs. Otherwise it's over: how it ended times 2^32, plus how many bytes it said.
int64_t bl_job_poll(uint32_t k, uint8_t *out, size_t cap) {
    if (k >= JOBS || !jobs[k].pid) return -2;
    for (;;) {
        uint8_t spare[4096]; bool full = jobs[k].n >= SAID;
        ssize_t r = full ? read(jobs[k].fd, spare, sizeof spare) : read(jobs[k].fd, jobs[k].said + jobs[k].n, SAID - jobs[k].n);
        if (r > 0) { if (!full) jobs[k].n += (size_t)r; continue; }
        if (r == 0) jobs[k].shut = true;
        break;
    }
    int st; if (waitpid(jobs[k].pid, &st, WNOHANG) != jobs[k].pid) return -1;
    // Its last words may have come between reading and its end.
    ssize_t r; while (!jobs[k].shut && jobs[k].n < SAID && (r = read(jobs[k].fd, jobs[k].said + jobs[k].n, SAID - jobs[k].n)) > 0) jobs[k].n += (size_t)r;
    close(jobs[k].fd); jobs[k].pid = 0;
    size_t n = jobs[k].n < cap ? jobs[k].n : cap; memcpy(out, jobs[k].said, n);
    return (int64_t)(WIFEXITED(st) ? WEXITSTATUS(st) : 255) << 32 | (int64_t)n;
}

void bl_job_stop(uint32_t k) {
    if (k >= JOBS || !jobs[k].pid) return;
    kill(-jobs[k].pid, SIGKILL); waitpid(jobs[k].pid, NULL, 0); close(jobs[k].fd); jobs[k].pid = 0;
}

// ── The process that runs the clips ──────────────────────────────────────────────────────────

static struct { pid_t pid; int in, out; } all_clips[SEATS];
#define clips all_clips[bl_at]

void bl_clips_stop(void) {
    if (!clips.pid) return;
    kill(clips.pid, SIGKILL); waitpid(clips.pid, NULL, 0); close(clips.in); close(clips.out); clips.pid = 0;
}

int32_t bl_clips_start(Bytes path, size_t n) { @autoreleasepool {
    bl_clips_stop(); signal(SIGPIPE, SIG_IGN);
    int a[2], b[2]; if (pipe(a)) return 0;
    if (pipe(b)) { close(a[0]); close(a[1]); return 0; }
    pid_t pid = start(@[text(path, n)], nil, a[0], b[1], -1);
    close(a[0]); close(b[1]);
    if (!pid) { close(a[1]); close(b[0]); return 0; }
    fcntl(b[0], F_SETFL, O_NONBLOCK);
    clips.pid = pid; clips.in = a[1]; clips.out = b[0];
    return 1;
} }

static int pull(uint8_t *to, size_t n, double until) {
    while (n) {
        ssize_t r = read(clips.out, to, n);
        if (r > 0) { to += r; n -= (size_t)r; continue; }
        if (r == 0) return 2;
        if (errno != EAGAIN && errno != EINTR) return 2;
        double left = until - seconds(); if (left <= 0) return 3;
        struct pollfd p = {clips.out, POLLIN, 0}; poll(&p, 1, (int)(left * 1000) + 1);
    }
    return 0;
}

int32_t bl_clips_alive(void) { return clips.pid != 0; }

/// Asks the clips' process, and waits for the answer. The result is a status times 2^32 plus the size of the
/// answer. 0: here it is. 1: the clip failed, and the answer says why. 2: the process died. 3: it took longer
/// than `wait_ms`, so it's been stopped.
int64_t bl_clips_ask(uint32_t what, Bytes in, size_t n, uint8_t *out, size_t cap, uint32_t wait_ms) {
    if (!clips.pid) return (int64_t)2 << 32;
    uint32_t head[2] = {what, (uint32_t)n}; int bad = 0;
    if (write(clips.in, head, 8) != 8) bad = 2;
    for (size_t at = 0; !bad && at < n;) { ssize_t r = write(clips.in, in + at, n - at); if (r <= 0) bad = 2; else at += (size_t)r; }
    double until = seconds() + wait_ms / 1000.0;
    if (!bad) bad = pull((uint8_t *)head, 8, until);
    if (!bad && head[1] > cap) bad = 2;
    if (!bad) bad = pull(out, head[1], until);
    if (bad) { bl_clips_stop(); return (int64_t)bad << 32; }
    return (int64_t)(head[0] ? 1 : 0) << 32 | head[1];
}

// ── Pictures for the window ──────────────────────────────────────────────────────────────────

/// Puts BGRA pixels where the graphics card can read them without another copy, and answers where that is. The window
/// keeps up to three frames on their way, so each picture goes into a surface that nobody uses any more.
uint64_t bl_surface(Bytes px, size_t n, uint32_t w, uint32_t h) { @autoreleasepool {
    enum { MOST = 6 };
    static IOSurfaceRef all[MOST]; static uint32_t aw, ah;
    if (!w || !h || n < (size_t)w * h * 4) return 0;
    if (w != aw || h != ah) { for (int i = 0; i < MOST; i++) if (all[i]) { CFRelease(all[i]); all[i] = NULL; } aw = w; ah = h; }
    int k = 0; while (k < MOST && all[k] && IOSurfaceIsInUse(all[k])) k++;
    if (k == MOST) return 0;
    if (!all[k]) all[k] = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth: @(w), (id)kIOSurfaceHeight: @(h), (id)kIOSurfaceBytesPerElement: @4, (id)kIOSurfacePixelFormat: @(kCVPixelFormatType_32BGRA)});
    if (!all[k] || IOSurfaceLock(all[k], 0, NULL)) return 0;
    uint8_t *to = IOSurfaceGetBaseAddress(all[k]); size_t row = IOSurfaceGetBytesPerRow(all[k]);
    if (row == (size_t)w * 4) memcpy(to, px, (size_t)w * h * 4); else for (uint32_t y = 0; y < h; y++) memcpy(to + y * row, px + (size_t)y * w * 4, (size_t)w * 4);
    IOSurfaceUnlock(all[k], 0, NULL);
    return (uint64_t)(uintptr_t)all[k];
} }

// A picture for a file: an empty one, frames that are put on it, and a PNG in the end.
static CGContextRef sheet; static uint32_t sheet_h;
int32_t bl_sheet(uint32_t w, uint32_t h) {
    if (sheet) CGContextRelease(sheet);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    sheet = CGBitmapContextCreate(NULL, w, h, 8, 0, rgb, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaNoneSkipFirst); sheet_h = h;
    CGColorSpaceRelease(rgb);
    if (sheet) { CGContextSetInterpolationQuality(sheet, kCGInterpolationHigh); CGContextSetRGBFillColor(sheet, 0, 0, 0, 1); CGContextFillRect(sheet, CGRectMake(0, 0, w, h)); }
    return sheet != NULL;
}
/// Puts a BGRA frame at x, y from the top left, `tw` wide and `th` high.
void bl_sheet_add(Bytes px, size_t n, uint32_t w, uint32_t h, uint32_t x, uint32_t y, uint32_t tw, uint32_t th) {
    if (!sheet || n < (size_t)w * h * 4) return;
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef from = CGDataProviderCreateWithData(NULL, px, (size_t)w * h * 4, NULL);
    CGImageRef one = CGImageCreate(w, h, 8, 32, (size_t)w * 4, rgb, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaNoneSkipFirst, from, NULL, true, kCGRenderingIntentDefault);
    if (one) { CGContextDrawImage(sheet, CGRectMake(x, (double)sheet_h - y - th, tw, th), one); CGImageRelease(one); }
    CGDataProviderRelease(from); CGColorSpaceRelease(rgb);
}
int32_t bl_sheet_write(Bytes path, size_t n) { @autoreleasepool {
    if (!sheet) return 0;
    // Under another name first, so that nobody ever opens half of it.
    NSString *to = text(path, n), *part = [to stringByAppendingFormat:@".%d.part", getpid()];
    CGImageRef all = CGBitmapContextCreateImage(sheet); CGContextRelease(sheet); sheet = NULL;
    CGImageDestinationRef out = all ? CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:part], CFSTR("public.png"), 1, NULL) : NULL;
    bool ok = false;
    if (out) { CGImageDestinationAddImage(out, all, NULL); ok = CGImageDestinationFinalize(out); CFRelease(out); }
    if (all) CGImageRelease(all);
    if (ok) ok = rename(part.fileSystemRepresentation, to.fileSystemRepresentation) == 0;
    if (!ok) unlink(part.fileSystemRepresentation);
    return ok;
} }

// ── Sound that plays ─────────────────────────────────────────────────────────────────────────

enum { RATE = 48000, RING = 1 << 15 }; // frames, two thirds of a second
static float ring[RING * 2];
static _Atomic uint64_t wrote, played;
static _Atomic bool running;
static _Atomic double stamp;          // when the last piece was handed over
static _Atomic float peak[2];
static int64_t base; static double latency, silent_since; static bool silent;
static AVAudioEngine *engine;

void bl_set_monitor(float gain) { if (engine) engine.mainMixerNode.outputVolume = gain; }

static void hand_over(float *l, float *r, uint32_t n) {
    uint64_t p = atomic_load(&played), w = atomic_load(&wrote); float a = 0, b = 0;
    uint32_t k = 0;
    if (atomic_load(&running)) for (; k < n && p < w; k++, p++) {
        l[k] = ring[(p % RING) * 2]; r[k] = ring[(p % RING) * 2 + 1];
        if (fabsf(l[k]) > a) a = fabsf(l[k]);
        if (fabsf(r[k]) > b) b = fabsf(r[k]);
    }
    for (; k < n; k++) l[k] = r[k] = 0;
    atomic_store(&peak[0], a); atomic_store(&peak[1], b);
    atomic_store(&stamp, seconds()); atomic_store(&played, p);
}

/// Opens the loudspeakers. With `quiet` nothing is heard, and time goes on all the same.
int32_t bl_sound_open(uint32_t quiet) { @autoreleasepool {
    silent = quiet != 0; if (silent || engine) return 1;
    engine = [AVAudioEngine new];
    AVAudioFormat *f = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:RATE channels:2];
    AVAudioSourceNode *node = [[AVAudioSourceNode alloc] initWithFormat:f renderBlock:^OSStatus(BOOL *hush, const AudioTimeStamp *t, AVAudioFrameCount n, AudioBufferList *to) {
        (void)hush; (void)t; hand_over(to->mBuffers[0].mData, to->mBuffers[1].mData, n); return noErr;
    }];
    [engine attachNode:node]; [engine connect:node to:engine.mainMixerNode format:f];
    NSError *e; if (![engine startAndReturnError:&e]) { engine = nil; silent = true; return 0; }
    latency = engine.outputNode.presentationLatency;
    return 1;
} }

/// Playback starts at this frame of the video's sound. What was still waiting is thrown away.
void bl_sound_begin(int64_t at) {
    atomic_store(&running, false); atomic_store(&played, 0); atomic_store(&wrote, 0); base = at;
    if (engine && !engine.running) [engine startAndReturnError:nil]; // headphones came or went
    atomic_store(&stamp, seconds()); silent_since = seconds(); atomic_store(&running, true);
}
void bl_sound_end(void) { atomic_store(&running, false); atomic_store(&peak[0], 0); atomic_store(&peak[1], 0); }
uint64_t bl_sound_room(void) { uint64_t w = atomic_load(&wrote), p = silent ? (uint64_t)((seconds() - silent_since) * RATE) : atomic_load(&played), used = w > p ? w - p : 0; return used >= RING ? 0 : RING - used; }
void bl_sound_push(const float *s, size_t n) {
    uint64_t w = atomic_load(&wrote);
    for (size_t i = 0; i + 1 < n; i += 2, w++) { ring[(w % RING) * 2] = s[i]; ring[(w % RING) * 2 + 1] = s[i + 1]; }
    if (silent) { float a = 0; for (size_t i = 0; i < n; i++) if (fabsf(s[i]) > a) a = fabsf(s[i]); atomic_store(&peak[0], a); atomic_store(&peak[1], a); }
    atomic_store(&wrote, w);
}
/// The frame that can be heard right now.
int64_t bl_sound_now(void) {
    if (!atomic_load(&running)) return base;
    if (silent) return base + (int64_t)((seconds() - silent_since) * RATE);
    uint64_t p = atomic_load(&played); if (!p) return base;
    double since = seconds() - atomic_load(&stamp); if (since > 0.05) since = 0.05;
    int64_t at = base + (int64_t)p + (int64_t)((since - latency) * RATE) - 512;
    return at < base ? base : at;
}
float bl_sound_peak(uint32_t side) { return atomic_load(&peak[side & 1]); }

// ── Sound and pictures out of files, made in the background ──────────────────────────────────

typedef struct { _Atomic int state; void *data; uint64_t n; } Task; // 0 free, 1 working, 2 here, 3 failed
enum { TASKS = 4096 };
static Task tasks[TASKS];
static int32_t task_new(void) { for (int i = 0; i < TASKS; i++) if (!atomic_load(&tasks[i].state)) { atomic_store(&tasks[i].state, 1); tasks[i].data = NULL; tasks[i].n = 0; return i; } return -1; }
// AVFoundation's synchronous readers need other dispatch workers to make
// progress. Bound admission before dispatching, without blocking pool threads.
static NSOperationQueue *media_queue(bool audio) {
    static NSOperationQueue *sound, *pictures;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sound = [NSOperationQueue new];
        sound.name = @"bloodline.audio";
        sound.maxConcurrentOperationCount = 4;
        pictures = [NSOperationQueue new];
        pictures.name = @"bloodline.thumbnails";
        pictures.maxConcurrentOperationCount = 2;
        sound.qualityOfService = pictures.qualityOfService = NSQualityOfServiceUtility;
    });
    return audio ? sound : pictures;
}

/// -1: not yet. -2: it failed. Otherwise its size: frames of sound, or bytes of a picture.
int64_t bl_task_poll(int32_t k) { if (k < 0 || k >= TASKS) return -2; int s = atomic_load(&tasks[k].state); return s == 2 ? (int64_t)tasks[k].n : s == 1 ? -1 : -2; }
static void task_free(int32_t k) { free(tasks[k].data); tasks[k].data = NULL; atomic_store(&tasks[k].state, 0); }
void bl_task_sound(int32_t k, float *to, size_t n) { if (k >= 0 && k < TASKS && atomic_load(&tasks[k].state) == 2) memcpy(to, tasks[k].data, (n < tasks[k].n * 2 ? n : tasks[k].n * 2) * sizeof(float)); if (k >= 0 && k < TASKS && atomic_load(&tasks[k].state) >= 2) task_free(k); }
void bl_task_bytes(int32_t k, uint8_t *to, size_t n) { if (k >= 0 && k < TASKS && atomic_load(&tasks[k].state) == 2) memcpy(to, tasks[k].data, n < tasks[k].n ? n : tasks[k].n); if (k >= 0 && k < TASKS && atomic_load(&tasks[k].state) >= 2) task_free(k); }

// A long audio tail cannot supply the missing frames of a shorter video track.
double bl_source_end(Bytes path, size_t n, int32_t audio) { @autoreleasepool {
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:text(path, n)] options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    AVAssetTrack *track = [a tracksWithMediaType:audio ? AVMediaTypeAudio : AVMediaTypeVideo].firstObject;
    double end = track ? CMTimeGetSeconds(CMTimeRangeGetEnd(track.timeRange)) : 0;
#pragma clang diagnostic pop
    return isfinite(end) ? end : 0;
} }

/// What's in a file: 1 for a picture that moves, 2 for sound, 3 for both. Then its length in milliseconds. This one waits.
int64_t bl_media(Bytes path, size_t n) { @autoreleasepool {
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:text(path, n)] options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    int64_t has = ([a tracksWithMediaType:AVMediaTypeVideo].count ? 1 : 0) | ([a tracksWithMediaType:AVMediaTypeAudio].count ? 2 : 0);
#pragma clang diagnostic pop
    double s = CMTimeGetSeconds(a.duration); if (!(s > 0)) return 0;
    return has << 40 | (int64_t)(s * 1000);
} }

/// The width and height of a picture, as it's meant to be looked at: width times 2^32 plus height. 0 if it isn't one.
int64_t bl_size(Bytes path, size_t n) { @autoreleasepool {
    CGImageSourceRef s = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:text(path, n)], NULL); if (!s) return 0;
    NSDictionary *p = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(s, 0, NULL)); CFRelease(s);
    int64_t w = [p[(id)kCGImagePropertyPixelWidth] longLongValue], h = [p[(id)kCGImagePropertyPixelHeight] longLongValue];
    if ([p[(id)kCGImagePropertyOrientation] intValue] >= 5) { int64_t t = w; w = h; h = t; }
    return w > 0 && h > 0 ? w << 32 | h : 0;
} }

/// All sound of a file, as 48 kHz stereo.
int32_t bl_decode(Bytes path, size_t n) {
    int32_t k = task_new(); if (k < 0) return -1;
    NSURL *url = [NSURL fileURLWithPath:text(path, n)];
    [media_queue(true) addOperationWithBlock:^{ @autoreleasepool {
        AVURLAsset *a = [AVURLAsset URLAssetWithURL:url options:nil];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        AVAssetTrack *track = [a tracksWithMediaType:AVMediaTypeAudio].firstObject;
#pragma clang diagnostic pop
        AVAssetReader *reader = track ? [AVAssetReader assetReaderWithAsset:a error:nil] : nil;
        size_t cap = 0, have = 0; float *all = NULL; bool ok = false;
        if (reader) {
            AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:@{
                AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @(RATE), AVNumberOfChannelsKey: @2,
                AVLinearPCMBitDepthKey: @32, AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsNonInterleaved: @NO, AVLinearPCMIsBigEndianKey: @NO}];
            out.alwaysCopiesSampleData = NO; [reader addOutput:out];
            // Sound may begin later than the picture. What's missing is silence.
            double first = -1;
            if ([reader startReading]) for (CMSampleBufferRef s; (s = [out copyNextSampleBuffer]);) {
                CMBlockBufferRef b = CMSampleBufferGetDataBuffer(s); size_t bytes = b ? CMBlockBufferGetDataLength(b) : 0;
                if (first < 0) { first = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(s)); if (first > 0 && first < 3600) have = (size_t)(first * RATE) * 2; }
                size_t need = have + bytes / 4;
                if (need > cap) { size_t was = cap; cap = need * 2; all = realloc(all, cap * 4); memset(all + was, 0, (cap - was) * 4); }
                if (b) CMBlockBufferCopyDataBytes(b, 0, bytes, all + have);
                have = need; CFRelease(s);
            }
            ok = reader.status == AVAssetReaderStatusCompleted;
        }
        tasks[k].data = all; tasks[k].n = have / 2; atomic_store(&tasks[k].state, ok ? 2 : 3);
    } }];
    return k;
}

/// Small pictures of a video side by side, as RGBA of `w` by `h`: what a block on the timeline shows.
int32_t bl_strip(Bytes path, size_t n, double from, double lasts, uint32_t w, uint32_t h, uint32_t tiles) {
    if (!tiles || !w || !h) return -1;
    int32_t k = task_new(); if (k < 0) return -1;
    NSURL *url = [NSURL fileURLWithPath:text(path, n)];
    [media_queue(false) addOperationWithBlock:^{ @autoreleasepool {
        uint8_t *px = calloc((size_t)w * h, 4);
        CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(px, w, h, 8, (size_t)w * 4, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(rgb);
        CGImageSourceRef still = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        CGImageRef one = still && CGImageSourceGetCount(still) ? CGImageSourceCreateThumbnailAtIndex(still, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(h * 4), (id)kCGImageSourceCreateThumbnailWithTransform: @YES}) : NULL;
        if (still) CFRelease(still);
        AVAssetImageGenerator *g = one ? nil : [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset URLAssetWithURL:url options:nil]];
        g.appliesPreferredTrackTransform = YES; g.maximumSize = CGSizeMake(0, h);
        g.requestedTimeToleranceBefore = g.requestedTimeToleranceAfter = CMTimeMakeWithSeconds(0.4, 600);
        double wide = (double)w / tiles;
        for (uint32_t i = 0; c && i < tiles; i++) {
            CGImageRef im = one ? CGImageRetain(one) : NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            if (g) im = [g copyCGImageAtTime:CMTimeMakeWithSeconds(from + lasts * (i + 0.5) / tiles, 600) actualTime:NULL error:NULL];
#pragma clang diagnostic pop
            if (im) { CGContextDrawImage(c, CGRectMake(i * wide, 0, wide, h), im); CGImageRelease(im); }
        }
        if (one) CGImageRelease(one);
        if (c) CGContextRelease(c);
        tasks[k].data = px; tasks[k].n = (uint64_t)w * h * 4; atomic_store(&tasks[k].state, 2);
    } }];
    return k;
}

// ── Files that people bring ──────────────────────────────────────────────────────────────────

static NSMutableArray<NSString *> *dropped; static float drop_x, drop_y;
static NSDragOperation drag_in(id self, SEL _cmd, id<NSDraggingInfo> d) { (void)self; (void)_cmd; (void)d; return NSDragOperationCopy; }
static BOOL drag_done(NSView *self, SEL _cmd, id<NSDraggingInfo> d) {
    (void)_cmd;
    NSPoint p = [self convertPoint:d.draggingLocation fromView:nil];
    drop_x = (float)p.x; drop_y = (float)(self.isFlipped ? p.y : self.bounds.size.height - p.y);
    for (NSURL *u in [d.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]) [dropped addObject:u.path];
    return YES;
}
/// Lets files be dropped on the window.
void bl_drop_open(void) { @autoreleasepool {
    dropped = [NSMutableArray new];
    for (NSWindow *w in NSApp.windows) {
        NSView *v = w.contentView; if (!v) continue;
        Class c = object_getClass(v);
        class_addMethod(c, @selector(draggingEntered:), (IMP)drag_in, "Q@:@"); class_addMethod(c, @selector(draggingUpdated:), (IMP)drag_in, "Q@:@");
        class_addMethod(c, @selector(performDragOperation:), (IMP)drag_done, "B@:@");
        [v registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    }
} }
static uint64_t give(NSArray<NSString *> *a, uint8_t *out, size_t cap) { NSData *d = [[a componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding]; if (!d.length || d.length > cap) return 0; memcpy(out, d.bytes, d.length); return d.length; }
/// Files that were dropped since the last call, one in each line, and where.
uint64_t bl_dropped(uint8_t *out, size_t cap, float *at, size_t two) { @autoreleasepool {
    if (!dropped.count || two < 2) return 0;
    uint64_t n = give(dropped, out, cap); at[0] = drop_x; at[1] = drop_y; [dropped removeAllObjects]; return n;
} }
/// Asks for files. This one waits for the person.
uint64_t bl_pick(uint8_t *out, size_t cap, uint32_t folder) { @autoreleasepool {
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp activate];
    NSOpenPanel *p = [NSOpenPanel openPanel];
    if (folder) { p.message = @"Pick a video’s folder, or an empty one for a new video."; p.prompt = @"Open"; } p.allowsMultipleSelection = !folder; p.canChooseDirectories = folder != 0; p.canChooseFiles = !folder; p.canCreateDirectories = YES;
    if ([p runModal] != NSModalResponseOK) return 0;
    NSMutableArray *a = [NSMutableArray new]; for (NSURL *u in p.URLs) [a addObject:u.path];
    return give(a, out, cap);
} }
/// The same for a folder while the editor goes on. `bl_picked` has the answer once.
static NSOpenPanel *panel; static NSString *picked;
void bl_pick_open(void) { @autoreleasepool {
    if (panel) { [panel makeKeyAndOrderFront:nil]; return; }
    panel = [NSOpenPanel openPanel];
    panel.message = @"Pick a video’s folder, or an empty one for a new video."; panel.prompt = @"Open";
    panel.canChooseDirectories = YES; panel.canChooseFiles = NO; panel.canCreateDirectories = YES;
    [panel beginWithCompletionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK) picked = panel.URL.path; panel = nil; }];
} }
uint64_t bl_picked(uint8_t *out, size_t cap) { @autoreleasepool {
    if (!picked) return 0;
    NSArray *a = @[picked]; picked = nil;
    return give(a, out, cap);
} }
/// Files for the library, also while the editor goes on.
static NSOpenPanel *shelf; static NSArray *chosen;
void bl_pick_files(void) { @autoreleasepool {
    if (shelf) { [shelf makeKeyAndOrderFront:nil]; return; }
    shelf = [NSOpenPanel openPanel];
    shelf.message = @"Pick files for this video’s library."; shelf.prompt = @"Import"; shelf.allowsMultipleSelection = YES;
    [shelf beginWithCompletionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK) chosen = [shelf.URLs valueForKey:@"path"]; shelf = nil; }];
} }
uint64_t bl_picked_files(uint8_t *out, size_t cap) { @autoreleasepool {
    if (!chosen) return 0;
    NSArray *a = chosen; chosen = nil;
    return give(a, out, cap);
} }
/// A thread in T3 Code, for the few things that only its window can do.
void bl_open_link(Bytes url, size_t n) { @autoreleasepool {
    NSURL *u = [NSURL URLWithString:text(url, n)];
    if ([u.scheme isEqual:@"https"]) [NSWorkspace.sharedWorkspace openURL:u];
} }
/// Says something to somebody who has no terminal open.
void bl_tell(Bytes words, size_t n) { @autoreleasepool {
    [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; [NSApp activate];
    NSAlert *a = [NSAlert new]; a.messageText = @"Bloodline can’t go on"; a.informativeText = text(words, n); [a runModal];
} }
/// Brings the window to the front, when somebody opened something in it from outside.
void bl_come(void) { @autoreleasepool {
    for (NSWindow *w in NSApp.windows) if (w.visible || w.miniaturized) [w makeKeyAndOrderFront:nil];
    [NSApp activate];
} }
/// Opens a file as a double click would, or shows it in the Finder.
void bl_reveal(Bytes path, size_t n, uint32_t show) { @autoreleasepool {
    NSURL *u = [NSURL fileURLWithPath:text(path, n)];
    if (show) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[u]]; else [NSWorkspace.sharedWorkspace openURL:u];
} }

// ── Commands from outside ────────────────────────────────────────────────────────────────────

enum { CALLS = 16, LETTER = 1 << 16 };
// `owner` is the lock file, one more than its number. 0: this seat has no door.
static struct { int fd, owner; struct { int fd; bool pending; size_t n; uint8_t in[LETTER]; } calls[CALLS]; } doors[SEATS];
#define calls doors[bl_at].calls

static bool address(struct sockaddr_un *a, Bytes path, size_t n) {
    memset(a, 0, sizeof *a); a->sun_family = AF_UNIX; if (n >= sizeof a->sun_path) return false;
    memcpy(a->sun_path, path, n); return true;
}
/// 1: other programs of this user can now send commands here. 0: they can't, for instance because the project is open already.
int32_t bl_listen(Bytes path, size_t n) {
    struct sockaddr_un a; if (doors[bl_at].owner || !address(&a, path, n)) return 0;
    // A busy editor can have a full accept queue. A failed connection alone
    // doesn't mean its socket is stale. Hold this lock until the door closes.
    char lock[sizeof a.sun_path + 6];
    snprintf(lock, sizeof lock, "%s.lock", a.sun_path);
    int owner = open(lock, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (owner < 0) return 0;
    int s = socket(AF_UNIX, SOCK_STREAM, 0);
    if (s < 0 || !connect(s, (struct sockaddr *)&a, sizeof a)) { if (s >= 0) close(s); close(owner); return 0; }
    close(s); unlink(a.sun_path);
    s = socket(AF_UNIX, SOCK_STREAM, 0); mode_t was = umask(0077);
    bool ok = s >= 0 && !bind(s, (struct sockaddr *)&a, sizeof a) && !listen(s, 8); umask(was);
    if (!ok) { if (s >= 0) close(s); close(owner); return 0; }
    fcntl(s, F_SETFL, O_NONBLOCK); fcntl(s, F_SETFD, FD_CLOEXEC); doors[bl_at].fd = s; doors[bl_at].owner = owner + 1;
    for (int i = 0; i < CALLS; i++) calls[i].fd = -1;
    return 1;
}
/// Nobody gets in here any more. Another window may have the project now.
void bl_unlisten(void) {
    if (!doors[bl_at].owner) return;
    for (int i = 0; i < CALLS; i++) if (calls[i].fd >= 0) { close(calls[i].fd); calls[i].fd = -1; }
    close(doors[bl_at].fd); close(doors[bl_at].owner - 1); doors[bl_at].owner = 0;
}
/// The next command that has arrived: who asks times 2^32, plus its size. -1 if there is none. A command ends with a 0.
int64_t bl_ask(uint8_t *out, size_t cap) {
    if (!doors[bl_at].owner) return -1;
    int s = accept(doors[bl_at].fd, NULL, NULL);
    if (s >= 0) {
        fcntl(s, F_SETFL, O_NONBLOCK); fcntl(s, F_SETFD, FD_CLOEXEC);
        int i = 0; while (i < CALLS && calls[i].fd >= 0) i++;
        if (i == CALLS) close(s); else { calls[i].fd = s; calls[i].n = 0; calls[i].pending = false; }
    }
    for (int i = 0; i < CALLS; i++) {
        if (calls[i].fd < 0 || calls[i].pending) continue;
        ssize_t r = read(calls[i].fd, calls[i].in + calls[i].n, LETTER - calls[i].n);
        if (r > 0) calls[i].n += (size_t)r;
        else if (r == 0 || (errno != EAGAIN && errno != EINTR) || calls[i].n == LETTER) { close(calls[i].fd); calls[i].fd = -1; continue; }
        if (calls[i].n && !calls[i].in[calls[i].n - 1]) {
            size_t n = calls[i].n - 1 < cap ? calls[i].n - 1 : cap;
            memcpy(out, calls[i].in, n); calls[i].pending = true;
            return (int64_t)i << 32 | (int64_t)n;
        }
    }
    return -1;
}
// A deferred request owns its slot until the tab replies or drops it.
// Otherwise Ctrl-C can leave a reply addressed to a later, unrelated client.
int32_t bl_waiting(uint32_t i) {
    if (i >= CALLS || calls[i].fd < 0 || !calls[i].pending) return 0;
    uint8_t b;
    ssize_t r = recv(calls[i].fd, &b, 1, MSG_PEEK | MSG_DONTWAIT);
    if (r > 0 || (r < 0 && (errno == EAGAIN || errno == EINTR))) return 1;
    close(calls[i].fd);
    calls[i].fd = -1;
    return 0;
}
void bl_reply(uint32_t i, Bytes p, size_t n) {
    if (i >= CALLS || calls[i].fd < 0) return;
    int s = calls[i].fd; fcntl(s, F_SETFL, 0);
    struct timeval t = {1, 0}; setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t);
    int on = 1; setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    while (n) { ssize_t r = write(s, p, n); if (r <= 0) break; p += r; n -= (size_t)r; }
    close(s); calls[i].fd = -1;
}
/// Sends a command to an editor that is open, and waits for its answer. -1: none is open there.
int64_t bl_send(Bytes path, size_t pn, Bytes in, size_t n, uint8_t *out, size_t cap) {
    struct sockaddr_un a; if (!address(&a, path, pn)) return -1;
    int s = socket(AF_UNIX, SOCK_STREAM, 0); if (s < 0) return -1;
    if (connect(s, (struct sockaddr *)&a, sizeof a)) { close(s); return -1; }
    struct timeval t = {120, 0}; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t);
    uint8_t end = 0; size_t got = 0; ssize_t r;
    while (n && (r = write(s, in, n)) > 0) { in += r; n -= (size_t)r; }
    if (write(s, &end, 1) == 1) while (got < cap && (r = read(s, out + got, cap - got)) > 0) got += (size_t)r;
    close(s); return (int64_t)got;
}
