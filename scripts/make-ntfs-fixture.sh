#!/bin/zsh
# Recreates ntfs-core-tests/fixtures/ntfs-64m.img.lzfse: an empty 64 MiB NTFS volume labelled TESTNTFS.
# Needs mkntfs, built from the same ntfs-3g release we vendor (ntfsprogs are not part of the app).
set -euo pipefail
cd "${0:A:h}/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
curl -fsSL -o "$WORK/ntfs-3g.tgz" https://tuxera.com/opensource/ntfs-3g_ntfsprogs-2022.10.3.tgz
echo "f20e36ee68074b845e3629e6bced4706ad053804cbaf062fbae60738f854170c  $WORK/ntfs-3g.tgz" | shasum -a 256 -c -
tar -xzf "$WORK/ntfs-3g.tgz" -C "$WORK"
SRC="$WORK/ntfs-3g_ntfsprogs-2022.10.3"
(cd "$SRC" && ./configure --disable-ntfs-3g --disable-plugins --enable-static --disable-shared >/dev/null \
  && make -C libntfs-3g >/dev/null && make -C ntfsprogs mkntfs LIBS="-framework CoreFoundation $(pkg-config --libs-only-L libintl 2>/dev/null) -lintl" >/dev/null)
mkfile -n 64m "$WORK/ntfs-64m.img"
"$SRC/ntfsprogs/mkntfs" -F -f -q -L TESTNTFS -c 4096 "$WORK/ntfs-64m.img"
swift -e 'import Foundation
let a = CommandLine.arguments
try (try NSData(contentsOfFile: a[1], options: [])).compressed(using: .lzfse).write(toFile: a[2])' \
  "$WORK/ntfs-64m.img" ntfs-core-tests/fixtures/ntfs-64m.img.lzfse
echo "✅ fixture regenerated"
