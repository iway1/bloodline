// A library is ordinary files. One folder per agent task, with a record and a
// private inbox for each unfinished version. Only the editor's "add" edits a video.
#import "controller.h"
#include <stdatomic.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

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
        ![t[@"text"] isKindOfClass:NSNumber.class] || !component(t[@"threadId"]) || !component(t[@"controller"]) || !component(t[@"name"]) ||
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
static BOOL active(NSDictionary *v) { return [v[@"status"] isEqual:@"running"] || [v[@"status"] isEqual:@"waiting"]; }

// Never let opening a downloaded project query unrelated local threads or send
// follow-ups to them. Bind a handle to the project where it was started.
static NSString *binding(NSString *dir) {
    NSString *base = NSProcessInfo.processInfo.environment[@"BLOODLINE_CACHES"] ?:
        [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Bloodline"];
    return join(join(base, @"controllers"), dir.lastPathComponent);
}
static NSArray *identity(NSString *dir, NSDictionary *t) { return @[dir, t[@"controller"], t[@"threadId"]]; }
static BOOL local(NSString *dir, NSDictionary *t) {
    NSData *receipt = [NSData dataWithContentsOfFile:binding(dir)];
    return receipt && [identity(dir,t) isEqual:[NSJSONSerialization JSONObjectWithData:receipt options:0 error:nil]];
}

static void refresh(NSString *project, NSString *dir, NSMutableDictionary *t) {
    NSMutableDictionary *v = [t[@"versions"] lastObject];
    if (!active(v)) return;
    if (!local(dir, t)) { t[@"notice"] = @"This controller belongs to another project or computer."; return; }
    NSString *error;
    NSDictionary *update = [bl_controller(t[@"controller"], project) inspect:t[@"threadId"] run:v[@"runId"] error:&error];
    if (!update) { t[@"notice"] = error ?: @"Unknown controller."; return; }
    // A simultaneous poll or iteration may already have advanced the record.
    int fd = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0) return;
    if (flock(fd, LOCK_EX | LOCK_NB)) { close(fd); return; }
    NSDictionary *current = readTask(dir);
    if ([current isEqual:t]) {
        NSString *status = update[@"status"];
        if ([update[@"link"] isKindOfClass:NSString.class]) t[@"link"] = update[@"link"];
        if ([status isEqual:@"completed"]) {
            NSUInteger n = [t[@"versions"] count];
            NSString *stage = inbox(dir, n), *dest = join(dir, version(n));
            if (file(stage, YES)) {
                // A text-only job can answer in the thread instead of writing a file.
                if ([t[@"text"] boolValue] && [update[@"reply"] length])
                    [[update[@"reply"] dataUsingEncoding:NSUTF8StringEncoding] writeToFile:join(stage, t[@"name"]) options:NSDataWritingWithoutOverwriting error:nil];
                if (renamex_np(stage.fileSystemRepresentation, dest.fileSystemRepresentation, RENAME_EXCL)) {
                    t[@"notice"] = @"Couldn't publish the task output.";
                    close(fd);
                    return;
                }
            }
            if (!file(dest, YES) || !file(join(dest, t[@"name"]), NO)) {
                status = @"failed";
                v[@"error"] = [NSString stringWithFormat:@"Finished without %@.", t[@"name"]];
            }
        }
        v[@"status"] = status;
        if (!active(v)) v[@"reply"] = update[@"reply"];
        if (![current isEqual:t] && !save(dir, t)) t[@"notice"] = @"Couldn't save task status.";
    } else if (current) { [t setDictionary:current]; }
    close(fd);
}

static NSDictionary *launch(NSString *project, NSDictionary *q, NSString **error) {
    NSString *root = join(project, @"library");
    BOOL again = [q[@"action"] isEqual:@"iterate"];
    NSString *key = again ? q[@"id"] : NSUUID.UUID.UUIDString.lowercaseString;
    if (!component(key) || ![q[@"prompt"] length]) { *error = @"Give the task a prompt and, for an iteration, its asset ID."; return nil; }
    NSString *dir = join(root, key);
    if (!again && mkdir(dir.fileSystemRepresentation, 0755)) { *error = @"Can't create the task folder."; return nil; }
    int fd = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (fd < 0 || flock(fd, LOCK_EX | LOCK_NB)) {
        if (fd >= 0) close(fd);
        *error = @"No such task or another request is updating it."; return nil;
    }
    @try {
        NSMutableDictionary *t;
        if (again) {
            t = readTask(dir);
            if (!t || !local(dir, t)) { *error = @"No local controller for this task."; return nil; }
            if (active([t[@"versions"] lastObject])) { *error = @"This task is still running. See task show first."; return nil; }
        } else {
            BOOL plain = ![q[@"output"] length];
            NSString *name = plain ? @"result.md" : q[@"output"];
            if (!component(name)) { *error = @"--output needs a filename without folders."; return nil; }
            t = [@{@"id":key, @"controller":@"t3", @"name":name, @"text":@(plain), @"versions":[NSMutableArray array]} mutableCopy];
        }
        id<BLController> agent = bl_controller(t[@"controller"], project);
        if (!agent) { *error = @"This controller isn't installed."; return nil; }
        NSUInteger n = [t[@"versions"] count] + 1;
        NSString *stage = inbox(dir, n);
        if (mkdir(stage.fileSystemRepresentation, 0755)) { *error = @"Can't reserve the next version."; return nil; }
        NSString *previous = n == 1 ? @"" : [NSString stringWithFormat:@"Previous published versions are in %@ (v1, v2, etc.). ",dir];
        NSString *message = [NSString stringWithFormat:
            @"Bloodline background task, version %lu. Video project (absolute path): %@\n%@"
             "Even if your working directory differs, work only in this video project. Leave project.json, other files and previous versions untouched. "
             "Put all new outputs directly in this existing absolute folder: %@\n"
             "Primary output: %@. %@\n\n%@",
             (unsigned long)n, project, previous, stage, join(stage, t[@"name"]),
             [t[@"text"] boolValue] ? @"For a text answer simply reply in this thread." : @"Write the finished file there before replying.", q[@"prompt"]];
        NSDictionary *handle = again ? [agent resume:t[@"threadId"] message:message error:error] : [agent start:message options:q error:error];
        if (!handle) { rmdir(stage.fileSystemRepresentation); return nil; }
        if (!component(handle[@"threadId"]) || ![handle[@"runId"] isKindOfClass:NSString.class] || ![handle[@"runId"] length] ||
            (again && ![handle[@"threadId"] isEqual:t[@"threadId"]])) {
            *error = @"The controller didn't confirm the run. Check T3 Code before retrying."; return nil;
        }
        t[@"threadId"] = handle[@"threadId"];
        if ([handle[@"link"] isKindOfClass:NSString.class]) t[@"link"] = handle[@"link"];
        [t[@"versions"] addObject:@{@"runId":handle[@"runId"], @"prompt":q[@"prompt"], @"status":@"running", @"src":source(t,n), @"version":@(n)}];
        [NSFileManager.defaultManager createDirectoryAtPath:binding(dir).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        if (!save(dir,t) || ![json(identity(dir,t)) writeToFile:binding(dir) atomically:YES]) {
            *error = [NSString stringWithFormat:@"Started %@ but couldn't save the task.", t[@"threadId"]]; return nil;
        }
        return t;
    } @finally { close(fd); if (!again) rmdir(dir.fileSystemRepresentation); }
}

static NSArray *names(NSString *dir) {
    return [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}
static NSDictionary *catalog(NSString *project, BOOL poll, NSString *only) {
    NSString *root = join(project, @"library");
    NSMutableArray *tasks = [NSMutableArray array], *assets = [NSMutableArray array];
    if (file(root, YES)) for (NSString *key in names(root)) {
        if (!component(key) || (only.length && ![key isEqual:only])) continue;
        NSString *dir = join(root,key);
        NSMutableDictionary *t = readTask(dir);
        if (!t) {
            if (file(dir, NO)) [assets addObject:@{@"src":join(@"library",key), @"status":@"ready"}];
            continue;
        }
        if (poll) refresh(project,dir,t);
        [tasks addObject:t];
        for (NSUInteger n = [t[@"versions"] count]; n > 0; n--) {
            NSDictionary *v = t[@"versions"][n-1];
            NSString *folder = join(dir,version(n)), *src = source(t,n);
            NSMutableDictionary *row = [@{@"id":key, @"controller":t[@"controller"], @"threadId":t[@"threadId"], @"version":@(n),
                @"src":src, @"status":active(v) ? @"loading" : [v[@"status"] isEqual:@"completed"] ? @"ready" : @"failed"} mutableCopy];
            if (file(folder,YES)) {
                for (NSString *name in names(folder)) {
                    if (!component(name) || !file(join(folder,name), NO)) continue;
                    if ([name isEqual:t[@"name"]]) continue;
                    NSMutableDictionary *other = [row mutableCopy];
                    other[@"src"] = join(src.stringByDeletingLastPathComponent,name);
                    other[@"status"] = @"ready";
                    [assets addObject:other];
                }
            }
            if ([row[@"status"] isEqual:@"ready"] && (!file(folder, YES) || !file(join(folder,t[@"name"]),NO))) row[@"status"] = @"missing";
            [assets addObject:row];
        }
    }
    return @{@"tasks":tasks, @"assets":assets};
}

static NSDictionary *importFile(NSString *root, NSString *path, NSString **error) {
    NSString *name = path.lastPathComponent;
    if (!component(name) || !file(path, NO)) { *error = @"Give a regular file to import."; return nil; }
    NSString *stage = join(root, [@"." stringByAppendingString:NSUUID.UUID.UUIDString]);
    NSError *why;
    if (![NSFileManager.defaultManager copyItemAtPath:path toPath:stage error:&why]) { *error = why.localizedDescription; return nil; }
    for (int i = 2; renamex_np(stage.fileSystemRepresentation, join(root,name).fileSystemRepresentation, RENAME_EXCL); i++) {
        if (errno != EEXIST) { unlink(stage.fileSystemRepresentation); *error = @"Can't publish the import."; return nil; }
        name = [NSString stringWithFormat:@"%@-%d", path.lastPathComponent.stringByDeletingPathExtension,i];
        if (path.pathExtension.length) name = [name stringByAppendingPathExtension:path.pathExtension];
    }
    return @{@"src":join(@"library",name), @"status":@"ready"};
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
        [s appendFormat:@"%@  %@  %@\n",item[@"id"],item[@"controller"],item[@"link"] ?: item[@"threadId"]];
        for (NSDictionary *v in item[@"versions"]) {
            [s appendFormat:@"  %@  %@  %@\n",v[@"status"],v[@"src"],v[@"prompt"]];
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
    else if ([action isEqual:@"import"]) value = importFile(root,q[@"id"],&error);
    else if ([action isEqual:@"start"] || [action isEqual:@"iterate"]) {
        if ([action isEqual:@"iterate"] && component(q[@"id"])) {
            NSString *dir = join(root,q[@"id"]);
            refresh(project, dir, readTask(dir));
        }
        value = launch(project,q,&error);
    }
    else {
        NSDictionary *c = catalog(project,YES,q[@"id"]);
        if ([action isEqual:@"show"]) {
            value = [c[@"tasks"] firstObject];
            if (!value) error = @"No such task in this project.";
        } else value = c[action];
    }
    return answer(error ? [error dataUsingEncoding:NSUTF8StringEncoding] : [q[@"json"] boolValue] ? json(value) : summary(value),out,cap,error != nil);
} }

// The window consumes snapshots. No process launch, wait, or file enumeration on the frame loop.
static _Atomic(bool) busy;
static NSData *snapshot;
int64_t bl_catalog_poll(const uint8_t *p, size_t len, uint8_t *out, size_t cap) { @autoreleasepool {
    if (atomic_exchange(&busy,true)) return 0;
    NSString *project = [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding];
    int64_t count = answer(snapshot,out,cap,NO);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{ @autoreleasepool {
        static unsigned tick;
        snapshot = json(catalog(project,tick++ % 6 == 0,nil)[@"assets"]);
        atomic_store(&busy,false);
    } });
    return count;
} }

// Only paths reserved by a live task may be added before the file exists.
int32_t bl_pending(const uint8_t *p, size_t len, const uint8_t *s, size_t n) { @autoreleasepool {
    NSString *root = join([[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding],@"library");
    NSString *src = [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding];
    NSArray *parts = src.pathComponents;
    if (parts.count != 4 || !component(parts[1]) || !file(root,YES)) return 0;
    NSDictionary *t = readTask(join(root,parts[1]));
    return t && active([t[@"versions"] lastObject]) && [src isEqual:source(t,[t[@"versions"] count])];
} }
