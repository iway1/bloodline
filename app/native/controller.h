// A controller owns its thread handles and translates its run states. The library owns
// the project paths, version numbers, publication and retries.
#import <Foundation/Foundation.h>

@protocol BLController
- (NSDictionary *)start:(NSString *)message options:(NSDictionary *)options error:(NSString **)error;
- (NSDictionary *)resume:(NSString *)thread message:(NSString *)message error:(NSString **)error;
- (NSDictionary *)inspect:(NSString *)thread run:(NSString *)run error:(NSString **)error;
- (BOOL)settle:(NSString *)thread run:(NSString *)run;
@end

id<BLController> bl_controller(NSString *name, NSString *project);
