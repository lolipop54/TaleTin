/* LGPL-3.0-or-later. Large-file stdio for the TaleTin build of libmobi. */
#ifndef MOBI_FILE_OFFSET_H
#define MOBI_FILE_OFFSET_H
#include <stdio.h>

/* At exactly 2 GiB even the end position no longer fits in a signed long
 * on Windows or 32-bit Android. Keep offsets wide on both read paths. */
#ifdef _WIN32
#define mobi_file_seek _fseeki64
#define mobi_file_tell _ftelli64
#elif defined(__ANDROID__)
#define mobi_file_seek fseeko64
#define mobi_file_tell ftello64
#else
#define mobi_file_seek fseeko
#define mobi_file_tell ftello
#endif
#endif
