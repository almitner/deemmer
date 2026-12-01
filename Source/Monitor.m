#import "Language.h"
#import "Monitor.h"
#import <IOKit/IOKitLib.h>
#import <unistd.h>

// Apple Silicon display transport. Symbols are exported by IOKit without a public header.
extern CFTypeRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t) __attribute__((weak_import));
extern IOReturn IOAVServiceCopyEDID(CFTypeRef, CFDataRef *) __attribute__((weak_import));
extern IOReturn IOAVServiceReadI2C(CFTypeRef, uint32_t, uint32_t, void *, uint32_t) __attribute__((weak_import));
extern IOReturn IOAVServiceWriteI2C(CFTypeRef, uint32_t, uint32_t, void *, uint32_t) __attribute__((weak_import));

// A fallback for connections which expose the monitor identity only on the framebuffer.
// Match the display route on the proxy to the corresponding framebuffer, never by list order.
static NSDictionary *framebufferProduct(io_service_t item) {
    id attrs = CFBridgingRelease(IORegistryEntryCreateCFProperty(item, CFSTR("DisplayAttributes"), NULL, 0));
    if (![attrs isKindOfClass:NSDictionary.class]) return nil;
    id product = attrs[@"ProductAttributes"];
    return [product isKindOfClass:NSDictionary.class] ? product : nil;
}

static NSDictionary *findProduct(io_service_t proxy) {
    io_string_t path;
    if (IORegistryEntryGetPath(proxy, kIOServicePlane, path) != KERN_SUCCESS) return nil;
    NSString *proxyPath = @(path);
    NSString *parent = proxyPath.stringByDeletingLastPathComponent.lastPathComponent;
    NSString *route = [parent componentsSeparatedByString:@":"].firstObject;
    NSMutableDictionary *matches = [NSMutableDictionary dictionary];
    for (NSString *type in @[@"AppleCLCD2", @"IOMobileFramebufferShim"]) {
        io_iterator_t frames = IO_OBJECT_NULL;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(type.UTF8String), &frames) != KERN_SUCCESS) continue;
        io_service_t item;
        while ((item = IOIteratorNext(frames))) {
            if (IORegistryEntryGetPath(item, kIOServicePlane, path) == KERN_SUCCESS) {
                NSString *framePath = @(path);
                NSString *node = framePath.stringByDeletingLastPathComponent.lastPathComponent;
                BOOL sameBranch = [proxyPath hasPrefix:[framePath stringByAppendingString:@"/"]];
                BOOL sameRoute = [parent containsString:@":"] && route.length &&
                    [[node componentsSeparatedByString:@"@"].firstObject isEqual:route];
                if (sameBranch || sameRoute) matches[framePath] = framebufferProduct(item) ?: @{};
            }
            IOObjectRelease(item);
        }
        IOObjectRelease(frames);
    }
    return matches.count == 1 ? matches.allValues.firstObject : nil;
}

static NSString *edidName(CFDataRef edid) {
    if (!edid) return nil;
    const uint8_t *bytes = CFDataGetBytePtr(edid);
    if (!validEDID(bytes, CFDataGetLength(edid))) return nil;
    for (int i = 54; i <= 108; i += 18) {
        if (bytes[i] || bytes[i+1] || bytes[i+2] || bytes[i+3] != 0xfc) continue;
        size_t length = 0;
        while (length < 13 && bytes[i+5+length] >= 32 && bytes[i+5+length] < 127) length++;
        NSString *name = [[NSString alloc] initWithBytes:bytes+i+5 length:length encoding:NSASCIIStringEncoding];
        name = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (name.length) return name;
    }
    return DisplayText(@"Monitor", @"Монитор");
}

// DisplayID 1.x Display Device Data Block, display operating mode (VESA).
static BOOL declaresProjection(CFDataRef edid) {
    const uint8_t *base = CFDataGetBytePtr(edid);
    size_t size = CFDataGetLength(edid);
    if (!validEDID(base, size)) return NO;
    for (size_t block = 1; block <= base[126] && block < size / 128; block++) {
        const uint8_t *ext = base + block * 128;
        if (ext[0] != 0x70 || (ext[1] >> 4) != 1 || ext[2] > 121) continue;
        size_t end = 5 + ext[2];
        uint8_t outerSum = 0, sectionSum = 0;
        for (size_t i = 0; i < 128; i++) outerSum += ext[i];
        for (size_t i = 1; i <= end; i++) sectionSum += ext[i];
        if (outerSum || sectionSum) continue;
        for (size_t pos = 5; pos + 3 <= end;) {
            size_t length = ext[pos + 2];
            if (pos + 3 + length > end) break;
            if (ext[pos] == 0x0c && ext[pos + 1] == 0 && length == 13) {
                unsigned mode = ext[pos + 4] >> 4;
                if (mode >= 0x0b && mode <= 0x0d) return YES;
            }
            pos += 3 + length;
        }
    }
    return NO;
}

static BOOL projectorName(NSString *name) {
    NSArray *words = [name.lowercaseString componentsSeparatedByCharactersInSet:
        NSCharacterSet.alphanumericCharacterSet.invertedSet];
    return [words containsObject:@"projector"] || [words containsObject:@"проектор"];
}

@interface ExternalMonitor ()
@property uint64_t routeID;
@property(copy) NSString *name;
@property(copy) id identity;
@property unsigned readVariant;
@property(getter=isProjector) BOOL projector;
@end

static ExternalMonitor *describeMonitor(io_service_t entry, CFTypeRef port, BOOL classify) {
    ExternalMonitor *monitor = [ExternalMonitor new];
    uint64_t route = 0;
    if (IORegistryEntryGetRegistryEntryID(entry, &route) != KERN_SUCCESS) return nil;
    monitor.routeID = route;
    CFDataRef edid = NULL;
    if (port && IOAVServiceCopyEDID && IOAVServiceCopyEDID(port, &edid) == kIOReturnSuccess &&
        edid && CFGetTypeID(edid) == CFDataGetTypeID()) {
        monitor.name = edidName(edid);
        if (classify) monitor.projector = declaresProjection(edid);
        if (monitor.name) monitor.identity = [NSData dataWithBytes:CFDataGetBytePtr(edid) length:128];
    }
    if (edid) CFRelease(edid);
    if (!monitor.name) {
        NSDictionary *product = findProduct(entry);
        id name = product[@"ProductName"];
        if ([name isKindOfClass:NSString.class] && [name length]) monitor.name = name;
        else if ([product[@"ProductID"] isKindOfClass:NSNumber.class]) monitor.name = DisplayText(@"Monitor", @"Монитор");
        monitor.identity = product;
    }
    if (classify && !monitor.projector) monitor.projector = projectorName(monitor.name);
    return monitor.name ? monitor : nil;
}

NSArray<ExternalMonitor *> *FindExternalMonitors(NSString **error) {
    *error = nil;
    if (!IOAVServiceCreateWithService || !IOAVServiceReadI2C || !IOAVServiceWriteI2C) {
        *error = DisplayText(@"This version of macOS does not provide the display interface.", @"Эта версия macOS не предоставляет интерфейс дисплея.");
        return @[];
    }
    io_iterator_t it = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &it) != KERN_SUCCESS) {
        *error = DisplayText(@"Could not list connected displays.", @"Не удалось получить список подключённых дисплеев.");
        return @[];
    }
    NSMutableArray *monitors = [NSMutableArray array];
    io_service_t entry;
    while ((entry = IOIteratorNext(it))) {
        NSString *location = CFBridgingRelease(IORegistryEntryCreateCFProperty(entry, CFSTR("Location"), NULL, 0));
        if ([@"External" isEqual:location]) {
            CFTypeRef port = IOAVServiceCreateWithService(NULL, entry);
            ExternalMonitor *monitor = describeMonitor(entry, port, YES);
            if (monitor) [monitors addObject:monitor];
            if (port) CFRelease(port);
        }
        IOObjectRelease(entry);
    }
    IOObjectRelease(it);
    return [monitors sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"routeID" ascending:YES]]];
}

// Repeat an identical frame: a number of display controllers ignore the first transaction.
static IOReturn sendFrame(CFTypeRef port, uint8_t *frame, unsigned length, BOOL (^current)(void)) {
    if (current && !current()) return kIOReturnAborted;
    IOReturn first = IOAVServiceWriteI2C(port, 0x37, 0x51, frame, length);
    usleep(12000);
    if (current && !current()) return kIOReturnAborted;
    IOReturn second = IOAVServiceWriteI2C(port, 0x37, 0x51, frame, length);
    return second == kIOReturnSuccess ? second : first;
}

static NSString *getLevel(CFTypeRef port, Luminance *level, unsigned *variant, BOOL polling, BOOL (^current)(void)) {
    BOOL silent = NO, malformed = NO;
    IOReturn lastError = kIOReturnError;
    for (unsigned i = 0; i < (polling ? 1U : 4U); i++) {
        unsigned attempt = polling ? *variant : i;
        uint8_t frame[4], reply[11] = {0};
        getBrightnessFrame(frame, (attempt % 2) == 0);
        IOReturn status = sendFrame(port, frame, sizeof(frame), current);
        if (status == kIOReturnSuccess) {
            usleep(attempt < 2 ? 55000 : 100000);
            if (current && !current()) return nil;
            status = IOAVServiceReadI2C(port, 0x37, 0, reply, sizeof(reply));
            if (status == kIOReturnSuccess) {
                BrightnessReply parsed = parseBrightness(reply, sizeof(reply), level);
                if (parsed == ReplyMeasured) {
                    *variant = attempt;
                    return nil;
                }
                if (parsed == ReplyUnsupported) return DisplayText(@"This monitor does not support DDC/CI brightness control.", @"Монитор не поддерживает управление яркостью по DDC/CI.");
                static const uint8_t empty[11] = {0};
                BOOL nullReply = reply[0] == 0x6e && reply[1] == 0x80 && checksum(0x50, reply, 3) == 0;
                if (nullReply || memcmp(reply, empty, sizeof(empty)) == 0) silent = YES;
                else malformed = YES;
            } else if (status == kIOReturnTimeout || status == kIOReturnNotResponding) {
                silent = YES;
            }
        }
        if (status == kIOReturnNoDevice || status == kIOReturnOffline)
            return DisplayText(@"The monitor is disconnected or asleep.", @"Монитор отключён или находится в режиме сна.");
        if (status != kIOReturnSuccess) lastError = status;
        if (current && !current()) return nil;
        if (!polling) usleep(20000);
    }
    // Some controllers accept SET even when GET is silent.
    if (malformed) return DisplayText(@"Invalid DDC/CI response. Check the connection.", @"Некорректный ответ DDC/CI. Проверьте подключение.");
    if (silent) return nil;
    return [NSString stringWithFormat:DisplayText(@"Monitor communication error (0x%08x).", @"Ошибка обмена с монитором (0x%08x)."), (unsigned)lastError];
}

@implementation ExternalMonitor

- (BOOL)matchesMonitor:(ExternalMonitor *)other {
    return other && self.routeID == other.routeID && [self.identity isEqual:other.identity];
}

- (CFTypeRef)copyPort CF_RETURNS_RETAINED {
    io_service_t entry = IOServiceGetMatchingService(kIOMainPortDefault, IORegistryEntryIDMatching(self.routeID));
    if (!entry) return NULL;
    CFTypeRef port = IOAVServiceCreateWithService(NULL, entry);
    if (port && ![self matchesMonitor:describeMonitor(entry, port, NO)]) {
        CFRelease(port);
        port = NULL;
    }
    IOObjectRelease(entry);
    return port;
}

- (NSString *)readLevel:(Luminance *)level polling:(BOOL)polling current:(BOOL (^)(void))current {
    *level = (Luminance){0};
    CFTypeRef port = [self copyPort];
    if (!port) return DisplayText(@"The monitor is unavailable. Check the connection.", @"Канал монитора недоступен. Проверьте подключение.");
    NSString *error = getLevel(port, level, &_readVariant, polling, current);
    CFRelease(port);
    return error;
}

- (NSString *)setPercent:(unsigned)percent maximum:(uint16_t)knownMaximum level:(Luminance *)level current:(BOOL (^)(void))current {
    *level = (Luminance){0};
    if (percent > 100) return DisplayText(@"Brightness is out of range.", @"Значение яркости вне диапазона.");
    CFTypeRef port = [self copyPort];
    if (!port) return DisplayText(@"The monitor connection changed. Check the connection.", @"Подключение изменилось. Проверьте подключение.");
    NSString *error = nil;
    // Some monitors accept Set VCP without reporting their scale.
    Luminance scale = {0, knownMaximum ? knownMaximum : 100};
    uint8_t frame[6];
    setBrightnessFrame(percent, scale, frame);
    IOReturn result = sendFrame(port, frame, sizeof(frame), current);
    if (result == kIOReturnSuccess) {
        usleep(100000);
        if (current()) {
            NSString *readError = getLevel(port, level, &_readVariant, NO, current);
            if (readError) error = [DisplayText(@"Command sent. ", @"Команда отправлена. ") stringByAppendingString:readError];
        }
    } else {
        error = [NSString stringWithFormat:DisplayText(@"Could not send the command to the monitor (0x%08x).", @"Не удалось передать команду монитору (0x%08x)."), (unsigned)result];
    }
    CFRelease(port);
    return error;
}
@end
