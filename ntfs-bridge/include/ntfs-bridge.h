//
//  ntfs-bridge.h — a small, Swift-friendly C API over libntfs-3g.
//
//  Functions returning int give 0 on success or a positive errno value.
//  nb_pread / nb_pwrite return a byte count, or a negative errno.
//  libntfs-3g is not thread-safe: callers serialise every call that touches
//  one volume (NTFSVolume does this with a per-volume lock).
//
//  SPDX-License-Identifier: GPL-2.0-or-later
//

#ifndef NTFS_BRIDGE_H
#define NTFS_BRIDGE_H

#include <stdint.h>

typedef struct nb_volume nb_volume;
typedef struct nb_file nb_file;

typedef struct {
    char     label[256];
    int      major_ver;
    int      minor_ver;
    uint32_t cluster_size;
    uint32_t sector_size;
    uint32_t mft_record_size;
    int64_t  total_bytes;
    int64_t  free_bytes;
    int      read_only;      // 1 if mounted read-only (requested, or forced because Windows left it in use)
    int      was_dirty;      // volume is flagged dirty / hibernated by Windows
} nb_info;

typedef struct {
    const char *name;        // UTF-8, valid only during the callback
    int      is_dir;
    int64_t  size;           // logical size in bytes (0 for directories)
    int64_t  mtime;          // Unix seconds
    int64_t  ctime;          // creation time, Unix seconds
    uint32_t attributes;     // raw NTFS FILE_ATTR_* flags
    int      hidden;
    int      system;
} nb_entry;

/// Device-level I/O counters (diagnostics and tests).
typedef struct {
    int64_t reads;
    int64_t writes;
    int64_t read_bytes;
    int64_t write_bytes;
} nb_io_stats;

/// Return non-zero to stop listing.
typedef int (*nb_list_cb)(void *ctx, const nb_entry *entry);

/// Spawns /usr/libexec/authopen (which shows the system admin-password prompt only
/// when needed) and receives an open descriptor for `device_path` over a socket.
int nb_authopen(const char *device_path, int writable, int *fd_out);

/// Mounts the NTFS volume on an open raw device or image file. Takes ownership of `fd`
/// (closed on unmount, or on failure).
int nb_mount(int fd, const char *name, int read_only, nb_volume **out);
int nb_unmount(nb_volume *vol);
int nb_get_info(nb_volume *vol, nb_info *out);
void nb_get_io_stats(nb_volume *vol, nb_io_stats *out);
/// Non-zero if libntfs-3g's debug/trace logging is enabled (it logs every disk operation).
int nb_trace_logging_enabled(void);
int nb_sync(nb_volume *vol);

int nb_stat(nb_volume *vol, const char *path, nb_list_cb cb, void *ctx);
int nb_list(nb_volume *vol, const char *path, int show_system, nb_list_cb cb, void *ctx);
/// Creates a folder; an existing folder of that name is fine (merge).
int nb_mkdir(nb_volume *vol, const char *path);
/// Removes a file or an empty folder.
int nb_remove(nb_volume *vol, const char *path);
/// Renames a file or folder in place (same folder). `new_name` is one name, not a path. A name already taken
/// (ignoring case, as Windows does) is EEXIST; changing only the case of the name is fine.
int nb_rename(nb_volume *vol, const char *path, const char *new_name);

/// Opens an existing file for reading.
int nb_open(nb_volume *vol, const char *path, nb_file **out, int64_t *size_out);
/// Creates (or replaces) a file and preallocates `size` bytes of real clusters, so the
/// copy fails fast on a full disk and lands contiguously. `mtime` > 0 dates it now (Unix seconds),
/// so closing it with the same date after writing all `size` bytes touches nothing on disk.
int nb_create(nb_volume *vol, const char *path, int64_t size, int64_t mtime, nb_file **out);
int64_t nb_pread(nb_file *file, void *buf, int64_t count, int64_t offset);
int64_t nb_pwrite(nb_file *file, const void *buf, int64_t count, int64_t offset);
/// Closes a handle. For files from nb_create: trims to the bytes actually written and,
/// if `mtime` > 0, sets the modification time (Unix seconds). Nothing is written if the file
/// got all its bytes and the date it was created with.
int nb_close(nb_file *file, int64_t mtime);

#endif
