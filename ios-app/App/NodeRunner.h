#import <Foundation/Foundation.h>

/// Starts the embedded Node.js engine (nodejs-mobile) on a background thread.
/// Node can only be started once per app process.
@interface NodeRunner : NSObject

+ (void)startEngineWithArguments:(NSArray<NSString *> *)arguments
                     environment:(NSDictionary<NSString *, NSString *> *)environment;

@end
