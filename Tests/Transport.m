// Replace only the transport boundary. No physical display receives these frames.
#define IOAVServiceReadI2C FakeRead
#define IOAVServiceWriteI2C FakeWrite
#import "Monitor.m"
#include <assert.h>

static IOReturn readStatus, writeStatus;
static unsigned writes;
static uint8_t response[11];

IOReturn FakeRead(CFTypeRef port, uint32_t address, uint32_t subaddress, void *out, uint32_t size) {
    assert(size == sizeof(response));
    memcpy(out, response, size);
    return readStatus;
}

IOReturn FakeWrite(CFTypeRef port, uint32_t address, uint32_t subaddress, void *frame, uint32_t size) {
    writes++;
    return writeStatus;
}

static void checkProjectorDetection(void) {
    uint8_t bytes[256] = {0,255,255,255,255,255,255,0};
    bytes[126] = 1;
    bytes[127] = 5;
    uint8_t *ext = bytes + 128;
    ext[0] = 0x70;
    ext[1] = 0x13;
    ext[2] = 16;
    ext[5] = 0x0c;
    ext[7] = 13;
    for (unsigned mode = 6; mode <= 13; mode++) {
        ext[9] = mode << 4;
        ext[21] = 0;
        for (unsigned i = 1; i < 21; i++) ext[21] -= ext[i];
        ext[127] = (uint8_t)-ext[0];
        NSData *data = [NSData dataWithBytes:bytes length:sizeof(bytes)];
        assert(declaresProjection((__bridge CFDataRef)data) == (mode >= 11));
    }
    ext[127]++;
    assert(!declaresProjection((__bridge CFDataRef)[NSData dataWithBytes:bytes length:256]));
    assert(!declaresProjection((__bridge CFDataRef)[NSData dataWithBytes:bytes length:150]));
    assert(projectorName(@"EPSON PROJECTOR") && !projectorName(@"LG HDR 4K") && !projectorName(@"BenQ"));
}

int main(void) {
    @autoreleasepool {
        checkProjectorDetection();
        Luminance level = {0};
        unsigned variant = 0;
        uint8_t measured[] = {0x6e, 0x88, 2, 0, 0x10, 0, 0, 100, 0, 43, 0};
        memcpy(response, measured, sizeof(response));
        response[10] = checksum(0x50, response, 10);
        assert(!getLevel(NULL, &level, &variant, NO, nil) && level.current == 43 && level.maximum == 100);
        response[3] = 1;
        response[10] = checksum(0x50, response, 10);
        assert([getLevel(NULL, &level, &variant, NO, nil) containsString:DisplayText(@"does not support", @"не поддерживает")]);
        response[10] ^= 1;
        assert([getLevel(NULL, &level, &variant, NO, nil) containsString:DisplayText(@"Invalid", @"Некорректный")]);
        readStatus = kIOReturnTimeout;
        assert(!getLevel(NULL, &level, &variant, NO, nil));
        readStatus = kIOReturnOffline;
        assert(getLevel(NULL, &level, &variant, NO, nil));
        writeStatus = kIOReturnNotPermitted;
        assert(getLevel(NULL, &level, &variant, NO, nil));
        writes = 0;
        __block unsigned checks = 0;
        assert(sendFrame(NULL, response, 6, ^BOOL {
                 return ++checks == 1;
               }) == kIOReturnAborted);
        assert(writes == 1);
        ExternalMonitor *first = [ExternalMonitor new], *second = [ExternalMonitor new];
        first.routeID = second.routeID = 1;
        first.name = second.name = @"Same name";
        first.identity = @"A";
        second.identity = @"B";
        assert(![first matchesMonitor:second]);
        puts("DDC replies, I/O errors, identity and cancellation between writes: OK");
    }
}
