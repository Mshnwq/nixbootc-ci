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
# opt: root build, default stages (the cache only changes where tuigreet comes from)
( cd opt && sudo buildah build --format oci -t localhost/cmp:opt -f Containerfile . ) > opt.log 2>&1 || { tail -30 opt.log; exit 1; }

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

report() {
  local name=$1
  if diff -q "$name-base.txt" "$name-opt.txt" >/dev/null; then
    echo "== $name: IDENTICAL ($(wc -l < "$name-base.txt") lines)"
  else
    echo "== $name: $(diff "$name-base.txt" "$name-opt.txt" | grep -c '^[<>]') differing lines"
    diff "$name-base.txt" "$name-opt.txt" | grep '^[<>]' | head -40
  fi
}
for n in rpm files caps sha; do report $n; done
