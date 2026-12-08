#import "IXACExceptionTrap.h"

@implementation IXACExceptionTrap

+ (nullable NSException *)catchException:(NS_NOESCAPE void (^)(void))block
{
    @try {
        block();
    }
    @catch (NSException *exception) {
        NSLog(@"IsiXAIChat caught exception %@: %@", exception.name, exception.reason);
        return exception;
    }
    return nil;
}

@end
