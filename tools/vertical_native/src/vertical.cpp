// SPDX-License-Identifier: GPL-3.0-only
#include "vertical.h"
#include <hb.h>
#include <hb-ot.h>

#include <memory>
#include <vector>

struct TvFont {
  hb_font_t *font;
  hb_draw_funcs_t *draw;
  ~TvFont() {
    hb_draw_funcs_destroy(draw);
    hb_font_destroy(font);
  }
};
struct TvResult { std::vector<TvGlyph> glyphs; };
struct TvOutline { std::vector<TvPoint> points; };

static void add(void *data, TvPoint point) {
  static_cast<TvOutline *>(data)->points.push_back(point);
}
static void move_to(hb_draw_funcs_t *, void *data, hb_draw_state_t *, float x, float y, void *) {
  add(data, {0, x, y, 0, 0, 0, 0});
}
static void line_to(hb_draw_funcs_t *, void *data, hb_draw_state_t *, float x, float y, void *) {
  add(data, {1, x, y, 0, 0, 0, 0});
}
static void quad_to(hb_draw_funcs_t *, void *data, hb_draw_state_t *, float a, float b, float x, float y, void *) {
  add(data, {2, a, b, x, y, 0, 0});
}
static void cubic_to(hb_draw_funcs_t *, void *data, hb_draw_state_t *, float a, float b, float c, float d, float x, float y, void *) {
  add(data, {3, a, b, c, d, x, y});
}
static void close_path(hb_draw_funcs_t *, void *data, hb_draw_state_t *, void *) {
  add(data, {4, 0, 0, 0, 0, 0, 0});
}

static TvFont *open_blob(hb_blob_t *blob, uint32_t face_index, float weight) {
  if (!blob) return nullptr;
  if (face_index >= hb_face_count(blob)) { hb_blob_destroy(blob); return nullptr; }
  auto *face = hb_face_create(blob, face_index);
  hb_blob_destroy(blob);
  auto *font = hb_font_create(face);
  hb_face_destroy(face);
  hb_ot_font_set_funcs(font);
  const hb_variation_t variation{HB_TAG('w','g','h','t'), weight};
  hb_font_set_variations(font, &variation, 1);
  auto *draw = hb_draw_funcs_create();
  hb_draw_funcs_set_move_to_func(draw, move_to, nullptr, nullptr);
  hb_draw_funcs_set_line_to_func(draw, line_to, nullptr, nullptr);
  hb_draw_funcs_set_quadratic_to_func(draw, quad_to, nullptr, nullptr);
  hb_draw_funcs_set_cubic_to_func(draw, cubic_to, nullptr, nullptr);
  hb_draw_funcs_set_close_path_func(draw, close_path, nullptr, nullptr);
  return new TvFont{font, draw};
}
TvFont *tv_font_open(const uint8_t *data, uint32_t length, uint32_t face_index, float weight) {
  return open_blob(hb_blob_create(reinterpret_cast<const char *>(data), length,
                                 HB_MEMORY_MODE_DUPLICATE, nullptr, nullptr),
                   face_index, weight);
}

// The face owns the mapping, including while shaping subsequent blocks.
TvFont *tv_font_open_file(const char *path, uint32_t face_index, float weight) {
  return open_blob(hb_blob_create_from_file_or_fail(path), face_index, weight);
}
// Only used for a stored font in a verified local APK. The face retains its own range.
TvFont *tv_font_open_region(const char *path, uint32_t start, uint32_t length, float weight) {
  auto *file = hb_blob_create_from_file_or_fail(path);
  if (!file) return nullptr;
  const uint32_t size = hb_blob_get_length(file);
  auto *region = start < size && length && length <= size - start
      ? hb_blob_create_sub_blob(file, start, length) : nullptr;
  hb_blob_destroy(file);
  return open_blob(region, 0, weight);
}
void tv_font_close(TvFont *font) { delete font; }
uint32_t tv_font_units(TvFont *font) { return hb_face_get_upem(hb_font_get_face(font->font)); }

TvResult *tv_shape(TvFont *font, const uint16_t *text, int32_t length, const char *language) {
  const std::unique_ptr<hb_buffer_t, decltype(&hb_buffer_destroy)> buffer(hb_buffer_create(), hb_buffer_destroy);
  hb_buffer_add_utf16(buffer.get(), text, length, 0, length);
  hb_buffer_set_direction(buffer.get(), HB_DIRECTION_TTB);
  hb_buffer_set_language(buffer.get(), hb_language_from_string(language, -1));
  hb_buffer_guess_segment_properties(buffer.get());
  hb_shape(font->font, buffer.get(), nullptr, 0);
  unsigned count = 0;
  const auto *info = hb_buffer_get_glyph_infos(buffer.get(), &count);
  const auto *position = hb_buffer_get_glyph_positions(buffer.get(), nullptr);
  auto *result = new TvResult;
  result->glyphs.reserve(count);
  for (unsigned i = 0; i < count; ++i) {
    result->glyphs.push_back({info[i].codepoint, info[i].cluster,
      position[i].x_advance, position[i].y_advance, position[i].x_offset, position[i].y_offset});
  }
  return result;
}
uint32_t tv_glyph_count(TvResult *result) { return static_cast<uint32_t>(result->glyphs.size()); }
const TvGlyph *tv_glyphs(TvResult *result) { return result->glyphs.data(); }
void tv_shape_close(TvResult *result) { delete result; }

TvOutline *tv_outline(TvFont *font, uint32_t glyph) {
  auto *outline = new TvOutline;
  hb_font_draw_glyph(font->font, glyph, font->draw, outline);
  return outline;
}
uint32_t tv_outline_count(TvOutline *outline) { return static_cast<uint32_t>(outline->points.size()); }
const TvPoint *tv_outline_points(TvOutline *outline) { return outline->points.data(); }
void tv_outline_close(TvOutline *outline) { delete outline; }
