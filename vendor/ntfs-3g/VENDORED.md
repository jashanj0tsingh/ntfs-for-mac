# Vendored: libntfs-3g 2022.10.3

- Source: https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2022.10.3.tgz
- SHA-256: f20e36ee68074b845e3629e6bced4706ad053804cbaf062fbae60738f854170c
- Licence: GPL-2.0-or-later (see COPYING and the header of every source file).

Only the library (`libntfs-3g/`, `include/ntfs-3g/`) is kept; `unix_io.c` and `win32_io.c` are
dropped because the app supplies its own device I/O (see `ntfs-bridge/`).

`config.h` was generated on macOS 26 with:

    ./configure --disable-ntfs-3g --disable-ntfsprogs --disable-plugins --disable-device-default-io-ops

It is identical for x86_64 and arm64 (both little-endian LP64 on the same SDK). No upstream source is modified.
`HAVE_LIBINTL_H` is undefined in `config.h` (configure picked up Homebrew gettext; the library never uses it).
