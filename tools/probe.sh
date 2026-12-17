#!/usr/bin/env bash
# Shadow-only: time storage and rechunk variants on one runner.
set -uo pipefail
G=/var/lib/containers
I=localhost/img
R=ghcr.io/mshnwq/nixbootc-ci
AUTH="$HOME/auth.json"

lscpu | grep -E 'Model name|^CPU\(s\)'; free -g | head -3; df -h / ; swapon --show
buildah --version; podman --version; skopeo --version

T=/var/tmp
if [[ $STORE == tmpfs ]]; then
  sudo mkdir -p $G
  sudo mount -t tmpfs -o size=15G,mode=755 tmpfs $G
  sudo mkdir -p $G/tmp
  T=$G/tmp
fi
sudo podman info --format '{{.Store.GraphDriverName}} {{.Store.GraphRoot}} {{.Store.GraphStatus}}'

vmstat 1 > /tmp/vmstat.txt &
( while sleep 1; do
    echo "$(sudo df --output=used -BM $G | tail -1 | tr -dc 0-9) $(free -m | awk '/Mem/{print $7}')"
  done ) > /tmp/use.txt &

B=(sudo "TMPDIR=$T" buildah)
P=(sudo "TMPDIR=$T" podman)
S=(sudo "TMPDIR=$T" skopeo)

phase() {
  local n=$1 a b rc d; shift
  a=$(date +%s.%N); "$@" > /tmp/out.txt 2>&1; rc=$?; b=$(date +%s.%N)
  d=$(echo "$b - $a" | bc)
  echo "PHASE $n rc=$rc ${d%.*}s us/sy/id/wa=$(tail -n "$(( ${d%.*} + 1 ))" /tmp/vmstat.txt 2>/dev/null \
    | awk '/^ *[0-9]/{U+=$13;S+=$14;I+=$15;W+=$16;c++} END{if(c)printf "%d/%d/%d/%d",U/c,S/c,I/c,W/c}') used=$(sudo df --output=used -BM $G | tail -1) avail=$(free -m | awk '/Mem/{print $7}')M"
  if [[ $rc != 0 ]]; then tail -15 /tmp/out.txt; fi
}
rechunk() {
  "${P[@]}" run --rm --privileged --security-opt label=disable -v $G:$G \
    quay.io/fedora/fedora-bootc:45 \
    rpm-ostree compose build-chunked-oci --bootc --format-version=2 --from $I:a --output "$1"
}
manifest() { jq -c '{mediaType, n:(.layers|length), mt:([.layers[].mediaType]|unique), size:([.layers[].size]|add)}'; }

phase pull "${P[@]}" pull quay.io/fedora/fedora-bootc:45
phase build-all "${B[@]}" build --format oci -t $I:a .
grep -E '^(real|=== )' /tmp/out.txt | head -0
phase rechunk-cs rechunk containers-storage:$I:cs

# An oci: output is opened before it is written, so it needs a valid image.
sudo mkdir -p $G/oci
printf 'FROM scratch\nLABEL a=b\n' | "${B[@]}" build -t localhost/empty - >/dev/null 2>&1
"${S[@]}" copy containers-storage:localhost/empty oci:$G/oci:latest
phase rechunk-oci rechunk oci:$G/oci:latest
sudo cat $G/oci/index.json; echo; sudo du -sm $G/oci
D=$(sudo jq -r '.manifests[-1].digest' $G/oci/index.json | cut -d: -f2)
sudo cat "$G/oci/blobs/sha256/$D" | manifest

phase push-cs "${P[@]}" push --authfile "$AUTH" $I:cs "docker://$R:probe-$STORE-$N"
sudo skopeo inspect --raw --authfile "$AUTH" "docker://$R:probe-$STORE-$N" | manifest
phase push-cs-again "${P[@]}" push --authfile "$AUTH" $I:cs "docker://$R:probe-$STORE-$N"
sudo ls -la $G/cache
sudo rm -f $G/cache/*
phase push-cs-nocache "${P[@]}" push --authfile "$AUTH" $I:cs "docker://$R:probe-$STORE-$N"
phase push-oci "${S[@]}" copy --authfile "$AUTH" oci:$G/oci:latest "docker://$R:probe-oci-$STORE-$N"
phase push-oci-again "${S[@]}" copy --authfile "$AUTH" oci:$G/oci:latest "docker://$R:probe-oci-$STORE-$N"
phase load-oci "${S[@]}" copy oci:$G/oci:latest containers-storage:$I:fromoci
phase lint-oci "${P[@]}" run --rm $I:fromoci bootc container lint
echo "peak used: $(awk '{print $1}' /tmp/use.txt | sort -n | tail -1)M  min mem avail: $(awk '{print $2}' /tmp/use.txt | sort -n | head -1)M"
swapon --show
