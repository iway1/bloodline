// A controller owns its thread handles and translates its run states. The library owns
// the project paths, version numbers, publication and retries.
#import <Foundation/Foundation.h>

@protocol BLController
/// `options` has the title, `home` (the folder that all videos share there), a provider and a model if somebody chose them, and an `effort` for that model.
- (NSDictionary *)start:(NSString *)message options:(NSDictionary *)options error:(NSString **)error;
- (NSDictionary *)resume:(NSString *)thread message:(NSString *)message error:(NSString **)error;
/// `latest` is the thread's newest run, which isn't `run` if somebody went on in the thread itself.
- (NSDictionary *)inspect:(NSString *)thread run:(NSString *)run error:(NSString **)error;
/// Each provider and model that threads in these folders have used, the latest first.
- (NSArray *)modelsUsedIn:(NSArray *)folders;
/// What these providers offer: `provider`, `models` and how many `more` there are. One that isn't set up is left out.
- (NSArray *)modelsOf:(NSArray *)providers in:(NSString *)home title:(NSString *)title error:(NSString **)error;
- (BOOL)settle:(NSString *)thread run:(NSString *)run;
/// Ends whatever the thread is doing. NO if the controller didn't confirm it.
- (BOOL)stop:(NSString *)thread;
@end

id<BLController> bl_controller(NSString *name, NSString *project);
