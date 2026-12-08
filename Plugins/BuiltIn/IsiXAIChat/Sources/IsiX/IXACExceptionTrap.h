#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Swift cannot catch Objective-C exceptions, and one that escapes the plugin's own tasks takes
/// the application down. The IXAC prefix keeps the class apart from the classes of the
/// application and of other plugins, the legacy HorosAIChat build included: the Objective-C
/// runtime keeps one class per name in the process.
@interface IXACExceptionTrap : NSObject
+ (nullable NSException *)catchException:(NS_NOESCAPE void (^)(void))block;
@end

NS_ASSUME_NONNULL_END
