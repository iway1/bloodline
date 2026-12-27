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

- (NSDictionary *)start:(NSString *)message options:(NSDictionary *)options error:(NSString **)error {
    // One T3 project for all videos. It has to be there itself, or its path would pick a project around it.
    NSString *home = options[@"home"], *why;
    NSArray *add = options[@"homeTitle"] ? @[@"project", @"add", @"--title", options[@"homeTitle"], home] : @[@"project", @"add", home];
    if (![self call:add error:&why] &&
        ![why containsString:@"ProjectAlreadyExistsError"] && ![why containsString:@"already exists"]) {
        *error = why;
        return nil;
    }
    NSMutableArray *args = [@[@"thread", @"start", @"--json", @"--title", options[@"title"]] mutableCopy];
    if ([options[@"model"] length]) [args addObjectsFromArray:@[@"--provider", options[@"provider"], @"--model", options[@"model"]]];
    [args addObjectsFromArray:@[home, message]];
    NSDictionary *started = [self json:args error:error];
    if (!started && [*error containsString:@"no default model"])
        *error = @"No model is chosen. See: bloodline task model\nT3 Code has no default for this. bloodline task model <provider> <model> sets one for all videos, and task retry takes --provider <id> --model <slug> for this task alone.";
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
    // T3 also calls a run `waiting` while it winds down and nobody is asked anything. The count tells them apart.
    NSNumber *requests = [info[@"pendingRequestCount"] isKindOfClass:NSNumber.class] ? info[@"pendingRequestCount"] : nil;
    if (requests ? requests.integerValue > 0 : [state containsString:@"waiting"]) status = @"waiting";
    else if ([info[@"latestRunId"] isEqual:run]) {
        if ([@[@"completed", @"idle", @"success"] containsObject:state]) status = @"completed";
        else if ([@[@"failed", @"error", @"cancelled", @"canceled", @"interrupted", @"stopped"] containsObject:state]) status = @"failed";
    } else if (reply.length) status = @"completed";
    NSMutableDictionary *answer = [@{@"status":status, @"reply":reply, @"link":info[@"link"] ?: @""} mutableCopy];
    if ([info[@"latestRunId"] isKindOfClass:NSString.class]) answer[@"latest"] = info[@"latestRunId"];
    if ([info[@"providerInstanceId"] isKindOfClass:NSString.class] && [info[@"model"] isKindOfClass:NSString.class])
        answer[@"model"] = [NSString stringWithFormat:@"%@ %@", info[@"providerInstanceId"], info[@"model"]];
    return answer;
}

// The T3 CLI can't list models. What its threads ran on is known to work, and a wrong name gets T3's own list.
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
