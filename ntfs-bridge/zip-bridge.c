#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "miniz.h"
#include "zip-bridge.h"

struct zb_archive {
    mz_zip_archive zip;
};

int zb_create(zb_write_fn write, void *ctx, zb_archive **out)
{
    zb_archive *a = calloc(1, sizeof *a);
    if (!a) return ENOMEM;
    a->zip.m_pWrite = write;
    a->zip.m_pIO_opaque = ctx;
    if (!mz_zip_writer_init_v2(&a->zip, 0, 0)) { free(a); return EIO; }
    *out = a;
    return 0;
}

int zb_add_folder(zb_archive *a, const char *name, int64_t mtime)
{
    size_t len = strlen(name);
    char *dir = malloc(len + 2);
    if (!dir) return ENOMEM;
    memcpy(dir, name, len);
    dir[len] = '/'; dir[len + 1] = 0;
    time_t t = (time_t)mtime;
    mz_bool ok = mz_zip_writer_add_mem_ex_v2(&a->zip, dir, NULL, 0, NULL, 0, MZ_NO_COMPRESSION, 0, 0,
                                             mtime > 0 ? &t : NULL, NULL, 0, NULL, 0);
    free(dir);
    return ok ? 0 : EIO;
}

int zb_add_file(zb_archive *a, const char *name, int64_t size, int64_t mtime, int deflate,
                zb_read_fn read, void *ctx)
{
    time_t t = mtime > 0 ? (time_t)mtime : time(NULL);
    mz_uint level = deflate ? MZ_DEFAULT_LEVEL : MZ_NO_COMPRESSION;
    return mz_zip_writer_add_read_buf_callback(&a->zip, name, read, ctx, (mz_uint64)size, &t, NULL, 0, level,
                                               NULL, 0, NULL, 0) ? 0 : EIO;
}

int zb_finish(zb_archive *a)
{
    mz_bool ok = mz_zip_writer_finalize_archive(&a->zip);
    mz_zip_writer_end(&a->zip);
    free(a);
    return ok ? 0 : EIO;
}

void zb_discard(zb_archive *a)
{
    mz_zip_writer_end(&a->zip);
    free(a);
}
