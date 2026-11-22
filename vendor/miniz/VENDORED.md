# Vendored: miniz 3.1.2

- Source: https://github.com/richgel999/miniz/releases/download/3.1.2/miniz-3.1.2.zip
- SHA-256: f0446d863f9c19926ad9483c523fdc42e42b8d4a6a431d27e09d49c79a140d9a
- Licence: MIT (see LICENSE).

Only the amalgamated `miniz.c`, `miniz.h` and `LICENSE` from the release are kept; the examples are dropped.
No upstream source is modified. It is compiled with `MINIZ_NO_STDIO` (the app streams through its own file
stores, see `ntfs-bridge/zip-bridge.c`) and `MINIZ_NO_ZLIB_COMPATIBLE_NAMES` (so it can't clash with zlib).
