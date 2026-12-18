#!/usr/bin/env bash
# Sourced by 10-packages.sh. Defers the SELinux policy rebuilds that package
# scriptlets trigger, so the policy is rebuilt once instead of once per call.
#
# Every *-selinux package's %post runs `semodule -n -s targeted -X 200 -i
# <module>` (a full policy rebuild, ~5s here) and then varrun-convert.sh,
# which reads the rebuilt file_contexts and, if it finds /var/run entries,
# installs an `extra_varrun` module with a second rebuild. waydroid-, greetd-
# and flatpak-selinux made five rebuilds in a row.
#
# While deferred, /usr/sbin/semodule is a stand-in that accepts exactly those
# two calls and queues the module installs. semodule_defer_finish puts the
# real binary back (checked against the RPM database), installs the queued
# modules in ONE transaction and runs varrun-convert.sh once against the
# result. The policy store ends up with the same modules at the same
# priorities, and extra_varrun is computed from the same file contexts as
# the last scriptlet's run computed it. Any other semodule call is recorded
# and fails the build at the end: scriptlets swallow semodule failures with
# `|| :`, so failing inside the stand-in would go unnoticed.

semodule_defer_dir=/tmp/semodule-defer

semodule_defer_start() {
  mkdir -p "${semodule_defer_dir}"
  : > "${semodule_defer_dir}/queue"
  : > "${semodule_defer_dir}/unexpected"
  mv /usr/sbin/semodule "${semodule_defer_dir}/semodule.real"
  cat > /usr/sbin/semodule <<'STANDIN'
#!/bin/bash
# Build-time stand-in; see build_files/semodule-defer.sh.
d=/tmp/semodule-defer
if [[ $# -eq 7 && $1 == -n && $2 == -s && $3 == targeted && $4 == -X && $5 == 200 && $6 == -i && -f $7 ]]; then
  printf '%s\n' "$7" >> "$d/queue"
  exit 0
fi
# varrun-convert.sh, run by the same scriptlet against a policy that has not
# been rebuilt yet. semodule_defer_finish runs it again on the real result.
if [[ $# -eq 4 && $1 == -s && $2 == targeted && $3 == -i && $4 == /run/selinux-policy/extra_varrun.cil ]]; then
  exit 0
fi
printf 'semodule %s\n' "$*" >> "$d/unexpected"
exit 1
STANDIN
  chmod 0755 /usr/sbin/semodule
}

semodule_defer_finish() {
  mv -f "${semodule_defer_dir}/semodule.real" /usr/sbin/semodule
  # rpm -V exits non-zero when any file of the package differs, so read its
  # output rather than piping it (pipefail would report rpm's status).
  local verify
  verify="$(rpm -V policycoreutils || true)"
  if grep -E ' /usr/sbin/semodule$' <<<"${verify}"; then
    echo "semodule-defer: /usr/sbin/semodule differs from its package after the stand-in" >&2
    return 1
  fi
  if [[ -s ${semodule_defer_dir}/unexpected ]]; then
    echo "semodule-defer: unexpected semodule calls while deferred:" >&2
    cat "${semodule_defer_dir}/unexpected" >&2
    return 1
  fi
  local -a mods
  mapfile -t mods < "${semodule_defer_dir}/queue"
  if (( ${#mods[@]} )); then
    echo "semodule-defer: installing ${#mods[@]} deferred module(s): ${mods[*]}"
    semodule -n -s targeted -X 200 -i "${mods[@]}"
    /usr/libexec/selinux/varrun-convert.sh targeted
  fi
  rm -rf "${semodule_defer_dir}"
}
