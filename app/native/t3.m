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
    // A path inside another T3 project would otherwise pick that parent project.
    NSString *why;
    if (![self call:@[@"project", @"add", self.project] error:&why] &&
        ![why containsString:@"ProjectAlreadyExistsError"] && ![why containsString:@"already exists"]) {
        *error = why;
        return nil;
    }
    NSMutableArray *args = [@[@"thread", @"start", @"--json", @"--title", options[@"title"]] mutableCopy];
    if ([options[@"model"] length]) [args addObjectsFromArray:@[@"--provider", options[@"provider"], @"--model", options[@"model"]]];
    [args addObjectsFromArray:@[self.project, message]];
    NSDictionary *started = [self json:args error:error];
    if (!started && [*error containsString:@"no default model"])
        *error = @"This T3 project has no default model. Choose one in T3 Code or pass --provider <id> --model <slug>.";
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
    return @{@"status":status, @"reply":reply, @"link":info[@"link"] ?: @""};
}
@end
