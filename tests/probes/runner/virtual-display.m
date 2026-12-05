// Runner experiments only (exp/gate-screen). Adds a HiDPI virtual display through CoreGraphics' private
// CGVirtualDisplay classes (the ones DeskPad and BetterDisplay use), switches it to W by H points at 2x, makes it the
// main display (origin 0,0, the runner's own display moved to its right, or mirrored onto it), moves the pointer onto
// it, prints what it got, touches READY_FILE, and holds the display until it is killed.
//
//   virtual-display W H main|mirror READY_FILE
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain, nonatomic) dispatch_queue_t queue;
@property(retain, nonatomic) NSString *name;
@property(nonatomic) unsigned int maxPixelsHigh;
@property(nonatomic) unsigned int maxPixelsWide;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) unsigned int serialNum;
@property(nonatomic) unsigned int productID;
@property(nonatomic) unsigned int vendorID;
@property(copy, nonatomic) void (^terminationHandler)(id, id);
- (void)setDispatchQueue:(dispatch_queue_t)queue;
@end

@interface CGVirtualDisplayMode : NSObject
@property(readonly, nonatomic) unsigned int width;
@property(readonly, nonatomic) unsigned int height;
@property(readonly, nonatomic) double refreshRate;
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property(retain, nonatomic) NSArray *modes;
@property(nonatomic) unsigned int hiDPI;
@end

@interface CGVirtualDisplay : NSObject
@property(readonly, nonatomic) unsigned int displayID;
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@end

static void printMode(const char *label, CGDisplayModeRef mode) {
  if (!mode) { printf("%s none\n", label); return; }
  size_t w = CGDisplayModeGetWidth(mode), pw = CGDisplayModeGetPixelWidth(mode);
  printf("%s %zux%zu pt, %zux%zu px, scale %.2f\n", label, w, CGDisplayModeGetHeight(mode), pw,
         CGDisplayModeGetPixelHeight(mode), w ? (double)pw / w : 0);
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    if (argc != 5) { fprintf(stderr, "usage: virtual-display W H main|mirror READY_FILE\n"); return 2; }
    unsigned int w = (unsigned int)atoi(argv[1]), h = (unsigned int)atoi(argv[2]);
    BOOL mirror = strcmp(argv[3], "mirror") == 0;
    setvbuf(stdout, NULL, _IOLBF, 0);
    [NSApplication sharedApplication];
    CGDirectDisplayID physical = CGMainDisplayID();

    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    if (!descriptorClass) { printf("CGVirtualDisplayDescriptor is missing on this system\n"); return 1; }
    CGVirtualDisplayDescriptor *descriptor = [[descriptorClass alloc] init];
    [descriptor setDispatchQueue:dispatch_get_main_queue()];
    descriptor.name = @"Runner Retina";
    descriptor.maxPixelsWide = w * 2;
    descriptor.maxPixelsHigh = h * 2;
    descriptor.sizeInMillimeters = CGSizeMake(w * 0.2245, h * 0.2245); // about 113 points per inch, a MacBook's
    descriptor.productID = 0x1234;
    descriptor.vendorID = 0x3456;
    descriptor.serialNum = 0x0001;
    descriptor.terminationHandler = ^(id a, id b) { printf("virtual display terminated\n"); };
    CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
    if (!display || display.displayID == 0) { printf("CGVirtualDisplay did not start\n"); return 1; }
    CGVirtualDisplaySettings *settings = [[NSClassFromString(@"CGVirtualDisplaySettings") alloc] init];
    settings.hiDPI = 1;
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    settings.modes = @[
      [[modeClass alloc] initWithWidth:w * 2 height:h * 2 refreshRate:60],
      [[modeClass alloc] initWithWidth:w height:h refreshRate:60],
    ];
    BOOL applied = [display applySettings:settings];
    CGDirectDisplayID vid = display.displayID;
    printf("virtual display %u applySettings %d\n", vid, applied);
    [NSThread sleepForTimeInterval:2];

    NSDictionary *options = @{(__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES};
    NSArray *modes = CFBridgingRelease(CGDisplayCopyAllDisplayModes(vid, (__bridge CFDictionaryRef)options));
    CGDisplayModeRef want = NULL;
    for (id m in modes) {
      CGDisplayModeRef mode = (__bridge CGDisplayModeRef)m;
      printMode("  mode", mode);
      if (CGDisplayModeGetWidth(mode) == w && CGDisplayModeGetHeight(mode) == h && CGDisplayModeGetPixelWidth(mode) == w * 2) want = mode;
    }
    CGDisplayConfigRef config;
    CGBeginDisplayConfiguration(&config);
    CGError modeError = want ? CGConfigureDisplayWithDisplayMode(config, vid, want, NULL) : kCGErrorIllegalArgument;
    CGError placeError;
    if (mirror) {
      placeError = CGConfigureDisplayMirrorOfDisplay(config, physical, vid);
    } else {
      placeError = CGConfigureDisplayOrigin(config, vid, 0, 0);
      CGConfigureDisplayOrigin(config, physical, (int32_t)w, 0);
    }
    CGError done = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    printf("wanted mode found %d, set mode %d, place %d, complete %d\n", want != NULL, modeError, placeError, done);
    [NSThread sleepForTimeInterval:3];
    CGRect bounds = CGDisplayBounds(vid);
    CGWarpMouseCursorPosition(CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds)));
    CGDisplayModeRef now = CGDisplayCopyDisplayMode(vid);
    printMode("virtual now", now);
    printf("main display %u (virtual %u, physical %u), virtual bounds %s\n", CGMainDisplayID(), vid, physical,
           NSStringFromRect(NSRectFromCGRect(bounds)).UTF8String);
    [[NSFileManager defaultManager] createFileAtPath:@(argv[4]) contents:nil attributes:nil];
    signal(SIGTERM, SIG_DFL);
    dispatch_main();
  }
}
