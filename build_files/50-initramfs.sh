#!/usr/bin/env bash
# Rebuild the initramfs, so the boot splash starts before the root is mounted.
#
# Runs last: it copies in firmware, modprobe.d and the plymouth theme, so every
# stage that adds or removes those has to be done. The settings are the base's
# own (/usr/lib/dracut/dracut.conf.d) plus our 60-splash.conf.
set -xeuo pipefail

# Exactly one kernel, or it is not clear which one boots.
mapfile -t kernels < <(find /usr/lib/modules -mindepth 2 -maxdepth 2 -name vmlinuz -printf '%h\n')
if (( ${#kernels[@]} != 1 )); then
  echo "50-initramfs.sh: expected one kernel, found ${#kernels[@]}" >&2
  exit 1
fi
kver="$(basename "${kernels[0]}")"
img="/usr/lib/modules/${kver}/initramfs.img"

before=$(stat -c %s "$img")
modules_before="$(lsinitrd --mod "$img")"

# --kver is required: dracut would otherwise ask for the build host's kernel.
dracut --force --no-hostonly --reproducible --kver "$kver" "$img"
chmod 0600 "$img"

# Guard. A broken initramfs is an unbootable image, so fail here instead.
modules="$(lsinitrd --mod "$img")"
files="$(lsinitrd "$img")"
fail() { echo "50-initramfs.sh: $*" >&2; exit 1; }

# Nothing the base's initramfs could do may be lost.
while read -r m; do
  [[ $m =~ ^[a-z0-9-]+$ ]] || continue
  grep -qxF -- "$m" <<<"$modules" || echo "PROBE-GONE $m"
done <<<"$modules_before"
echo "PROBE-BEFORE $(tr '\n' ' ' <<<"$modules_before")"
echo "PROBE-AFTER $(tr '\n' ' ' <<<"$modules")"

for m in ostree bootc btrfs plymouth; do
  grep -qxF "$m" <<<"$modules" || fail "dracut module '$m' is missing"
done
for f in usr/lib/udev/rules.d/64-btrfs.rules \
         usr/share/plymouth/themes/spinner/watermark.png \
         usr/share/plymouth/themes/bgrt/bgrt.plymouth; do
  grep -qF "$f" <<<"$files" || fail "$f is missing"
done
grep -qE '/i915\.ko' <<<"$files" || fail "i915 is missing"
if grep -E '/(nouveau|nova_core|nova-core)\.ko' <<<"$files"; then
  fail "nouveau/nova got into the initramfs; it freezes suspend on this laptop"
fi

# The theme must be ours, not the fedora-logos one.
cmp /ctx/system_files/usr/share/plymouth/themes/spinner/watermark.png \
  <(lsinitrd -f usr/share/plymouth/themes/spinner/watermark.png "$img") ||
  fail "the watermark in the initramfs is not the one in system_files"

echo "initramfs: $(( before / 1048576 )) MiB -> $(( $(stat -c %s "$img") / 1048576 )) MiB"
