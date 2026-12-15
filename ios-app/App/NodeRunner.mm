#import "NodeRunner.h"
#include <NodeMobile/NodeMobile.h>
#include <string.h>
#include <stdlib.h>
#include <vector>
#include <unistd.h>
#include <fcntl.h>

@implementation NodeRunner

+ (void)startEngineWithArguments:(NSArray<NSString *> *)arguments
                     environment:(NSDictionary<NSString *, NSString *> *)environment {
    static BOOL started = NO;
    if (started) { return; }
    started = YES;

    // Environment must be set before node_start().
    [environment enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        setenv(key.UTF8String, value.UTF8String, 1);
    }];

    // Critical for iOS: disable experimental fetch / undici paths that require
    // WebAssembly (unsupported on nodejs-mobile → process crash → white screen).
    setenv("NODE_OPTIONS", "--no-experimental-fetch --no-warnings", 1);
    setenv("UV_THREADPOOL_SIZE", "4", 1);

    // Redirect stdout/stderr to a log file so we can diagnose with Filza.
    NSString *logPath = environment[@"NODE_LOG_PATH"];
    if (logPath.length > 0) {
        const char *path = logPath.UTF8String;
        int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd >= 0) {
            dup2(fd, STDOUT_FILENO);
            dup2(fd, STDERR_FILENO);
            close(fd);
        }
    }

    NSArray<NSString *> *args = [arguments copy];
    NSThread *thread = [[NSThread alloc] initWithBlock:^{
        [NodeRunner runNodeWithArguments:args];
    }];
    thread.name = @"nodejs";
    // nodejs-mobile needs a larger stack than the default.
    thread.stackSize = 4 * 1024 * 1024;
    [thread start];
}

+ (void)runNodeWithArguments:(NSArray<NSString *> *)arguments {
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
