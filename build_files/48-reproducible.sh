#!/usr/bin/env bash
# Files that came out different on every build although nothing they describe
# had changed. rpm-ostree packs every file no RPM owns into one catch-all layer
# (~140 MiB, mostly the initramfs, which is already reproducible), so these
# few KiB made every build re-upload that whole layer and every machine
# download it again on each `bootc upgrade`.
set -xeuo pipefail

# fontconfig's caches record each font directory's mtime, i.e. when this build
# ran. With the directory mtimes and SOURCE_DATE_EPOCH pinned, fc-cache writes
# the same caches every time. (SOURCE_DATE_EPOCH alone makes fc-cache write
# nothing at all: it treats directories newer than the epoch as unstable.)
# ostree stores no mtimes, so the pinned directory times do not ship.
epoch=1
before="$(find /usr/lib/fontconfig/cache -type f -printf '%f\n' | sort)"
find /usr/share/fonts /usr/share/X11/fonts /usr/local/share/fonts -type d \
  -exec touch -h -d "@${epoch}" {} + 2>/dev/null || true
SOURCE_DATE_EPOCH=${epoch} HOME=/root fc-cache -s -f
after="$(find /usr/lib/fontconfig/cache -type f -printf '%f\n' | sort)"
if [[ ${before} != "${after}" ]]; then
  echo "48-reproducible.sh: fc-cache produced a different set of cache files" >&2
  diff <(echo "${before}") <(echo "${after}") >&2 || true
  exit 1
fi

# dnf's countme state: a per-repo time window written by the build's dnf runs.
# Nothing on a deployed bootc system reads the image's copy, and bootc lint
# flags it as a plain file in /var.
rm -f /var/lib/dnf/repos/*/countme
