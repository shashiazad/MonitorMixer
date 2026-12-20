#import "PrivateOSD.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>

// OSDManager lives in the private /System/Library/PrivateFrameworks/OSD.framework.
// It is resolved at runtime so unsupported macOS versions fail cleanly and the
// caller can fall back to a plain overlay. Only the one method we need is declared.
@interface MMOSDManager : NSObject
+ (id)sharedManager;
- (void)showImage:(long long)image
      onDisplayID:(uint32_t)displayID
         priority:(unsigned int)priority
    msecUntilFade:(unsigned int)msec
   filledChiclets:(unsigned int)filled
    totalChiclets:(unsigned int)total
           locked:(BOOL)locked;
@end

// OSDGraphic constants from OSD.framework.
static const long long kMMOSDGraphicSpeaker = 3;
static const long long kMMOSDGraphicSpeakerMute = 4;
static const unsigned int kMMOSDPriorityDefault = 0x1f4;

bool MMShowVolumeOSD(uint32_t displayID, uint32_t filled, uint32_t total, bool muted) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/OSD.framework/OSD", RTLD_LAZY | RTLD_LOCAL);
    });

    Class cls = NSClassFromString(@"OSDManager");
    if (!cls) return false;

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    id manager = [cls performSelector:@selector(sharedManager)];
#pragma clang diagnostic pop
    SEL show = @selector(showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:);
    if (!manager || ![manager respondsToSelector:show]) return false;

    [(MMOSDManager *)manager showImage:(muted ? kMMOSDGraphicSpeakerMute : kMMOSDGraphicSpeaker)
                          onDisplayID:displayID
                             priority:kMMOSDPriorityDefault
                        msecUntilFade:1500
                       filledChiclets:(muted ? 0 : filled)
                        totalChiclets:total
                               locked:NO];
    return true;
}
