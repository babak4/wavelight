// Put into the release app by scripts/measure-live.sh, so that live playback is measured in the app itself, unchanged.
// It opens a song, gives the picture 1920 by 1080 pixels, plays in silence, and notes when each picture really
// reached the screen, as each Metal drawable tells.

#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/lock.h>

static const double kSettle = 5;       // From pressing play until counting starts.
static const CGSize kPicture = {1920, 1080};

static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSNumber *> *times;  // When each picture reached the screen; 0 if it never did.
static BOOL counting;
static NSUInteger drawables;
static CAMetalLayer *pictureLayer;
static NSMutableArray<NSString *> *lines;
static id activity;

static NSString *setting(NSString *name) { return NSProcessInfo.processInfo.environment[name]; }

static void say(NSString *line) {
    [lines addObject:line];
    [[lines componentsJoinedByString:@"\n"] writeToFile:setting(@"WAVELIGHT_MEASURE_OUT") atomically:YES
                                               encoding:NSUTF8StringEncoding error:NULL];
}

static void after(double seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

static void giveUp(NSString *why) {
    say([@"NOT MEASURED: " stringByAppendingString:why]);
    [NSApp terminate:nil];
}

static id<CAMetalDrawable> (*nextDrawable)(id, SEL);

static id<CAMetalDrawable> notedDrawable(CAMetalLayer *layer, SEL selector) {
    id<CAMetalDrawable> drawable = nextDrawable(layer, selector);
    pictureLayer = layer;
    drawables++;
    [drawable addPresentedHandler:^(id<MTLDrawable> shown) {
        os_unfair_lock_lock(&lock);
        if (counting) [times addObject:@(shown.presentedTime)];
        os_unfair_lock_unlock(&lock);
    }];
    return drawable;
}

// Whatever the app asks for, nothing is heard.
static void (*setOutputVolume)(id, SEL, float);
static void silence(id mixer, SEL selector, float volume) { setOutputVolume(mixer, selector, 0); }

static NSView *find(NSView *view, NSString *name) {
    if ([NSStringFromClass(view.class) containsString:name]) return view;
    for (NSView *inner in view.subviews) {
        NSView *found = find(inner, name);
        if (found) return found;
    }
    return nil;
}

static BOOL isLocked(void) {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    return session == nil || [session[@"CGSSessionScreenIsLocked"] boolValue];
}

static void report(NSWindow *window, double seconds, int hidden, int locked) {
    os_unfair_lock_lock(&lock);
    counting = NO;
    NSArray<NSNumber *> *all = [times copy];
    os_unfair_lock_unlock(&lock);

    NSMutableArray<NSNumber *> *shown = [NSMutableArray array];
    for (NSNumber *time in all) if (time.doubleValue > 0) [shown addObject:time];
    [shown sortUsingSelector:@selector(compare:)];
    say([NSString stringWithFormat:@"samples once a second with the window hidden: %d, screen locked: %d", hidden, locked]);
    if (shown.count < 2) return giveUp(@"no picture reached the screen");

    // A picture is late by every refresh of the screen that passed with the one before still on it.
    double period = 1.0 / window.screen.maximumFramesPerSecond;
    double first = shown.firstObject.doubleValue, last = shown.lastObject.doubleValue, longest = 0;
    long gaps = 0, missed = 0;
    NSMutableArray<NSString *> *where = [NSMutableArray array];
    for (NSUInteger index = 1; index < shown.count; index++) {
        double gap = shown[index].doubleValue - shown[index - 1].doubleValue;
        long refreshes = lround(gap / period);
        longest = MAX(longest, gap);
        if (refreshes < 2) continue;
        gaps++;
        missed += refreshes - 1;
        if (where.count < 40) {
            [where addObject:[NSString stringWithFormat:@"%.1f s (%.0f ms)", shown[index].doubleValue - first, gap * 1000]];
        }
    }
    double expected = (last - first) / period + 1;
    say([NSString stringWithFormat:@"screen refresh: %ld Hz", (long)window.screen.maximumFramesPerSecond]);
    say([NSString stringWithFormat:@"counted over %.1f s of %.0f asked for", last - first, seconds]);
    say([NSString stringWithFormat:@"pictures shown: %lu (%.3f a second), never shown: %lu",
         shown.count, (shown.count - 1) / (last - first), all.count - shown.count]);
    say([NSString stringWithFormat:@"late pictures: %ld, missing %ld refreshes of %.0f: %.3f%% late",
         gaps, missed, expected, 100.0 * missed / expected]);
    say([NSString stringWithFormat:@"longest time between pictures: %.1f ms", longest * 1000]);
    say([@"first late ones: " stringByAppendingString:where.count ? [where componentsJoinedByString:@", "] : @"none"]);
    [NSApp terminate:nil];
}

static void play(NSWindow *window) {
    double seconds = setting(@"WAVELIGHT_MEASURE_SECONDS").doubleValue ?: 300;
    CGSize size = pictureLayer.drawableSize;
    say([NSString stringWithFormat:@"picture: %.0f x %.0f pixels, in a window on a %.0f x %.0f point screen",
         size.width, size.height, window.screen.frame.size.width, window.screen.frame.size.height]);
    if (!CGSizeEqualToSize(size, kPicture)) return giveUp(@"the picture could not be made 1920 x 1080");
    if (isLocked()) return giveUp(@"the screen is locked");

    [window makeKeyAndOrderFront:nil];
    [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                     timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
                                       context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO
                                       keyCode:49]
             atStart:NO];
    NSUInteger before = drawables;

    after(kSettle, ^{
        if (drawables - before < 30 * kSettle) return giveUp(@"the song did not play");
        os_unfair_lock_lock(&lock);
        counting = YES;
        os_unfair_lock_unlock(&lock);
        __block int hidden = 0, locked = 0;
        NSTimer *watch = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *timer) {
            if (!(window.occlusionState & NSWindowOcclusionStateVisible)) hidden++;
            if (isLocked()) locked++;
        }];
        after(seconds, ^{
            [watch invalidate];
            report(window, seconds, hidden, locked);
        });
    });
}

// Sets the window's width so that the picture is 960 points wide, which is 1920 pixels on this kind of screen.
static void fit(NSWindow *window, int tries) {
    NSView *picture = find(window.contentView, @"PictureNSView");
    if (!picture) return giveUp(@"the picture's view was not found");
    double extra = kPicture.width / window.backingScaleFactor - picture.bounds.size.width;
    if ((fabs(extra) < 0.25 && CGSizeEqualToSize(pictureLayer.drawableSize, kPicture)) || tries == 0) return play(window);
    NSRect frame = window.frame, screen = window.screen.visibleFrame;
    frame.size.width += extra;
    // Taller than the picture needs, so that the width is what limits it.
    frame.size.height = MIN(720, screen.size.height);
    frame.origin = NSMakePoint(screen.origin.x + 20, NSMaxY(screen) - frame.size.height);
    [window setFrame:frame display:YES];
    after(1, ^{ fit(window, tries - 1); });
}

static void waitForSong(int seconds) {
    if (drawables == 0) {
        if (seconds == 0) return giveUp(@"the song did not open");
        after(1, ^{ waitForSong(seconds - 1); });
        return;
    }
    fit(NSApp.windows.firstObject, 5);
}

static void start(void) {
    if ([NSUserDefaults.standardUserDefaults doubleForKey:@"volume"] != 0) return giveUp(@"the volume is not 0");
    // Only while this app runs; no setting of the Mac's is changed.
    activity = [NSProcessInfo.processInfo
        beginActivityWithOptions:NSActivityUserInitiated | NSActivityIdleDisplaySleepDisabled
                          reason:@"Measuring playback"];
    [NSApp activate];
    NSURL *song = [NSURL fileURLWithPath:setting(@"WAVELIGHT_MEASURE_SONG")];
    [NSApp.delegate application:NSApp openURLs:@[song]];
    waitForSong(120);
}

__attribute__((constructor)) static void load(void) {
    if (!setting(@"WAVELIGHT_MEASURE_OUT")) return;
    times = [NSMutableArray array];
    lines = [NSMutableArray array];
    Method next = class_getInstanceMethod(CAMetalLayer.class, @selector(nextDrawable));
    nextDrawable = (void *)method_setImplementation(next, (IMP)notedDrawable);
    Method volume = class_getInstanceMethod(AVAudioMixerNode.class, @selector(setOutputVolume:));
    setOutputVolume = (void *)method_setImplementation(volume, (IMP)silence);
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *note) { after(2, ^{ start(); }); }];
}
