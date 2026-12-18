#!/usr/bin/env bash
# Shadow-only. Build two refs of the image the way their own CI does (root
# buildah, RPM-cache mounts at each ref's own target, same greeter artifacts
# for both so tuigreet is byte-identical), rechunk both, and diff what would
# ship. Reads the image trees with `podman image mount`, so /run and /tmp are
# compared too (podman run would hide them behind fresh mounts).
#   usage: verify2.sh <base checkout dir> <base cache target> <cand dir> <cand cache target>
set -euo pipefail
BD=$1 BT=$2 CD=$3 CT=$4
B=quay.io/fedora/fedora-bootc:45
sudo podman pull -q $B >/dev/null
echo "base image: $(sudo podman image inspect $B --format '{{.Digest}}')"
sudo podman run --rm $B cat /etc/dnf/dnf.conf > dnf-base.conf
mkdir -p rpm-cache

conf() { sed "/^\[main\]/a keepcache=True\nsystem_cachedir=$1" dnf-base.conf > "dnf-ci-$2.conf"; }
build() { # dir target name [extra args]
  local d=$1 t=$2 n=$3; shift 3
  conf "$t" "$n"
  ( cd "$d" && sudo buildah build --format oci --volume "$PWD/../rpm-cache:$t:rw" \
      --volume "$PWD/../dnf-ci-$n.conf:/etc/dnf/dnf.conf:ro" "$@" -f Containerfile . ) > "build-$n.log" 2>&1 \
    || { tail -40 "build-$n.log"; exit 1; }
}
# Greeter artifacts once, from the candidate's Containerfile, used by both.
build "$CD" "$CT" art --jobs 3 --target artifacts-build -t localhost/greeter-artifacts:ci
# Warm-up so both measured builds start from a cache with every package, in
# the state each ref's own CI leaves it: base (v2) deletes metadata after a
# build; cand (v2.1) keeps it and dates it 1970 so dnf re-validates it.
build "$CD" "$CT" warm --build-arg ARTIFACTS=localhost/greeter-artifacts:ci -t localhost/cmp:warm
if [[ ${BASE_KEEPS_METADATA:-0} == 1 ]]; then
  sudo find rpm-cache -mindepth 1 -exec touch -h -d @1 {} +
else
  sudo find rpm-cache -mindepth 2 -maxdepth 2 ! -name packages -exec rm -rf {} +
fi
build "$BD" "$BT" base --build-arg ARTIFACTS=localhost/greeter-artifacts:ci -t localhost/cmp:base
if [[ ${CAND_KEEPS_METADATA:-1} == 1 ]]; then
  sudo find rpm-cache -mindepth 1 -exec touch -h -d @1 {} +
else
  sudo find rpm-cache -mindepth 2 -maxdepth 2 ! -name packages -exec rm -rf {} +
fi
build "$CD" "$CT" cand --build-arg ARTIFACTS=localhost/greeter-artifacts:ci -t localhost/cmp:cand
for v in base cand; do
  echo "$v build: $(grep -c 'Already downloaded' build-$v.log) packages from cache; metadata: $(grep -E '^ ?Fedora 45 - x86_64 +100%' build-$v.log | head -1)"
done

for v in base cand; do
  sudo podman run --rm --privileged --security-opt label=disable \
    -v /var/lib/containers/storage:/var/lib/containers/storage $B \
    rpm-ostree compose build-chunked-oci --bootc --format-version=2 \
    --from localhost/cmp:$v --output containers-storage:localhost/cmp:$v-rc > rc-$v.log 2>&1 || { tail -20 rc-$v.log; exit 1; }
  sudo podman run --rm localhost/cmp:$v-rc bootc container lint > lint-$v.txt 2>&1 || echo "LINT FAILED: $v"
  sudo podman run --rm localhost/cmp:$v-rc rpm -qa --qf '%{NEVRA}\n' | sort > rpm-$v.txt
  sudo podman run --rm localhost/cmp:$v-rc sh -c 'getcap -r /usr /etc 2>/dev/null | sort' > caps-$v.txt
  m=$(sudo podman image mount localhost/cmp:$v-rc)
  sudo sh -c "cd $m && find . -xdev -printf '%p %m %U %G %y %s %l\n' | sort" > files-$v.txt
  sudo sh -c "cd $m && find ./usr ./etc ./var ./run ./tmp -xdev -type f -print0 | sort -z | xargs -0 sha256sum" > sha-$v.txt
  sudo sh -c "cd $m && find ./etc/selinux -type f -print0 | sort -z | xargs -0 sha256sum" > selinux-$v.txt
  sudo sh -c "cd $m && cut -d: -f1,3,4 etc/passwd usr/lib/passwd | sort; cut -d: -f1,3 etc/group usr/lib/group | sort" > ids-$v.txt
  for f in etc/passwd etc/group etc/shadow etc/gshadow usr/lib/passwd usr/lib/group etc/subuid etc/subgid; do
    sudo sh -c "cd $m && { echo \"## $f\"; cut -d: -f1,3- $f 2>/dev/null || echo missing; }"
  done > accounts-$v.txt
  sudo podman image inspect localhost/cmp:$v-rc --format '{{range .RootFS.Layers}}{{println .}}{{end}}' | grep . > layers-$v.txt
  sudo podman image unmount localhost/cmp:$v-rc >/dev/null
done

set +o pipefail
noise='^\./sysroot/ostree/repo/objects/|^\./etc/hosts |^\./etc/hostname |^\./etc/resolv.conf '
report() {
  local n=$1
  grep -vE "$noise" "$n-base.txt" > "$n-base.f"; grep -vE "$noise" "$n-cand.txt" > "$n-cand.f"
  if cmp -s "$n-base.f" "$n-cand.f"; then
    echo "== $n: IDENTICAL ($(wc -l < "$n-base.f") lines)"
  else
    echo "== $n: $(diff "$n-base.f" "$n-cand.f" | grep -c '^[<>]') differing lines"
    diff "$n-base.f" "$n-cand.f" | grep '^[<>]' | head -60 || true
  fi
}
for n in rpm caps ids accounts selinux files sha; do report $n; done
echo "== SELinux store differences, decoded"
for v in base cand; do
  m=$(sudo podman image mount localhost/cmp:$v-rc)
  sudo sh -c "cd $m/etc/selinux/targeted/active && od -An -tu4 commit_num | tr -s ' '; for f in modules/400/extra_varrun/cil; do bzcat \$f 2>/dev/null || cat \$f; done" > sel-$v.txt
  sudo podman image unmount localhost/cmp:$v-rc >/dev/null
done
diff sel-base.txt sel-cand.txt && echo "commit_num and extra_varrun: identical" || true
echo "== lint"; for v in base cand; do echo "-- $v"; grep -E 'Lint warning|^  /|Checks|Warnings|error' lint-$v.txt; done
echo "== rechunked layers: $(wc -l < layers-base.txt) vs $(wc -l < layers-cand.txt); differing positions:"
paste -d' ' layers-base.txt layers-cand.txt | awk '$1 != $2 {print NR-1}' | tr '\n' ' '; echo
