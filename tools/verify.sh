#!/usr/bin/env bash
# Shadow-only: build baseline (production's way) and opt (new way) side by side
# from the same base and repos, rechunk both, and diff what would ship.
set -euo pipefail
B=quay.io/fedora/fedora-bootc:45
sudo podman pull -q $B; podman pull -q $B
echo "base: $(sudo podman image inspect $B --format '{{.Digest}}')"

# baseline: rootless build as redhat-actions/buildah-build did, then save/load to root
( cd base && buildah build --format oci -t localhost/cmp:base -f Containerfile . ) > base.log 2>&1 || { tail -30 base.log; exit 1; }
podman save --format oci-archive -o /tmp/pre.tar localhost/cmp:base
sudo podman load -i /tmp/pre.tar >/dev/null; rm -f /tmp/pre.tar
# opt: root build with CI's RPM-cache mounts, built twice so the second build
# installs every package from a warm cache (the case that matters).
sudo podman run --rm $B cat /etc/dnf/dnf.conf > dnf-base.conf
sed "/^\[main\]/a keepcache=True\nsystem_cachedir=/run/ci-dnf" dnf-base.conf > dnf-ci.conf
mkdir -p rpm-cache
V=(--volume "$PWD/rpm-cache:/run/ci-dnf:rw" --volume "$PWD/dnf-ci.conf:/etc/dnf/dnf.conf:ro")
( cd opt && sudo buildah build --format oci "${V[@]}" -t localhost/cmp:warmup -f Containerfile . ) > warm.log 2>&1 || { tail -30 warm.log; exit 1; }
# Same pruning as CI's "Prune RPM cache": packages stay, metadata goes.
sudo find rpm-cache -mindepth 2 -maxdepth 2 ! -name packages -exec rm -rf {} +
echo "cache after prune: $(sudo find rpm-cache -name '*.rpm' | wc -l) rpms, $(sudo find rpm-cache -mindepth 2 -maxdepth 2 | wc -l) entries"
( cd opt && sudo buildah build --format oci "${V[@]}" -t localhost/cmp:opt -f Containerfile . ) > opt.log 2>&1 || { tail -30 opt.log; exit 1; }
echo "opt build from cache: $(grep -c 'Already downloaded' opt.log) packages already downloaded; $(grep -c 'Need to download 0 B' opt.log) of $(grep -c 'Need to download' opt.log) transactions downloaded nothing"

for v in base opt; do
  sudo podman run --rm --privileged --security-opt label=disable \
    -v /var/lib/containers/storage:/var/lib/containers/storage $B \
    rpm-ostree compose build-chunked-oci --bootc --format-version=2 \
    --from localhost/cmp:$v --output containers-storage:localhost/cmp:$v-rc > rc-$v.log 2>&1 || { tail -20 rc-$v.log; exit 1; }
  sudo podman run --rm localhost/cmp:$v-rc bootc container lint > lint-$v.log 2>&1 && echo "lint $v: ok" || { echo "lint $v: FAIL"; cat lint-$v.log; }
  sudo podman run --rm localhost/cmp:$v-rc rpm -qa --qf '%{NEVRA}\n' | sort > rpm-$v.txt
  sudo podman run --rm localhost/cmp:$v-rc sh -c '
    find / -xdev \( -path /proc -o -path /sys -o -path /dev -o -path /run -o -path /tmp \) -prune -o -printf "%p %m %U %G %y %s %l\n" | sort' > files-$v.txt
  sudo podman run --rm localhost/cmp:$v-rc sh -c '
    find /usr /etc -xdev -type f -print0 | sort -z | xargs -0 sha256sum' > sha-$v.txt
  sudo podman run --rm localhost/cmp:$v-rc sh -c 'getcap -r /usr /etc 2>/dev/null | sort' > caps-$v.txt
  sudo podman image inspect localhost/cmp:$v-rc --format '{{len .RootFS.Layers}} layers' | sed "s/^/$v: /"
done

set +o pipefail
noise='^/sysroot/ostree/repo/objects/|^/etc/hosts |^/etc/hostname |^/etc/resolv.conf '
report() {
  local name=$1
  grep -vE "$noise" "$name-base.txt" > "$name-base.f"; grep -vE "$noise" "$name-opt.txt" > "$name-opt.f"
  if cmp -s "$name-base.f" "$name-opt.f"; then
    echo "== $name: IDENTICAL ($(wc -l < "$name-base.f") lines, ostree objects and podman-injected files excluded)"
  else
    echo "== $name: $(diff "$name-base.f" "$name-opt.f" | grep -c '^[<>]') differing lines (ostree objects and podman-injected files excluded)"
    diff "$name-base.f" "$name-opt.f" | grep '^[<>]' | head -150 || true
  fi
}
for n in rpm files caps sha; do report $n; done
echo "== content diffs of account and SELinux files"
for f in /etc/passwd /etc/group /etc/shadow /etc/gshadow /etc/passwd- /etc/group- /etc/subuid /etc/subgid \
         /etc/selinux/targeted/active/modules/400/extra_varrun/cil; do
  sudo podman run --rm localhost/cmp:base-rc cat "$f" > a.txt 2>/dev/null || echo "(missing)" > a.txt
  sudo podman run --rm localhost/cmp:opt-rc cat "$f" > b.txt 2>/dev/null || echo "(missing)" > b.txt
  if [[ $f == */shadow* || $f == */gshadow* ]]; then
    # names and field layout only; hashes are irrelevant here (system accounts are locked)
    cut -d: -f1,3- a.txt > a2.txt; cut -d: -f1,3- b.txt > b2.txt; mv a2.txt a.txt; mv b2.txt b.txt
  fi
  if cmp -s a.txt b.txt; then echo "-- $f: identical"; else echo "-- $f:"; diff a.txt b.txt || true; fi
done
echo "== uid/gid sets (sorted by name)"
for v in base opt; do sudo podman run --rm localhost/cmp:$v-rc sh -c 'cut -d: -f1,3,4 /etc/passwd /usr/lib/passwd 2>/dev/null | sort' > ids-$v.txt; done
diff ids-base.txt ids-opt.txt && echo "uid/gid: IDENTICAL ($(wc -l < ids-base.txt) accounts)" || true
