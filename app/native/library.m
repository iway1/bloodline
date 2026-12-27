// A library is ordinary files. One folder per agent task, with a record and a
// private inbox for each unfinished version. Only the editor's "add" edits a video.
#import "controller.h"
#import "seat.h"
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <stdatomic.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;

static NSString *join(NSString *a, NSString *b) { return [a stringByAppendingPathComponent:b]; }
static BOOL component(NSString *s) {
    return [s isKindOfClass:NSString.class] && s.length && ![s hasPrefix:@"."] && ![s containsString:@".."] &&
        ![s containsString:@"/"] && [s rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}
static BOOL file(NSString *path, BOOL folder) {
    struct stat st;
    return !lstat(path.fileSystemRepresentation, &st) && (folder ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode));
}
static BOOL mkdirOne(NSString *path) {
    return mkdir(path.fileSystemRepresentation, 0755) == 0 || file(path, YES);
}
static NSData *json(id value) { return [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingWithoutEscapingSlashes error:nil]; }
static NSMutableDictionary *readTask(NSString *dir) {
    NSString *path = join(dir, @".task.json");
    if (!file(dir, YES) || !file(path, NO) || ![[NSUUID alloc] initWithUUIDString:dir.lastPathComponent]) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    id t = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    if (![t isKindOfClass:NSDictionary.class] || ![t[@"id"] isEqual:dir.lastPathComponent] ||
        ![t[@"text"] isKindOfClass:NSNumber.class] || (t[@"threadId"] && !component(t[@"threadId"])) || !component(t[@"controller"]) || !component(t[@"name"]) ||
        ![t[@"versions"] isKindOfClass:NSArray.class] || ![t[@"versions"] count]) return nil;
    for (id v in t[@"versions"]) {
        if (![v isKindOfClass:NSDictionary.class] || ![v[@"runId"] isKindOfClass:NSString.class] ||
            ![v[@"status"] isKindOfClass:NSString.class]) return nil;
    }
    return t;
}
static BOOL save(NSString *dir, NSDictionary *t) {
    return [json(t) writeToFile:join(dir, @".task.json") atomically:YES];
}
static NSString *version(NSUInteger n) { return [NSString stringWithFormat:@"v%lu", (unsigned long)n]; }
// Where the agent of the latest version writes. After a stop the next one gets another folder, because the first may go on writing.
static NSString *inbox(NSString *dir, NSUInteger n, NSDictionary *v) {
    int tries = [v[@"tries"] isKindOfClass:NSNumber.class] ? [v[@"tries"] intValue] : 0;
    return join(dir, [NSString stringWithFormat:tries ? @".%@-%d" : @".%@", version(n), tries + 1]);
}
// A job is an agent that carries a larger piece of work through in this video. It has no file to deliver, so it's no
// asset: its record and its reports lie apart from the library, and what it makes gets there by commands.
static NSString *const JOBS = @".jobs";
static BOOL isJob(NSDictionary *t) { return [t[@"job"] isEqual:@YES]; }
static NSString *records(NSString *project, BOOL job) { return join(project, job ? JOBS : @"library"); }
static NSString *source(NSDictionary *t, NSUInteger n) {
    return join(join(join(isJob(t) ? JOBS : @"library", t[@"id"]), version(n)), t[@"name"]);
}
static BOOL blood(NSString *name) { return [name.pathExtension.lowercaseString isEqual:@"blood"]; }
static NSString *shared(NSString *key, NSString *name) {
    return join(join(join(@"library",key),@"source"),name);
}

// A task publishes a snapshot. Only a clean working copy follows the next
// generation. Never overwrite edits made by a person working on the asset.
static BOOL publishSource(NSString *dir, NSString *name, NSUInteger n) {
    NSString *folder = join(dir,@"source"), *path = join(folder,name);
    NSString *latest = join(join(dir,version(n)),name);
    if (!file(latest,NO) || !mkdirOne(folder)) return NO;
    if (file(path,NO)) {
        if ([NSFileManager.defaultManager contentsEqualAtPath:path andPath:latest]) return YES;
        for (NSUInteger i = n-1; i > 0; i--) {
            NSString *old = join(join(dir,version(i)),name);
            if (!file(old.stringByDeletingLastPathComponent,YES) || !file(old,NO)) continue;
            if (![NSFileManager.defaultManager contentsEqualAtPath:path andPath:old]) return NO;
            return [[NSData dataWithContentsOfFile:latest] writeToFile:path atomically:YES];
        }
        return NO;
    }
    return [[NSData dataWithContentsOfFile:latest] writeToFile:path options:NSDataWritingWithoutOverwriting error:nil];
}

// "starting" is reserved but not confirmed by the controller yet. The thread ID comes with "running".
static BOOL starting(NSDictionary *v) { return [v[@"status"] isEqual:@"starting"]; }
static BOOL active(NSDictionary *v) { return starting(v) || [v[@"status"] isEqual:@"running"] || [v[@"status"] isEqual:@"waiting"]; }

// What a placeholder calls itself: the given label, or "Big reaction" for big-reaction.mp4.
static NSString *label(NSDictionary *t) {
    if ([t[@"label"] isKindOfClass:NSString.class] && [t[@"label"] length]) return t[@"label"];
    NSString *s = [[[t[@"name"] stringByDeletingPathExtension] stringByReplacingOccurrencesOfString:@"-" withString:@" "] stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    return s.length ? [[s substringToIndex:1].uppercaseString stringByAppendingString:[s substringFromIndex:1]] : s;
}

// How long a version has been at work, in seconds, and in one line why it failed.
static long long age(NSDictionary *v) {
    long long began = [v[@"started"] isKindOfClass:NSNumber.class] ? [v[@"started"] longLongValue] : 0;
    return active(v) && began ? MAX((long long)NSDate.date.timeIntervalSince1970 - began, 0) : 0;
}
static NSString *reason(NSDictionary *v) {
    if (active(v)) return @"";
    NSString *why = [v[@"error"] isKindOfClass:NSString.class] ? v[@"error"] : [v[@"reply"] isKindOfClass:NSString.class] ? v[@"reply"] : @"";
    // There's room for one line. `task show` has all of it.
    why = [[why stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject;
    if (why.length > 120) why = [[why substringToIndex:[why rangeOfComposedCharacterSequenceAtIndex:119].location] stringByAppendingString:@"…"];
    return why.length ? why : @"The task stopped in T3 Code.";
}
// The first line of what somebody asked for, to tell versions apart.
static NSString *request(NSDictionary *v) {
    if (![v[@"prompt"] isKindOfClass:NSString.class]) return @"";
    NSString *s = [[v[@"prompt"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject;
    return s.length > 200 ? [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:199].location] stringByAppendingString:@"…"] : s;
}

// Never let opening a downloaded project query unrelated local threads or send
// follow-ups to them. Bind a handle to the project where it was started.
static NSString *binding(NSString *dir) {
    NSString *base = NSProcessInfo.processInfo.environment[@"BLOODLINE_CACHES"] ?:
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Bloodline"];
    // Copies of a project keep the IDs of its tasks, so the folder is part of the name.
    uint64_t hash = 14695981039346656037u;
    for (const char *c = dir.UTF8String; *c; c++) hash = (hash ^ (uint8_t)*c) * 1099511628211u;
    return join(join(base, @"controllers"), [NSString stringWithFormat:@"%@-%016llx", dir.lastPathComponent, hash]);
}
// Where receipts were before that.
static NSString *oldBinding(NSString *dir) {
    return join(binding(dir).stringByDeletingLastPathComponent, dir.lastPathComponent);
}
static NSArray *identity(NSString *dir, NSDictionary *t) { return @[dir, t[@"controller"], t[@"threadId"] ?: @""]; }
static BOOL local(NSString *dir, NSDictionary *t) {
    NSData *receipt = [NSData dataWithContentsOfFile:binding(dir)] ?: [NSData dataWithContentsOfFile:oldBinding(dir)];
    return receipt && [identity(dir,t) isEqual:[NSJSONSerialization JSONObjectWithData:receipt options:0 error:nil]];
}
static BOOL remember(NSString *dir, NSDictionary *t) {
    [NSFileManager.defaultManager createDirectoryAtPath:binding(dir).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    return [json(identity(dir,t)) writeToFile:binding(dir) atomically:YES];
}
// What this person chose for the tasks of all videos: one line of text each, beside the global instructions.
static NSString *configFolder(void) { return NSProcessInfo.processInfo.environment[@"BLOODLINE_CONFIG"] ?: join(NSHomeDirectory(), @".bloodline"); }
static NSString *setting(NSString *name) {
    NSString *s = [NSString stringWithContentsOfFile:join(configFolder(), name) encoding:NSUTF8StringEncoding error:nil];
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static BOOL choose(NSString *name, NSString *value) {
    NSString *path = join(configFolder(), name);
    if (!value.length) return !unlink(path.fileSystemRepresentation) || errno == ENOENT;
    [NSFileManager.defaultManager createDirectoryAtPath:configFolder() withIntermediateDirectories:YES attributes:nil error:nil];
    return [[value stringByAppendingString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
// `claudeAgent claude-sonnet-5-5`, or nothing.
static NSArray *chosenModel(void) {
    NSArray *two = [setting(@"task-model") componentsSeparatedByString:@" "];
    return two.count == 2 ? two : nil;
}
// The folder that is one T3 project for the tasks of all videos. The assets stay with their video.
static NSString *sharedHome(void) { return setting(@"task-project").length ? setting(@"task-project") : join(configFolder(), @"t3"); }

// Somebody else's folder keeps the name it has. Ours is made when it's needed. Answers what's wrong with it, if anything.
static NSString *readyHome(void) {
    if (!setting(@"task-project").length) [NSFileManager.defaultManager createDirectoryAtPath:sharedHome() withIntermediateDirectories:YES attributes:nil error:nil];
    return file(sharedHome(), YES) ? nil : [NSString stringWithFormat:@"The folder %@ for tasks isn't there. See: bloodline task project", sharedHome()];
}

// Agents ask by ending their reply with this. A question asked with a tool of T3's could only be answered there.
static NSString *const ASKS = @"BLOODLINE QUESTION:";
// A job has no missing file that would tell a failure from a success, so its agent says it.
static NSString *const GIVES_UP = @"BLOODLINE FAILED:";
static NSString *after(NSString *mark, NSString *reply) {
    if (![reply isKindOfClass:NSString.class]) return nil;
    NSRange at = [reply rangeOfString:mark options:NSBackwardsSearch];
    if (at.location == NSNotFound) return nil;
    NSRange line = [reply lineRangeForRange:NSMakeRange(at.location, 0)];
    NSString *before = [reply substringWithRange:NSMakeRange(line.location, at.location - line.location)];
    // Bold or a heading is fine. The words in the middle of a sentence don't count.
    if ([before stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t*_#>`"]].length) return nil;
    NSString *asked = [reply substringFromIndex:NSMaxRange(at)];
    NSUInteger from = 0;
    while (from < asked.length && [@" \t\r\n*_`" containsString:[asked substringWithRange:NSMakeRange(from, 1)]]) from++;
    asked = [[asked substringFromIndex:from] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return asked.length ? asked : nil;
}

static int lock(NSString *dir) {
    int fd = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd >= 0 && flock(fd, LOCK_EX | LOCK_NB)) { close(fd); return -1; }
    return fd;
}

// The finished files of a version, from its inbox to where they stay. What it answers is the version's status, or
// nothing if it couldn't be done now.
static NSString *publish(NSString *dir, NSMutableDictionary *t, NSMutableDictionary *v, NSString *reply) {
    NSUInteger n = [t[@"versions"] count];
    NSString *stage = inbox(dir, n, v), *dest = join(dir, version(n));
    if (file(stage, YES)) {
        // A text-only job can answer in the thread instead of writing a file.
        if ([t[@"text"] boolValue] && [reply length])
            [[reply dataUsingEncoding:NSUTF8StringEncoding] writeToFile:join(stage, t[@"name"]) options:NSDataWritingWithoutOverwriting error:nil];
        if (renamex_np(stage.fileSystemRepresentation, dest.fileSystemRepresentation, RENAME_EXCL)) return nil;
    }
    if (!file(dest, YES) || !file(join(dest, t[@"name"]), NO)) {
        v[@"error"] = isJob(t) ? @"It ended without saying what it did. Its thread in T3 Code has the details." : [NSString stringWithFormat:@"Finished without %@.", t[@"name"]];
        return @"failed";
    }
    if (isJob(t)) return @"completed";
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dest error:nil]) {
        if (!component(name) || !blood(name) || !file(join(dest,name),NO)) continue;
        if (!publishSource(dir,name,n))
            v[@"notice"] = @"The new version is pinned separately. Check the shared source for local edits or a write error.";
    }
    return @"completed";
}

// A copy of a project has no part in the thread. What was still being made when it was copied comes from the
// project that asked for it, as soon as that has it.
static void refresh(NSString *project, NSString *dir, NSMutableDictionary *t);
static void follow(NSString *dir, NSMutableDictionary *t) {
    NSString *from = t[@"follow"];
    NSUInteger n = [t[@"versions"] count];
    NSMutableDictionary *o = readTask(from);
    if (o) refresh(from.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent, from, o);
    NSDictionary *v = [o[@"versions"] count] >= n ? o[@"versions"][n-1] : nil;
    if (active(v)) return;
    int fd = lock(dir);
    if (fd < 0) return;
    NSMutableDictionary *current = readTask(dir), *mine = [current[@"versions"] lastObject];
    if ([current isEqual:t] && active(mine)) {
        NSString *stage = inbox(dir, n, mine), *made = join(from, version(n)), *status = @"failed";
        BOOL done = [v[@"status"] isEqual:@"completed"] && file(join(made, t[@"name"]), NO);
        if (done && !file(join(dir, version(n)), YES)) {
            [NSFileManager.defaultManager removeItemAtPath:stage error:nil];
            done = [NSFileManager.defaultManager copyItemAtPath:made toPath:stage error:nil];
        }
        if (done) status = publish(dir, current, mine, nil);
        else mine[@"error"] = [v[@"error"] ?: v[@"reply"] description] ?: @"The project that asked for this doesn't have it.";
        if (status) {
            mine[@"status"] = status;
            [current removeObjectForKey:@"follow"];
            save(dir, current);
        }
    }
    if (current) [t setDictionary:current];
    close(fd);
}

static void refresh(NSString *project, NSString *dir, NSMutableDictionary *t) {
    NSMutableDictionary *v = [t[@"versions"] lastObject];
    BOOL pending = [t[@"threadId"] length] && [v[@"status"] isEqual:@"completed"] && [v[@"settlementPending"] isEqual:@YES];
    if (!active(v) && !pending) return;
    if (!local(dir, t)) { t[@"notice"] = @"This controller belongs to another project or computer."; return; }
    if ([t[@"follow"] isKindOfClass:NSString.class]) { follow(dir, t); return; }
    if (starting(v)) {
        // The launching process holds the lock from the reservation until the controller has answered.
        int fd = lock(dir);
        if (fd < 0) return;
        NSDictionary *current = readTask(dir);
        if ([current isEqual:t]) {
            v[@"status"] = @"failed";
            v[@"error"] = @"The launch was interrupted. Check T3 Code, then retry.";
            save(dir, t);
        } else if (current) [t setDictionary:current];
        close(fd);
        return;
    }
    NSString *error;
    id<BLController> controller = bl_controller(t[@"controller"], project);
    NSDictionary *update = pending ? @{} : [controller inspect:t[@"threadId"] run:v[@"runId"] error:&error];
    if (!update) { t[@"notice"] = error ?: @"Unknown controller."; return; }
    // A simultaneous poll or iteration may already have advanced the record.
    int fd = lock(dir);
    if (fd < 0) return;
    NSDictionary *current = readTask(dir);
    if (![current isEqual:t]) {
        if (current) [t setDictionary:current];
        close(fd);
        return;
    }
    if (!pending) {
        NSString *status = update[@"status"];
        if ([update[@"link"] isKindOfClass:NSString.class]) t[@"link"] = update[@"link"];
        if (update[@"model"]) v[@"model"] = update[@"model"];
        NSString *asked = [status isEqual:@"completed"] && !file(join(inbox(dir, [t[@"versions"] count], v), t[@"name"]), NO) ? after(ASKS, update[@"reply"]) : nil;
        if (isJob(t) && [v[@"past"] containsObject:update[@"latest"] ?: @""]) {
            // T3 doesn't show the run yet that was just asked for, only the one before.
            status = @"running"; asked = nil;
        } else if ((asked || isJob(t)) && update[@"latest"] && ![update[@"latest"] isEqual:v[@"runId"]]) {
            // Somebody answered in the thread itself. That run goes on with this version.
            // The thread of a job also has a new run whenever something that it waited for is finished.
            v[@"runId"] = update[@"latest"];
            status = @"running"; asked = nil;
        }
        if (asked) { status = @"waiting"; v[@"question"] = asked; } else [v removeObjectForKey:@"question"];
        NSString *why = isJob(t) && [status isEqual:@"completed"] ? after(GIVES_UP, update[@"reply"]) : nil;
        if (why) { status = @"failed"; v[@"error"] = why; }
        if ([status isEqual:@"completed"]) {
            status = publish(dir, t, v, update[@"reply"]);
            if (!status) { t[@"notice"] = @"Couldn't publish the task output."; close(fd); return; }
        }
        v[@"status"] = status;
        if (!active(v)) v[@"reply"] = update[@"reply"];
        if (!active(v) && isJob(t)) {
            v[@"ended"] = @((long long)NSDate.date.timeIntervalSince1970);
            // Its last words aren't the reason.
            if ([status isEqual:@"failed"] && !v[@"error"]) v[@"error"] = @"The agent stopped in T3 Code before it was done.";
        }
        pending = [status isEqual:@"completed"] && [update[@"canSettle"] boolValue];
        if (pending) v[@"settlementPending"] = @YES;
        if (![current isEqual:t] && !save(dir, t)) {
            t[@"notice"] = @"Couldn't save task status.";
            pending = NO;
        }
    }
    // The result must be durable before T3 files the thread away. Keep the
    // version lock through settlement so an iteration can't race its own send.
    if (pending) {
        if ([controller settle:t[@"threadId"] run:v[@"runId"]]) {
            [v removeObjectForKey:@"settlementPending"];
            save(dir,t);
        } else t[@"notice"] = @"Couldn't settle the T3 thread. Will try again on refresh.";
    }
    close(fd);
}

// Only explicit launches read guidance. Never include a linked file in a thread.
static NSString *guidance(NSString *root, NSString *projectLibrary, NSString **error) {
    NSString *global = configFolder();
    NSMutableString *text = [NSMutableString stringWithFormat:
        @"Asset tool executable (quote this path and run each subcommand with --help for options): %@\n"
         "Commands: capture GAME TICK_OR_RANGE (60 ticks/sec, e.g. 300..600), reaction PROMPT, narrate TEXT.\n"
         "Use capture for Vibe Party game PNGs or MP4s, reaction for Seedance 2.5 drafts via fal, "
         "and narrate for ElevenLabs Turbo v2.5 via fal MP3s. Pass the exact primary path as --output.\n"
         "Generate every sound effect with Codex's own sound generation: its generate-audio skill and the Sound "
         "plugin's generate_audio tool. That covers hits, whooshes, ambience and any other sound that isn't speech or music. "
         "If you aren't Codex or don't have that tool, run codex exec with the brief and have it use them. "
         "Submit each sound once, and check a job that failed or is unclear before another. Work in a temporary folder "
         "outside the output folder, because every file there becomes an asset, then convert the result to the format of "
         "the exact primary path. If Codex can't make the sound, stop and report why. Don't use fal, reaction, narrate, "
         "another generator or synthesis from code instead. This doesn't change narration, which stays with narrate, "
         "or the sound that belongs to a capture or reaction.\n"
         "Only generate requested media. Never print credentials or swap providers on failure. "
         "The capture tool may use the game's build cache. Keep all video edits in the assigned output folder.\n"
         "These are the current asset instructions, replacing earlier versions. Apply global defaults, "
         "then project preferences, then the specific request.\n", join(root, @"skills/bloodline/asset.py")];
    for (NSString *folder in @[global, projectLibrary]) {
        NSString *path = join(folder, @"AGENTS.md");
        struct stat st;
        int result = lstat(path.fileSystemRepresentation, &st);
        if (result && errno == ENOENT) continue;
        NSString *rules = nil;
        if (!result && file(folder, YES) && S_ISREG(st.st_mode) && st.st_size <= 32768)
            rules = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (!rules || [rules containsString:@"\0"]) {
            *error = [NSString stringWithFormat:@"Use a regular UTF-8 file of at most 32 KiB for %@.", path];
            return nil;
        }
        [text appendFormat:@"\n%@ asset instructions:\n%@\n", [folder isEqual:global] ? @"Global" : @"Project", rules];
    }
    [text appendString:@"\nTask request:\n"];
    return text;
}

// Reserving a version is quick and local, so its path can go on the timeline at once. The lock stays
// with this process until `release` hands it to the one that talks to the controller, or `drop` gives up.
static int held = -1;
static NSString *const BUSY = @"This task is still running. See task show first.";
static NSString *const BUSY_JOB = @"This background task is still at work. Answer or stop it first.";
static NSString *const ELSEWHERE = @"T3 Code itself is asking for a permission or an answer, and only its window can give that:";
static NSString *orders(NSString *project, NSString *root, NSString *previous, NSString *prompt);
// The runs of a job's thread that are over once it gets another message.
static NSArray *over(NSDictionary *v) {
    NSArray *past = [v[@"past"] isKindOfClass:NSArray.class] ? v[@"past"] : @[];
    return [v[@"runId"] length] ? [past arrayByAddingObject:v[@"runId"]] : past;
}
static NSMutableDictionary *reserve(NSString *project, NSDictionary *q, NSString **error) {
    BOOL job = [q[@"job"] boolValue];
    NSString *root = records(project, job), *action = q[@"action"], *busy = job ? BUSY_JOB : BUSY;
    NSString *rules = job ? @"" : guidance(q[@"root"], root, error);
    if (!rules) return nil;
    BOOL again = [action isEqual:@"iterate"], retry = [action isEqual:@"retry"], fresh = !again && !retry;
    NSString *key = fresh ? NSUUID.UUID.UUIDString.lowercaseString : q[@"id"];
    if (!component(key) || (!retry && ![q[@"prompt"] length])) { *error = @"Give the task a prompt and, for an iteration, its asset ID."; return nil; }
    NSString *dir = join(root, key);
    if (fresh && mkdir(dir.fileSystemRepresentation, 0755)) { *error = @"Can't create the task folder."; return nil; }
    int fd = lock(dir);
    // The window checks on tasks now and then, and only for a moment.
    for (int i = 0; fd < 0 && i < 20 && !active([readTask(dir)[@"versions"] lastObject]); i++) { usleep(25000); fd = lock(dir); }
    if (fd < 0) {
        *error = active([readTask(dir)[@"versions"] lastObject]) ? busy : @"No such task or another request is updating it.";
        return nil;
    }
    BOOL good = NO;
    @try {
        NSMutableDictionary *t;
        if (fresh) {
            BOOL plain = ![q[@"output"] length];
            NSString *name = job ? @"report.md" : plain ? @"result.md" : q[@"output"];
            if (!component(name)) { *error = @"--output needs a filename without folders."; return nil; }
            t = [@{@"id":key, @"controller":@"t3", @"name":name, @"text":@(plain), @"title":q[@"title"], @"versions":[NSMutableArray array]} mutableCopy];
            if (job) t[@"job"] = @YES;
            for (NSString *k in @[@"label", @"provider", @"model", @"effort"]) if ([q[k] length]) t[k] = q[k];
            if ([q[@"w"] intValue] > 0) { t[@"w"] = q[@"w"]; t[@"h"] = q[@"h"]; }
        } else {
            t = readTask(dir);
            [t removeObjectForKey:@"follow"];
            if (!t || !local(dir, t)) { *error = @"No local controller for this task."; return nil; }
            NSString *status = [t[@"versions"] lastObject][@"status"];
            if (active([t[@"versions"] lastObject])) { *error = !job && [t[@"versions"] lastObject][@"question"] ? @"This task has a question. Answer it first with task answer." : busy; return nil; }
            if (retry && ![status isEqual:@"failed"]) { *error = job ? @"Only one that failed or was stopped can be tried again. Use job continue for more." : @"Only a failed task can be retried. Use task iterate for another version."; return nil; }
        }
        // A thread keeps its model, so another one needs another thread. The old one stays until T3 has the new one.
        // The effort belongs to the model, so it goes with the old one.
        if (!fresh && [q[@"model"] length]) { t[@"provider"] = q[@"provider"]; t[@"model"] = q[@"model"]; t[@"effort"] = [q[@"effort"] length] ? q[@"effort"] : nil; if (t[@"threadId"]) t[@"fresh"] = @YES; }
        if (blood(t[@"name"])) t[@"source"] = shared(key,t[@"name"]);
        if (!bl_controller(t[@"controller"], project)) { *error = @"This controller isn't installed."; return nil; }
        NSUInteger n = [t[@"versions"] count] + (retry ? 0 : 1);
        NSMutableDictionary *failed = retry ? [t[@"versions"] lastObject] : nil;
        NSString *stage = inbox(dir, n, failed), *dest = join(dir, version(n));
        // A retry fills the same path, so blocks that wait for it need no edit.
        BOOL reuse = retry && (file(stage, YES) || (file(dest, YES) && !file(join(dest, t[@"name"]), NO) &&
            !renamex_np(dest.fileSystemRepresentation, stage.fileSystemRepresentation, RENAME_EXCL)));
        if (!reuse && mkdir(stage.fileSystemRepresentation, 0755)) { *error = @"Can't reserve the next version."; return nil; }
        NSString *prompt = retry ? failed[@"prompt"] : q[@"prompt"];
        NSString *previous = n == 1 ? @"" : [NSString stringWithFormat:job ? @"You have reported on earlier parts of this in %@ (v1/report.md etc.).\n" : @"Previous published versions are in %@ (v1, v2, etc.). ",dir];
        if (retry) previous = [previous stringByAppendingString:job ? [NSString stringWithFormat:@"The last attempt didn't get to the end: %@\nLook at what's there already and go on from that. Don't make anything twice.\n", reason(failed)] :
            @"The last attempt at this version failed, so do it again. "];
        // A thread that hasn't seen the first request needs it to understand the changes.
        if ((again || (job && n > 1)) && (!t[@"threadId"] || t[@"fresh"])) previous = [previous stringByAppendingFormat:@"The first request was: %@\n", [t[@"versions"] firstObject][@"prompt"]];
        for (NSDictionary *a in failed[@"answers"]) previous = [previous stringByAppendingFormat:@"You asked: %@\nThe answer was: %@\n", a[@"question"], a[@"answer"]];
        if (again && blood(t[@"name"])) previous = [previous stringByAppendingFormat:@"Use the editable asset at %@ as your starting point if present. ", join(project,t[@"source"])];
        NSString *message = job ? orders(project, q[@"root"], previous, prompt) : [NSString stringWithFormat:
            @"Bloodline background task, version %lu. Video project (absolute path): %@\n%@"
             "Even if your working directory differs, write the deliverables only in this video project. The T3 project is shared by other videos, so leave nothing in its folder. Leave project.json, other files and previous versions untouched. "
             "Put all new outputs directly in this existing absolute folder: %@\n"
             "Primary output: %@. %@\n"
             "Nobody watches this thread. If you can't go on without a decision, don't use a question tool. Leave out the primary output and end your reply with a line "
             "that begins with %@ followed by the question and its choices. The answer comes as your next message, and then you go on with this version.\n\n%@",
             (unsigned long)n, project, previous, stage, join(stage, t[@"name"]),
             [t[@"text"] boolValue] ? @"For a text answer simply reply in this thread." : @"Write the finished file there before replying.", ASKS, [rules stringByAppendingString:prompt]];
        NSMutableDictionary *v = [@{@"runId":@"", @"prompt":prompt, @"status":@"starting", @"started":@((long long)NSDate.date.timeIntervalSince1970), @"src":source(t,n), @"version":@(n)} mutableCopy];
        for (NSString *k in @[@"answers", @"tries"]) if (failed[k]) v[k] = failed[k];
        if (job) v[@"past"] = over([t[@"versions"] lastObject]);
        [[t[@"versions"] lastObject] removeObjectForKey:@"settlementPending"];
        if (retry) [t[@"versions"] removeLastObject];
        [t[@"versions"] addObject:v];
        if (![message writeToFile:join(dir, @".message") atomically:YES encoding:NSUTF8StringEncoding error:nil] || !remember(dir, t) || !save(dir,t)) {
            rmdir(stage.fileSystemRepresentation);
            *error = @"Couldn't save the task."; return nil;
        }
        good = YES;
        held = fd;
        return t;
    } @finally { if (!good) { close(fd); if (fresh) rmdir(dir.fileSystemRepresentation); } }
}

static NSMutableDictionary *fail(NSString *dir, NSMutableDictionary *t, NSString *why) {
    NSMutableDictionary *v = [t[@"versions"] lastObject];
    v[@"status"] = @"failed";
    v[@"error"] = [why stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (isJob(t)) v[@"ended"] = @((long long)NSDate.date.timeIntervalSince1970);
    save(dir, t);
    return t;
}

// Starts this program once more, on its own, with the lock as file 3. The T3 CLI can take seconds, and
// neither the caller nor the window should wait for it.
static void release(NSString *project, NSString *dir, NSMutableDictionary *t) {
    char me[PATH_MAX]; uint32_t size = sizeof me;
    int fd = fcntl(held, F_DUPFD_CLOEXEC, 10);
    close(held); held = -1;
    pid_t pid = 0;
    if (fd >= 0 && !_NSGetExecutablePath(me, &size)) {
        posix_spawn_file_actions_t files; posix_spawn_file_actions_init(&files);
        for (int i = 0; i < 3; i++) posix_spawn_file_actions_addopen(&files, i, "/dev/null", i ? O_WRONLY : O_RDONLY, 0);
        posix_spawn_file_actions_adddup2(&files, fd, 3);
        posix_spawnattr_t how; posix_spawnattr_init(&how);
        posix_spawnattr_setflags(&how, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
        const char *args[] = {me, "--project", project.fileSystemRepresentation, isJob(t) ? "job" : "task", "launch", [t[@"id"] UTF8String], NULL};
        if (posix_spawn(&pid, me, &files, &how, (char **)args, environ)) pid = 0;
        posix_spawn_file_actions_destroy(&files); posix_spawnattr_destroy(&how);
    }
    if (pid) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ int st; waitpid(pid, &st, 0); });
    else fail(dir, t, @"Can't start the launcher. Retry it.");
    if (fd >= 0) close(fd);
}

// The timeline refused the placement, so nothing was started.
static void drop(NSString *dir, NSMutableDictionary *t) {
    NSUInteger n = [t[@"versions"] count];
    rmdir(inbox(dir, n, [t[@"versions"] lastObject]).fileSystemRepresentation);
    unlink(join(dir, @".message").fileSystemRepresentation);
    [t[@"versions"] removeLastObject];
    if (n > 1) save(dir, t);
    else {
        unlink(join(dir, @".task.json").fileSystemRepresentation);
        unlink(binding(dir).fileSystemRepresentation);
        rmdir(dir.fileSystemRepresentation);
    }
    close(held); held = -1;
}

// The process that `release` started. It owns the version until the controller confirms a run.
static NSDictionary *launch(NSString *project, NSString *key, BOOL job, NSString **error) {
    NSString *dir = join(records(project, job), key);
    struct stat a, b;
    BOOL given = component(key) && !fstat(3, &a) && !lstat(dir.fileSystemRepresentation, &b) && a.st_ino == b.st_ino && a.st_dev == b.st_dev;
    int fd = given ? 3 : -1;
    if (given) fcntl(3, F_SETFD, FD_CLOEXEC);
    NSMutableDictionary *t = given ? readTask(dir) : nil;
    if (!t || !starting([t[@"versions"] lastObject]) || !local(dir, t)) { if (given) close(fd); *error = @"There's nothing to launch. Use task start, iterate or retry."; return nil; }
    @try {
        NSString *message = [NSString stringWithContentsOfFile:join(dir, @".message") encoding:NSUTF8StringEncoding error:nil], *why;
        unlink(join(dir, @".message").fileSystemRepresentation);
        if (!message) return fail(dir, t, @"The message for this task is missing. Retry it.");
        id<BLController> agent = bl_controller(t[@"controller"], project);
        NSString *thread = t[@"fresh"] ? nil : t[@"threadId"];
        if (![t[@"title"] length]) t[@"title"] = [NSString stringWithFormat:@"%@ · %@", project.lastPathComponent, t[@"name"]];
        NSDictionary *handle;
        if (thread) handle = [agent resume:thread message:message error:&why];
        else {
            NSMutableDictionary *how = [@{@"title":t[@"title"], @"home":sharedHome()} mutableCopy];
            NSArray *model = [t[@"model"] length] ? @[t[@"provider"] ?: @"", t[@"model"]] : chosenModel();
            if (model) { how[@"provider"] = model[0]; how[@"model"] = model[1]; }
            if ([t[@"model"] length] && [t[@"effort"] length]) how[@"effort"] = t[@"effort"];
            if (!setting(@"task-project").length) how[@"homeTitle"] = @"Bloodline";
            why = readyHome();
            if (why) return fail(dir, t, why);
            handle = [agent start:message options:how error:&why];
        }
        if (!handle) return fail(dir, t, why ?: @"T3 Code didn't start the task.");
        if (!component(handle[@"threadId"]) || ![handle[@"runId"] isKindOfClass:NSString.class] || ![handle[@"runId"] length] ||
            (thread && ![handle[@"threadId"] isEqual:thread])) return fail(dir, t, @"The controller didn't confirm the run. Check T3 Code before retrying.");
        t[@"threadId"] = handle[@"threadId"];
        [t removeObjectForKey:@"fresh"];
        if ([handle[@"link"] isKindOfClass:NSString.class]) t[@"link"] = handle[@"link"];
        NSMutableDictionary *v = [t[@"versions"] lastObject];
        v[@"runId"] = handle[@"runId"];
        v[@"status"] = @"running";
        if (!remember(dir, t) || !save(dir, t)) *error = [NSString stringWithFormat:@"Started %@ but couldn't save the task.", t[@"threadId"]];
        return t;
    } @finally { close(fd); }
}

// The answer goes to the thread that asked, and its next run goes on with the same version.
static NSDictionary *reply(NSString *project, NSString *key, NSString *text, BOOL job, NSString **error) {
    NSString *dir = component(key) ? join(records(project, job), key) : nil;
    NSMutableDictionary *t = dir ? readTask(dir) : nil;
    if (!t) { *error = @"No such task in this project."; return nil; }
    refresh(project, dir, t);
    NSMutableDictionary *v = [t[@"versions"] lastObject];
    NSString *asked = v[@"question"];
    if (!asked) {
        *error = t[@"notice"] ?: [v[@"status"] isEqual:@"waiting"] ? [NSString stringWithFormat:@"%@ %@", ELSEWHERE, t[@"link"] ?: @""] : [NSString stringWithFormat:@"This task isn't asking anything. See %@ show.", job ? @"job" : @"task"];
        return nil;
    }
    if (!text.length && isatty(STDIN_FILENO)) {
        fprintf(stderr, "%s asks:\n%s\n\nYour answer: ", label(t).UTF8String, asked.UTF8String);
        char *line = NULL; size_t cap = 0;
        ssize_t n = getline(&line, &cap, stdin);
        if (n > 0) text = [[NSString alloc] initWithBytes:line length:n encoding:NSUTF8StringEncoding];
        free(line);
    }
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) { *error = [NSString stringWithFormat:@"Give an answer: bloodline %@ answer %@ \"...\"\n%@", job ? @"job" : @"task", key, asked]; return nil; }
    // The window checks on tasks now and then, and only for a moment.
    int fd = lock(dir);
    for (int i = 0; fd < 0 && i < 40; i++) { usleep(25000); fd = lock(dir); }
    if (fd < 0) { *error = @"Another request is updating this task. Try again."; return nil; }
    @try {
        // Whoever was quicker has answered it.
        [t removeObjectForKey:@"notice"];
        if (![readTask(dir) isEqual:t]) { *error = @"This task has changed in the meantime. See task show."; return nil; }
        NSUInteger n = [t[@"versions"] count];
        NSString *message = job ? [NSString stringWithFormat:
            @"The answer to your question: %@\n\nGo on with the job. Everything said before still holds, and the video may have changed in the meantime.", text] : [NSString stringWithFormat:
            @"The answer to your question about version %lu: %@\n\nGo on with the request. Everything said before still holds. Primary output: %@. If you need another decision, ask again with %@",
            (unsigned long)n, text, join(inbox(dir, n, v), t[@"name"]), ASKS];
        NSDictionary *handle = [bl_controller(t[@"controller"], project) resume:t[@"threadId"] message:message error:error];
        if (!handle) return nil;
        if (![handle[@"threadId"] isEqual:t[@"threadId"]] || ![handle[@"runId"] isKindOfClass:NSString.class] || ![handle[@"runId"] length]) {
            *error = @"T3 Code didn't confirm the answer. See task show before answering again."; return nil;
        }
        if (job) v[@"past"] = over(v);
        v[@"runId"] = handle[@"runId"];
        v[@"status"] = @"running";
        v[@"answers"] = [v[@"answers"] ?: @[] arrayByAddingObject:@{@"question":asked, @"answer":text}];
        [v removeObjectForKey:@"question"];
        if (!save(dir, t)) *error = @"Sent the answer but couldn't save the task.";
        return t;
    } @finally { close(fd); }
}

// The agent of a job changes the video itself, so it has to end and not just be forgotten.
static void halt(NSString *project, NSString *dir, NSString *controller, NSString *thread) {
    if ([bl_controller(controller, project) stop:thread]) return;
    int fd = lock(dir);
    for (int i = 0; fd < 0 && i < 40; i++) { usleep(25000); fd = lock(dir); }
    if (fd < 0) return;
    NSMutableDictionary *t = readTask(dir), *v = [t[@"versions"] lastObject];
    if ([v[@"status"] isEqual:@"failed"]) {
        v[@"error"] = @"Stopped here, but T3 Code didn't confirm it. The agent may still be changing this video. Stop its thread in T3 Code.";
        save(dir, t);
    }
    close(fd);
}

// Gives up on a version, so that it can be tried again. The agent of an asset may go on for
// a while. It writes into a folder where nobody looks any more, and the next try has a thread and a folder of its own.
// `later`: don't wait for T3 Code, because a window is waiting.
static NSDictionary *stop(NSString *project, NSString *key, BOOL job, BOOL later, NSString **error) {
    NSString *dir = component(key) ? join(records(project, job), key) : nil;
    NSMutableDictionary *t = dir ? readTask(dir) : nil;
    if (!t) { *error = @"No such task in this project."; return nil; }
    if (!local(dir, t)) { *error = @"No local controller for this task."; return nil; }
    int fd = lock(dir);
    for (int i = 0; fd < 0 && i < 40; i++) { usleep(25000); fd = lock(dir); }
    if (fd < 0) { *error = @"T3 Code is just getting this task. Try again in a moment."; return nil; }
    @try {
        t = readTask(dir);
        NSMutableDictionary *v = [t[@"versions"] lastObject];
        if (!active(v)) { *error = @"This task isn't running."; return nil; }
        v[@"status"] = @"failed";
        for (NSString *k in @[@"question", @"reply"]) [v removeObjectForKey:k];
        [t removeObjectForKey:@"follow"];
        if (job) {
            v[@"error"] = @"Stopped. What it did so far stays. Try again goes on from there.";
            v[@"ended"] = @((long long)NSDate.date.timeIntervalSince1970);
        } else {
            v[@"error"] = @"Stopped here. Its agent may go on for a while in T3 Code, but nothing of that arrives any more. Retry begins again in a new thread.";
            v[@"tries"] = @([v[@"tries"] intValue] + 1);
            if (t[@"threadId"]) t[@"fresh"] = @YES;
        }
        if (!save(dir, t)) { *error = @"Couldn't save the task."; return nil; }
    } @finally { close(fd); }
    NSString *thread = t[@"threadId"], *controller = t[@"controller"];
    if (job && thread && later) dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{ @autoreleasepool { halt(project, dir, controller, thread); } });
    else if (job && thread) { halt(project, dir, controller, thread); return readTask(dir); }
    return t;
}

// What the agent of a job has to know. It works in T3's folder, so it gets every path. It uses the same commands as
// anybody else: they reach the open editor, are steps of undo, and refuse what doesn't fit.
static NSString *orders(NSString *project, NSString *root, NSString *previous, NSString *prompt) {
    NSString *skill = join(root, @"skills/bloodline");
    return [NSString stringWithFormat:
        @"Bloodline background task for the whole video in this folder (absolute path): %@\n"
         "Carry the job through by yourself, to the end, in this thread. Whoever asked goes on with other things and doesn't check on you.\n\n"
         "- Your command is %@ (quote the path). Your working directory is another one, so pass --project with the video's path to every command. "
         "Read %@ first, then AGENTS.md in the video's folder. Before you write a script, read %@.\n"
         "- Change timelines, libraries, folders and projects only with that command. Never open or edit project.json or files whose names begin with a dot. "
         "If the command can't do something, say so in your report and don't work around it. Keep temporary files outside the video's folder.\n"
         "- Somebody may be watching and editing this video right now. Your commands reach the open editor. Run state --json right before you change the timeline "
         "and pass its token as --if, so that a change from the meantime isn't overwritten. If that's refused, read the state again. Put edits that belong together into "
         "one do command, which is one step of undo. Don't use undo, redo, select, seek or play, and don't bring another tab to the front: open projects with open <folder> --background.\n"
         "- Each clip, picture, sound or script is an asset of its own: one task start for each, never several in one. Start all of them before you wait for any. "
         "Give each one --output, --label and, if they belong together, --folder. With --at it also gets a placeholder on the timeline, so do that if it belongs there. "
         "A file that you have already goes in with library import.\n"
         "- Wait with a single task wait <id>... for all of them. It returns when they're finished or one has a question. If a command of yours may not take that long, run it in the background. "
         "Answer a question with task answer if this request settles it. Don't poll, and don't end while something that you started is still being made.\n"
         "- Nobody watches this thread. If you can't go on without a decision, don't use a question tool. End your reply with a line that begins with %@ "
         "followed by the question and its choices. The answer comes as your next message.\n"
         "- If the job can't be done, end your reply with a line that begins with %@ followed by why.\n"
         "- Otherwise your last reply ends the task. It's the report that people read in the editor: in a few sentences what you did, where it is, and what's missing.\n\n"
         "%@Request:\n%@", project, join(root, @"target/bloodline"), join(skill, @"SKILL.md"), join(skill, @"scripts.md"), ASKS, GIVES_UP, previous, prompt];
}

// Everything about one asset, for the window: the row only has room for its first line.
static NSString *upTo(NSString *s, NSUInteger most) {
    if (![s isKindOfClass:NSString.class]) return @"";
    return s.length <= most ? s : [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:most].location] stringByAppendingString:@"…"];
}
static NSDictionary *resolveGlobal(NSString *src);
static NSDictionary *detail(NSString *project, NSString *src) {
    if ([src hasPrefix:@"library/.global/"]) {
        // Another project's. Its task can only be answered, stopped or tried again over there.
        NSDictionary *found = resolveGlobal(src);
        if (!found) return file(join(project, src), NO) ? @{@"src":src, @"status":@"ready", @"notice":@"The project that this came from isn't there any more. This copy stays."} : nil;
        NSString *there = found[@"row"][@"src"], *owner = found[@"owner"];
        NSMutableDictionary *all = [detail(owner, there) mutableCopy];
        [all addEntriesFromDictionary:@{@"src":src, @"mine":@NO, @"owner":owner, @"there":there}];
        return all;
    }
    NSArray *parts = src.pathComponents;
    if (parts.count < 2 || ![parts[0] isEqual:@"library"]) return nil;
    for (NSString *part in parts) if (!component(part)) return nil;
    NSString *path = join(project, src), *dir = join(join(project, @"library"), parts[1]);
    NSDictionary *t = parts.count == 4 ? readTask(dir) : nil;
    NSMutableDictionary *all = [@{@"src":src, @"status":file(path, NO) ? @"ready" : @"missing"} mutableCopy];
    NSUInteger count = [t[@"versions"] count], n = 0;
    for (NSUInteger i = 1; i <= count; i++) if ([parts[2] isEqual:version(i)]) n = i;
    if (t && !n) return nil;
    if (t) {
        NSDictionary *v = t[@"versions"][n-1];
        BOOL main = [parts[3] isEqual:t[@"name"]];
        [all addEntriesFromDictionary:@{@"id":t[@"id"], @"name":t[@"name"], @"label":label(t), @"version":@(n), @"versions":@(count), @"mine":local(dir, t) ? @YES : @NO,
            @"busy":active([t[@"versions"] lastObject]) ? @YES : @NO, @"request":upTo(v[@"prompt"], 6000), @"link":t[@"link"] ?: @""}];
        if (main && active(v)) { all[@"status"] = @"loading"; all[@"state"] = v[@"status"]; all[@"age"] = @(age(v)); }
        if (main && [v[@"status"] isEqual:@"failed"]) all[@"status"] = @"failed";
        for (NSString *k in @[@"question", @"error", @"reply", @"notice"]) if ([v[k] isKindOfClass:NSString.class]) all[k] = upTo(v[k], 8000);
        if ([v[@"answers"] isKindOfClass:NSArray.class]) all[@"answers"] = v[@"answers"];
        all[@"model"] = [v[@"model"] isKindOfClass:NSString.class] ? v[@"model"] : [t[@"model"] length] ? [NSString stringWithFormat:@"%@ %@", t[@"provider"], t[@"model"]] : @"";
    }
    // A text is an asset too, and there's no other place in the window to read it.
    NSDictionary *about = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    if ([@[@"md", @"txt", @"srt", @"vtt", @"csv", @"blood"] containsObject:src.pathExtension.lowercaseString] && file(path, NO) && about.fileSize < 262144)
        all[@"text"] = upTo([NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil], 12000);
    return all;
}

// `task model` and `task project`: what tasks of all videos use. Without a value they say what that is.
static NSDictionary *settings(NSString *project, NSDictionary *q, NSString **error) {
    BOOL model = [q[@"action"] isEqual:@"model"];
    NSString *value = q[@"id"];
    if (value.length) {
        BOOL reset = [value isEqual:@"default"];
        if (!model && !reset) {
            char real[PATH_MAX];
            if (!realpath(value.fileSystemRepresentation, real) || !file(@(real), YES)) { *error = [NSString stringWithFormat:@"%@ isn't a folder.", value]; return nil; }
            value = @(real);
        }
        if (!choose(model ? @"task-model" : @"task-project", reset ? nil : value)) { *error = [NSString stringWithFormat:@"Can't write to %@.", configFolder()]; return nil; }
    }
    NSString *home = sharedHome();
    if (!model) return @{@"folder":home, @"say":[NSString stringWithFormat:@"New tasks of all videos go to one T3 project, %@. Tasks that have a thread stay where they are, and assets stay with their video.", home]};
    NSArray *now = chosenModel();
    NSMutableString *say = now ? [NSMutableString stringWithFormat:@"New tasks of all videos use %@ %@.", now[0], now[1]] :
        [@"No model is chosen, so new tasks use T3 Code's default, if it has one." mutableCopy];
    if (value.length) [say appendString:@" Do a task again that failed: bloodline task retry <id>"];
    id<BLController> agent = bl_controller(@"t3", project);
    NSArray *used = value.length ? @[] : [agent modelsUsedIn:[NSOrderedSet orderedSetWithArray:@[project, home, q[@"root"]]].array], *offers = @[];
    if (!value.length) {
        // The usual ones first, then whatever else somebody has used here.
        NSMutableOrderedSet *providers = [NSMutableOrderedSet orderedSetWithArray:@[@"claudeAgent", @"codex"]];
        if (now) [providers addObject:now[0]];
        for (NSDictionary *m in used) [providers addObject:m[@"provider"]];
        NSString *why = readyHome();
        offers = why ? @[] : [agent modelsOf:providers.array in:home title:setting(@"task-project").length ? nil : @"Bloodline" error:&why];
        for (NSDictionary *o in offers) [say appendFormat:@"\n%@ has: %@%@", o[@"provider"], [o[@"models"] componentsJoinedByString:@", "],
            [o[@"more"] intValue] ? [NSString stringWithFormat:@" and %@ more", o[@"more"]] : @""];
        if (!offers.count && why.length) { *error = why; return nil; }
        for (NSDictionary *m in used) [say appendFormat:@"%@\n  bloodline task model %@ %@", m == used.firstObject ? @"\nUsed in T3 Code lately:" : @"", m[@"provider"], m[@"model"]];
        if (!used.count && !offers.count) [say appendString:@"\nChoose one with: bloodline task model <provider> <model>, for example claudeAgent claude-sonnet-5-5"];
    }
    NSMutableDictionary *all = [@{@"used":used, @"say":say} mutableCopy];
    if (!value.length) all[@"offers"] = offers;
    if (now) { all[@"provider"] = now[0]; all[@"model"] = now[1]; }
    return all;
}

static NSArray *names(NSString *dir);
// How a job is doing, in short. `more`: also all that was said.
static NSMutableDictionary *jobRow(NSString *dir, NSDictionary *t, BOOL more) {
    NSUInteger n = [t[@"versions"] count];
    NSDictionary *v = t[@"versions"][n-1];
    BOOL mine = local(dir, t);
    NSMutableDictionary *row = [@{@"id":t[@"id"], @"label":label(t), @"round":@(n), @"mine":mine ? @YES : @NO, @"status":!mine && active(v) ? @"elsewhere" : v[@"status"],
        @"age":@(age(v)), @"request":more ? upTo(v[@"prompt"], 6000) : request(v), @"link":t[@"link"] ?: @""} mutableCopy];
    for (NSString *k in @[@"started", @"ended"]) if ([v[k] isKindOfClass:NSNumber.class]) row[k] = v[k];
    if ([v[@"question"] isKindOfClass:NSString.class]) row[@"question"] = upTo(v[@"question"], more ? 8000 : 400);
    if ([v[@"status"] isEqual:@"failed"]) row[@"error"] = more ? upTo(v[@"error"] ?: reason(v), 8000) : reason(v);
    NSString *report = [v[@"reply"] isKindOfClass:NSString.class] ? v[@"reply"] : @"";
    if (report.length && !active(v)) row[@"report"] = upTo([report stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], more ? 12000 : 240);
    if (!more) return row;
    if ([t[@"notice"] isKindOfClass:NSString.class]) row[@"notice"] = t[@"notice"];
    if ([v[@"answers"] isKindOfClass:NSArray.class]) row[@"answers"] = v[@"answers"];
    row[@"model"] = [v[@"model"] isKindOfClass:NSString.class] ? v[@"model"] : [t[@"model"] length] ? [NSString stringWithFormat:@"%@ %@", t[@"provider"], t[@"model"]] : @"";
    if ([t[@"effort"] length]) row[@"effort"] = t[@"effort"];
    // What was asked for and reported before, the latest first.
    NSMutableArray *earlier = [NSMutableArray array];
    for (NSUInteger i = n-1; i > 0 && earlier.count < 5; i--) [earlier addObject:@{@"question":upTo(t[@"versions"][i-1][@"prompt"], 2000), @"answer":upTo(t[@"versions"][i-1][@"reply"], 4000)}];
    row[@"earlier"] = earlier;
    return row;
}
// The jobs of a project, the latest first.
static NSArray *jobs(NSString *project, BOOL poll) {
    NSString *root = records(project, YES);
    NSMutableArray *rows = [NSMutableArray array];
    if (file(root, YES)) for (NSString *key in names(root)) {
        NSString *dir = join(root, key);
        NSMutableDictionary *t = component(key) ? readTask(dir) : nil;
        if (!t || !isJob(t)) continue;
        if (poll) refresh(project, dir, t);
        [rows addObject:jobRow(dir, t, NO)];
    }
    [rows sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"started"] ?: @0 compare:a[@"started"] ?: @0]; }];
    return rows;
}
// Takes the record of a job that has ended out of the list. What it made stays.
static BOOL forget(NSString *project, NSString *key, NSString **error) {
    NSString *dir = component(key) ? join(records(project, YES), key) : nil;
    NSDictionary *t = dir ? readTask(dir) : nil;
    int fd = t && isJob(t) ? lock(dir) : -1;
    if (fd < 0) { *error = t ? @"This background task is just being updated. Try again." : @"No such background task in this project."; return NO; }
    BOOL ends = !active([readTask(dir)[@"versions"] lastObject]) || !local(dir, t);
    if (ends) { [NSFileManager.defaultManager removeItemAtPath:dir error:nil]; unlink(binding(dir).fileSystemRepresentation); }
    else *error = @"This background task is still at work. Stop it first.";
    close(fd);
    return ends;
}
static NSString *jobSays(NSDictionary *row) {
    NSString *status = row[@"status"], *key = row[@"id"];
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@  %@  %@", key, status, row[@"label"]];
    if ([status isEqual:@"running"]) [s appendFormat:@", for %lld:%02lld", [row[@"age"] longLongValue] / 60, [row[@"age"] longLongValue] % 60];
    if (row[@"question"]) [s appendFormat:@"\n  It asks: %@\n  Answer with: bloodline job answer %@ \"...\"", row[@"question"], key];
    else if ([status isEqual:@"waiting"]) [s appendFormat:@"\n  %@ %@", ELSEWHERE, row[@"link"]];
    if (row[@"error"]) [s appendFormat:@"\n  %@\n  Go on with: bloodline job retry %@", row[@"error"], key];
    if (row[@"report"] && ![row[@"report"] isEqual:row[@"error"]]) [s appendFormat:@"\n  %@", row[@"report"]];
    if (row[@"notice"]) [s appendFormat:@"\n  %@", row[@"notice"]];
    return s;
}
// The `job` commands. Like those for assets, they run outside of the window.
static id work(NSString *project, NSDictionary *q, NSString **error) {
    NSString *action = q[@"action"], *root = records(project, YES), *key = q[@"id"];
    if ([action isEqual:@"list"]) return jobs(project, YES);
    if ([action isEqual:@"remove"]) return forget(project, key, error) ? @[] : nil;
    if ([action isEqual:@"start"] && !mkdirOne(root)) { *error = @"Can't write into the project's folder."; return nil; }
    if (![action isEqual:@"start"] && !(component(key) && isJob(readTask(join(root,key))))) { *error = @"No such background task in this project. See: bloodline job list"; return nil; }
    NSMutableDictionary *t;
    if ([@[@"start", @"iterate", @"retry"] containsObject:action]) {
        if ([action isEqual:@"iterate"]) refresh(project, join(root,key), readTask(join(root,key)));
        t = reserve(project, q, error);
        if (t) release(project, join(root,t[@"id"]), t);
    }
    else if ([action isEqual:@"answer"]) t = [reply(project,key,q[@"prompt"],YES,error) mutableCopy];
    else if ([action isEqual:@"stop"]) t = [stop(project,key,YES,[q[@"hold"] boolValue],error) mutableCopy];
    else if ([action isEqual:@"launch"]) t = [launch(project,key,YES,error) mutableCopy];
    else {
        t = readTask(join(root,key));
        // The window reads what's there. Its own looks around keep that up to date.
        if ([action isEqual:@"show"]) refresh(project, join(root,key), t);
    }
    return t && !*error ? jobRow(join(root,t[@"id"]), t, [action isEqual:@"show"] || [action isEqual:@"detail"]) : nil;
}

static NSArray *names(NSString *dir) {
    return [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}
// Folder names are labels only. The key is the first component below library/,
// shared by every version and companion file belonging to the same task.
static NSDictionary *organization(NSString *root) {
    NSString *path = join(root,@".folders.plist");
    struct stat st;
    if (lstat(path.fileSystemRepresentation,&st)) return errno == ENOENT ? @{@"folders":@[], @"items":@{}} : nil;
    if (!S_ISREG(st.st_mode)) return nil;
    NSDictionary *book = [NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:path] error:nil];
    NSArray *folders = book[@"folders"];
    NSDictionary *items = book[@"items"];
    if (![folders isKindOfClass:NSArray.class] || ![items isKindOfClass:NSDictionary.class]) return nil;
    NSSet *known = [NSSet setWithArray:folders];
    for (NSString *f in folders) {
        if (![f isKindOfClass:NSString.class] || !component(f.lastPathComponent) ||
            (f.stringByDeletingLastPathComponent.length && ![known containsObject:f.stringByDeletingLastPathComponent])) return nil;
    }
    for (NSString *f in items.allValues) if (![known containsObject:f]) return nil;
    return book;
}

static id arrange(NSString *root, NSString *folder, NSString *key, NSString *name, NSString **error) {
    NSDictionary *book = organization(root);
    if (!book) { *error = @"Can't read the library folders."; return nil; }
    NSMutableArray *folders = [book[@"folders"] mutableCopy];
    NSMutableDictionary *items = [book[@"items"] mutableCopy];
    if (folder.length && ![folders containsObject:folder]) { *error = @"That folder is gone."; return nil; }
    if (key.length) {
        if (folder.length) items[key] = folder;
        else [items removeObjectForKey:key];
    } else if (name) {
        name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!component(name) || name.length > 64) { *error = @"Use 1–64 characters, no slash, leading dot or double dots."; return nil; }
        NSString *path = folder.length ? join(folder,name) : name;
        for (NSString *f in folders) if ([f caseInsensitiveCompare:path] == NSOrderedSame) {
            *error = @"That folder already exists."; return nil;
        }
        [folders addObject:path];
        [folders sortUsingSelector:@selector(localizedStandardCompare:)];
    } else {
        for (NSString *f in folders) if ([f hasPrefix:[folder stringByAppendingString:@"/"]]) {
            *error = @"Move or remove the subfolders first."; return nil;
        }
        if (!folder.length || [items.allValues containsObject:folder]) { *error = @"Only empty folders can be removed."; return nil; }
        [folders removeObject:folder];
    }
    if (![@{@"folders":folders, @"items":items} writeToFile:join(root,@".folders.plist") atomically:YES]) {
        *error = @"Can't save the library folders."; return nil;
    }
    return @[];
}

// The window and several agents may file things at the same moment. Each of them reads all of it and writes all of it.
static int gate(NSString *root, NSString **error) {
    int fd = lock(root);
    for (int i = 0; fd < 0 && i < 200; i++) { usleep(10000); fd = lock(root); }
    if (fd < 0) *error = @"The library's folders are busy. Try again.";
    return fd;
}
static id organize(NSString *root, NSString *folder, NSString *key, NSString *name, NSString **error) {
    int fd = gate(root, error);
    if (fd < 0) return nil;
    id done = arrange(root, folder, key, name, error);
    close(fd);
    return done;
}
// The folder that somebody calls `Clips/xQc`, with those around it. What isn't there yet is made.
static NSString *folderAt(NSString *root, NSString *path, NSString **error) {
    int fd = gate(root, error);
    if (fd < 0) return nil;
    NSString *at = @"";
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        NSString *name = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!name.length) continue;
        NSString *next = at.length ? join(at,name) : name, *known = nil;
        for (NSString *f in organization(root)[@"folders"]) if ([f caseInsensitiveCompare:next] == NSOrderedSame) known = f;
        if (!known && !arrange(root,at,nil,name,error)) { at = nil; break; }
        at = known ?: next;
    }
    close(fd);
    return at;
}
// What an asset is filed under: the first part of its path in the library, which all of its versions share.
static NSString *filed(NSString *root, NSString *what) {
    NSArray *parts = what.pathComponents;
    NSString *key = parts.count > 1 && [parts[0] isEqual:@"library"] ? parts[1] : what;
    return component(key) && [key caseInsensitiveCompare:@"AGENTS.md"] != NSOrderedSame && (readTask(join(root,key)) || file(join(root,key),NO)) ? key : nil;
}

static NSDictionary *catalog(NSString *project, BOOL poll, NSString *only) {
    NSString *root = join(project, @"library");
    NSMutableArray *tasks = [NSMutableArray array], *assets = [NSMutableArray array], *loose = [NSMutableArray array], *made = [NSMutableArray array];
    if (file(root, YES)) for (NSString *key in (only.length ? @[only] : names(root))) {
        if ([key caseInsensitiveCompare:@"AGENTS.md"] == NSOrderedSame || !component(key) || (only.length && ![key isEqual:only])) continue;
        NSString *dir = join(root,key);
        NSMutableDictionary *t = readTask(dir);
        if (!t) {
            if (file(dir, NO)) {
                NSString *path = join(@"library",key);
                [loose addObject:blood(key) ? @{@"src":path, @"source":path, @"status":@"ready"} : @{@"src":path, @"status":@"ready"}];
            }
            continue;
        }
        if (poll) refresh(project,dir,t);
        [tasks addObject:t];
        NSMutableArray *rows = [NSMutableArray array];
        id began = [t[@"versions"] lastObject][@"started"];
        [made addObject:@{@"rows":rows, @"started":[began isKindOfClass:NSNumber.class] ? began : @0}];
        for (NSUInteger n = [t[@"versions"] count]; n > 0; n--) {
            NSDictionary *v = t[@"versions"][n-1];
            NSString *folder = join(dir,version(n)), *src = source(t,n);
            NSMutableDictionary *row = [@{@"id":key, @"controller":t[@"controller"], @"threadId":t[@"threadId"] ?: @"", @"version":@(n),
                @"src":src, @"status":active(v) ? @"loading" : [v[@"status"] isEqual:@"completed"] ? @"ready" : @"failed", @"label":label(t),
                @"retry":n == [t[@"versions"] count] && [v[@"status"] isEqual:@"failed"] ? @YES : @NO} mutableCopy];
            if (request(v).length) row[@"request"] = request(v);
            if (active(v)) { row[@"state"] = v[@"status"]; row[@"age"] = @(age(v)); }
            if (v[@"error"]) row[@"error"] = v[@"error"];
            else if ([row[@"status"] isEqual:@"failed"]) row[@"error"] = reason(v);
            if (v[@"question"]) row[@"question"] = v[@"question"];
            if (blood(t[@"name"])) row[@"source"] = shared(key,t[@"name"]);
            if (file(folder,YES)) {
                for (NSString *name in names(folder)) {
                    if (!component(name) || !file(join(folder,name), NO)) continue;
                    if ([name isEqual:t[@"name"]]) continue;
                    NSMutableDictionary *other = [row mutableCopy];
                    if (blood(name)) other[@"source"] = shared(key,name); else [other removeObjectForKey:@"source"];
                    other[@"src"] = join(src.stringByDeletingLastPathComponent,name);
                    other[@"status"] = @"ready";
                    other[@"retry"] = @NO;
                    for (NSString *k in @[@"error", @"state", @"age"]) [other removeObjectForKey:k];
                    [rows addObject:other];
                }
            }
            if ([row[@"status"] isEqual:@"ready"] && (!file(folder, YES) || !file(join(folder,t[@"name"]),NO))) row[@"status"] = @"missing";
            [rows addObject:row];
        }
    }
    // What was asked for last comes first. Its folder has a random name.
    [made sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) { return [b[@"started"] compare:a[@"started"]]; }];
    for (NSDictionary *t in made) [assets addObjectsFromArray:t[@"rows"]];
    [assets addObjectsFromArray:loose];
    NSDictionary *book = file(root,YES) ? organization(root) : nil;
    NSDictionary *items = book[@"items"];
    if (items.count) for (NSUInteger i = 0; i < assets.count; i++) {
        NSDictionary *row = assets[i];
        NSString *folder = items[row[@"id"] ?: [row[@"src"] lastPathComponent]];
        if (folder) {
            NSMutableDictionary *placed = [row mutableCopy];
            placed[@"folder"] = folder;
            assets[i] = placed;
        }
    }
    return @{@"tasks":tasks, @"assets":assets, @"folders":book[@"folders"] ?: @[]};
}

// One user-owned bookmark per promoted task or loose file. Never move a task,
// transfer a controller receipt, or trust a source path from another video.
static NSString *shelf(void) {
    NSString *base = NSProcessInfo.processInfo.environment[@"BLOODLINE_CONFIG"] ?: join(NSHomeDirectory(), @".bloodline");
    return join(base, @"global");
}
static NSString *bookmark(NSString *owner, NSString *key) {
    NSString *name = binding(join(join(owner,@"library"),key)).lastPathComponent;
    return join(shelf(),[name substringFromIndex:name.length - 16]);
}
static NSArray *originFor(NSString *token) {
    if (!component(token)) return nil;
    NSArray *pair = [NSArray arrayWithContentsOfFile:join(shelf(),token)];
    if (![pair isKindOfClass:NSArray.class] || pair.count != 2 || ![pair[0] isKindOfClass:NSString.class] || ![pair[0] isAbsolutePath] ||
        !component(pair[1]) || ![bookmark(pair[0],pair[1]).lastPathComponent isEqual:token]) return nil;
    return pair;
}
static BOOL promote(NSString *project, NSString *src) {
    NSString *entry = src.pathComponents.count > 1 ? src.pathComponents[1] : nil;
    if (!component(entry)) return NO;
    for (NSDictionary *row in catalog(project,NO,entry)[@"assets"]) {
        if (![row[@"src"] isEqual:src]) continue;
        NSString *key = row[@"id"] ?: src.lastPathComponent;
        NSString *path = bookmark(project,key);
        if (![NSFileManager.defaultManager createDirectoryAtPath:shelf() withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
        if (file(path,NO)) return [originFor(path.lastPathComponent) isEqual:@[project,key]];
        return [@[project,key] writeToFile:path atomically:YES];
    }
    return NO;
}

// A placed copy stays playable if the original video goes away. A reserved
// version directory survives undo and restart. Publish with no overwrite.
static BOOL receive(NSString *project, NSString *src, NSString *from, BOOL reserve) {
    NSString *dir = project;
    for (NSString *part in src.stringByDeletingLastPathComponent.pathComponents) {
        dir = join(dir,part);
        if (!(reserve ? mkdirOne(dir) : file(dir,YES))) return NO;
    }
    NSString *to = join(project,src);
    if (file(to,NO)) return YES;
    // Only the requested primary file should arrive, not all its companions.
    NSString *ticket = join(dir,@".waiting");
    if (!from) return [src writeToFile:ticket atomically:YES encoding:NSUTF8StringEncoding error:nil];
    if (!reserve && ![[NSString stringWithContentsOfFile:ticket encoding:NSUTF8StringEncoding error:nil] isEqual:src]) return NO;
    if (!file(from,NO)) return NO;
    NSString *temp = join(dir,[@"." stringByAppendingString:NSUUID.UUID.UUIDString]);
    if (![NSFileManager.defaultManager copyItemAtPath:from toPath:temp error:nil]) return NO;
    if (renamex_np(temp.fileSystemRepresentation,to.fileSystemRepresentation,RENAME_EXCL)) unlink(temp.fileSystemRepresentation);
    if (!file(to,NO)) return NO;
    if (!reserve) unlink(ticket.fileSystemRepresentation);
    return YES;
}

static NSString *foreignPath(NSString *token, NSDictionary *row, NSString *owner) {
    NSString *src = row[@"src"];
    NSString *folder = src.stringByDeletingLastPathComponent.lastPathComponent;
    if (!row[@"id"]) {
        struct stat st;
        if (lstat(join(owner,src).fileSystemRepresentation,&st)) return nil;
        folder = [NSString stringWithFormat:@"snapshot-%llu-%ld-%ld",st.st_ino,st.st_mtimespec.tv_sec,st.st_mtimespec.tv_nsec];
    }
    return join(join(join(@"library/.global",token),folder),src.lastPathComponent);
}

// Resolve only a real catalog entry. A token alone never authorizes copying
// arbitrary paths from the originating project.
static NSDictionary *resolveGlobal(NSString *src) {
    NSArray *parts = src.pathComponents;
    if (parts.count != 5 || ![src hasPrefix:@"library/.global/"]) return nil;
    NSArray *pair = originFor(parts[2]);
    if (!pair) return nil;
    for (NSDictionary *row in catalog(pair[0],NO,pair[1])[@"assets"]) {
        if ([src isEqual:foreignPath(parts[2],row,pair[0])])
            return @{@"row":row, @"path":join(pair[0],row[@"src"]), @"owner":pair[0]};
    }
    return nil;
}

// A closed owner still needs a poll, even if nobody has placed the asset.
// All tabs in this process share one refresh per interval.
static BOOL due(NSString *token) {
    static NSMutableDictionary *last;
    @synchronized(NSFileManager.defaultManager) {
        if (!last) last = [NSMutableDictionary dictionary];
        double now = NSProcessInfo.processInfo.systemUptime;
        if (last[token] && now - [last[token] doubleValue] < 1.0) return NO;
        last[token] = @(now);
        return YES;
    }
}

static NSArray *globalRows(NSString *project, BOOL poll, NSArray *localRows) {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *item in localRows) {
        NSString *key = item[@"id"] ?: [item[@"src"] lastPathComponent];
        NSMutableDictionary *row = [item mutableCopy];
        if ([originFor(bookmark(project,key).lastPathComponent) isEqual:@[project,key]]) row[@"origin"] = project.lastPathComponent;
        [rows addObject:row];
    }
    for (NSString *token in names(shelf())) {
        NSArray *pair = originFor(token);
        if (!pair || [pair[0] isEqual:project]) continue;
        NSString *owner = pair[0];
        NSString *base = join(join(project,@"library/.global"),token);
        BOOL placed = file(base,YES);
        BOOL refreshOwner = poll && due(token);
        if (poll && !placed && !refreshOwner) continue;
        for (NSDictionary *item in catalog(owner,refreshOwner,pair[1])[@"assets"]) {
            NSString *src = foreignPath(token,item,owner);
            if (!src) continue;
            NSString *path = join(owner,item[@"src"]);
            if (poll) {
                if (placed && [item[@"status"] isEqual:@"ready"] && item[@"id"])
                    receive(project,src,path,NO);
                continue;
            }
            NSMutableDictionary *row = [item mutableCopy];
            row[@"origin"] = owner.lastPathComponent;
            row[@"original"] = path;
            row[@"src"] = src;
            row[@"retry"] = @NO;
            [row removeObjectForKey:@"source"];
            [rows addObject:row];
        }
    }
    return rows;
}

static NSDictionary *importFile(NSString *root, NSString *path, NSString **error) {
    NSString *name = path.lastPathComponent;
    if ([name caseInsensitiveCompare:@"AGENTS.md"] == NSOrderedSame) { *error = @"AGENTS.md is reserved for asset instructions."; return nil; }
    if (!component(name) || !file(path, NO)) { *error = @"Give a regular file to import."; return nil; }
    NSString *stage = join(root, [@"." stringByAppendingString:NSUUID.UUID.UUIDString]);
    NSError *why;
    if (![NSFileManager.defaultManager copyItemAtPath:path toPath:stage error:&why]) { *error = why.localizedDescription; return nil; }
    for (int i = 2; renamex_np(stage.fileSystemRepresentation, join(root,name).fileSystemRepresentation, RENAME_EXCL); i++) {
        if (errno != EEXIST) { unlink(stage.fileSystemRepresentation); *error = @"Can't publish the import."; return nil; }
        name = [NSString stringWithFormat:@"%@-%d", path.lastPathComponent.stringByDeletingPathExtension,i];
        if (path.pathExtension.length) name = [name stringByAppendingPathExtension:path.pathExtension];
    }
    NSString *src = join(@"library",name);
    return blood(name) ? @{@"src":src, @"source":src, @"status":@"ready"} : @{@"src":src, @"status":@"ready"};
}

static NSData *summary(id value) {
    NSArray *items = [value isKindOfClass:NSArray.class] ? value : @[value];
    NSMutableString *s = [NSMutableString string];
    if (!items.count) [s appendString:@"Nothing here yet."];
    for (NSDictionary *item in items) {
        if (item[@"src"]) {
            [s appendFormat:@"%@  %@\n",item[@"status"],item[@"src"]];
            continue;
        }
        [s appendFormat:@"%@  %@  %@\n",item[@"id"],item[@"controller"],item[@"link"] ?: item[@"threadId"] ?: @"thread not started"];
        for (NSDictionary *v in item[@"versions"]) {
            [s appendFormat:@"  %@  %@  %@\n",v[@"status"],v[@"src"],v[@"prompt"]];
            if (v[@"notice"]) [s appendFormat:@"  %@\n",v[@"notice"]];
            if (v[@"question"]) [s appendFormat:@"  It asks: %@\n  Answer with: bloodline task answer %@ \"...\"\n",v[@"question"],item[@"id"]];
            else if ([v[@"status"] isEqual:@"waiting"]) [s appendFormat:@"  %@ %@\n",ELSEWHERE,item[@"link"] ?: @""];
            if (v[@"error"]) [s appendFormat:@"  %@\n",v[@"error"]];
            if ([v[@"status"] isEqual:@"failed"] && v[@"reply"]) [s appendFormat:@"  %@\n",v[@"reply"]];
        }
        if (item[@"notice"]) [s appendFormat:@"  %@\n",item[@"notice"]];
    }
    return [[s stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] dataUsingEncoding:NSUTF8StringEncoding];
}

static int64_t answer(NSData *data, uint8_t *out, size_t cap, BOOL bad) {
    if (!data.length || data.length > cap) return 0;
    memcpy(out,data.bytes,data.length);
    return bad ? -(int64_t)data.length : (int64_t)data.length;
}

// Direct commands run outside the window, even when the project is open.
int64_t bl_catalog(const uint8_t *p, size_t len, const uint8_t *request, size_t n, uint8_t *out, size_t cap) { @autoreleasepool {
    NSString *project = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
    NSDictionary *q = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:request length:n] options:0 error:nil];
    NSString *error, *action = q[@"action"], *root = join(project,@"library");
    id value;
    if ([q[@"job"] boolValue]) {
        value = work(project,q,&error);
        NSMutableArray *said = [NSMutableArray array];
        for (NSDictionary *row in [value isKindOfClass:NSDictionary.class] ? @[value] : value) [said addObject:jobSays(row)];
        NSString *text = said.count ? [said componentsJoinedByString:@"\n"] : [action isEqual:@"list"] ? @"No background tasks in this project." : @"Done.";
        return answer(error ? [error dataUsingEncoding:NSUTF8StringEncoding] : [q[@"json"] boolValue] ? json(value) : [text dataUsingEncoding:NSUTF8StringEncoding],out,cap,error != nil);
    }
    if ([action isEqual:@"show"] && !component(q[@"id"])) error = @"Give the task ID.";
    else if ([action isEqual:@"model"] || [action isEqual:@"project"]) {
        NSDictionary *all = settings(project,q,&error);
        NSMutableDictionary *plain = [all mutableCopy]; [plain removeObjectForKey:@"say"];
        return answer(error ? [error dataUsingEncoding:NSUTF8StringEncoding] : [q[@"json"] boolValue] ? json(plain) : [all[@"say"] dataUsingEncoding:NSUTF8StringEncoding],out,cap,error != nil);
    }
    else if (!mkdirOne(root)) error = @"Can't open the project's library folder.";
    else if ([action isEqual:@"promote"]) {
        if (!promote(project,q[@"id"])) error = @"Could not make this asset global.";
        else value = @[];
    }
    else if ([action isEqual:@"take"]) {
        NSDictionary *found = resolveGlobal(q[@"id"]);
        NSString *status = found[@"row"][@"status"];
        BOOL ready = [status isEqual:@"ready"];
        if ((!ready && ![status isEqual:@"loading"]) || !receive(project,q[@"id"],ready ? found[@"path"] : nil,YES))
            error = @"Can't place this global asset. Check the original project and available space.";
        else value = @[];
    }
    else if ([action isEqual:@"organize"] || [action isEqual:@"removeFolder"])
        value = organize(root,q[@"folder"],q[@"id"],[action isEqual:@"organize"] ? q[@"title"] : nil,&error);
    else if ([action isEqual:@"folder"]) { NSString *at = folderAt(root,q[@"folder"],&error); value = at ? @{@"folder":at} : nil; }
    else if ([action isEqual:@"file"]) {
        NSString *key = filed(root,q[@"id"]);
        if (!key) error = [NSString stringWithFormat:@"There's no asset %@ in this library.",q[@"id"]];
        else if (organize(root,q[@"folder"],key,nil,&error)) value = @{@"id":key, @"folder":q[@"folder"]};
    }
    else if ([action isEqual:@"globals"]) {
        globalRows(project,YES,nil);
        NSMutableArray *rows = [NSMutableArray array];
        for (NSDictionary *row in globalRows(project,NO,catalog(project,NO,nil)[@"assets"])) if (row[@"origin"]) [rows addObject:row];
        value = rows;
    }
    else if ([action isEqual:@"import"]) {
        value = importFile(root,q[@"id"],&error);
        if (value && [q[@"folder"] length]) organize(root,q[@"folder"],[value[@"src"] lastPathComponent],nil,&error);
    }
    else if ([@[@"start", @"iterate", @"retry"] containsObject:action]) {
        if ([action isEqual:@"iterate"] && component(q[@"id"])) {
            NSString *dir = join(root,q[@"id"]);
            refresh(project, dir, readTask(dir));
        }
        NSMutableDictionary *t = reserve(project,q,&error);
        if (t && [q[@"folder"] length] && !organize(root,q[@"folder"],t[@"id"],nil,&error)) {
            drop(join(root,t[@"id"]),t);
            t = nil;
        }
        if (t && ![q[@"hold"] boolValue]) release(project,join(root,t[@"id"]),t);
        value = t;
    }
    else if ([action isEqual:@"release"] || [action isEqual:@"drop"]) {
        NSString *dir = component(q[@"id"]) ? join(root,q[@"id"]) : nil;
        NSMutableDictionary *t = dir && held >= 0 ? readTask(dir) : nil;
        if (!t) error = @"This task isn't reserved.";
        else if ([action isEqual:@"drop"]) { drop(dir,t); value = @[]; }
        else { release(project,dir,t); if ([q[@"clip"] length]) t[@"clip"] = q[@"clip"]; value = t; }
    }
    else if ([action isEqual:@"answer"]) value = reply(project,q[@"id"],q[@"prompt"],NO,&error);
    else if ([action isEqual:@"usual"]) { NSArray *now = chosenModel(); value = now ? @{@"provider":now[0], @"model":now[1]} : @{}; }
    else if ([action isEqual:@"stop"]) value = stop(project,q[@"id"],NO,NO,&error);
    else if ([action isEqual:@"detail"]) { value = detail(project,q[@"id"]); if (!value) error = @"This asset isn't in the library any more."; }
    else if ([action isEqual:@"launch"]) value = launch(project,q[@"id"],NO,&error);
    else {
        if ([action isEqual:@"assets"]) globalRows(project,YES,nil);
        NSDictionary *c = catalog(project,YES,q[@"id"]);
        if ([action isEqual:@"show"]) {
            value = [c[@"tasks"] firstObject];
            if (!value) error = @"No such task in this project.";
        } else value = c[action];
    }
    return answer(error ? [error dataUsingEncoding:NSUTF8StringEncoding] : [q[@"json"] boolValue] ? json(value) : summary(value),out,cap,error != nil);
} }

// The window consumes snapshots. No process launch, wait, or file enumeration on the frame loop.
// T3 Code can take seconds to answer. The rows don't wait for it, so a new one shows at once and its time goes on.
static struct { _Atomic(bool) busy, asking; unsigned tick; NSString *project; NSData *assets; } seen[SEATS];
int64_t bl_catalog_poll(const uint8_t *p, size_t len, uint8_t *out, size_t cap) { @autoreleasepool {
    int k = bl_at;
    if (atomic_exchange(&seen[k].busy,true)) return 0;
    NSString *project = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
    // The seat may have been somebody else's a moment ago.
    int64_t count = [seen[k].project isEqual:project] ? answer(seen[k].assets,out,cap,NO) : 0;
    if (seen[k].tick++ % 6 == 0 && !atomic_exchange(&seen[k].asking,true))
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
            // Jobs first: somebody may wait for their questions and reports.
            jobs(project,YES);
            catalog(project,YES,nil);
            globalRows(project,YES,nil);
            atomic_store(&seen[k].asking,false);
        } });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        NSDictionary *snapshot = catalog(project,NO,nil);
        // The window shows the latest ones. `job list` has all of them.
        NSArray *working = jobs(project,NO);
        if (working.count > 60) working = [working subarrayWithRange:NSMakeRange(0,60)];
        seen[k].assets = json(@{@"assets":globalRows(project,NO,snapshot[@"assets"]), @"folders":snapshot[@"folders"], @"jobs":working});
        seen[k].project = project;
        atomic_store(&seen[k].busy,false);
    } });
    return count;
} }

// What stands in for a file that a task hasn't delivered: its label, how the task is doing and for how long.
// Nothing for any other missing file.
int64_t bl_ghost(const uint8_t *p, size_t len, const uint8_t *s, size_t n, uint8_t *out, size_t cap) { @autoreleasepool {
    NSString *root = join([[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding],@"library");
    NSString *src = [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding];
    NSArray *parts = src.pathComponents;
    NSString *placed = src;
    if ([src hasPrefix:@"library/.global/"]) {
        if (parts.count != 5 || !component(parts[3]) || !component(parts[4])) return 0;
        NSArray *pair = originFor(parts[2]);
        if (!pair) return 0;
        root = join(pair[0],@"library");
        src = join(join(join(@"library",pair[1]),parts[3]),parts[4]);
        parts = src.pathComponents;
    }
    if (parts.count != 4 || !component(parts[1]) || !file(root,YES)) return 0;
    NSDictionary *t = readTask(join(root,parts[1])), *v;
    NSUInteger count = [t[@"versions"] count];
    for (NSUInteger i = 1; i <= count; i++) if ([src isEqual:source(t,i)]) v = t[@"versions"][i-1];
    if (!v && t && blood(t[@"name"]) && [src isEqual:shared(t[@"id"],t[@"name"])]) v = [t[@"versions"] lastObject];
    if (![placed isEqual:src] && [v[@"status"] isEqual:@"completed"] && file(join(root.stringByDeletingLastPathComponent,src),NO)) {
        NSDictionary *g = @{@"src":placed, @"task":t[@"id"], @"label":label(t), @"status":@"running"};
        return answer(json(g),out,cap,NO);
    }
    if (!v || !(active(v) || [v[@"status"] isEqual:@"failed"])) return 0;
    NSMutableDictionary *g = [@{@"src":placed, @"task":t[@"id"], @"label":label(t), @"status":v[@"status"], @"age":@(age(v)), @"error":reason(v)} mutableCopy];
    if (active(v) && [v[@"question"] isKindOfClass:NSString.class]) g[@"question"] = v[@"question"];
    for (NSString *k in @[@"w", @"h"]) if ([t[k] isKindOfClass:NSNumber.class] && [t[k] intValue] > 0) g[k] = t[k];
    return answer(json(g),out,cap,NO);
} }

// Resolve a library entry to its editable file, including tasks created before
// editable assets. Never use a published version as the working copy.
static NSString *workingSource(NSString *project, NSString *src) {
    NSArray *parts = src.pathComponents;
    NSString *name = src.lastPathComponent;
    if (![parts.firstObject isEqual:@"library"] || !blood(name) || !file(join(project,@"library"),YES)) return nil;
    for (NSString *part in parts) if (!component(part)) return nil;
    if (parts.count == 2) return file(join(project,src),NO) ? src : nil;
    if (parts.count != 4) return nil;
    NSString *dir = join(join(project,@"library"),parts[1]);
    NSDictionary *task = readTask(dir);
    if (!task) return nil;
    NSUInteger n = [task[@"versions"] count];
    NSString *canonical = shared(parts[1],name);
    if (![src isEqual:canonical]) {
        NSUInteger index = [parts[2] hasPrefix:@"v"] ? [[parts[2] substringFromIndex:1] integerValue] : 0;
        if (!index || index > n || ![parts[2] isEqual:version(index)]) return nil;
        if (!(index == n && active([task[@"versions"] lastObject]) && [task[@"name"] isEqual:name]) &&
            (!file(join(dir,version(index)),YES) || !file(join(project,src),NO))) return nil;
    }
    if (file(join(dir,@"source"),YES) && file(join(project,canonical),NO)) return canonical;
    for (NSUInteger i = n; i > 0; i--) {
        NSString *folder = join(dir,version(i));
        if (!file(folder,YES) || !file(join(folder,name),NO)) continue;
        // Initialization only. Concurrent edits always win.
        if (!mkdirOne(join(dir,@"source"))) return nil;
        [NSFileManager.defaultManager copyItemAtPath:join(folder,name) toPath:join(project,canonical) error:nil];
        return file(join(project,canonical),NO) ? canonical : nil;
    }
    return active([task[@"versions"] lastObject]) && [task[@"name"] isEqual:name] ? canonical : nil;
}

// A fresh path keeps undo/redo and unrelated blocks independent, even across
// simultaneous commands or repeated edits of a clip with the same name.
uint64_t bl_asset_file(const uint8_t *p, size_t len, const uint8_t *s, size_t n, uint32_t mode, uint8_t *out, size_t cap) { @autoreleasepool {
    NSString *project = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
    NSString *src = [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding];
    NSString *path;
    if (!mode) path = workingSource(project,src);
    else {
        if (!blood(src) || src.isAbsolutePath) return 0;
        NSString *from = project;
        for (NSString *part in src.pathComponents) {
            if (![part isEqual:@".pins"] && !component(part)) return 0;
            from = join(from,part);
            if ([NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:from error:nil]) return 0;
        }
        if (!file(from,NO)) return 0;
        NSString *folder = mode == 1 ? @"library/.pins" : @"clips/overrides";
        if (!mkdirOne(join(project,folder.stringByDeletingLastPathComponent)) || !mkdirOne(join(project,folder))) return 0;
        NSString *unique = join(folder,NSUUID.UUID.UUIDString.lowercaseString);
        if (mkdir(join(project,unique).fileSystemRepresentation,0755)) return 0;
        path = join(unique,src.lastPathComponent);
        if (![NSFileManager.defaultManager copyItemAtPath:from toPath:join(project,path) error:nil]) return 0;
    }
    NSData *data = [path dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length || data.length > cap) return 0;
    memcpy(out,data.bytes,data.length);
    return data.length;
} }

/// Honor the user's editor for Blood files. Plain text is the fallback on a
/// Mac without a .blood association.
void bl_edit_source(const uint8_t *p, size_t len) { @autoreleasepool {
    NSString *path = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
    if (!blood(path) || !file(path,NO)) return;
    NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    NSURL *url = [NSURL fileURLWithPath:path];
    NSURL *app = [ws URLForApplicationToOpenURL:url] ?: [ws URLForApplicationWithBundleIdentifier:@"com.apple.TextEdit"];
    if (app) [ws openURLs:@[url] withApplicationAtURL:app configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil];
    else [ws activateFileViewerSelectingURLs:@[url]];
} }

// A video of its own that begins like this one. The files are clones, so this is quick and takes no room.
static NSString *copyProject(NSString *from, NSString *to) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *why;
    if (!file(join(from, @"project.json"), NO)) return [NSString stringWithFormat:@"There's no project in %@.", from];
    if ([[to stringByAppendingString:@"/"] hasPrefix:[from stringByAppendingString:@"/"]]) return @"A copy can't be inside the project.";
    if ([fm fileExistsAtPath:to]) return [NSString stringWithFormat:@"%@ is there already.", to];
    NSString *part = join(to.stringByDeletingLastPathComponent, [NSString stringWithFormat:@".%@.part", NSUUID.UUID.UUIDString]);
    if (mkdir(part.fileSystemRepresentation, 0755)) return [NSString stringWithFormat:@"Can't write to %@.", to.stringByDeletingLastPathComponent];
    NSString *movie = [from.lastPathComponent stringByAppendingPathExtension:@"mp4"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:from error:nil]) {
        // The finished movie is the other video's, and so are its history and the agents that work on it.
        if ([@[@".git", @".DS_Store", JOBS, movie] containsObject:name]) continue;
        if (![fm copyItemAtPath:join(from,name) toPath:join(part,name) error:&why]) { [fm removeItemAtPath:part error:nil]; return why.localizedDescription; }
    }
    NSMutableArray *made = [NSMutableArray array];
    NSString *library = join(part, @"library");
    if (file(library, YES)) for (NSString *key in names(library)) {
        NSString *dir = join(library,key), *origin = join(join(from,@"library"),key), *home = join(join(to,@"library"),key);
        NSMutableDictionary *t = readTask(dir);
        if (!t || !local(origin, readTask(origin) ?: t)) continue;
        [fm removeItemAtPath:join(dir, @".message") error:nil];
        // Another version from here gets a thread of its own, which finds the earlier ones as files.
        [t removeObjectForKey:@"threadId"];
        [t removeObjectForKey:@"link"];
        [t removeObjectForKey:@"fresh"];
        NSMutableDictionary *v = [t[@"versions"] lastObject];
        [v removeObjectForKey:@"settlementPending"];
        NSUInteger n = [t[@"versions"] count];
        BOOL missing = !file(join(join(dir, version(n)), t[@"name"]), NO);
        if (active(v) || ([v[@"status"] isEqual:@"completed"] && missing && [fm fileExistsAtPath:join(join(origin, version(n)), t[@"name"])])) {
            // Only the first project can answer. This one hears of it when the file is there.
            v[@"status"] = @"running"; [v removeObjectForKey:@"question"];
            if (!t[@"follow"]) t[@"follow"] = origin;
            [fm removeItemAtPath:inbox(dir, n, v) error:nil];
        }
        if (!save(dir, t) || !remember(home, t)) { [fm removeItemAtPath:part error:nil]; return @"Can't copy the project's tasks."; }
        [made addObject:binding(home)];
    }
    if (renamex_np(part.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL)) {
        for (NSString *path in made) [fm removeItemAtPath:path error:nil];
        [fm removeItemAtPath:part error:nil];
        return [NSString stringWithFormat:@"Can't make %@.", to];
    }
    return nil;
}
/// 0 if it worked. Otherwise how long the reason is.
int64_t bl_copy_project(const uint8_t *p, size_t len, const uint8_t *q, size_t n, uint8_t *out, size_t cap) { @autoreleasepool {
    NSString *why = copyProject([[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding], [[NSString alloc] initWithBytes:q length:n encoding:NSUTF8StringEncoding]);
    return why ? answer([why dataUsingEncoding:NSUTF8StringEncoding], out, cap, NO) : 0;
} }
