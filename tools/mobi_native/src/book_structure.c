/* Copyright (c) 2026 TaleTin contributors. LGPL-3.0-or-later.
 * libmobi supplies the structural metadata; spans replace its full flow buffer. */
#include "book_internal.h"
#include "read.h"
#include "file_offset.h"
#include "index.h"
#include "memory.h"
#include "opf.h"
#include "util.h"
#include <stdlib.h>
#include <string.h>

/* Internal libmobi helper (the upstream public header omits this declaration). */
MOBIFiletype mobi_determine_font_type(const unsigned char *data, size_t length);

static uint32_t be32(const unsigned char *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static int load_index(gt_mobi_session *s, MOBIIndx **target, uint32_t *index, bool multiple_titles) {
    if (!index || *index == UINT32_MAX) return 0;
    size_t first = *index + mobi_get_kf8offset(s->m);
    if (gt_load(s, first)) return 1;
    MOBIPdbRecord *record = s->records[first];
    if (record->size < 56 || memcmp(record->data, "INDX", 4)) return 1;
    uint32_t count = be32(record->data + 24), cncx = be32(record->data + 52);
    if (count > 20000 || cncx > 15 || count + cncx >= s->count - first) return 4;
    if (multiple_titles && cncx < 2) return 0;
    for (size_t i = 1; i <= count + cncx; i++) if (gt_load(s, first + i)) return 1;
    MOBIIndx *parsed = mobi_init_indx();
    if (!parsed) return 5;
    /* On failure libmobi's parser has already freed parsed. */
    if (mobi_parse_index(s->m, parsed, first) != MOBI_SUCCESS) return 1;
    *target = parsed;
    return 0;
}

static int read_navigation(gt_mobi_session *s, bool multiple_only) {
    if (!s) return 1;
    MOBIIndx *index = NULL;
    const MOBIMobiHeader *header = s->m->mh;
    int status = header ? load_index(s, &index, header->ncx_index, multiple_only) : 0;
    if (status) return status;
    free(s->result);
    s->result = NULL;
    s->result_size = 0;
    if (!index) return 0;
    MOBI_RET result = mobi_ncx_title_xml(index, &s->result, &s->result_size);
    mobi_free_indx(index);
    return result == MOBI_SUCCESS ? 0 : 1;
}

int gt_mobi_navigation_titles(gt_mobi_session *s) {
    return read_navigation(s, true);
}

/* A range-backed directory contains only the original header and NCX records. */
GT_EXPORT int gt_mobi_navigation_ranges(gt_mobi_session *s) {
    return read_navigation(s, false);
}

static GTEntry *entry_add(gt_mobi_book *b, MOBIPart *part, int kind, const char *prefix) {
    if (b->entry_count >= 19998) return NULL;
    GTEntry *e = &b->entries[b->entry_count++];
    e->meta = part; e->kind = kind; e->output_size = (uint32_t)part->size;
    snprintf(e->name, sizeof(e->name), "%s%05zu.%s", prefix, part->uid,
             mobi_get_filemeta_by_type(part->type).extension);
    return e;
}

static int span_set(GTEntry *e, uint32_t offset, uint32_t length) {
    e->spans = malloc(sizeof(GTSpan));
    if (!e->spans) return 5;
    e->spans[0] = (GTSpan){offset, length}; e->span_count = 1;
    return 0;
}

static int span_insert(GTEntry *e, uint32_t at, GTSpan inserted) {
    uint32_t position = 0;
    for (uint32_t i = 0; i < e->span_count; i++) {
        GTSpan old = e->spans[i];
        if (at > position + old.length) { position += old.length; continue; }
        uint32_t cut = at - position;
        GTSpan *next = realloc(e->spans, (e->span_count + 2) * sizeof(GTSpan));
        if (!next) return 5;
        e->spans = next;
        memmove(next + i + 3, next + i + 1, (e->span_count - i - 1) * sizeof(GTSpan));
        next[i] = (GTSpan){old.offset, cut};
        next[i + 1] = inserted;
        next[i + 2] = (GTSpan){old.offset + cut, old.length - cut};
        e->span_count += 2;
        e->meta->size += inserted.length;
        e->output_size += inserted.length;
        return 0;
    }
    return 1;
}

static int build_markup(gt_mobi_book *b) {
    MOBIRawml *raw = b->raw;
    uint32_t total = (uint32_t)raw->flow->size;
    uint32_t flow_start = raw->fdst ? raw->fdst->fdst_section_starts[0] : 0;
    if (!raw->skel || !raw->skel->entries_count) {
        raw->markup = calloc(1, sizeof(MOBIPart));
        if (!raw->markup) return 5;
        raw->markup->size = total; raw->markup->type = T_HTML;
        GTEntry *e = entry_add(b, raw->markup, 0, "part");
        b->markup_count = 1;
        return e ? span_set(e, flow_start, total) : 4;
    }
    if (!raw->frag || raw->skel->entries_count > 20000) return 1;
    MOBIPart **tail = &raw->markup;
    uint32_t current = 0, frag_index = 0;
    for (uint32_t i = 0; i < raw->skel->entries_count; i++) {
        MOBIIndexEntry *index = &raw->skel->entries[i];
        uint32_t count, offset, size;
        if (mobi_get_indxentry_tagvalue(&count, index, INDX_TAG_SKEL_COUNT) ||
            mobi_get_indxentry_tagvalue(&offset, index, INDX_TAG_SKEL_POSITION) ||
            mobi_get_indxentry_tagvalue(&size, index, INDX_TAG_SKEL_LENGTH) ||
            offset > total || size > total - offset ||
            count > raw->frag->entries_count - frag_index) return 1;
        MOBIPart *part = calloc(1, sizeof(*part));
        if (!part) return 5;
        *tail = part; tail = &part->next;
        part->uid = i; part->size = size; part->type = T_HTML;
        GTEntry *e = entry_add(b, part, 0, "part");
        if (!e) return 4;
        if (span_set(e, flow_start + offset, size)) return 5;
        uint32_t cursor = offset + size;
        while (count--) {
            MOBIIndexEntry *fragment = &raw->frag->entries[frag_index++];
            unsigned long absolute = strtoul(fragment->label, NULL, 10);
            uint32_t file, length;
            if (absolute < current || absolute > UINT32_MAX ||
                mobi_get_indxentry_tagvalue(&file, fragment, INDX_TAG_FRAG_FILE_NR) || file != i ||
                mobi_get_indxentry_tagvalue(&length, fragment, INDX_TAG_FRAG_LENGTH) ||
                cursor > total || length > total - cursor) return 1;
            uint32_t insert = (uint32_t)absolute - current;
            if (insert > part->size) insert = (uint32_t)part->size;
            int status = span_insert(e, insert, (GTSpan){flow_start + cursor, length});
            if (status) return status;
            cursor += length;
        }
        current += (uint32_t)part->size;
        b->markup_count++;
    }
    return 0;
}

static int build_resources(gt_mobi_book *b) {
    gt_mobi_session *s = b->session;
    MOBIPart **tail = &b->raw->resources;
    size_t first = s->resource_first == MOBI_NOTSET ? 0 : s->resource_first;
    for (size_t i = first; i < s->count; i++) {
        MOBIPdbRecord *record = s->records[i];
        unsigned char header[64] = {0};
        size_t length = record->size < sizeof(header) ? record->size : sizeof(header);
        if (mobi_file_seek(s->file, record->offset, SEEK_SET) || fread(header, 1, length, s->file) != length) return 5;
        s->bytes_read += length;
        MOBIPdbRecord view = *record; view.data = header;
        MOBIFiletype type = mobi_determine_resource_type(&view);
        if (type == T_BREAK) break;
        if (type == T_UNKNOWN) continue;
        uint32_t size = (uint32_t)record->size;
        if (type == T_FONT) {
            /* The extension depends on the decoded font signature. Inspect one
             * font at a time; never persist a font merely to discover its type. */
            if (gt_mobi_record(s, (uint32_t)i, 2)) continue;
            type = mobi_determine_font_type(s->result, s->result_size);
            if (type == T_UNKNOWN) type = T_TTF;
            size = (uint32_t)s->result_size;
        } else if (type == T_AUDIO || type == T_VIDEO) {
            if (length < 12) continue;
            uint32_t offset = be32(header + 4);
            if (offset > record->size) continue;
            type = type == T_AUDIO ? T_MP3 : T_MPG; size -= offset;
        }
        if (size > 50 * 1024 * 1024) return 4;
        MOBIPart *part = calloc(1, sizeof(*part));
        if (!part) return 5;
        part->uid = i - first; part->type = type; part->size = size;
        *tail = part; tail = &part->next;
        if (!entry_add(b, part, 2, "resource")) return 4;
    }
    return 0;
}

/* The remote session has the PDB directory, dictionaries and INDX records,
 * but no body or image bytes. Resolve KF8 fragments using the same insertion
 * rules as the local reader, without scanning text or enumerating resources.
 * The result contains counts, flow ranges and the ordered spans of each part. */
GT_EXPORT int gt_mobi_cloud_plan(gt_mobi_session *s) {
    if (!s || s->book || !s->m->rh || gt_mobi_scan(s, 0)) return 1;
    gt_mobi_book *b = s->book;
    MOBIRawml *raw = b->raw = mobi_init_rawml(s->m);
    if (!raw || !(b->entries = calloc(20000, sizeof(GTEntry)))) return 5;
    const MOBIMobiHeader *h = s->m->mh;
    if (h && raw->version >= 8) {
        int status = load_index(s, &raw->skel, h->skeleton_index, false);
        if (!status) status = load_index(s, &raw->frag, h->fragment_index, false);
        if (status) return status;
        if (mobi_exists_fdst(s->m) && h->fdst_section_count && *h->fdst_section_count > 1) {
            if (gt_load(s, mobi_get_fdst_record_number(s->m)) ||
                mobi_parse_fdst(s->m, raw) != MOBI_SUCCESS) return 1;
        }
    }
    uint32_t length = s->m->rh->text_length;
    uint32_t flows = raw->fdst ? raw->fdst->fdst_section_count : 1;
    if (!flows || flows > 20000 || !length) return 1;
    raw->flow = calloc(1, sizeof(MOBIPart));
    if (!raw->flow) return 5;
    raw->flow->size = length;
    if (raw->fdst) {
        for (uint32_t i = 0; i < flows; i++) {
            uint32_t start = raw->fdst->fdst_section_starts[i];
            uint32_t end = raw->fdst->fdst_section_ends[i];
            /* KF8 may store only the first flow length in the PalmDOC
             * header. CSS and SVG flows follow it in the same text records. */
            uint64_t bound = (uint64_t)s->text_count * mobi_get_textrecord_maxsize(s->m);
            if (start > end || end > bound) return 1;
        }
        raw->flow->size = raw->fdst->fdst_section_ends[0] - raw->fdst->fdst_section_starts[0];
    }
    int status = build_markup(b);
    if (status) return status;
    size_t words = 2 + 2 * flows;
    for (uint32_t i = 0; i < b->entry_count; i++) {
        words += 1 + 2 * (size_t)b->entries[i].span_count;
        if (words > 4000000) return 4;
    }
    /* Only offsets are needed to resolve kindle:pos:fid links on demand. */
    size_t fragments = raw->frag ? raw->frag->entries_count : 0;
    if (fragments > 4000000 - words) return 4;
    words += fragments;
    uint32_t *out = malloc(words * sizeof(uint32_t));
    if (!out) return 5;
    free(s->result);
    s->result = (unsigned char *)out;
    s->result_size = words * sizeof(uint32_t);
    *out++ = flows;
    *out++ = b->entry_count;
    for (uint32_t i = 0; i < flows; i++) {
        uint32_t start = raw->fdst ? raw->fdst->fdst_section_starts[i] : 0;
        *out++ = start;
        *out++ = (raw->fdst ? raw->fdst->fdst_section_ends[i] : length) - start;
    }
    for (uint32_t i = 0; i < b->entry_count; i++) {
        const GTEntry *e = &b->entries[i];
        *out++ = e->span_count;
        for (uint32_t j = 0; j < e->span_count; j++) {
            *out++ = e->spans[j].offset;
            *out++ = e->spans[j].length;
        }
    }
    for (size_t i = 0; i < fragments; i++) {
        const char *label = raw->frag->entries[i].label;
        if (!label) return 1;
        *out++ = (uint32_t)strtoul(label, NULL, 10);
    }
    return 0;
}

/* Borrow only the requested record for the duration of the synchronous
 * decoder. The miniature metadata file and the worker keep no body copy. */
static int cloud_record(gt_mobi_session *s, uint32_t number,
                        unsigned char *input, size_t size, int mode) {
    if (!s || number >= s->count || !input || !size || size > 50u*1024*1024) return 1;
    MOBIPdbRecord *record = s->records[number];
    if (record->data) return 1;
    size_t previous = record->size;
    record->data = input;
    record->size = size;
    int status = gt_mobi_record(s, number, mode);
    record->data = NULL;
    record->size = previous;
    return status;
}

GT_EXPORT int gt_mobi_cloud_decode(gt_mobi_session *s, uint32_t number,
                                   unsigned char *input, size_t size) {
    return cloud_record(s, number, input, size, 1);
}

GT_EXPORT int gt_mobi_cloud_resource(gt_mobi_session *s, uint32_t number,
                                     unsigned char *input, size_t size) {
    return cloud_record(s, number, input, size, 2);
}

int gt_book_structure(gt_mobi_book *b) {
    if (b->raw) return 1;
    gt_mobi_session *s = b->session;
    /* Dictionaries and legacy encodings keep their existing compatible reader
     * until their distinct coordinate conversions have an equivalent recipe. */
    if (mobi_is_cp1252(s->m) || mobi_is_dictionary(s->m)) return 6;
    b->raw = mobi_init_rawml(s->m);
    b->entries = calloc(20000, sizeof(GTEntry));
    if (!b->raw || !b->entries) return 5;
    MOBIRawml *raw = b->raw;
    raw->position_context = b; raw->position_id = gt_position_id;
    const MOBIMobiHeader *h = s->m->mh;
    if (h) {
        int status = load_index(s, &raw->skel, h->skeleton_index, false);
        if (!status) status = load_index(s, &raw->frag, h->fragment_index, false);
        if (!status) status = load_index(s, &raw->guide, h->guide_index, false);
        if (!status) status = load_index(s, &raw->ncx, h->ncx_index, false);
        if (status) return status;
    }
    if (mobi_exists_fdst(s->m) && h->fdst_section_count && *h->fdst_section_count > 1) {
        size_t number = mobi_get_fdst_record_number(s->m);
        if (gt_load(s, number) || mobi_parse_fdst(s->m, raw) != MOBI_SUCCESS) return 1;
    }
    uint32_t flow_count = raw->fdst ? (uint32_t)raw->fdst->fdst_section_count : 1;
    if (flow_count > 20000) return 4;
    MOBIPart **tail = &raw->flow;
    for (uint32_t i = 0; i < flow_count; i++) {
        uint32_t start = raw->fdst ? raw->fdst->fdst_section_starts[i] : 0;
        uint32_t end = raw->fdst ? raw->fdst->fdst_section_ends[i] : b->text_starts[b->scanned];
        if (end < start || end > b->text_starts[b->scanned]) return 1;
        MOBIPart *part = calloc(1, sizeof(*part));
        if (!part) return 5;
        *tail = part; tail = &part->next;
        part->uid = i; part->size = end - start;
        part->type = i == 0 || raw->version < 8 ? T_HTML : T_UNKNOWN;
        if (i) {
            GTEntry *e = entry_add(b, part, 1, "flow");
            if (!e || span_set(e, start, end - start)) return 5;
        }
    }
    b->flow_count = flow_count;
    int status = build_markup(b);
    if (!status) status = build_resources(b);
    if (!status) {
        int gt_flow_types(gt_mobi_book *);
        status = gt_flow_types(b);
    }
    return status;
}
