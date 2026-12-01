#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

typedef struct { uint16_t current, maximum; } Luminance;

static inline uint8_t checksum(uint8_t seed, const uint8_t *bytes, size_t n) {
    for (size_t i = 0; i < n; i++) seed ^= bytes[i];
    return seed;
}

// Validate the base block independently of display vendor and product.
static inline bool validEDID(const uint8_t *bytes, size_t n) {
    static const uint8_t header[] = {0,255,255,255,255,255,255,0};
    if (!bytes || n < 128) return false;
    for (size_t i = 0; i < sizeof(header); i++) if (bytes[i] != header[i]) return false;
    uint8_t sum = 0;
    for (size_t i = 0; i < 128; i++) sum += bytes[i];
    return sum == 0;
}

static inline void getBrightnessFrame(uint8_t frame[4], bool standardChecksum) {
    frame[0] = 0x82; frame[1] = 0x01; frame[2] = 0x10;
    frame[3] = checksum(standardChecksum ? (0x6e ^ 0x51) : 0x6e, frame, 3);
}

typedef enum { ReplyInvalid, ReplyMeasured, ReplyUnsupported } BrightnessReply;

static inline BrightnessReply parseBrightness(const uint8_t *reply, size_t len, Luminance *result) {
    if (len != 11 || reply[0] != 0x6e || reply[1] != 0x88 || reply[2] != 0x02 ||
        reply[4] != 0x10 || checksum(0x50, reply, len) != 0) return ReplyInvalid;
    if (reply[3] == 1) return ReplyUnsupported;
    if (reply[3] != 0) return ReplyInvalid;
    uint16_t maximum = (uint16_t)(reply[6] << 8) | reply[7];
    uint16_t value = (uint16_t)(reply[8] << 8) | reply[9];
    if (maximum == 0 || value > maximum) return ReplyInvalid;
    *result = (Luminance){value, maximum};
    return ReplyMeasured;
}

static inline bool setBrightnessFrame(unsigned percent, Luminance level, uint8_t frame[6]) {
    if (percent > 100 || level.maximum == 0) return false;
    unsigned value = (level.maximum * percent + 50) / 100;
    frame[0] = 0x84; frame[1] = 0x03; frame[2] = 0x10;
    frame[3] = (uint8_t)(value >> 8); frame[4] = (uint8_t)value;
    frame[5] = checksum(0x6e ^ 0x51, frame, 5);
    return true;
}
