#import "controller.h"
#include <signal.h>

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
    BOOL canSettle = NO;
    if ([info[@"latestRunId"] isEqual:run]) {
        // T3 also waits on tools and renders. Only an outstanding request needs a person.
        NSNumber *requests = [info[@"pendingRequestCount"] isKindOfClass:NSNumber.class] ? info[@"pendingRequestCount"] : nil;
        if ([@[@"failed", @"error", @"cancelled", @"canceled", @"interrupted", @"stopped", @"rolled_back"] containsObject:state]) status = @"failed";
        else if (requests.integerValue > 0) status = @"waiting";
        else if ([@[@"completed", @"idle", @"success"] containsObject:state] &&
                 (!info[@"activeRunId"] || info[@"activeRunId"] == NSNull.null) &&
                 (!info[@"pendingBackgroundTasks"] || info[@"pendingBackgroundTasks"] == NSNull.null ||
                  [info[@"pendingBackgroundTasks"] isEqual:@[]]) && ![info[@"blockedOnThreadWait"] isEqual:@YES]) {
            status = @"completed";
            canSettle = [requests isEqual:@0] && ![state isEqual:@"idle"] &&
                ![info[@"settled"] isEqual:@YES] && ![info[@"archived"] isEqual:@YES] &&
                ![info[@"pinned"] isEqual:@YES] && ![info[@"snoozed"] isEqual:@YES];
        }
    } else if (reply.length) status = @"completed";
    NSMutableDictionary *answer = [@{@"status":status, @"reply":reply, @"link":info[@"link"] ?: @"", @"canSettle":@(canSettle)} mutableCopy];
    if ([info[@"latestRunId"] isKindOfClass:NSString.class]) answer[@"latest"] = info[@"latestRunId"];
    return answer;
}

// The desktop CLI exposes thread show and send, but settlement is a T3
// orchestration command. Use the same live loopback server as the CLI.
static NSURL *server(void) {
    NSString *home = NSProcessInfo.processInfo.environment[@"T3CODE_HOME"] ?: [NSHomeDirectory() stringByAppendingPathComponent:@".t3"];
    NSData *data = [NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:@"userdata/server-runtime.json"]];
    id state = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![state isKindOfClass:NSDictionary.class] || ![state[@"origin"] isKindOfClass:NSString.class] ||
        ![state[@"pid"] isKindOfClass:NSNumber.class]) return nil;
    int pid = [state[@"pid"] intValue];
    NSURL *origin = [NSURL URLWithString:state[@"origin"]];
    if (pid <= 0 || kill(pid,0) || ![origin.scheme isEqual:@"http"] ||
        ![origin.host isEqual:@"127.0.0.1"] || !origin.port) return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:@"ws://127.0.0.1:%@/ws?orchestrationProtocol=2", origin.port]];
}

static BOOL settleCommand(NSURL *url, NSString *token, NSString *thread) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    NSURLSessionWebSocketTask *socket = [session webSocketTaskWithRequest:request];
    NSDictionary *command = @{@"type":@"thread.settle", @"threadId":thread, @"commandId":NSUUID.UUID.UUIDString};
    NSDictionary *rpc = @{@"_tag":@"Request", @"tag":@"orchestration.dispatchCommand", @"id":@"1", @"headers":@[], @"payload":command};
    NSData *data = [NSJSONSerialization dataWithJSONObject:rpc options:0 error:nil];
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL ok = NO;
    [socket resume];
    [socket sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:body] completionHandler:^(NSError *error) {
        if (error) { dispatch_semaphore_signal(done); return; }
        [socket receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *message, NSError *why) {
            NSData *bytes = message.string ? [message.string dataUsingEncoding:NSUTF8StringEncoding] : message.data;
            id reply = bytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            ok = !why && [reply isKindOfClass:NSDictionary.class] && [reply[@"requestId"] isEqual:@"1"] &&
                 [reply[@"exit"] isKindOfClass:NSDictionary.class] && [reply[@"exit"][@"_tag"] isEqual:@"Success"];
            dispatch_semaphore_signal(done);
        }];
    }];
    BOOL received = !dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 4*NSEC_PER_SEC));
    [session invalidateAndCancel];
    return received && ok;
}

- (BOOL)settle:(NSString *)thread run:(NSString *)run {
    NSURL *url = server();
    if (!url) return NO;
    NSString *why;
    NSDictionary *auth = [self json:@[@"auth", @"session", @"issue", @"--scope", @"orchestration:read",
        @"--scope", @"orchestration:operate", @"--ttl", @"30s", @"--label", @"Bloodline", @"--json"] error:&why];
    NSString *token = auth[@"token"], *session = auth[@"sessionId"];
    if (![session isKindOfClass:NSString.class] || !session.length) return NO;
    // Another message may have arrived in T3 since publication.
    NSDictionary *update = [self inspect:thread run:run error:&why];
    BOOL ok = update && (![update[@"canSettle"] boolValue] ||
        ([token isKindOfClass:NSString.class] && token.length && settleCommand(url,token,thread)));
    [self call:@[@"auth", @"session", @"revoke", session] error:&why];
    return ok;
}
@end
