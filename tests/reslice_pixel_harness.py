"""DCMPix storage and geometry shared by the isolated orthogonal reslicer probes."""

HEADER = r'''
#import <Cocoa/Cocoa.h>
typedef NS_ENUM(NSInteger, TestAnatomy) { TestAnatomyBiped, TestAnatomyHead, TestAnatomyUnknown };
@interface DCMPix : NSObject { float *_pixels; float _cosines[9]; }
@property long pwidth,pheight;
@property double pixelSpacingX,pixelSpacingY,pixelRatio,sliceInterval,sliceThickness,sliceLocation,originX,originY,originZ;
@property BOOL isRGB,displayInverted,isSource;
@property(retain) NSString *frameofReferenceUID,*modalityString;
@property(setter=setID:) long ID;
@property long frameNo;
@property(getter=Tot, setter=setTot:) long Tot;
@property TestAnatomy anatomicalOrientation;
+(TestAnatomy)orientationOfVolume:(NSMutableArray *)images first:(DCMPix *)first NS_SWIFT_NAME(orientationOfVolume(_:first:));
-(id)initWithData:(float*)data :(short)bits :(long)w :(long)h :(float)sx :(float)sy :(float)x :(float)y :(float)z :(BOOL)rgb;
@property(readonly) float* fImage;
-(void)orientation:(float*)o;
-(void)setOrientation:(float*)o;
-(void)setOrigin:(float*)o;
-(void)convertPixX:(float)x pixY:(float)y toDICOMCoords:(float*)p pixelCenter:(BOOL)center
    NS_SWIFT_NAME(convertX(_:pixY:toDICOMCoords:pixelCenter:));
-(void)copySUVfrom:(DCMPix*)p;
-(void)takeAnnotationsFrom:(DCMPix*)source placed:(BOOL)placed NS_SWIFT_NAME(takeAnnotations(from:placed:));
-(void)computeSliceLocation;
@end
extern void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
'''

# Supply the image getter separately so the cache tests can control its timing.
IMPLEMENTATION = r'''
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) { NSLog(@"%@", e); }
@implementation DCMPix
@synthesize ID, frameNo, Tot;
-(id)initWithData:(float*)data :(short)bits :(long)w :(long)h :(float)sx :(float)sy :(float)x :(float)y :(float)z :(BOOL)rgb {
    if ((self = [super init])) {
        self.pwidth = w; self.pheight = h; self.pixelSpacingX = sx; self.pixelSpacingY = sy;
        self.originX = x; self.originY = y; self.originZ = z; self.isRGB = rgb;
        _pixels = calloc(w * h, sizeof(float));
        _cosines[0] = _cosines[4] = _cosines[8] = 1;
    }
    return self;
}
+(TestAnatomy)orientationOfVolume:(NSMutableArray *)images first:(DCMPix *)first {
    TestAnatomy context = first.anatomicalOrientation;
    if (context != TestAnatomyBiped) {
        for (DCMPix *image in images)
            if (image.anatomicalOrientation != context) return TestAnatomyUnknown;
    }
    return context;
}
-(void)orientation:(float*)o { memcpy(o, _cosines, sizeof(_cosines)); }
-(void)setOrientation:(float*)o {
    memcpy(_cosines, o, sizeof(_cosines));
    _cosines[6] = o[1]*o[5]-o[2]*o[4]; _cosines[7] = o[2]*o[3]-o[0]*o[5]; _cosines[8] = o[0]*o[4]-o[1]*o[3];
}
-(void)setOrigin:(float*)o { self.originX = o[0]; self.originY = o[1]; self.originZ = o[2]; }
-(void)convertPixX:(float)x pixY:(float)y toDICOMCoords:(float*)p pixelCenter:(BOOL)center {
    if (center) { x -= 0.5; y -= 0.5; }
    double origin[] = {self.originX, self.originY, self.originZ};
    for (int j = 0; j < 3; j++)
        p[j] = origin[j] + x * self.pixelSpacingX * _cosines[j] + y * self.pixelSpacingY * _cosines[j+3];
}
-(void)copySUVfrom:(DCMPix*)p {}
-(void)takeAnnotationsFrom:(DCMPix*)source placed:(BOOL)placed {}
-(void)computeSliceLocation { self.sliceLocation = self.originX*_cosines[6]+self.originY*_cosines[7]+self.originZ*_cosines[8]; }
-(void)dealloc { free(_pixels); [_frameofReferenceUID release]; [_modalityString release]; [super dealloc]; }
'''
