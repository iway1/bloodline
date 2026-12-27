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
static NSString *inbox(NSString *dir, NSUInteger n) { return join(dir, [@"." stringByAppendingString:version(n)]); }
static NSString *source(NSDictionary *t, NSUInteger n) {
    return join(join(join(@"library", t[@"id"]), version(n)), t[@"name"]);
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
static int lock(NSString *dir) {
    int fd = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd >= 0 && flock(fd, LOCK_EX | LOCK_NB)) { close(fd); return -1; }
    return fd;
}

// The finished files of a version, from its inbox to where they stay. What it answers is the version's status, or
// nothing if it couldn't be done now.
static NSString *publish(NSString *dir, NSMutableDictionary *t, NSMutableDictionary *v, NSString *reply) {
    NSUInteger n = [t[@"versions"] count];
    NSString *stage = inbox(dir, n), *dest = join(dir, version(n));
    if (file(stage, YES)) {
        // A text-only job can answer in the thread instead of writing a file.
        if ([t[@"text"] boolValue] && [reply length])
            [[reply dataUsingEncoding:NSUTF8StringEncoding] writeToFile:join(stage, t[@"name"]) options:NSDataWritingWithoutOverwriting error:nil];
        if (renamex_np(stage.fileSystemRepresentation, dest.fileSystemRepresentation, RENAME_EXCL)) return nil;
    }
    if (!file(dest, YES) || !file(join(dest, t[@"name"]), NO)) {
        v[@"error"] = [NSString stringWithFormat:@"Finished without %@.", t[@"name"]];
        return @"failed";
    }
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
        NSString *stage = inbox(dir, n), *made = join(from, version(n)), *status = @"failed";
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
        // A decision can end a T3 turn without completing the asset. An
        // answer sent directly in T3 continues this version in a new run.
        if ([status isEqual:@"completed"] && [update[@"reply"] rangeOfString:@"(?m)^[ \\t*_#>`]*BLOODLINE QUESTION:"
                options:NSRegularExpressionSearch].location != NSNotFound) {
            status = @"waiting";
            if ([update[@"latest"] length] && ![update[@"latest"] isEqual:v[@"runId"]]) {
                v[@"runId"] = update[@"latest"];
                status = @"running";
            }
        }
        if ([status isEqual:@"completed"]) {
            status = publish(dir, t, v, update[@"reply"]);
            if (!status) { t[@"notice"] = @"Couldn't publish the task output."; close(fd); return; }
        }
        v[@"status"] = status;
        if (!active(v)) v[@"reply"] = update[@"reply"];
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
    NSString *global = NSProcessInfo.processInfo.environment[@"BLOODLINE_CONFIG"] ?: join(NSHomeDirectory(), @".bloodline");
    NSMutableString *text = [NSMutableString stringWithFormat:
        @"Asset tool executable (quote this path and run each subcommand with --help for options): %@\n"
         "Commands: capture GAME TICK_OR_RANGE (60 ticks/sec, e.g. 300..600), reaction PROMPT, narrate TEXT.\n"
         "Use capture for Vibe Party game PNGs or MP4s, reaction for Seedance 2.5 drafts via fal, "
         "and narrate for ElevenLabs Turbo v2.5 via fal MP3s. Pass the exact primary path as --output. "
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
static NSMutableDictionary *reserve(NSString *project, NSDictionary *q, NSString **error) {
    NSString *root = join(project, @"library"), *action = q[@"action"];
    NSString *rules = guidance(q[@"root"], root, error);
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
        *error = active([readTask(dir)[@"versions"] lastObject]) ? @"This task is still running. See task show first." : @"No such task or another request is updating it.";
        return nil;
    }
    BOOL good = NO;
    @try {
        NSMutableDictionary *t;
        if (fresh) {
            BOOL plain = ![q[@"output"] length];
            NSString *name = plain ? @"result.md" : q[@"output"];
            if (!component(name)) { *error = @"--output needs a filename without folders."; return nil; }
            t = [@{@"id":key, @"controller":@"t3", @"name":name, @"text":@(plain), @"title":q[@"title"], @"versions":[NSMutableArray array]} mutableCopy];
            for (NSString *k in @[@"label", @"provider", @"model"]) if ([q[k] length]) t[k] = q[k];
            if ([q[@"w"] intValue] > 0) { t[@"w"] = q[@"w"]; t[@"h"] = q[@"h"]; }
        } else {
            t = readTask(dir);
            [t removeObjectForKey:@"follow"];
            if (!t || !local(dir, t)) { *error = @"No local controller for this task."; return nil; }
            NSString *status = [t[@"versions"] lastObject][@"status"];
            if (active([t[@"versions"] lastObject])) { *error = @"This task is still running. See task show first."; return nil; }
            if (retry && ![status isEqual:@"failed"]) { *error = @"Only a failed task can be retried. Use task iterate for another version."; return nil; }
        }
        if (blood(t[@"name"])) t[@"source"] = shared(key,t[@"name"]);
        if (!bl_controller(t[@"controller"], project)) { *error = @"This controller isn't installed."; return nil; }
        NSUInteger n = [t[@"versions"] count] + (retry ? 0 : 1);
        NSString *stage = inbox(dir, n), *dest = join(dir, version(n));
        // A retry fills the same path, so blocks that wait for it need no edit.
        BOOL reuse = retry && (file(stage, YES) || (file(dest, YES) && !file(join(dest, t[@"name"]), NO) &&
            !renamex_np(dest.fileSystemRepresentation, stage.fileSystemRepresentation, RENAME_EXCL)));
        if (!reuse && mkdir(stage.fileSystemRepresentation, 0755)) { *error = @"Can't reserve the next version."; return nil; }
        NSMutableDictionary *failed = retry ? [t[@"versions"] lastObject] : nil;
        NSString *prompt = retry ? failed[@"prompt"] : q[@"prompt"];
        NSString *previous = n == 1 ? @"" : [NSString stringWithFormat:@"Previous published versions are in %@ (v1, v2, etc.). ",dir];
        if (retry) previous = [previous stringByAppendingString:@"The last attempt at this version failed, so do it again. "];
        if (again && blood(t[@"name"])) previous = [previous stringByAppendingFormat:@"Use the editable asset at %@ as your starting point if present. ", join(project,t[@"source"])];
        NSString *message = [NSString stringWithFormat:
            @"Bloodline background task, version %lu. Video project (absolute path): %@\n%@"
             "Even if your working directory differs, write the deliverables only in this video project. Leave project.json, other files and previous versions untouched. "
             "Put all new outputs directly in this existing absolute folder: %@\n"
             "Primary output: %@. %@\n\n%@",
             (unsigned long)n, project, previous, stage, join(stage, t[@"name"]),
             [t[@"text"] boolValue] ? @"For a text answer simply reply in this thread." : @"Write the finished file there before replying.", [rules stringByAppendingString:prompt]];
        NSDictionary *v = @{@"runId":@"", @"prompt":prompt, @"status":@"starting", @"started":@((long long)NSDate.date.timeIntervalSince1970), @"src":source(t,n), @"version":@(n)};
        [[t[@"versions"] lastObject] removeObjectForKey:@"settlementPending"];
        if (retry) [t[@"versions"] removeLastObject];
        [t[@"versions"] addObject:[v mutableCopy]];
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
        const char *args[] = {me, "--project", project.fileSystemRepresentation, "task", "launch", [t[@"id"] UTF8String], NULL};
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
    rmdir(inbox(dir, n).fileSystemRepresentation);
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
static NSDictionary *launch(NSString *project, NSString *key, NSString **error) {
    NSString *dir = join(join(project, @"library"), key);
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
        NSString *thread = t[@"threadId"];
        if (![t[@"title"] length]) t[@"title"] = [@"Bloodline · " stringByAppendingString:t[@"name"]];
        NSDictionary *handle = thread ? [agent resume:thread message:message error:&why] : [agent start:message options:t error:&why];
        if (!handle) return fail(dir, t, why ?: @"T3 Code didn't start the task.");
        if (!component(handle[@"threadId"]) || ![handle[@"runId"] isKindOfClass:NSString.class] || ![handle[@"runId"] length] ||
            (thread && ![handle[@"threadId"] isEqual:thread])) return fail(dir, t, @"The controller didn't confirm the run. Check T3 Code before retrying.");
        t[@"threadId"] = handle[@"threadId"];
        if ([handle[@"link"] isKindOfClass:NSString.class]) t[@"link"] = handle[@"link"];
        NSMutableDictionary *v = [t[@"versions"] lastObject];
        v[@"runId"] = handle[@"runId"];
        v[@"status"] = @"running";
        if (!remember(dir, t) || !save(dir, t)) *error = [NSString stringWithFormat:@"Started %@ but couldn't save the task.", t[@"threadId"]];
        return t;
    } @finally { close(fd); }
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

static id organize(NSString *root, NSString *folder, NSString *key, NSString *name, NSString **error) {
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
            return @{@"row":row, @"path":join(pair[0],row[@"src"])};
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
    if ([action isEqual:@"show"] && !component(q[@"id"])) error = @"Give the task ID.";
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
    else if ([action isEqual:@"import"]) value = importFile(root,q[@"id"],&error);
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
    else if ([action isEqual:@"launch"]) value = launch(project,q[@"id"],&error);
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
            catalog(project,YES,nil);
            globalRows(project,YES,nil);
            atomic_store(&seen[k].asking,false);
        } });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        NSDictionary *snapshot = catalog(project,NO,nil);
        seen[k].assets = json(@{@"assets":globalRows(project,NO,snapshot[@"assets"]), @"folders":snapshot[@"folders"]});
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
        // The finished movie is the other video's, and so is its history.
        if ([@[@".git", @".DS_Store", movie] containsObject:name]) continue;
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
        NSMutableDictionary *v = [t[@"versions"] lastObject];
        [v removeObjectForKey:@"settlementPending"];
        NSUInteger n = [t[@"versions"] count];
        BOOL missing = !file(join(join(dir, version(n)), t[@"name"]), NO);
        if (active(v) || ([v[@"status"] isEqual:@"completed"] && missing && [fm fileExistsAtPath:join(join(origin, version(n)), t[@"name"])])) {
            if (!active(v)) v[@"status"] = @"running";
            if (!t[@"follow"]) t[@"follow"] = origin;
            [fm removeItemAtPath:inbox(dir, n) error:nil];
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
