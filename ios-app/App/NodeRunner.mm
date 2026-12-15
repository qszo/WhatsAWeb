#import "NodeRunner.h"
#include <NodeMobile/NodeMobile.h>
#include <string.h>
#include <stdlib.h>
#include <vector>

@implementation NodeRunner

+ (void)startEngineWithArguments:(NSArray<NSString *> *)arguments
                     environment:(NSDictionary<NSString *, NSString *> *)environment {
    static BOOL started = NO;
    if (started) { return; }
    started = YES;

    // Environment variables must be set before node_start(); the server reads them from process.env.
    [environment enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        setenv(key.UTF8String, value.UTF8String, 1);
    }];

    NSArray<NSString *> *args = [arguments copy];
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        [NodeRunner runNodeWithArguments:args];
    }];
    thread.name = @"nodejs";
    thread.stackSize = 2 * 1024 * 1024; // nodejs-mobile needs a bigger stack than the default thread
    [thread start];
}

+ (void)runNodeWithArguments:(NSArray<NSString *> *)arguments {
    // node_start() expects argv to live in one contiguous block of memory.
    size_t total = 0;
    for (NSString *a in arguments) { total += strlen(a.UTF8String) + 1; }

    std::vector<char> buffer(total, 0);
    std::vector<char *> argv;
    size_t offset = 0;
    for (NSString *a in arguments) {
        const char *s = a.UTF8String;
        size_t len = strlen(s) + 1;
        memcpy(buffer.data() + offset, s, len);
        argv.push_back(buffer.data() + offset);
        offset += len;
    }

    node_start((int)argv.size(), argv.data());
}

@end
