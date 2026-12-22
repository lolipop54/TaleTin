// SPDX-License-Identifier: GPL-3.0-only
#ifndef TALETIN_VERTICAL_H
#define TALETIN_VERTICAL_H
#include <stdint.h>

#ifdef _WIN32
#define TV_API __declspec(dllexport)
#else
#define TV_API __attribute__((visibility("default")))
#endif
#ifdef __cplusplus
extern "C" {
#endif

typedef struct TvFont TvFont;
typedef struct TvResult TvResult;
typedef struct TvOutline TvOutline;

typedef struct TvGlyph {
  uint32_t id, cluster;
  int32_t advance_x, advance_y, offset_x, offset_y;
} TvGlyph;

typedef struct TvPoint {
  uint32_t operation;
  float x1, y1, x2, y2, x3, y3;
} TvPoint;

TV_API TvFont *tv_font_open(const uint8_t *data, uint32_t length, uint32_t face, float weight);
TV_API TvFont *tv_font_open_file(const char *path, uint32_t face, float weight);
TV_API TvFont *tv_font_open_region(const char *path, uint32_t start, uint32_t length, float weight);
TV_API void tv_font_close(TvFont *font);
TV_API uint32_t tv_font_units(TvFont *font);
TV_API TvResult *tv_shape(TvFont *font, const uint16_t *text, int32_t length, const char *language);
TV_API uint32_t tv_glyph_count(TvResult *result);
TV_API const TvGlyph *tv_glyphs(TvResult *result);
TV_API void tv_shape_close(TvResult *result);
TV_API TvOutline *tv_outline(TvFont *font, uint32_t glyph);
TV_API uint32_t tv_outline_count(TvOutline *outline);
TV_API const TvPoint *tv_outline_points(TvOutline *outline);
TV_API void tv_outline_close(TvOutline *outline);

#ifdef __cplusplus
}
#endif
#endif
