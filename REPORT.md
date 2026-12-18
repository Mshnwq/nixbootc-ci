# CI v2.1 report (shadow repo, 2026-12-19)

Branches in Mshnwq/nixbootc-ci:

| branch | what | content change? |
|---|---|---|
| `v2.1-baseline` | production main 847c478 + shadow commit 0cfb915 | none (this is the reference) |
| `v2.1` | baseline + 10 commits below | only drops the empty `/run/ci-dnf` that v2 leaks into every image |
| `v2.1-churn` | v2.1 + reproducible fontconfig caches, no dnf `countme` | yes, PROTOTYPE, needs approval |
| `v2.1-selinux` | v2.1 + one SELinux policy rebuild for the `*-selinux` packages | yes, PROTOTYPE, needs approval |
| `v2.1-full` | v2.1 + both prototypes | yes |

Shadow commit 0cfb915 (drop it when porting): throwaway cosign key so signing is measured, publish from any branch, unique tags per run so concurrent runs don't move each other's tags, runner facts in the log.

## Timings (wall time of the job, signing included, ubuntu-24.04, 4 vCPU)

Warm: 12 paired sets, with all three branches dispatched at the same moment each time (runner image 20261129.29.1 in all of them).

| branch | n | p50 | p90 | worst | best |
|---|---|---|---|---|---|
| v2.1-baseline | 12 | 265 | 308 | 314 | 223 |
| **v2.1** | 12 | **228** | 276 | 282 | 191 |
| v2.1-full | 12 | 219 | 251 | 260 | 182 |

Final heads only (last 4 sets): baseline p50 266 / worst 314; v2.1 236 / 271; full 209 / 239. All four v2.1 runs in these sets landed on slower CPUs.

The runner CPU accounts for most of the spread. Medians by CPU (n in brackets):

| CPU | baseline | v2.1 | v2.1-full |
|---|---|---|---|
| Xeon 6975P-C | 231 (3) | 197 (3) | 183 (3) |
| EPYC 9V45 | 234 (2) | 211 (3) | 211 (1) |
| EPYC 9V74 | 271 (3) | 237 (4) | 219 (3) |
| Xeon Platinum 8573C | 281 (1) | - | 220 (2) |
| EPYC 7763 | 302 (3) | 274 (2) | 252 (3) |

On every CPU model, v2.1 is 23-34s faster than baseline, and v2.1-full is a further 0-22s faster.

Cold runs (fewer samples, and the CPUs are mixed, so read them as indications only):

| scenario | baseline | v2.1 | v2.1-full |
|---|---|---|---|
| all cold (greeter + RPM + blob memory), paired | 438 (7763) | 411 (7763) | 279 (6975P) |
| cold RPM cache only, paired | 267 (9V45) | 324 (7763) | - |
| cold greeter only | - | 257 (6975P) | - |
| earlier all-cold runs | 334 (6973P) | 352 (9V74) | 315 churn (6975P) |

## Where v2.1 still spends its time (warm)

Measured on a fast runner (Xeon 6975P, 197s) and a slow one (EPYC 7763, 274s):

| part | fast | slow | notes |
|---|---|---|---|
| set up, checkout, metadata, cache restore | ~12 | ~14 | |
| wait for the base pull | ~5 | ~8-14 | the pull (~15-20s) is the critical path at the start; cosign now installs inside it |
| build: 10-packages.sh | 45 | 62 | 23 dnf transactions; scriptlets, mostly 5 SELinux policy rebuilds of ~5s each |
| build: 50-initramfs.sh | 24.5 | 34 | dracut 18s (zstd 7s, kernel modules 5s); checks now take ~1s |
| build: other scripts | ~13 | ~17 | system_files+semodule 4-6, desktop-base 4.5, strip 3, slim 1.5 |
| build: buildah start and commits | ~11 | ~15 | big RUN layer commit 5s, lint, final commit |
| rechunk | 46 | 72 | single-threaded: "Generating commit" ~9s, "Generating container image" ~35s; rpm-ostree 2026.3 has no compression or parallelism option |
| login + push | 20-26 | 20-26 | 4 changed layers, 166 MiB; blob memory hit |
| sign | 3-4 | 3-4 | was 10-14 (3 signatures) |

## v2.1 commits (no image-content change apart from `/run/ci-dnf`)

| commit | change | measured effect |
|---|---|---|
| 492f1af | sign the pushed digest once instead of once per tag | sign 11-14s → 3-4s |
| 51fc995 | pull the base image in the background during setup | pull 14-21s → 0-8s of waiting |
| f76fa48 | RPM cache mounted on the empty `/usr/games` and the `/etc/dnf/dnf.conf` file only; the image check now compares both with the base and can actually fail | removes `/run/ci-dnf` (bootc lint: 13 passed, 1 warning instead of 12 passed, 2 warnings) |
| a9e2387 | keep repo metadata in the RPM cache, revalidated against the metalink | first transaction fetches 20 KiB instead of ~40 MiB: about 5s |
| b23c49d | greeter stages one at a time | fixes a dnf cache race that failed a cold greeter build (run 50399757865) |
| 8a6bd41 | build-grub-fonts.sh: read the font name without a SIGPIPE race | fixes exit 141 seen in run 50402681224; bytes identical |
| fae65da | unpack the new initramfs once for its checks | 5 lsinitrd calls (~4s) → 1 unpack (~1s); same checks |
| ebc610d | detach the background pull from the step's stdout/stderr | that step took 5s, now 0s |
| f178284 | install cosign while the pull runs | 3-4s off the tail |
| 1a71dbe | `max_parallel_downloads=10` in the CI-only dnf.conf | cold: the 66-package transaction runs at 9.8 MiB/s instead of 3.8-4.4 MiB/s; ~7s less downloading |

## Correctness evidence

`tools/verify2.sh` (branch verify-2.1) builds both refs from the same base digest and the same greeter artifacts, rechunks both, and compares the results. Final run 50409703930 (baseline vs v2.1 at 1a71dbe):

- rpm -qa (789), file capabilities (9), UID/GID sets (120), passwd/group/shadow entries (243), SELinux store /etc/selinux (1363 files): **IDENTICAL**
- file manifest: `/run/ci-dnf` gone; countme sizes differ (a weekly counter that differs between any two builds)
- content sha256: differs only in fontconfig caches, the dnf history db, rpmdb.sqlite and countme, the same files that differ between two baseline builds
- SELinux commit_num and extra_varrun: identical
- bootc container lint: baseline 12 passed, 2 warnings (`nonempty-run-tmp: /run/ci-dnf`, var-tmpfiles); v2.1 13 passed, 1 warning (var-tmpfiles, pre-existing)
- rechunked layers: 65 vs 65; positions 0, 8, 38 and 63 differ, the same as between two baseline builds
- Published blobs on GHCR: production `nixbootc:latest` → shadow v2.1 push: 61 of 65 blobs byte-identical; new blobs only at [0, 8, 38, 63], 165.6 MiB. That is the same set as production → shadow baseline, and baseline → baseline. Media type is still tar+gzip.
- Artifacts: GRUB fonts, initramfs.img and greetd_kmscon.pp have the same sha256 in production and in v2.1. tuigreet matches the shadow baseline but not production: it is rebuilt weekly and is not bit-reproducible across toolchain weeks, which was already true in v2.

Prototype verification:

- v2.1-selinux (run 50403192307): rpm, caps, ids, accounts identical. The SELinux store differs. commit_num is 12849 instead of 13617. extra_varrun gains `(filecon "/run/greetd.run" file (system_u object_r xdm_var_run_t …))`, and file_contexts and file_contexts.bin change to match. Production's file_contexts already has `/run/greetd\.run` with the same type, so `/run/greetd.run` gets the same label (matchpathcon, probe run 50412348970). The new entry's dot is unescaped, though, so it also matches names like `/run/greetdXrun`: `xdm_var_run_t` instead of `var_run_t`. That is a small but real labelling difference. The difference exists because production's extra_varrun is computed from an intermediate policy: the scriptlet's `rm` of `/var/lib/selinux/...` is a no-op when the store lives in /etc/selinux. Saves 8-10s in 10-packages.sh (45 → 34-39s on a Xeon 6975P).
- v2.1-churn: two consecutive pushes change 3 layers / 25 MiB ([0, 8, 38]) instead of 4 / 166 MiB. Push takes 5-10s less, and clients download 140 MiB less per update. The fontconfig file set is the same (the build checks this), and the cache contents become deterministic. `countme` (dnf's weekly counter) is dropped from the image, and dnf recreates it. Switching to it costs one extra download of layer 63, which already changes on every build today.

## Targets

- Warm median must not regress: met. 228 vs 265 pooled; better on every CPU model.
- Normal warm runs comfortably under 4 min including signing: met on the median (228s) and on fast and middle CPUs (197-237s). Not met on EPYC 7763 runners (271-282s).
- Stretch, worst warm ≤ 240s: **not met** by v2.1 (worst 282s). v2.1-full reaches a worst of 239s in the final sets but 260s pooled.

What is left above 240s on a slow runner is CPU time: build ~125-140s, rechunk ~72s, push ~20s, pull ~15-20s, setup and signing ~15s. That totals about 250s even with both prototypes. None of it can be removed without one of the following:
- changing what is published: package freshness (prebaked weekly layer), compression or layer layout (all published digests), or the policy store (needs approval);
- skipping work: caching dracut or the package step on input hashes would publish stale Fedora updates;
- choosing the runner, which the hardware assumption rules out.

## Rejected or not done

- One dnf transaction: shifts system UIDs (earlier experiment, reverted).
- `--noscripts` or skipping scriptlets: not done. The SELinux deferral replaces only `semodule` calls with a checked stand-in and fails the build on any unexpected call.
- buildah layer caching keyed on inputs: the build is one RUN whose real input includes the Fedora repos' state, so a hit would publish a stale image. Rejected as hiding work.
- Weekly prebaked package layer: freezes package versions for up to a week against today's daily updates. It changes what gets published and needs a second pipeline. Not done without approval.
- dracut output cache: its inputs are the whole tree. Rejected.
- zstd, compression level, OCI-directory push, `--max-layers`, `--previous-build`: they change published digests or layout. Rejected.
- Greeter stages in parallel (`--jobs 3`): they race on the shared dnf cache. Serial costs ~0-5s, and only on a cold greeter build.
- `buildah --squash`: 20s against 3s.
- cargo cache: the greeter rebuilds weekly, so it would rarely pay off.
- Starting the pull before checkout (~3s): needs the base name without the Containerfile. Not done.
- Running "Check the image" during rechunk: ~1s. Not worth the complexity.

## Defects found in production (all fixed on v2.1)

1. Every image since v2 contains an empty `/run/ci-dnf`. bootc lint warns `nonempty-run-tmp`. The CI guard could not see it: `podman run` mounts a tmpfs on /run, and `! cmd` is exempt from `set -e`.
2. The negated checks in "Check the image" could never fail.
3. A cold greeter build can fail with "primary data not present": parallel stages race on one dnf cache.
4. `build-grub-fonts.sh` can exit 141 (SIGPIPE under pipefail) on any greeter rebuild. This has been in production since 0637940.

## Production port plan (not done; needs your go-ahead)

1. Create branch `ci-v2.1` from production main and cherry-pick 492f1af..1a71dbe, without 0cfb915. In the sign step, set `COSIGN_PRIVATE_KEY: ${{ secrets.SIGNING_SECRET }}`.
2. Approval needed: removing `/run/ci-dnf` from published images. It only touches the layers that change on every build anyway (shown above).
3. Optional, each needs separate approval: v2.1-churn (one-time extra download of layer 63, then 140 MiB less per update), v2.1-selinux (SELinux store bytes change; one extra over-broad filecon).
4. Open a PR and merge. The first run after the merge has a cold greeter (the fonts script changed its key), and a cold RPM cache if the week rolled over.
