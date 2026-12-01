#import "Language.h"
#import <AppKit/AppKit.h>
#import "Monitor.h"
#import "BuiltinDisplay.h"

// Account for the optical insets of SF Symbols and the percentage label.
static const CGFloat PanelWidth = 224;
static const CGFloat RowHeight = 30;
static const CGFloat BottomInset = 4.5;
// The painted controls sit 2 pt above the center of their row.
static const CGFloat TopInset = BottomInset + 4;

static void alignControls(NSImageView *icon, NSSlider *slider, NSTextField *value, CGFloat bottom) {
    CGFloat center = bottom + RowHeight / 2;
    icon.frame = NSMakeRect(12,center - 7,22,18);
    slider.controlSize = NSControlSizeSmall;
    slider.trackFillColor = [NSColor colorWithWhite:0.72 alpha:1];
    slider.frame = NSMakeRect(40,center - 9,128,22);
    value.frame = NSMakeRect(174,center - 7,38,16);
}

static NSImageView *displayIcon(NSString *symbol, NSString *label) {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:label];
    NSImageView *icon = [NSImageView imageViewWithImage:image];
    icon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightRegular];
    icon.contentTintColor = NSColor.secondaryLabelColor;
    icon.imageAlignment = NSImageAlignCenter;
    icon.toolTip = label;
    return icon;
}

static NSImage *projectorImage(void) {
    NSImage *image = [NSImage imageWithSize:NSMakeSize(21, 17) flipped:NO drawingHandler:^BOOL(NSRect __unused rect) {
        const CGFloat centerX = 10;
        NSBezierPath *screen = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(centerX - 7.7, 5, 15.4, 9.5)
                                                               xRadius:1 yRadius:1];
        [[NSColor colorWithWhite:0 alpha:0.30] setFill];
        [screen fill];
        [NSColor.blackColor setStroke];
        screen.lineWidth = 1.1;
        [screen stroke];

        NSBezierPath *roller = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(centerX - 9.25, 13.9, 18.5, 1.5)
                                                               xRadius:1 yRadius:1];
        [NSColor.blackColor setFill];
        [roller fill];

        NSBezierPath *pull = [NSBezierPath bezierPath];
        [pull moveToPoint:NSMakePoint(centerX, 5)];
        [pull lineToPoint:NSMakePoint(centerX, 3.2)];
        [pull appendBezierPathWithOvalInRect:NSMakeRect(centerX - 1.15, 0.9, 2.3, 2.3)];
        pull.lineWidth = 1.1;
        [pull stroke];
        return YES;
    }];
    image.template = YES;
    [image setAccessibilityDescription:DisplayText(@"Projector", @"Проектор")];
    return image;
}

// AppKit tracks the mouse until release. Continuous actions preview the
// native slider position; keyboard and accessibility actions commit directly.
@interface BrightnessSlider : NSSlider
@property SEL previewAction;
@property BOOL trackingDrag;
@property BOOL hasPreview;
@property BOOL dragCancelled;
@end

@implementation BrightnessSlider
- (BOOL)sendAction:(SEL)action to:(id)target {
    if (self.trackingDrag && action == self.action) {
        if (self.dragCancelled) return NO;
        self.hasPreview = YES;
        return [super sendAction:self.previewAction to:target];
    }
    return [super sendAction:action to:target];
}

- (void)setEnabled:(BOOL)enabled {
    if (!enabled && self.trackingDrag) self.dragCancelled = YES;
    [super setEnabled:enabled];
}

- (void)mouseDown:(NSEvent *)event {
    self.dragCancelled = NO;
    self.hasPreview = NO;
    self.trackingDrag = YES;
    [super mouseDown:event];
    self.trackingDrag = NO;
    if (self.hasPreview && !self.dragCancelled && self.enabled && self.window)
        [self sendAction:self.action to:self.target];
}
@end

@interface MonitorRow : NSView
@property(strong) ExternalMonitor *monitor;
@property(strong) NSBox *separator;
@property(strong) BrightnessSlider *slider;
@property(strong) NSTextField *valueLabel;
@property(strong) NSTextField *message;
@property(strong) NSImageView *icon;
@property uint16_t maximum;
@property(strong) NSNumber *lastRequest;
@property BOOL failed;
@property NSUInteger transactionID;
@property(strong) dispatch_queue_t ioQueue;
@property NSTimeInterval nextPoll;
@property BOOL pollInFlight;
@end

@implementation MonitorRow
- (instancetype)initWithMonitor:(ExternalMonitor *)monitor target:(id)target {
    if ((self = [super initWithFrame:NSMakeRect(0,0,PanelWidth,RowHeight)])) {
        _monitor = monitor;
        _ioQueue = dispatch_queue_create("local.deemmer.monitor", DISPATCH_QUEUE_SERIAL);
        _separator = [[NSBox alloc] initWithFrame:NSMakeRect(12,0,PanelWidth - 24,1)];
        _separator.boxType = NSBoxSeparator;
        [_separator setAccessibilityElement:NO];
        [self addSubview:_separator];
        NSString *kind = monitor.isProjector ? DisplayText(@"Projector", @"Проектор") : DisplayText(@"Monitor", @"Монитор");
        _icon = displayIcon(@"display", kind);
        if (monitor.isProjector) _icon.image = projectorImage();
        [self addSubview:_icon];
        _slider = [BrightnessSlider sliderWithValue:50 minValue:0 maxValue:100 target:target action:@selector(adjust:)];
        _slider.continuous = YES;
        _slider.previewAction = @selector(previewExternal:);
        _slider.enabled = NO;
        [self addSubview:_slider];
        _valueLabel = [NSTextField labelWithString:@"…"];
        _valueLabel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
        _valueLabel.alignment = NSTextAlignmentRight;
        [self addSubview:_valueLabel];
        _message = [NSTextField wrappingLabelWithString:@""];
        _message.font = [NSFont systemFontOfSize:11];
        _message.textColor = NSColor.secondaryLabelColor;
        [self addSubview:_message];
    }
    return self;
}

- (CGFloat)placeAt:(CGFloat)y {
    BOOL hasMessage = self.message.stringValue.length > 0;
    self.message.hidden = !hasMessage;
    CGFloat extra = hasMessage ? ceil([self.message.cell cellSizeForBounds:NSMakeRect(0,0,200,CGFLOAT_MAX)].height) + 4 : 0;
    // Give each side of the divider the same inset as the corresponding panel edge.
    CGFloat gap = self.separator.hidden ? 0 : TopInset + NSHeight(self.separator.frame) + BottomInset;
    // Center the separator stroke between the visible slider thumbs on Retina.
    [self.separator setFrameOrigin:NSMakePoint(12,TopInset - 0.5)];
    self.frame = NSMakeRect(0,y,PanelWidth,RowHeight + gap + extra);
    self.message.frame = NSMakeRect(12,gap + 2,200,MAX(0, extra - 4));
    alignControls(self.icon, self.slider, self.valueLabel, gap + extra);
    if (self.monitor.isProjector) self.icon.frame = NSOffsetRect(self.icon.frame, 0, -1);
    return NSMaxY(self.frame);
}
@end

static const CGFloat TipHeight = 7;

@interface PanelSurface : NSView
@property CGFloat tipX;
@end

@implementation PanelSurface
- (void)drawRect:(NSRect)dirty {
    NSRect body = self.bounds;
    body.size.height -= TipHeight;
    CGFloat x = self.tipX, y = NSMaxY(body);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:body xRadius:16 yRadius:16];
    NSBezierPath *tip = [NSBezierPath bezierPath];
    [tip moveToPoint:NSMakePoint(x - 9,y - 1)];
    [tip curveToPoint:NSMakePoint(x - 2,y + 5.5) controlPoint1:NSMakePoint(x - 6,y) controlPoint2:NSMakePoint(x - 4,y + 4)];
    [tip curveToPoint:NSMakePoint(x + 2,y + 5.5) controlPoint1:NSMakePoint(x - 1,y + 7.5) controlPoint2:NSMakePoint(x + 1,y + 7.5)];
    [tip curveToPoint:NSMakePoint(x + 9,y - 1) controlPoint1:NSMakePoint(x + 4,y + 4) controlPoint2:NSMakePoint(x + 6,y)];
    [tip closePath];
    // Fill the union in a single opaque color in either system appearance.
    BOOL dark = [[self.effectiveAppearance bestMatchFromAppearancesWithNames:
        @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqual:NSAppearanceNameDarkAqua];
    [[NSColor colorWithSRGBRed:dark ? .115 : .96 green:dark ? .115 : .96
                          blue:dark ? .12 : .97 alpha:1] setFill];
    [path fill];
    [tip fill];
}
@end

@interface MenuPanel : NSPanel
@end
@implementation MenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (void)cancelOperation:(id)sender { [self close]; }
@end

@interface BrightnessPanel : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(strong) NSStatusItem *item;
@property(strong) MenuPanel *panel;
@property(strong) PanelSurface *surface;
@property(weak) NSView *anchor;
@property(strong) id outsideClick;
@property(strong) id localClick;
@property(copy) NSArray<MonitorRow *> *rows;
@property(strong) NSTextField *status;
@property(strong) NSButton *retry;
@property BOOL discoveryFailed;
@property(strong) NSView *builtinRow;
@property(strong) BrightnessSlider *builtinSlider;
@property(strong) NSTextField *builtinValue;
@property CGDirectDisplayID builtinID;
@property(strong) NSTimer *brightnessTimer;
@property(strong) dispatch_queue_t bus;
@property NSUInteger generation;
@property NSUInteger pollSession;
@end

@implementation BrightnessPanel

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    self.bus = dispatch_queue_create("local.deemmer.display", DISPATCH_QUEUE_SERIAL);
    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    NSStatusBarButton *button = self.item.button;
    NSImage *sun = [NSImage imageWithSystemSymbolName:@"sun.max" accessibilityDescription:DisplayText(@"Display brightness", @"Яркость дисплеев")];
    if (sun) button.image = sun; else button.title = @"☀";
    button.toolTip = DisplayText(@"Deemmer — display brightness", @"Deemmer — яркость дисплеев");
    button.target = self;
    button.action = @selector(toggle:);

    [button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    PanelSurface *content = [[PanelSurface alloc] initWithFrame:NSMakeRect(0,0,PanelWidth,40)];
    self.builtinRow = [[NSView alloc] initWithFrame:NSMakeRect(0,0,PanelWidth,RowHeight)];
    self.builtinRow.hidden = YES;
    [content addSubview:self.builtinRow];
    NSImageView *macIcon = displayIcon(@"laptopcomputer", DisplayText(@"Built-in Mac display", @"Встроенный дисплей Mac"));
    [self.builtinRow addSubview:macIcon];
    self.builtinSlider = [BrightnessSlider sliderWithValue:0 minValue:0 maxValue:100 target:self action:@selector(adjustBuiltin:)];
    self.builtinSlider.continuous = YES;
    self.builtinSlider.previewAction = @selector(previewBuiltin:);
    [self.builtinSlider setAccessibilityLabel:DisplayText(@"Built-in display brightness, percent", @"Яркость встроенного дисплея, в процентах")];
    [self.builtinRow addSubview:self.builtinSlider];
    self.builtinValue = [NSTextField labelWithString:@"—"];
    self.builtinValue.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    self.builtinValue.alignment = NSTextAlignmentRight;
    alignControls(macIcon, self.builtinSlider, self.builtinValue, 0);
    [self.builtinRow addSubview:self.builtinValue];

    self.status = [NSTextField wrappingLabelWithString:@""];
    self.status.font = [NSFont systemFontOfSize:11];
    self.status.textColor = NSColor.secondaryLabelColor;
    [content addSubview:self.status];
    self.retry = [NSButton buttonWithTitle:DisplayText(@"Retry", @"Повторить") target:self action:@selector(refresh:)];
    self.retry.frame = NSMakeRect(12,5,100,26);
    self.retry.hidden = YES;
    [content addSubview:self.retry];
    self.surface = content;
    self.panel = [[MenuPanel alloc] initWithContentRect:content.bounds
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:NO];
    self.panel.contentView = content;
    self.panel.delegate = self;
    self.panel.backgroundColor = NSColor.clearColor;
    self.panel.opaque = NO;
    self.panel.hasShadow = YES;
    self.panel.hidesOnDeactivate = NO;
    self.panel.releasedWhenClosed = NO;
    self.panel.level = NSPopUpMenuWindowLevel;
    self.panel.collectionBehavior = NSWindowCollectionBehaviorTransient | NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.panel.accessibilityLabel = DisplayText(@"Display brightness", @"Яркость дисплеев");
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screensChanged:)
        name:NSApplicationDidChangeScreenParametersNotification object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(screensChanged:)
        name:NSWorkspaceDidWakeNotification object:nil];
}

- (void)toggle:(id)sender {
    NSEvent *event = NSApp.currentEvent;
    if (event.type == NSEventTypeRightMouseUp || (event.modifierFlags & NSEventModifierFlagControl)) {
        [self.panel close];
        NSMenu *menu = [NSMenu new];
        [menu addItemWithTitle:DisplayText(@"Quit", @"Выход") action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSMinY(self.item.button.bounds))
                               inView:self.item.button];
        return;
    }
    if (self.panel.visible) { [self.panel close]; return; }
    [self refresh:sender];
    [self showPanelAt:self.item.button];
}

- (NSRect)anchorScreenRect {
    NSView *anchor = self.anchor;
    if (!anchor.window) return NSZeroRect;
    return [anchor.window convertRectToScreen:[anchor convertRect:anchor.bounds toView:nil]];
}

- (void)positionPanel {
    NSView *anchor = self.anchor;
    if (!anchor.window) return;
    NSRect button = self.anchorScreenRect;
    NSRect screen = anchor.window.screen.frame;
    NSSize size = self.panel.frame.size;
    CGFloat x = MIN(MAX(NSMidX(button) - size.width / 2, NSMinX(screen)), NSMaxX(screen) - size.width);
    self.surface.tipX = MIN(MAX(NSMidX(button) - x, 12), size.width - 12);
    self.surface.needsDisplay = YES;
    [self.panel setFrameTopLeftPoint:NSMakePoint(x, NSMinY(button))];
}

- (void)showPanelAt:(NSView *)anchor {
    if (self.panel.visible || !anchor.window) return;
    self.anchor = anchor;
    [self positionPanel];
    [self.panel makeKeyAndOrderFront:nil];
    [self.item.button highlight:YES];
    NSEventMask clicks = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown;
    __weak BrightnessPanel *owner = self;
    self.outsideClick = [NSEvent addGlobalMonitorForEventsMatchingMask:clicks handler:^(__unused NSEvent *event) {
        // The menu bar can deliver the press globally before the button handles release.
        if (!NSPointInRect(NSEvent.mouseLocation, owner.anchorScreenRect)) [owner.panel close];
    }];
    self.localClick = [NSEvent addLocalMonitorForEventsMatchingMask:clicks handler:^NSEvent *(NSEvent *event) {
        if (event.window != owner.panel && !NSPointInRect(NSEvent.mouseLocation, owner.anchorScreenRect))
            [owner.panel close];
        return event;
    }];
    [self.brightnessTimer invalidate];
    self.brightnessTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self
        selector:@selector(pollBrightness:) userInfo:nil repeats:YES];
    self.brightnessTimer.tolerance = 0.05;
}

- (void)windowWillClose:(NSNotification *)notification {
    if (self.localClick) [NSEvent removeMonitor:self.localClick];
    if (self.outsideClick) [NSEvent removeMonitor:self.outsideClick];
    self.localClick = nil;
    self.outsideClick = nil;
    self.anchor = nil;
    [self.item.button highlight:NO];
    [self.brightnessTimer invalidate];
    self.brightnessTimer = nil;
    self.pollSession++;
}

- (void)pollBrightness:(NSTimer *)timer {
    if (!self.panel.visible) return;
    if (self.builtinID && !self.builtinSlider.trackingDrag)
        [self updateBuiltinValue];
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    for (MonitorRow *row in self.rows) {
        if (row.nextPoll > 0 && now >= row.nextPoll && !row.pollInFlight &&
            row.slider.enabled && !row.slider.trackingDrag)
            [self pollExternal:row];
    }
}

- (void)pollExternal:(MonitorRow *)row {
    NSUInteger session = self.pollSession, generation = self.generation, transaction = row.transactionID;
    BOOL (^current)(void) = ^BOOL{
        return session == self.pollSession && generation == self.generation && transaction == row.transactionID;
    };
    row.pollInFlight = YES;
    dispatch_async(row.ioQueue, ^{
        Luminance level = {0};
        if (current()) [row.monitor readLevel:&level polling:YES current:current];
        dispatch_async(dispatch_get_main_queue(), ^{
            row.pollInFlight = NO;
            if (!current()) return;
            row.nextPoll = NSProcessInfo.processInfo.systemUptime + (level.maximum ? 1 : 8);
            if (!level.maximum || row.slider.trackingDrag) return;
            row.maximum = level.maximum;
            unsigned percent = (100U * level.current + level.maximum / 2) / level.maximum;
            if (row.slider.integerValue != percent) {
                row.slider.integerValue = percent;
                row.valueLabel.stringValue = [NSString stringWithFormat:@"%u%%", percent];
            }
        });
    });
}

- (void)screensChanged:(NSNotification *)note {
    self.generation++;
    for (MonitorRow *row in self.rows) {
        row.maximum = 0;
        row.lastRequest = nil;
        row.slider.enabled = NO;
    }
    if (self.panel.visible) [self refresh:nil];
}

- (void)refreshBuiltin {
    self.builtinID = FindBuiltinDisplay();
    self.builtinRow.hidden = !self.builtinID;
    [self updateBuiltinValue];
}

- (void)updateBuiltinValue {
    float level = 0;
    BOOL available = self.builtinID && ReadBuiltinBrightness(self.builtinID, &level);
    self.builtinSlider.enabled = available;
    double percent = available ? level * 100 : 0;
    if (self.builtinSlider.doubleValue != percent) self.builtinSlider.doubleValue = percent;
    NSString *label = available ? [NSString stringWithFormat:@"%ld%%", lround(percent)] : @"—";
    if (![self.builtinValue.stringValue isEqualToString:label]) self.builtinValue.stringValue = label;
    self.builtinValue.toolTip = available ? nil : DisplayText(@"Could not read the built-in display brightness.", @"Не удалось прочитать яркость встроенного дисплея.");
}

- (void)previewBuiltin:(NSSlider *)slider {
    self.builtinValue.stringValue = [NSString stringWithFormat:@"%ld%%", lround(slider.doubleValue)];
}

- (void)adjustBuiltin:(NSSlider *)sender {
    BOOL sent = SetBuiltinBrightness(self.builtinID, sender.floatValue / 100);
    [self refreshBuiltin];
    if (!sent && self.builtinSlider.enabled) {
        self.builtinValue.stringValue = @"!";
        self.builtinValue.toolTip = DisplayText(@"Could not change the built-in display brightness.", @"Не удалось изменить яркость встроенного дисплея.");
    }
    [self layoutPanel];
}

- (void)layoutPanel {
    BOOL failed = NO;
    for (MonitorRow *row in self.rows) failed |= row.failed;
    self.retry.hidden = !(failed || self.discoveryFailed);
    CGFloat y = self.retry.hidden ? BottomInset : 32;
    self.status.hidden = !self.status.stringValue.length;
    if (!self.status.hidden) {
        CGFloat h = ceil([self.status.cell cellSizeForBounds:NSMakeRect(0,0,174,CGFLOAT_MAX)].height);
        self.status.frame = NSMakeRect(12,y + 6,174,h);
        y += h + 12;
    }
    if (!self.builtinRow.hidden) {
        [self.builtinRow setFrameOrigin:NSMakePoint(0,y)];
        y += RowHeight;
    }
    for (MonitorRow *row in self.rows.reverseObjectEnumerator) {
        row.separator.hidden = self.builtinRow.hidden && row == self.rows.lastObject;
        y = [row placeAt:y];
    }
    NSSize size = NSMakeSize(PanelWidth, MAX(40,y + TopInset) + TipHeight);
    if (!NSEqualSizes(size, self.panel.frame.size)) {
        [self.panel setContentSize:size];
        [self.panel invalidateShadow];
    }
    if (self.panel.visible) [self positionPanel];
}

- (void)refresh:(id)sender {
    NSUInteger ticket = ++self.generation;
    NSUInteger session = self.pollSession;
    [self refreshBuiltin];
    for (MonitorRow *row in self.rows) row.slider.enabled = NO;
    self.discoveryFailed = NO;
    self.status.stringValue = self.rows.count ? @"" : DisplayText(@"Looking for monitors…", @"Поиск мониторов…");
    [self layoutPanel];
    dispatch_async(self.bus, ^{
        if (ticket != self.generation || session != self.pollSession) return;
        NSString *error = nil;
        NSArray *monitors = FindExternalMonitors(&error);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ticket != self.generation || session != self.pollSession) return;
            NSMutableDictionary *previous = [NSMutableDictionary dictionary];
            for (MonitorRow *row in self.rows) {
                previous[@(row.monitor.routeID)] = row;
            }
            NSMutableArray *rows = [NSMutableArray array];
            for (ExternalMonitor *monitor in monitors) {
                MonitorRow *row = previous[@(monitor.routeID)];
                if (![monitor matchesMonitor:row.monitor] || monitor.isProjector != row.monitor.isProjector)
                    row = [[MonitorRow alloc] initWithMonitor:monitor target:self];
                NSString *title = monitors.count == 1 ? monitor.name :
                    [NSString stringWithFormat:@"%@ · %@ %lu",monitor.name,monitor.isProjector ? DisplayText(@"projector", @"проектор") : DisplayText(@"monitor", @"монитор"),(unsigned long)rows.count + 1];
                row.icon.toolTip = title;
                row.slider.toolTip = title;
                [row.slider setAccessibilityLabel:[DisplayText(@"Brightness: ", @"Яркость: ") stringByAppendingString:title]];
                if (!row.superview) [self.surface addSubview:row];
                [rows addObject:row];
            }
            for (MonitorRow *oldRow in self.rows) {
                if (![rows containsObject:oldRow]) [oldRow removeFromSuperview];
            }
            self.rows = rows;
            self.discoveryFailed = error != nil;
            self.status.stringValue = error ?: @"";
            if (!error && !monitors.count && !self.builtinID) {
                self.status.stringValue = DisplayText(@"Connect a monitor and wake it from sleep.", @"Подключите монитор и выведите его из сна.");
                self.discoveryFailed = YES;
            }
            for (MonitorRow *row in self.rows) [self transact:row request:-1];
            [self layoutPanel];
        });
    });
}

- (void)previewExternal:(NSSlider *)slider {
    MonitorRow *row = (MonitorRow *)slider.superview;
    row.transactionID++;
    row.valueLabel.stringValue = [NSString stringWithFormat:@"%ld%%", lround(slider.doubleValue)];
}

- (void)adjust:(NSSlider *)slider {
    MonitorRow *row = (MonitorRow *)slider.superview;
    [self transact:row request:(NSInteger)lround(slider.doubleValue)];
}

- (void)transact:(MonitorRow *)row request:(NSInteger)request {
    NSUInteger ticket = self.generation;
    NSUInteger session = self.pollSession;
    row.nextPoll = 0;
    uint16_t maximum = row.maximum;
    NSUInteger transactionID = ++row.transactionID;
    if (request >= 0)
        row.valueLabel.stringValue = [NSString stringWithFormat:@"%ld%%", (long)request];
    ExternalMonitor *monitor = row.monitor;
    BOOL (^current)(void) = ^BOOL{
        return ticket == self.generation && transactionID == row.transactionID &&
            (request >= 0 || session == self.pollSession);
    };
    dispatch_async(row.ioQueue, ^{
        if (!current()) return;
        Luminance level = {0};
        NSString *error = request < 0 ? [monitor readLevel:&level polling:NO current:current]
            : [monitor setPercent:(unsigned)request maximum:maximum level:&level current:current];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!current()) return;
            row.failed = NO;
            row.message.stringValue = @"";
            row.slider.enabled = !error;
            if (error) {
                row.failed = YES;
                row.maximum = 0;
                row.lastRequest = nil;
                row.valueLabel.stringValue = @"—";
                row.message.stringValue = error;
            } else if (level.maximum) {
                unsigned actual = (100U * level.current + level.maximum / 2) / level.maximum;
                row.maximum = level.maximum;
                row.nextPoll = NSProcessInfo.processInfo.systemUptime + 1;
                row.lastRequest = nil;
                row.slider.doubleValue = actual;
                row.valueLabel.stringValue = [NSString stringWithFormat:@"%u%%",actual];
                if (request >= 0 && labs(request - (NSInteger)actual) > 1)
                    row.message.stringValue = DisplayText(@"Showing the brightness reported by the monitor.", @"Показано значение, которое вернул монитор.");
            } else {
                if (request >= 0) row.lastRequest = @(request);
                row.slider.doubleValue = row.lastRequest ? row.lastRequest.doubleValue : 50;
                row.valueLabel.stringValue = row.lastRequest ? [NSString stringWithFormat:@"%@%%",row.lastRequest] : @"—";
                row.message.stringValue = row.lastRequest ? DisplayText(@"Showing the requested brightness. The monitor did not respond.", @"Показан отправленный уровень. Ответа от монитора нет.")
                    : DisplayText(@"The monitor did not report its brightness. Check DDC/CI or try the slider.", @"Монитор не сообщил яркость. Проверьте DDC/CI или попробуйте ползунок.");
            }
            [self layoutPanel];
        });
    });
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        __attribute__((objc_precise_lifetime)) BrightnessPanel *delegate = [BrightnessPanel new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
