#define main dimmerMain
#import "main.m"
#undef main
static unsigned values[2] = {40, 80};
static unsigned setCount;
static unsigned polls[2];
static dispatch_semaphore_t slowDisplay;
static unsigned firstConnected = 1;
@implementation ExternalMonitor
- (BOOL)matchesMonitor:(ExternalMonitor *)other {
    return other && self.routeID == other.routeID;
}
- (NSString *)readLevel:(Luminance *)level polling:(BOOL)polling current:(BOOL (^)(void))current {
    if (polling) {
        polls[self.routeID - 1]++;
        if (self.routeID == 1 && slowDisplay)
            dispatch_semaphore_wait(slowDisplay, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        if (!current()) return nil;
    }
    *level = (Luminance){values[self.routeID - 1], 100};
    return nil;
}
- (NSString *)setPercent:(unsigned)p
                 maximum:(uint16_t)m
                   level:(Luminance *)l
                 current:(BOOL (^)(void))current {
    setCount++;
    assert(current());
    assert(m == 100);
    // The test monitor rounds 64% down to its nearest supported level.
    values[self.routeID - 1] = p == 64 ? 63 : p;
    return [self readLevel:l polling:NO current:current];
}
@end
NSArray *FindExternalMonitors(NSString **err) {
    *err = nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (unsigned i = firstConnected; i <= 2; i++) {
        ExternalMonitor *m = [ExternalMonitor new];
        [m setValue:@(i) forKey:@"routeID"];
        [m setValue:@"Twin" forKey:@"name"];
        [rows addObject:m];
    }
    return rows;
}
static float builtinBrightness = 0.5;
static unsigned builtinReads;
CGDirectDisplayID FindBuiltinDisplay(void) { return 7; }
bool ReadBuiltinBrightness(CGDirectDisplayID d, float *v) {
    builtinReads++;
    *v = builtinBrightness;
    return true;
}
bool SetBuiltinBrightness(CGDirectDisplayID d, float v) { return true; }
#define pump(...) waitUntil(__LINE__, __VA_ARGS__)
static void waitUntil(int line, BOOL (^ready)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!ready() && end.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    if (!ready()) { fprintf(stderr, "Timed out waiting at Rows.m:%d\n", line); abort(); }
}
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        BrightnessPanel *p = [BrightnessPanel new];
        [p applicationDidFinishLaunching:[NSNotification
                                             notificationWithName:NSApplicationDidFinishLaunchingNotification
                                                           object:NSApp]];
        [p refresh:nil];
        pump(^BOOL {
          return p.rows.count == 2 && p.rows.firstObject.slider.enabled && p.rows.lastObject.slider.enabled;
        });
        MonitorRow *a = p.rows[0], *b = p.rows[1];
        assert(a.slider.intValue == 40 && b.slider.intValue == 80);
        assert(NSEqualRects(a.slider.frame, b.slider.frame) &&
               NSMinX(b.slider.frame) == NSMinX(p.builtinSlider.frame) &&
               NSEqualSizes(b.slider.frame.size, p.builtinSlider.frame.size));

        b.slider.trackingDrag = YES;
        for (NSInteger percent = 41; percent <= 45; percent++) {
            b.slider.integerValue = percent;
            [b.slider sendAction:b.slider.action to:b.slider.target];
            assert(([b.valueLabel.stringValue isEqual:[NSString stringWithFormat:@"%ld%%", (long)percent]]));
        }
        dispatch_sync(b.ioQueue, ^{});
        assert(setCount == 0 && values[1] == 80);
        b.slider.trackingDrag = NO;
        [b.slider sendAction:b.slider.action to:b.slider.target];
        dispatch_sync(b.ioQueue, ^{});
        assert(setCount == 1 && values[1] == 45);
        puts("Live percentage preview; single commit: OK");

        NSRect sliderFrame = b.slider.frame;
        NSSize panelSize = p.panel.contentSize;
        b.slider.intValue = 55;
        [p adjust:b.slider];
        dispatch_sync(b.ioQueue, ^{}); // First reply is waiting on the main queue.
        dispatch_suspend(b.ioQueue);
        b.slider.intValue = 64;
        [p adjust:b.slider];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
        assert(b.slider.enabled && !b.slider.hidden && !b.valueLabel.hidden);
        assert(b.slider.intValue == 64 && [b.valueLabel.stringValue isEqual:@"64%"]);
        assert(NSEqualRects(sliderFrame, b.slider.frame) && NSEqualSizes(panelSize, p.panel.contentSize));
        dispatch_resume(b.ioQueue);
        pump(^BOOL {
          return b.slider.intValue == 63 && [b.valueLabel.stringValue isEqual:@"63%"];
        });
        puts("Pending adjustment remains visible; stale reply ignored; readback applied: OK");
        assert(values[0] == 40 && values[1] == 63);
        p.panel.animates = NO;
        p.panel.behavior = NSPopoverBehaviorApplicationDefined; // Keep focus changes outside this fixture.
        slowDisplay = dispatch_semaphore_create(0);
        [p.panel showRelativeToRect:p.item.button.bounds ofView:p.item.button preferredEdge:NSRectEdgeMinY];
        pump(^BOOL { return p.panel.shown && p.brightnessTimer != nil; });
        a.nextPoll = b.nextPoll = 1;
        values[1] = 77; // Physical button/remote on display 2.
        [p pollBrightness:p.brightnessTimer];
        pump(^BOOL { return a.pollInFlight && [b.valueLabel.stringValue isEqual:@"77%"]; });
        assert(b.slider.intValue == 77 && setCount == 3);
        b.slider.intValue = 63;
        [p adjust:b.slider];
        dispatch_sync(b.ioQueue, ^{});
        assert(a.pollInFlight && values[1] == 63);
        [p.panel close];
        dispatch_semaphore_signal(slowDisplay);
        dispatch_sync(a.ioQueue, ^{});
        dispatch_sync(b.ioQueue, ^{});
        unsigned closedPolls = polls[0] + polls[1];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.4]];
        assert(!p.brightnessTimer && polls[0] + polls[1] == closedPolls);
        puts("Physical brightness readback, independent slow monitor and zero closed polls: OK");
        firstConnected = 2;
        [p refresh:nil];
        pump(^BOOL {
          return p.rows.count == 1 && p.rows[0].slider.enabled;
        });
        assert(p.rows[0].monitor.routeID == 2 && p.rows[0].slider.intValue == 63);
        puts("Two independently addressed mock monitors and removal: OK");
        dispatch_suspend(b.ioQueue);
        b.slider.intValue = 42;
        [p adjust:b.slider];
        [p screensChanged:nil];
        dispatch_resume(b.ioQueue);
        dispatch_sync(b.ioQueue, ^{
                      });
        assert(values[1] == 63);
        firstConnected = 3;
        [p refresh:nil];
        pump(^BOOL {
          return !p.rows.count && !p.status.stringValue.length;
        });
        assert(!p.builtinRow.hidden && p.retry.hidden);
        puts("Pending write cancelled; built-in-only state: OK");

        p.panel.animates = NO;
        [p.panel showRelativeToRect:p.item.button.bounds ofView:p.item.button preferredEdge:NSRectEdgeMinY];
        builtinBrightness = 0.75;
        pump(^BOOL { return p.builtinSlider.intValue == 75 && [p.builtinValue.stringValue isEqual:@"75%"]; });
        p.builtinSlider.trackingDrag = YES;
        builtinBrightness = 0.25;
        unsigned reads = builtinReads;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
        assert(builtinReads == reads && p.builtinSlider.intValue == 75);
        p.builtinSlider.trackingDrag = NO;
        pump(^BOOL { return p.builtinSlider.intValue == 25; });
        [p.panel close];
        reads = builtinReads;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
        assert(!p.brightnessTimer && builtinReads == reads);
        puts("Built-in brightness follows system while visible; no reads during drag or after close: OK");
    }
}
