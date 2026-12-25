// Standalone database filter. Resolve C++ functions from the running application.
#import <Foundation/Foundation.h>
#include <vtkMatrix4x4.h>
#include <vtkVersionMacros.h>
#include <dlfcn.h>

static_assert(VTK_MAJOR_VERSION == 9 && VTK_MINOR_VERSION == 7 && VTK_BUILD_VERSION == 1);

@interface QAMatrix : NSObject
@end

@implementation QAMatrix
+ (id)filter { return [self new]; }
- (long)prepareFilter:(id)viewer { return 0; }
- (long)filterImage:(NSString *)menu
{
    double matrix[16], result[4];
    vtkMatrix4x4::Identity(matrix);
    matrix[3] = 15;
    matrix[7] = -7;
    const double point[4] = { 2, 4, 9, 1 };
    vtkMatrix4x4::MultiplyPoint(matrix, point, result);
    if (result[0] != 17 || result[1] != -3 || result[2] != 9 || result[3] != 1) return -1;

    Dl_info owner = {};
    auto identity = static_cast<void (*)(double *)>(&vtkMatrix4x4::Identity);
    if (!dladdr(reinterpret_cast<void *>(identity), &owner) || !owner.dli_fname) return -1;
    NSString *path = [NSString stringWithUTF8String:owner.dli_fname];
    if (![path.stringByResolvingSymlinksInPath
          isEqualToString:NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath]) return -1;
    NSString *dir = NSProcessInfo.processInfo.environment[@"HOROS_PLUGIN_MARKER_DIR"];
    if (!dir) return -1;
    return [path writeToFile:[dir stringByAppendingPathComponent:@"QAMatrix.executed"]
                   atomically:YES encoding:NSUTF8StringEncoding error:nil] ? 0 : -1;
}
@end
