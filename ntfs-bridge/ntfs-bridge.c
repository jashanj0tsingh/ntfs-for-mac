//
//  ntfs-bridge.c — glue between the Swift app and libntfs-3g.
//  SPDX-License-Identifier: GPL-2.0-or-later
//

#include "config.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>

#include "types.h"
#include "device.h"
#include "volume.h"
#include "inode.h"
#include "dir.h"
#include "attrib.h"
#include "unistr.h"
#include "logging.h"
#include "ntfstime.h"

#include "ntfs-bridge.h"

extern char **environ;

struct nb_volume {
    ntfs_volume *vol;
    int was_dirty;
};

/// Handles keep only MFT references; every call opens and closes the inode so no
/// in-memory inode outlives a (serialised) bridge call.
struct nb_file {
    nb_volume *nv;
    MFT_REF file;
    MFT_REF dir;
    int writable;
    int64_t high_water;
    int64_t size;               // preallocated by nb_create
    int64_t mtime;              // date given to nb_create (0 = none)
};

static int nb_err(int fallback) { return errno ? errno : fallback; }

// MARK: - authopen

int nb_authopen(const char *device_path, int writable, int *fd_out)
{
    int sv[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0)
        return errno;

    char flags[16];
    snprintf(flags, sizeof flags, "%d", writable ? O_RDWR : O_RDONLY);
    char *argv[] = { "/usr/libexec/authopen", "-stdoutpipe", "-o", flags, (char *)device_path, NULL };

    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, sv[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&fa, sv[0]);

    pid_t pid;
    int rc = posix_spawn(&pid, argv[0], &fa, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&fa);
    close(sv[1]);
    if (rc != 0) { close(sv[0]); return rc; }

    char data[1];
    char cbuf[CMSG_SPACE(sizeof(int))];
    struct iovec iov = { .iov_base = data, .iov_len = sizeof data };
    struct msghdr msg = { 0 };
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = cbuf;
    msg.msg_controllen = sizeof cbuf;

    ssize_t n;
    do { n = recvmsg(sv[0], &msg, 0); } while (n < 0 && errno == EINTR);
    close(sv[0]);

    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}

    struct cmsghdr *c = CMSG_FIRSTHDR(&msg);
    if (n > 0 && c && c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) {
        memcpy(fd_out, CMSG_DATA(c), sizeof(int));
        return 0;
    }
    // authopen exits non-zero when the user cancels the password prompt.
    return (WIFEXITED(status) && WEXITSTATUS(status) != 0) ? EACCES : EIO;
}

// MARK: - Device operations over a pre-opened descriptor
//
// /dev/rdiskN needs whole sectors at sector-aligned offsets, while libntfs-3g issues
// arbitrary I/O. Unaligned requests bounce through a sector-aligned buffer
// (read-modify-write for partial sectors). Regular image files work the same way.

// MARK: Bookkeeping cache
//
// libntfs-3g re-reads its bookkeeping (the $Bitmap free-space map, $MFT file records, folder
// indexes) in small pieces for every file it creates: ~19 device reads per file. On a spinning USB
// drive each one is a head seek away from the data being written, which held 50 MB video copies to
// ~5 MB/s in bursts. Small reads are served from 64 KiB blocks kept in memory instead.
//
// Write-through: every write goes to the disk first, then into any cached block it overlaps (a failed
// write drops those blocks), so the cache never holds anything the disk doesn't. All calls are
// serialised by NTFSVolume's lock, and only one handle writes a device, so nothing else can make it stale.

enum {
    NB_CACHE_BLOCK = 64 * 1024,
    NB_CACHE_SLOTS = 512,           // direct-mapped: 32 MiB at most, allocated as blocks are first used
    NB_CACHE_MAX_READ = 16 * 1024,  // anything larger is file data, read straight from the disk
};

typedef struct {
    s64 tag;                        // block number + 1; 0 = empty
    s64 len;                        // bytes valid (short only at the end of the device)
    char *data;
} nb_slot;

typedef struct {
    int fd;
    uint32_t sector;
    s64 pos;
    nb_io_stats st;
    nb_slot *cache;
} nb_dev;

static nb_dev *D(struct ntfs_device *dev) { return (nb_dev *)dev->d_private; }

static void cache_free(nb_dev *d)
{
    if (!d->cache) return;
    for (int i = 0; i < NB_CACHE_SLOTS; i++) free(d->cache[i].data);
    free(d->cache);
    d->cache = NULL;
}

static nb_slot *cache_slot(nb_dev *d, s64 block) { return &d->cache[block % NB_CACHE_SLOTS]; }

static s64 raw_pread(nb_dev *d, void *buf, s64 count, s64 off)
{
    s64 total = 0;
    d->st.reads++;
    while (total < count) {
        ssize_t r = pread(d->fd, (char *)buf + total, (size_t)(count - total), off + total);
        if (r < 0) { if (errno == EINTR) continue; return total ? total : -1; }
        if (r == 0) break;
        total += r;
    }
    d->st.read_bytes += total;
    return total;
}

static s64 raw_pwrite(nb_dev *d, const void *buf, s64 count, s64 off)
{
    s64 total = 0;
    d->st.writes++;
    while (total < count) {
        ssize_t w = pwrite(d->fd, (const char *)buf + total, (size_t)(count - total), off + total);
        if (w < 0) { if (errno == EINTR) continue; return total ? total : -1; }
        total += w;
    }
    d->st.write_bytes += total;
    return total;
}

/// The cached block holding `block`, read from the disk if it isn't in memory. NULL on a read error.
static nb_slot *cache_fetch(nb_dev *d, s64 block)
{
    if (!d->cache && !(d->cache = calloc(NB_CACHE_SLOTS, sizeof *d->cache))) return NULL;
    nb_slot *s = cache_slot(d, block);
    if (s->tag == block + 1) return s;
    if (!s->data && !(s->data = malloc(NB_CACHE_BLOCK))) return NULL;
    s->tag = 0;
    s64 got = raw_pread(d, s->data, NB_CACHE_BLOCK, block * NB_CACHE_BLOCK);
    if (got < 0) return NULL;
    s->tag = block + 1;
    s->len = got;
    return s;
}

static s64 cached_pread(nb_dev *d, void *buf, s64 count, s64 offset)
{
    s64 done = 0;
    while (done < count) {
        s64 at = offset + done, block = at / NB_CACHE_BLOCK, within = at % NB_CACHE_BLOCK;
        nb_slot *s = cache_fetch(d, block);
        if (!s) return done ? done : -1;
        s64 n = s->len - within;
        if (n <= 0) break;                                      // end of the device
        if (n > count - done) n = count - done;
        memcpy((char *)buf + done, s->data + within, (size_t)n);
        done += n;
    }
    return done;
}

/// After `len` bytes at `offset` were written (`ok`), copy them into the cached blocks they overlap;
/// after a failed write, forget those blocks.
static void cache_patch(nb_slot *s, const void *buf, s64 len, s64 offset, int ok)
{
    s64 b0 = (s->tag - 1) * NB_CACHE_BLOCK;
    if (offset >= b0 + NB_CACHE_BLOCK || offset + len <= b0) return;
    if (!ok) { s->tag = 0; return; }
    s64 lo = offset > b0 ? offset : b0;
    s64 hi = offset + len < b0 + s->len ? offset + len : b0 + s->len;
    if (hi > lo) memcpy(s->data + (lo - b0), (const char *)buf + (lo - offset), (size_t)(hi - lo));
}

static void cache_wrote(nb_dev *d, const void *buf, s64 len, s64 offset, int ok)
{
    if (!d->cache || len <= 0) return;
    s64 first = offset / NB_CACHE_BLOCK, last = (offset + len - 1) / NB_CACHE_BLOCK;
    if (last - first >= NB_CACHE_SLOTS) {                      // spans every slot: check each one once
        for (int i = 0; i < NB_CACHE_SLOTS; i++)
            if (d->cache[i].tag) cache_patch(&d->cache[i], buf, len, offset, ok);
        return;
    }
    for (s64 block = first; block <= last; block++) {
        nb_slot *s = cache_slot(d, block);
        if (s->tag == block + 1) cache_patch(s, buf, len, offset, ok);
    }
}

static s64 dev_pread(struct ntfs_device *dev, void *buf, s64 count, s64 offset)
{
    nb_dev *d = D(dev);
    s64 ss = d->sector;
    if (count <= 0) return 0;
    if (count <= NB_CACHE_MAX_READ) return cached_pread(d, buf, count, offset);
    if (offset % ss == 0 && count % ss == 0)
        return raw_pread(d, buf, count, offset);

    s64 start = offset - (offset % ss);
    s64 end = ((offset + count + ss - 1) / ss) * ss;
    char *bounce = malloc((size_t)(end - start));
    if (!bounce) { errno = ENOMEM; return -1; }
    s64 got = raw_pread(d, bounce, end - start, start);
    s64 avail = got - (offset - start);
    s64 ret;
    if (got < 0) ret = -1;
    else if (avail <= 0) ret = 0;
    else {
        ret = avail < count ? avail : count;
        memcpy(buf, bounce + (offset - start), (size_t)ret);
    }
    free(bounce);
    return ret;
}

static s64 dev_pwrite(struct ntfs_device *dev, const void *buf, s64 count, s64 offset)
{
    nb_dev *d = D(dev);
    s64 ss = d->sector;
    if (NDevReadOnly(dev)) { errno = EROFS; return -1; }
    if (count <= 0) return 0;
    NDevSetDirty(dev);
    if (offset % ss == 0 && count % ss == 0) {
        s64 w = raw_pwrite(d, buf, count, offset);
        cache_wrote(d, buf, count, offset, w == count);
        return w;
    }

    s64 start = offset - (offset % ss);
    s64 end = ((offset + count + ss - 1) / ss) * ss;
    s64 len = end - start;
    char *bounce = calloc(1, (size_t)len);
    if (!bounce) { errno = ENOMEM; return -1; }
    // Only the first and last sectors can be partial; fetch them.
    // (A few changed bytes of $Bitmap land here on every allocation, so these come from the cache.)
    if (cached_pread(d, bounce, ss, start) < 0 ||
        (len > ss && cached_pread(d, bounce + len - ss, ss, end - ss) < 0)) {
        free(bounce);
        return -1;
    }
    memcpy(bounce + (offset - start), buf, (size_t)count);
    s64 w = raw_pwrite(d, bounce, len, start);
    cache_wrote(d, bounce, len, start, w == len);
    free(bounce);
    return w == len ? count : -1;
}

static int dev_open(struct ntfs_device *dev, int flags)
{
    if (NDevOpen(dev)) { errno = EBUSY; return -1; }
    if ((flags & O_RDWR) != O_RDWR) NDevSetReadOnly(dev);
    NDevSetBlock(dev);
    NDevSetOpen(dev);
    return 0;
}

static int dev_sync(struct ntfs_device *dev)
{
    if (!NDevReadOnly(dev)) {
        fsync(D(dev)->fd);
        (void)ioctl(D(dev)->fd, DKIOCSYNCHRONIZECACHE);   // fails harmlessly on image files
        NDevClearDirty(dev);
    }
    return 0;
}

static int dev_close(struct ntfs_device *dev)
{
    if (!NDevOpen(dev)) { errno = EBADF; return -1; }
    if (NDevDirty(dev)) dev_sync(dev);
    close(D(dev)->fd);
    cache_free(D(dev));
    free(dev->d_private);
    dev->d_private = NULL;
    NDevClearOpen(dev);
    return 0;
}

static s64 dev_seek(struct ntfs_device *dev, s64 offset, int whence)
{
    nb_dev *d = D(dev);
    switch (whence) {
    case SEEK_SET: d->pos = offset; break;
    case SEEK_CUR: d->pos += offset; break;
    case SEEK_END: {
        uint64_t blocks = 0;
        struct stat st;
        if (ioctl(d->fd, DKIOCGETBLOCKCOUNT, &blocks) == 0) d->pos = (s64)(blocks * d->sector) + offset;
        else if (fstat(d->fd, &st) == 0) d->pos = st.st_size + offset;   // image file
        else return -1;
        break;
    }
    default: errno = EINVAL; return -1;
    }
    return d->pos;
}

static s64 dev_read(struct ntfs_device *dev, void *buf, s64 count)
{
    s64 r = dev_pread(dev, buf, count, D(dev)->pos);
    if (r > 0) D(dev)->pos += r;
    return r;
}

static s64 dev_write(struct ntfs_device *dev, const void *buf, s64 count)
{
    s64 r = dev_pwrite(dev, buf, count, D(dev)->pos);
    if (r > 0) D(dev)->pos += r;
    return r;
}

static int dev_stat(struct ntfs_device *dev, struct stat *st) { return fstat(D(dev)->fd, st); }

static int dev_ioctl(struct ntfs_device *dev, unsigned long request, void *argp)
{
    return ioctl(D(dev)->fd, request, argp);
}

static struct ntfs_device_operations nb_dev_ops = {
    .open = dev_open, .close = dev_close, .seek = dev_seek,
    .read = dev_read, .write = dev_write, .pread = dev_pread,
    .pwrite = dev_pwrite, .sync = dev_sync, .stat = dev_stat,
    .ioctl = dev_ioctl,
};

// MARK: - Mount

static pthread_once_t nb_init_once = PTHREAD_ONCE_INIT;

static void nb_init(void)
{
    ntfs_log_set_handler(ntfs_log_handler_stderr);
    ntfs_set_char_encoding("utf8");
}

int nb_trace_logging_enabled(void)
{
    pthread_once(&nb_init_once, nb_init);
    return (ntfs_log_get_levels() & (NTFS_LOG_LEVEL_DEBUG | NTFS_LOG_LEVEL_TRACE)) != 0;
}

int nb_mount(int fd, const char *name, int read_only, nb_volume **out)
{
    pthread_once(&nb_init_once, nb_init);
    if (fd < 0) return EBADF;

    nb_dev *d = calloc(1, sizeof *d);
    nb_volume *nv = calloc(1, sizeof *nv);
    if (!d || !nv) { free(d); free(nv); close(fd); return ENOMEM; }
    d->fd = fd;
    uint32_t bs = 0;
    d->sector = (ioctl(fd, DKIOCGETBLOCKSIZE, &bs) == 0 && bs >= 512) ? bs : 512;

    struct ntfs_device *dev = ntfs_device_alloc(name, 0, &nb_dev_ops, d);
    if (!dev) { free(d); free(nv); close(fd); return ENOMEM; }

    errno = 0;
    ntfs_mount_flags flags = read_only ? NTFS_MNT_RDONLY : NTFS_MNT_MAY_RDONLY;
    ntfs_volume *v = ntfs_device_mount(dev, flags);
    if (!v) {
        int e = nb_err(EIO);
        // libntfs-3g may already have closed the device (dev_close clears d_private).
        if (NDevOpen(dev)) dev_close(dev);
        else if (dev->d_private) { cache_free(d); free(d); close(fd); }
        ntfs_device_free(dev);
        free(nv);
        return e;
    }

    nv->vol = v;
    nv->was_dirty = (le16_to_cpu(v->flags) & le16_to_cpu(VOLUME_IS_DIRTY)) != 0
                    || (!read_only && NVolReadOnly(v));
    // Let readdir return everything; nb_list decides what to hide.
    ntfs_set_shown_files(v, TRUE, TRUE, FALSE);
    ntfs_volume_get_free_space(v);
    *out = nv;
    return 0;
}

int nb_unmount(nb_volume *nv)
{
    if (!nv) return 0;
    errno = 0;
    int rc = ntfs_umount(nv->vol, FALSE) ? nb_err(EIO) : 0;
    free(nv);
    return rc;
}

int nb_sync(nb_volume *nv)
{
    errno = 0;
    return ntfs_device_sync(nv->vol->dev) ? nb_err(EIO) : 0;
}

void nb_get_io_stats(nb_volume *nv, nb_io_stats *out)
{
    *out = D(nv->vol->dev)->st;
}

int nb_get_info(nb_volume *nv, nb_info *out)
{
    ntfs_volume *v = nv->vol;
    memset(out, 0, sizeof *out);
    if (v->vol_name) strlcpy(out->label, v->vol_name, sizeof out->label);
    out->major_ver = v->major_ver;
    out->minor_ver = v->minor_ver;
    out->cluster_size = v->cluster_size;
    out->sector_size = v->sector_size;
    out->mft_record_size = v->mft_record_size;
    out->total_bytes = v->nr_clusters * (s64)v->cluster_size;
    out->free_bytes = v->free_clusters * (s64)v->cluster_size;
    out->read_only = NVolReadOnly(v) ? 1 : 0;
    out->was_dirty = nv->was_dirty;
    return 0;
}

// MARK: - Paths

/// Splits "/a/b/c" into parent "/a/b" and leaf "c". Caller frees both.
static int split_path(const char *path, char **parent, char **leaf)
{
    const char *slash = strrchr(path, '/');
    if (path[0] != '/' || !slash || slash[1] == '\0') return EINVAL;
    *leaf = strdup(slash + 1);
    *parent = (slash == path) ? strdup("/") : strndup(path, (size_t)(slash - path));
    if (!*leaf || !*parent) { free(*leaf); free(*parent); return ENOMEM; }
    return 0;
}

static ntfs_inode *open_path(ntfs_volume *v, ntfs_inode *parent, const char *path)
{
    errno = 0;
    ntfs_inode *ni = ntfs_pathname_to_inode(v, parent, path);
    if (!ni && !errno) errno = ENOENT;
    return ni;
}

static int is_dir(ntfs_inode *ni) { return (ni->mrec->flags & MFT_RECORD_IS_DIRECTORY) != 0; }

static MFT_REF mref_of(ntfs_inode *ni)
{
    return MK_MREF(ni->mft_no, le16_to_cpu(ni->mrec->sequence_number));
}

static int64_t data_size(ntfs_inode *ni)
{
    ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
    if (!na) return 0;
    int64_t s = na->data_size;
    ntfs_attr_close(na);
    return s;
}

static void fill_entry(ntfs_inode *ni, const char *name, nb_entry *e)
{
    memset(e, 0, sizeof *e);
    e->name = name;
    e->is_dir = is_dir(ni);
    e->size = e->is_dir ? 0 : data_size(ni);
    e->mtime = ntfs2timespec(ni->last_data_change_time).tv_sec;
    e->ctime = ntfs2timespec(ni->creation_time).tv_sec;
    e->attributes = le32_to_cpu(ni->flags);
    e->hidden = (ni->flags & FILE_ATTR_HIDDEN) != 0;
    e->system = (ni->flags & FILE_ATTR_SYSTEM) != 0;
}

int nb_stat(nb_volume *nv, const char *path, nb_list_cb cb, void *ctx)
{
    ntfs_inode *ni = open_path(nv->vol, NULL, path);
    if (!ni) return nb_err(ENOENT);
    const char *slash = strrchr(path, '/');
    nb_entry e;
    fill_entry(ni, slash ? slash + 1 : path, &e);
    cb(ctx, &e);
    ntfs_inode_close(ni);
    return 0;
}

// MARK: - Listing

typedef struct { char *name; MFT_REF mref; } dent;
typedef struct { dent *items; size_t count, cap; int show_system; int err; } dlist;

static int collect(void *dirent, const ntfschar *uname, const int uname_len,
                   const int name_type, const s64 pos, const MFT_REF mref,
                   const unsigned dt_type)
{
    (void)pos; (void)dt_type;
    dlist *l = dirent;
    if (name_type == FILE_NAME_DOS) return 0;                       // 8.3 alias
    if (MREF(mref) < FILE_first_user && !l->show_system) return 0;  // $MFT…
    char *name = NULL;
    if (ntfs_ucstombs(uname, uname_len, &name, 0) < 0 || !name) return 0;
    if (!strcmp(name, ".") || !strcmp(name, "..")) { free(name); return 0; }
    if (l->count == l->cap) {
        size_t cap = l->cap ? l->cap * 2 : 64;
        dent *n = realloc(l->items, cap * sizeof *n);
        if (!n) { free(name); l->err = ENOMEM; return -1; }
        l->items = n; l->cap = cap;
    }
    l->items[l->count++] = (dent){ name, mref };
    return 0;
}

int nb_list(nb_volume *nv, const char *path, int show_system, nb_list_cb cb, void *ctx)
{
    ntfs_inode *dir = open_path(nv->vol, NULL, path);
    if (!dir) return nb_err(ENOENT);
    if (!is_dir(dir)) { ntfs_inode_close(dir); return ENOTDIR; }

    dlist l = { .show_system = show_system };
    s64 pos = 0;
    errno = 0;
    int rc = ntfs_readdir(dir, &pos, &l, collect) ? nb_err(EIO) : l.err;
    ntfs_inode_close(dir);

    // Stat after the walk: opening inodes mid-readdir isn't safe.
    for (size_t i = 0; i < l.count; i++) {
        if (rc == 0) {
            ntfs_inode *ni = ntfs_inode_open(nv->vol, l.items[i].mref);
            if (ni) {
                nb_entry e;
                fill_entry(ni, l.items[i].name, &e);
                ntfs_inode_close(ni);
                if (!(e.system && !show_system && e.name[0] == '$') && cb(ctx, &e)) rc = ECANCELED;
            }
        }
        free(l.items[i].name);
    }
    free(l.items);
    return rc;
}

// MARK: - Folders

int nb_mkdir(nb_volume *nv, const char *path)
{
    ntfs_volume *v = nv->vol;
    if (NVolReadOnly(v)) return EROFS;

    char *parent, *leaf;
    int rc = split_path(path, &parent, &leaf);
    if (rc) return rc;

    ntfschar *uname = NULL;
    int ulen = ntfs_mbstoucs(leaf, &uname);
    ntfs_inode *dir = NULL, *ni = NULL;

    if (ulen <= 0 || ulen > 255) { rc = ulen <= 0 ? EILSEQ : ENAMETOOLONG; goto out; }
    if (!(dir = open_path(v, NULL, parent))) { rc = nb_err(ENOENT); goto out; }
    if (!is_dir(dir)) { rc = ENOTDIR; goto out; }

    if ((ni = open_path(v, dir, leaf))) {
        rc = is_dir(ni) ? 0 : EEXIST;   // existing folder is fine (merge)
        ntfs_inode_close(ni);
        goto out;
    }
    errno = 0;
    if (!(ni = ntfs_create(dir, const_cpu_to_le32(0), uname, (u8)ulen, S_IFDIR))) {
        rc = nb_err(EIO);
        goto out;
    }
    if (ntfs_inode_close_in_dir(ni, dir)) rc = nb_err(EIO);
    ntfs_inode_update_times(dir, NTFS_UPDATE_MCTIME);

out:
    if (dir) ntfs_inode_close(dir);
    free(uname);
    free(parent);
    free(leaf);
    return rc;
}

int nb_remove(nb_volume *nv, const char *path)
{
    ntfs_volume *v = nv->vol;
    if (NVolReadOnly(v)) return EROFS;
    if (!strcmp(path, "/")) return EPERM;

    char *parent, *leaf;
    int rc = split_path(path, &parent, &leaf);
    if (rc) return rc;

    ntfschar *uname = NULL;
    int ulen = ntfs_mbstoucs(leaf, &uname);
    ntfs_inode *dir = NULL, *ni = NULL;

    if (ulen <= 0) { rc = EILSEQ; goto out; }
    if (!(dir = open_path(v, NULL, parent))) { rc = nb_err(ENOENT); goto out; }
    if (!(ni = open_path(v, dir, leaf))) { rc = nb_err(ENOENT); goto out; }

    if (is_dir(ni)) {
        errno = 0;
        if (ntfs_check_empty_dir(ni)) { rc = nb_err(ENOTEMPTY); goto out; }
    }
    errno = 0;
    // ntfs_delete() always closes both ni and dir.
    if (ntfs_delete(v, path, ni, dir, uname, (u8)ulen)) rc = nb_err(EIO);
    ni = dir = NULL;

out:
    if (ni) ntfs_inode_close(ni);
    if (dir) ntfs_inode_close(dir);
    free(uname);
    free(parent);
    free(leaf);
    return rc;
}

typedef struct { const ntfschar *name; int len; u64 self; ntfs_volume *v; int clash; } nb_name_search;

/// readdir callback: does any other entry already use this name, ignoring case (as Windows does)?
static int find_name_clash(void *ctx, const ntfschar *name, const int len, const int type,
                           const s64 pos, const MFT_REF mref, const unsigned dt_type)
{
    (void)type; (void)pos; (void)dt_type;
    nb_name_search *s = ctx;
    if (MREF(mref) != s->self
        && !ntfs_names_full_collate(name, (u32)len, s->name, (u32)s->len, IGNORE_CASE, s->v->upcase, s->v->upcase_len))
        s->clash = 1;
    return 0;
}

int nb_rename(nb_volume *nv, const char *path, const char *new_name)
{
    ntfs_volume *v = nv->vol;
    if (NVolReadOnly(v)) return EROFS;
    if (!strcmp(path, "/")) return EPERM;
    if (!*new_name || strchr(new_name, '/') || !strcmp(new_name, ".") || !strcmp(new_name, "..")) return EINVAL;

    char *parent, *leaf;
    int rc = split_path(path, &parent, &leaf);
    if (rc) return rc;

    ntfschar *old_uname = NULL, *new_uname = NULL;
    int old_len = ntfs_mbstoucs(leaf, &old_uname);
    int new_len = ntfs_mbstoucs(new_name, &new_uname);
    ntfs_inode *dir = NULL, *ni = NULL;
    char *new_path = NULL;

    if (old_len <= 0 || new_len <= 0) { rc = EILSEQ; goto out; }
    if (new_len > 255) { rc = ENAMETOOLONG; goto out; }
    if (ntfs_forbidden_chars(new_uname, new_len, TRUE)) { rc = EINVAL; goto out; }
    if (!(dir = open_path(v, NULL, parent))) { rc = nb_err(ENOENT); goto out; }
    if (!(ni = open_path(v, dir, leaf))) { rc = nb_err(ENOENT); goto out; }
    if (ni->mft_no < FILE_first_user) { rc = EPERM; goto out; }     // $MFT, $Extend…: found by name, never renamed
    if (!strcmp(leaf, new_name)) goto out;                          // same name: nothing to do

    nb_name_search search = { new_uname, new_len, ni->mft_no, v, 0 };
    s64 pos = 0;
    errno = 0;
    if (ntfs_readdir(dir, &pos, &search, find_name_clash)) { rc = nb_err(EIO); goto out; }
    if (search.clash) { rc = EEXIST; goto out; }

    // Add the new name first, then drop the old one, so a failure never leaves the item with no name at all.
    errno = 0;
    if (ntfs_link(ni, dir, new_uname, (u8)new_len)) { rc = nb_err(EIO); goto out; }
    ntfs_inode_update_times(ni, NTFS_UPDATE_CTIME);
    ntfs_inode_update_times(dir, NTFS_UPDATE_MCTIME);

    errno = 0;
    // ntfs_delete() always closes both ni and dir, even when it fails.
    int failed = ntfs_delete(v, path, ni, dir, old_uname, (u8)old_len);
    ni = dir = NULL;
    if (failed) {
        rc = nb_err(EIO);
        // Undo: take the new name off again, but only if the old one is still there. ntfs_delete can fail after
        // removing the name (while saving), and removing the new name then would delete the item outright.
        ntfs_inode *old_ni = NULL;
        if (asprintf(&new_path, "%s%s%s", parent, strcmp(parent, "/") ? "/" : "", new_name) > 0
            && (dir = open_path(v, NULL, parent))
            && (old_ni = open_path(v, dir, leaf))) {
            int same_item = (ni = open_path(v, dir, new_name)) && ni->mft_no == old_ni->mft_no;
            ntfs_inode_close(old_ni);
            if (same_item) {
                ntfs_delete(v, new_path, ni, dir, new_uname, (u8)new_len);
                ni = dir = NULL;
            }
        }
    }

out:
    if (ni) ntfs_inode_close(ni);
    if (dir) ntfs_inode_close(dir);
    free(new_path);
    free(old_uname);
    free(new_uname);
    free(parent);
    free(leaf);
    return rc;
}

// MARK: - Files

int nb_open(nb_volume *nv, const char *path, nb_file **out, int64_t *size_out)
{
    ntfs_inode *ni = open_path(nv->vol, NULL, path);
    if (!ni) return nb_err(ENOENT);
    if (is_dir(ni)) { ntfs_inode_close(ni); return EISDIR; }

    nb_file *f = calloc(1, sizeof *f);
    if (!f) { ntfs_inode_close(ni); return ENOMEM; }
    f->nv = nv;
    f->file = mref_of(ni);
    *size_out = data_size(ni);
    ntfs_inode_close(ni);
    *out = f;
    return 0;
}

int nb_create(nb_volume *nv, const char *path, int64_t size, int64_t mtime, nb_file **out)
{
    ntfs_volume *v = nv->vol;
    if (NVolReadOnly(v)) return EROFS;
    if (size < 0) return EINVAL;

    char *parent, *leaf;
    int rc = split_path(path, &parent, &leaf);
    if (rc) return rc;

    ntfschar *uname = NULL;
    int ulen = ntfs_mbstoucs(leaf, &uname);
    ntfs_inode *dir = NULL, *ni = NULL;
    ntfs_attr *na = NULL;
    nb_file *f = NULL;
    int created = 0;

    if (ulen <= 0 || ulen > 255) { rc = ulen <= 0 ? EILSEQ : ENAMETOOLONG; goto out; }
    if (!(dir = open_path(v, NULL, parent))) { rc = nb_err(ENOENT); goto out; }
    if (!is_dir(dir)) { rc = ENOTDIR; goto out; }

    ni = open_path(v, dir, leaf);
    if (ni && is_dir(ni)) { rc = EISDIR; goto out; }

    // Fail before touching anything if the data can't fit.
    s64 existing = 0;
    if (ni && (na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0))) {
        existing = NAttrNonResident(na) ? na->allocated_size : 0;
        ntfs_attr_close(na);
        na = NULL;
    }
    if (size > v->free_clusters * (s64)v->cluster_size + existing) { rc = ENOSPC; goto out; }

    if (!ni) {
        errno = 0;
        if (!(ni = ntfs_create(dir, const_cpu_to_le32(0), uname, (u8)ulen, S_IFREG))) { rc = nb_err(EIO); goto out; }
        created = 1;
    }
    errno = 0;
    if (!(na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0))) { rc = nb_err(EIO); goto out; }
    if (na->data_size != 0 && ntfs_attr_truncate(na, 0)) { rc = nb_err(EIO); goto out; }
    // Real clusters, no holes: contiguous allocation, no zero-fill, early ENOSPC.
    if (size > 0 && ntfs_attr_truncate_solid(na, size)) { rc = nb_err(ENOSPC); goto out; }
    // Dated now, while the record and folder entry are being written anyway, so closing needn't rewrite them.
    if (mtime > 0) {
        struct timespec ts = { .tv_sec = mtime, .tv_nsec = 0 };
        ni->last_data_change_time = timespec2ntfs(ts);
        NInoSetDirty(ni);
    }

    if (!(f = calloc(1, sizeof *f))) { rc = ENOMEM; goto out; }
    f->nv = nv;
    f->file = mref_of(ni);
    f->dir = mref_of(dir);
    f->writable = 1;
    f->size = size;
    f->mtime = mtime;

out:
    if (na) ntfs_attr_close(na);
    if (rc && created && ni) {
        // ntfs_delete() closes both inodes.
        ntfs_delete(v, path, ni, dir, uname, (u8)ulen);
        ni = dir = NULL;
    }
    if (ni) { if (dir) ntfs_inode_close_in_dir(ni, dir); else ntfs_inode_close(ni); }
    if (dir) ntfs_inode_close(dir);
    free(uname);
    free(parent);
    free(leaf);
    if (!rc) *out = f;
    return rc;
}

typedef s64 (*attr_io)(ntfs_attr *, const s64, s64, void *);

static int64_t file_io(nb_file *f, void *buf, int64_t count, int64_t offset, int writing)
{
    if (offset < 0 || count < 0) return -EINVAL;
    if (writing && !f->writable) return -EBADF;
    errno = 0;
    ntfs_inode *ni = ntfs_inode_open(f->nv->vol, f->file);
    if (!ni) return -nb_err(EIO);
    ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
    if (!na) { int e = nb_err(EIO); ntfs_inode_close(ni); return -e; }

    s64 done = 0;
    while (done < count) {
        errno = 0;
        s64 n = writing ? ntfs_attr_pwrite(na, offset + done, count - done, (char *)buf + done)
                        : ntfs_attr_pread(na, offset + done, count - done, (char *)buf + done);
        if (n < 0) { done = done ? done : -nb_err(EIO); break; }
        if (n == 0) { if (writing && !done) done = -nb_err(ENOSPC); break; }
        done += n;
    }
    if (writing && done > 0 && offset + done > f->high_water) f->high_water = offset + done;
    ntfs_attr_close(na);
    if (ntfs_inode_close(ni) && done >= 0 && writing) return -nb_err(EIO);
    return done;
}

int64_t nb_pread(nb_file *f, void *buf, int64_t count, int64_t offset)
{
    return file_io(f, buf, count, offset, 0);
}

int64_t nb_pwrite(nb_file *f, const void *buf, int64_t count, int64_t offset)
{
    return file_io(f, (void *)buf, count, offset, 1);
}

int nb_close(nb_file *f, int64_t mtime)
{
    if (!f) return 0;
    int rc = 0;
    // Every byte arrived and the date is the one it was created with: the disk already says so.
    int settled = f->writable && mtime > 0 && mtime == f->mtime && f->high_water == f->size;
    if (f->writable && !settled) {
        ntfs_volume *v = f->nv->vol;
        errno = 0;
        ntfs_inode *dir = ntfs_inode_open(v, f->dir);
        ntfs_inode *ni = ntfs_inode_open(v, f->file);
        if (!ni) rc = nb_err(EIO);
        else {
            ntfs_attr *na = ntfs_attr_open(ni, AT_DATA, AT_UNNAMED, 0);
            if (na) {
                if (na->data_size > f->high_water && ntfs_attr_truncate(na, f->high_water)) rc = nb_err(EIO);
                ntfs_attr_close(na);
            }
            ntfs_inode_update_times(ni, NTFS_UPDATE_MCTIME);
            if (mtime > 0) {
                struct timespec ts = { .tv_sec = mtime, .tv_nsec = 0 };
                ni->last_data_change_time = timespec2ntfs(ts);
                NInoSetDirty(ni);
            }
            // Closing in the directory refreshes the size/time cached in its index entry.
            int crc = dir ? ntfs_inode_close_in_dir(ni, dir) : ntfs_inode_close(ni);
            if (crc && !rc) rc = nb_err(EIO);
        }
        if (dir) {
            ntfs_inode_update_times(dir, NTFS_UPDATE_MCTIME);
            ntfs_inode_close(dir);
        }
    }
    free(f);
    return rc;
}
