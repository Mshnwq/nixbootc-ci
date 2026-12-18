# HISTORY. This image was built on ublue's bazzite until the fedora-bootc
# experiment won and became main; that lineage is archived on the `bazzite`
# branch. Three steps got here, and the sizes are why:
#
#   bazzite-nvidia      5.71 GB   the original base
#   base-main           3.10 GB   ublue's smallest base with ujust ("minimal-image")
#   + greetd/tuigreet             a terminal greeter instead of SDDM, ~5 MB net --
#                                 the point was a terminal login, not size
#   fedora-bootc        1.07 GB   upstream Fedora, no ublue layer at all
#
# This file now builds the last of those. Dropping the ublue base -- 1.069 GB against base-main's 3.107 GB. ublue's extra ~2 GB is
# mostly firmware for hardware we do not own (620 MB across 17 packages in F45:
# qcom 175.8, nvidia 105.9, Marvell switch ASICs 74.7 ...) plus RPMFusion
# codecs and container tooling. The registry is an ARG now because this base
# does not live under ghcr.io/ublue-os.
#
# WHAT THIS GIVES UP: the ujust framework (re-added in 25-ujust.sh) and
# whatever else ublue layered on.
ARG SOURCE_REGISTRY=quay.io/fedora
ARG SOURCE_IMAGE=fedora-bootc
ARG SOURCE_SUFFIX=
ARG SOURCE_TAG=45

# Where the final stage takes the compiled tuigreet and SELinux module from.
# The default is the `artifacts-build` stage below, so a plain build compiles
# them. CI passes an image it built from that same stage earlier (see "Greeter
# artifacts" in .github/workflows/build.yml); the two compile stages are then
# unused and buildah skips them.
ARG ARTIFACTS=artifacts-build

# Allow build scripts and the static config tree to be referenced without
# being copied into the final image
FROM scratch AS ctx
COPY build_files /build_files
COPY system_files /system_files

# Patched tuigreet 0.11.2 (matrix + wallpaper, Fedora only has 0.9.1).
# Built in a throwaway stage so cargo/rust/gcc never enter the final image.
# --mount=type=cache keeps the crate downloads across rebuilds.
# Not under /root: that is a symlink to /var/roothome, which is missing here, and
# the crun on GitHub's runners fails to create a mount point through it.
FROM ${SOURCE_REGISTRY}/${SOURCE_IMAGE}${SOURCE_SUFFIX}:${SOURCE_TAG} AS tuigreet-build
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/tmp/cargo \
    /ctx/build_files/build-tuigreet.sh

# Compile the small SELinux add-on for greetd -> kmscon -> tuigreet.
# checkpolicy/policycoreutils stay out of the final image; only the .pp is
# copied in, then loaded into the image store by 20-system-files.sh.
FROM ${SOURCE_REGISTRY}/${SOURCE_IMAGE}${SOURCE_SUFFIX}:${SOURCE_TAG} AS selinux-build
RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    /ctx/build_files/build-selinux.sh

# Only the outputs of the two stages above.
FROM scratch AS artifacts-build
COPY --from=tuigreet-build /out /tuigreet
COPY --from=selinux-build /out /selinux


# Base Image
FROM ${SOURCE_REGISTRY}/${SOURCE_IMAGE}${SOURCE_SUFFIX}:${SOURCE_TAG}

# Built artifacts copied in before build.sh; 20-system-files.sh checks the
# tuigreet binary and loads the SELinux module.
# Copied straight from ${ARTIFACTS} rather than through an alias stage
# (`FROM ${ARTIFACTS} AS artifacts`): buildah 1.33 removes stage images during
# cleanup, and an alias of a loaded image failed one CI build that way with
# "identifier is not an image" after the image was already tagged.
ARG ARTIFACTS
COPY --from=${ARTIFACTS} /tuigreet/tuigreet /usr/bin/tuigreet
COPY --from=${ARTIFACTS} /tuigreet/LICENSE /usr/share/licenses/tuigreet/LICENSE
COPY --from=${ARTIFACTS} /selinux/greetd_kmscon.pp /usr/share/selinux/targeted/greetd_kmscon.pp

RUN --mount=type=bind,from=ctx,source=/,target=/ctx \
    --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    --mount=type=tmpfs,dst=/tmp \
    /ctx/build_files/build.sh && \
    ostree container commit
    
# Verify final image and contents are correct.
RUN bootc container lint
