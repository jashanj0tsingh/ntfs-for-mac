// Writes a zip archive through callbacks, so the app can stream from any file store into any other.
// A thin layer over the vendored miniz (vendor/miniz, MIT).
#ifndef ZIP_BRIDGE_H
#define ZIP_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

typedef struct zb_archive zb_archive;

/// Writes `n` bytes of the archive at `offset` (always the end so far: the archive is written in order).
/// Returns the bytes written; anything short of `n` fails the archive.
typedef size_t (*zb_write_fn)(void *ctx, uint64_t offset, const void *buf, size_t n);
/// Reads up to `n` bytes of a file at `offset`. Returning fewer than asked before the end fails the archive
/// (that's how a cancelled or failed read stops it).
typedef size_t (*zb_read_fn)(void *ctx, uint64_t offset, void *buf, size_t n);

/// Starts an archive. Returns 0, or an errno value.
int zb_create(zb_write_fn write, void *ctx, zb_archive **out);
/// Adds a folder entry; `name` is its path inside the archive, without a trailing slash.
int zb_add_folder(zb_archive *archive, const char *name, int64_t mtime);
/// Adds a file of `size` bytes, read through `read`. `deflate` 0 stores it as is (for data that's already compressed).
/// Names are UTF-8; ZIP64 is used automatically when a file or the archive passes 4 GB.
int zb_add_file(zb_archive *archive, const char *name, int64_t size, int64_t mtime, int deflate,
                zb_read_fn read, void *ctx);
/// Writes the central directory and frees the archive. Returns 0, or an errno value.
int zb_finish(zb_archive *archive);
/// Frees an archive that won't be finished.
void zb_discard(zb_archive *archive);

#endif
