#import "controller.h"

@interface BLT3 : NSObject <BLController>
@property NSString *project;
@end

id<BLController> bl_controller(NSString *name, NSString *project) {
    if (![name isEqual:@"t3"]) return nil;
    BLT3 *agent = [BLT3 new];
    agent.project = project;
    return agent;
}

@implementation BLT3
// Only short control requests. The T3 server owns the work even after Bloodline quits.
- (NSData *)call:(NSArray *)args error:(NSString **)error {
    NSTask *task = [NSTask new];
    NSString *bin = NSProcessInfo.processInfo.environment[@"BLOODLINE_T3"] ?: [NSHomeDirectory() stringByAppendingPathComponent:@"bin/t3"];
    task.executableURL = [NSURL fileURLWithPath:bin];
    task.currentDirectoryURL = [NSURL fileURLWithPath:self.project];
    task.arguments = args;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    NSPipe *out = [NSPipe pipe];
    task.standardOutput = out;
    task.standardError = out;
    NSError *why;
    if (![task launchAndReturnError:&why]) {
        *error = [NSString stringWithFormat:@"Can't start %@. %@", bin, why.localizedDescription];
        return nil;
    }
    // A stalled CLI must not prevent future refreshes. This only bounds the
    // control process, never the server-side task.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
        if (task.running) [task terminate];
    });
    NSData *data = [out.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus) {
        NSString *detail = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        *error = detail.length ? detail : @"T3 Code stopped without a reply.";
        return nil;
    }
    return data;
}

- (NSDictionary *)json:(NSArray *)args error:(NSString **)error {
    NSData *data = [self call:args error:error];
    if (!data) return nil;
    id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([value isKindOfClass:NSDictionary.class]) return value;
    *error = @"T3 Code didn't return a JSON object.";
    return nil;
}

// One T3 project for all videos. It has to be there itself, or its path would pick a project around it.
- (BOOL)add:(NSString *)home title:(NSString *)title error:(NSString **)error {
    NSString *why;
    if ([self call:title ? @[@"project", @"add", @"--title", title, home] : @[@"project", @"add", home] error:&why] ||
        [why containsString:@"ProjectAlreadyExistsError"] || [why containsString:@"already exists"]) return YES;
    *error = why;
    return NO;
}

- (NSDictionary *)start:(NSString *)message options:(NSDictionary *)options error:(NSString **)error {
    NSString *home = options[@"home"];
    if (![self add:home title:options[@"homeTitle"] error:error]) return nil;
    NSMutableArray *args = [@[@"thread", @"start", @"--json", @"--title", options[@"title"]] mutableCopy];
    if ([options[@"model"] length]) [args addObjectsFromArray:@[@"--provider", options[@"provider"], @"--model", options[@"model"]]];
    [args addObjectsFromArray:@[home, message]];
    NSDictionary *started = [self json:args error:error];
    if (!started && [*error containsString:@"no default model"])
        *error = @"No model is chosen. Pick one with Change model, or see: bloodline task model\nT3 Code has no default for this. bloodline task model <provider> <model> sets one for all videos, and task retry takes --provider <id> --model <slug> for this task alone.";
    // What agents of T3 could do about it is no help here.
    NSRange tail = started ? NSMakeRange(NSNotFound, 0) : [*error rangeOfString:@"; orchestrator_capabilities"];
    if (tail.location != NSNotFound) *error = [[*error substringToIndex:tail.location] stringByAppendingString:@"."];
    return started;
}

- (NSDictionary *)resume:(NSString *)thread message:(NSString *)message error:(NSString **)error {
    return [self json:@[@"thread", @"send", @"--json", thread, message] error:error];
}

- (NSDictionary *)inspect:(NSString *)thread run:(NSString *)run error:(NSString **)error {
    NSDictionary *result = [self json:@[@"thread", @"show", @"--json", @"--messages", @"12", thread] error:error];
    if (!result) return nil;
    NSDictionary *info = result[@"thread"];
    if (![info isKindOfClass:NSDictionary.class] || ![info[@"threadId"] isEqual:thread] ||
        ![info[@"status"] isKindOfClass:NSString.class]) {
        *error = @"T3 Code didn't return the requested thread.";
        return nil;
    }
    NSString *state = info[@"status"], *reply = @"";
    NSArray *messages = result[@"messages"];
    if (![messages isKindOfClass:NSArray.class]) messages = @[];
    for (NSDictionary *m in messages) {
        if (![m isKindOfClass:NSDictionary.class]) continue;
        if ([m[@"role"] isEqual:@"assistant"] && [m[@"runId"] isEqual:run] && [m[@"text"] isKindOfClass:NSString.class]) reply = m[@"text"];
    }
    NSString *status = @"running";
    if ([info[@"latestRunId"] isEqual:run]) {
        // T3 also waits on tools and renders. Only an outstanding request needs a person.
        NSNumber *requests = [info[@"pendingRequestCount"] isKindOfClass:NSNumber.class] ? info[@"pendingRequestCount"] : nil;
        if ([@[@"completed", @"idle", @"success"] containsObject:state]) status = @"completed";
        else if ([@[@"failed", @"error", @"cancelled", @"canceled", @"interrupted", @"stopped"] containsObject:state]) status = @"failed";
        else if (requests.integerValue > 0) status = @"waiting";
    } else if (reply.length) status = @"completed";
    NSMutableDictionary *answer = [@{@"status":status, @"reply":reply, @"link":info[@"link"] ?: @""} mutableCopy];
    if ([info[@"latestRunId"] isKindOfClass:NSString.class]) answer[@"latest"] = info[@"latestRunId"];
    if ([info[@"providerInstanceId"] isKindOfClass:NSString.class] && [info[@"model"] isKindOfClass:NSString.class])
        answer[@"model"] = [NSString stringWithFormat:@"%@ %@", info[@"providerInstanceId"], info[@"model"]];
    return answer;
}

// The T3 CLI can't list models. But it refuses a name that a provider doesn't have, before it makes a thread, and then
// says which there are: "Advertised models: a, b, c and 2 more; …". No model is called `?`.
- (NSArray *)modelsOf:(NSArray *)providers in:(NSString *)home title:(NSString *)title error:(NSString **)error {
    if (![self add:home title:title error:error]) return @[];
    NSMutableArray *found = [NSMutableArray array];
    for (NSUInteger i = 0; i < providers.count; i++) [found addObject:NSNull.null];
    dispatch_apply(providers.count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) { @autoreleasepool {
        NSString *why;
        [self call:@[@"thread", @"start", @"--json", @"--title", @"Which models are there?", @"--provider", providers[i], @"--model", @"?", home, @"Bloodline only asks which models there are. There's nothing to do."] error:&why];
        NSRange at = [why rangeOfString:@"Advertised models: "];
        if (at.location == NSNotFound) return;
        NSString *list = [[why substringFromIndex:NSMaxRange(at)] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet].firstObject;
        list = [[list componentsSeparatedByString:@";"].firstObject stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ."]];
        NSRange rest = [list rangeOfString:@" and [0-9]+ more$" options:NSRegularExpressionSearch];
        int more = rest.location == NSNotFound ? 0 : [[list substringFromIndex:rest.location + 5] intValue];
        if (more) list = [list substringToIndex:rest.location];
        NSDictionary *one = @{@"provider":providers[i], @"models":[list componentsSeparatedByString:@", "], @"more":@(more)};
        @synchronized (found) { found[i] = one; }
    } });
    [found removeObject:NSNull.null];
    return found;
}

// What its threads ran on is known to work.
- (NSArray *)modelsUsedIn:(NSArray *)folders {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *folder in folders) {
        NSString *why;
        NSData *data = [self call:@[@"thread", @"list", @"--json", @"--project", folder] error:&why];
        NSArray *threads = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![threads isKindOfClass:NSArray.class]) continue;
        for (NSDictionary *t in threads) {
            if (![t isKindOfClass:NSDictionary.class] || ![t[@"providerInstanceId"] isKindOfClass:NSString.class] || ![t[@"model"] isKindOfClass:NSString.class]) continue;
            NSDictionary *one = @{@"provider":t[@"providerInstanceId"], @"model":t[@"model"]};
            if (![all containsObject:one]) [all addObject:one];
        }
    }
    return all;
}
@end
