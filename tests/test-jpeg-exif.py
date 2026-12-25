#!/usr/bin/env python3
"""Exercise actual JPEGExif with real ImageIO, including destination preservation.

JPEGExif is Swift: the source (tests/sources.py) is compiled as
module Horos, and the same Objective-C program calls it through the
compatibility header and the generated interface. The picture of a JPEG or
TIFF with texture and noise keeps every pixel when its EXIF is added: a JPEG
was compressed a second time for it."""
from pathlib import Path
import subprocess,sys,tempfile
sys.path.insert(0,str(Path(__file__).resolve().parent))
import sources
root=Path(__file__).resolve().parents[1]
path=sources.source_path('JPEGExif')
source=(subprocess.check_output(['git','show',sys.argv[1]+':'+str(path.relative_to(root))]).decode('utf-8') if len(sys.argv)>1 else sources.source_text('JPEGExif'))
program=r'''
#import <Cocoa/Cocoa.h>
#import <ImageIO/ImageIO.h>
#import "JPEGExif.h"
static NSData *decodedPixels(NSURL *url){
 CGImageSourceRef source=CGImageSourceCreateWithURL((CFURLRef)url,NULL);
 CGImageRef image=source?CGImageSourceCreateImageAtIndex(source,0,NULL):NULL;
 NSData *data=image?[(NSData*)CGDataProviderCopyData(CGImageGetDataProvider(image)) autorelease]:nil;
 if(image)CGImageRelease(image);
 if(source)CFRelease(source);
 return data;
}
int main(int argc,char **argv){@autoreleasepool{
 NSString *folder=[NSString stringWithUTF8String:argv[1]];
 [[NSFileManager defaultManager] createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
 for(NSString *format in @[@"jpeg",@"tiff"]){
  NSURL *url=[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:[@"image." stringByAppendingString:format]]];
  NSBitmapImageRep *bitmap=[[[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:16 pixelsHigh:16 bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0] autorelease];
  memset(bitmap.bitmapData,100,bitmap.bytesPerRow*16);
  // Texture and noise, which a second compression changes.
  unsigned seed=7;
  for(NSInteger i=0;i<bitmap.bytesPerRow*16;i++){seed=seed*1103515245u+12345u;bitmap.bitmapData[i]=(unsigned char)(seed>>16);}
  NSData *original=[bitmap representationUsingType:[format isEqual:@"jpeg"]?NSBitmapImageFileTypeJPEG:NSBitmapImageFileTypeTIFF properties:@{}];
  [original writeToURL:url atomically:YES];
  NSData *pixels=decodedPixels(url);
  NSDictionary *exif=@{(NSString*)kCGImagePropertyExifUserComment:@"Synthetic test metadata",(NSString*)kCGImagePropertyExifDateTimeOriginal:@"2026:09:08 12:00:00"};
  [JPEGExif addExif:url properties:exif format:format];
  CGImageSourceRef image=CGImageSourceCreateWithURL((CFURLRef)url,NULL);
  if(!image)return 1;
  NSDictionary *properties=[(NSDictionary*)CGImageSourceCopyPropertiesAtIndex(image,0,NULL) autorelease];
  NSDictionary *stored=properties[(NSString*)kCGImagePropertyExifDictionary];
  if(![stored[(NSString*)kCGImagePropertyExifUserComment] isEqual:exif[(NSString*)kCGImagePropertyExifUserComment]] || ![stored[(NSString*)kCGImagePropertyExifDateTimeOriginal] isEqual:exif[(NSString*)kCGImagePropertyExifDateTimeOriginal]])return 2;
  CGImageRef decoded=CGImageSourceCreateImageAtIndex(image,0,NULL);
  if(!decoded || CGImageGetWidth(decoded)!=16 || CGImageGetHeight(decoded)!=16)return 3;
  CGImageRelease(decoded);CFRelease(image);
  if(!pixels || ![decodedPixels(url) isEqual:pixels]){printf("FAIL: the EXIF of a %s changed its pixels\n",format.UTF8String);return 7;}
  NSData *before=[NSData dataWithContentsOfURL:url];
  [JPEGExif addExif:url properties:exif format:@"unsupported"];
  if(![[NSData dataWithContentsOfURL:url] isEqual:before])return 4;
  chmod([folder fileSystemRepresentation],0555);
  [JPEGExif addExif:url properties:@{(NSString*)kCGImagePropertyExifUserComment:@"Must not replace"} format:format];
  chmod([folder fileSystemRepresentation],0755);
  if(![[NSData dataWithContentsOfURL:url] isEqual:before])return 5;
 }
 NSArray *files=[[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder error:NULL];
 if(files.count!=2)return 6;
 puts("PASS: JPEG/TIFF EXIF persisted, images readable, failed writes preserve files, no leftover temporaries");
}}
'''
sdk=subprocess.check_output(['xcrun','--show-sdk-path'],text=True).strip()
with tempfile.TemporaryDirectory(prefix='horos-exif-') as folder:
 p=Path(folder);(p/'JPEGExif.swift').write_text(source);(p/'test.m').write_text('#include <sys/stat.h>\n'+program)
 # The class as module Horos; its generated interface is the Horos-Swift.h the compatibility header imports.
 subprocess.run(['xcrun','swiftc','-module-name','Horos','-parse-as-library','-sanitize=address','-c',str(p/'JPEGExif.swift'),
                 '-emit-objc-header-path',str(p/'Horos-Swift.h'),'-o',str(p/'JPEGExif.o')],check=True,cwd=folder)
 subprocess.run(['xcrun','clang','-include','ImageIO/ImageIO.h','-I',str(p),'-I',str(root/'Horos/Sources'),'-fsanitize=address',str(p/'JPEGExif.o'),str(p/'test.m'),
                 '-framework','Cocoa','-framework','ImageIO','-L',sdk+'/usr/lib/swift','-Wl,-rpath,/usr/lib/swift','-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test'),str(p/'files')],check=True)
