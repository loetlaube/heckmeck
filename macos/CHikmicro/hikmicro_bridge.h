#ifndef HIKMICRO_BRIDGE_H
#define HIKMICRO_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    HIKMICRO_FRAME_BYTES = 176128,
    HIKMICRO_PREVIEW_WIDTH = 256,
    HIKMICRO_PREVIEW_HEIGHT = 192,
    HIKMICRO_PALETTE_GRAY = 0,
    HIKMICRO_PALETTE_IRON = 1,
    HIKMICRO_OK = 0,
    HIKMICRO_INVALID_ARGUMENT = 1,
    HIKMICRO_WRONG_FRAME_SIZE = 2,
    HIKMICRO_MISSING_DEVICE_MARKER = 3,
    HIKMICRO_MISSING_SUMMARY_MARKER = 4,
};

typedef struct {
    uint16_t code;
    uint16_t x;
    uint16_t y;
} HikmicroPoint;

typedef struct {
    uint16_t available;
    HikmicroPoint hot;
    HikmicroPoint cold;
} HikmicroSummary;

bool hikmicro_check_live_frame(const uint8_t *input, size_t input_len);

/* Estimates a temperature code at the given source pixel, or returns NaN. */
double hikmicro_estimate_temperature_code(const uint8_t *input, size_t input_len,
                                          size_t x, size_t y);

/* Output is the palette at all 256 intensities as tightly packed RGB8. */
int hikmicro_render_palette(uint32_t palette, uint8_t *output, size_t output_len);

/* Output is tightly packed RGB8. The caller owns all buffers. */
int hikmicro_render_frame(const uint8_t *input, size_t input_len,
                          uint32_t palette, uint8_t *output, size_t output_len,
                          HikmicroSummary *summary);

#endif
