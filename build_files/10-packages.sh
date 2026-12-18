#!/usr/bin/env bash
# Every package layered on top of Bazzite.
set -xeuo pipefail

# tsflags=nodocs drops %doc, man and info pages: measured 63.4 MB installed
# (~29 MB compressed) across this package set, with no functional loss.
# %license files are NOT affected -- modern RPM keeps them under nodocs,
# which matters because this image is published publicly.
dnf_install() {
  dnf5 install -y \
    --setopt=install_weak_deps=False \
    --setopt=tsflags=nodocs \
    "$@"
}

# One policy rebuild for all the *-selinux packages below; see semodule-defer.sh.
# shellcheck source=build_files/semodule-defer.sh
source "$(dirname "$(readlink -f "$0")")/semodule-defer.sh"
semodule_defer_start
trap 'mv -f /tmp/semodule-defer/semodule.real /usr/sbin/semodule 2>/dev/null || true' EXIT

# NOTE: no third-party repos are enabled here, on purpose.
#
# This image used to pull `cliphist` from the solopasha/hyprland COPR, because
# Fedora didn't package it. Two things changed: that COPR now builds for
# fedora-rawhide only (it dropped every stable chroot, so the .repo URL 404s
# and broke the build), and Fedora 44 ships cliphist itself. So it's just a
# normal package below now. This does mean the build needs an F44-or-newer
# base -- which `bazzite:stable` already is.
#
# If you ever do need a COPR here, enable it for the build and disable the
# .repo file afterwards, so derived images don't inherit an enabled
# third-party repo that can shadow Fedora packages.

# Other Utils (WM)
#
# TODO: pavucontrol and blueman are archived below. They were the reason the
# GTK stack was in this image, and together they were ~62 MB installed.
# Replace with Flatpak/Nix equivalents, or a CLI (pactl/bluetoothctl), or
# uncomment to restore.
#
# CORRECTION, and the reason this comment is not just deleted: it used to say
# xdg-desktop-portal-gtk went with them. It did, and then it came back -- it is
# installed further down in this file, because a Flatpak FileChooser has nothing
# to talk to without a portal backend and 143 KiB is cheaper than a broken file
# dialog. The claim survived here long enough to be read as current.
#
# It also used to say "audio and Bluetooth still WORK". Audio did. Bluetooth did
# not: bluez shipped and the hardware was fine, but bluetooth.service had never
# been enabled, so the controller sat idle on every boot and no journal entry
# existed to contradict the claim. It works when started; the image leaves it
# off by choice (30-services.sh). Control is rofi-bluetooth from Nix.
# TODO: archived -- fontawesome-6-{brands,free}-fonts and powerline-fonts.
# These are icon/glyph fonts for status bars and shell prompts (waybar,
# starship and the like), which are configured on the Nix side anyway, so the
# Nix closure should provide them. Uncomment if icons render as boxes.
# MOVED TO NIX: brightnessctl, cliphist, ydotool. Each was audited before
# it moved; the short version:
#
#   cliphist (2.4 MiB)       ships one binary, /usr/bin/cliphist. No unit, no
#                            udev rule, no privileges. Nothing justified it
#                            being in the image.
#   brightnessctl (0.03 MiB) needs no privileges either, which is not obvious:
#                            it is NOT setuid, /sys/class/backlight/*/brightness
#                            is root:root 0644, and the user is not in `video`.
#                            It works by asking logind over D-Bus --
#                            SetBrightness on a seat-tagged device, per
#                            71-seat.rules. nixpkgs builds it against systemd
#                            too (buildInputs = ["systemd"]), so the Nix build
#                            keeps working for the same reason.
#   ydotool (0.08 MiB)       the one that needed something back: its daemon
#                            writes /dev/uinput. See
#                            system_files/usr/lib/udev/rules.d/60-uinput.rules.
#                            Moving it replaced a `sudo --background ydotoold`
#                            with a supervised user unit.
#
# chrony CANNOT move: it is a system daemon, enabled and active, that sets the
# clock (CAP_SYS_TIME) before anyone logs in. home-manager manages user units
# only. Same category as libvirtd.
#
# wl-clipboard stays: cliphist shells out to wl-copy/wl-paste, and the Nix
# cliphist finds whatever is on PATH. Moving one without the other is the kind
# of split that works on this machine and breaks on a fresh install.
dnf_install \
  glibc-langpack-en \
  wl-clipboard \
  chrony \
  stow \
  zsh
#  pavucontrol \
#  blueman \
#  fontawesome-6-brands-fonts \
#  fontawesome-6-free-fonts \
#  powerline-fonts \

# For ALSA/Audio (needed for some stupid Nix packages)
dnf_install pipewire-alsa alsa-plugins-pulseaudio

# The pipewire DAEMON. Found live on real hardware: audio was completely dead
# while `pipewire-alsa`, `pipewire-libs`, `pipewire-pulseaudio` and
# `wireplumber` were all installed -- but `/usr/bin/pipewire` and
# pipewire.service/.socket come from the `pipewire` package itself, which
# nothing above requires. `pipewire-pulse.socket` then fails at login.
#
# The kernel side was never the problem: card 0 (HDA Intel PCH, ALC269) comes
# up on the legacy snd_hda_intel path, so the missing alsa-sof-firmware this
# image was suspected over is irrelevant on this machine. 200 KiB.
dnf_install pipewire

# pactl, from pulseaudio-utils. pipewire-pulseaudio provides the pulse
# SERVER; the client tools are a separate package, and nothing requires it.
# The dotfiles' volume keys go through
# config/waybar/scripts/volume-control.sh, which is built entirely on
# `pactl get-sink-volume` / `set-sink-volume` / `get-sink-mute`, so
# XF86AudioRaiseVolume and friends silently did nothing even once audio
# itself worked. 254 KiB. (/usr/sbin is a symlink to bin here, so it lands
# on PATH.)
dnf_install pulseaudio-utils

# Bluetooth. `bluez` was absent entirely, so there was no stack at all --
# despite iwlbluetooth-firmware shipping and a local /etc/bluetooth/main.conf
# surviving the rebase. 2 MiB.
dnf_install bluez

# Flatpak file dialogs. Without a portal backend a Flatpak's FileChooser has
# nothing to talk to; xdg-desktop-portal is present but backendless. This was
# on the pre-deploy checklist and is 143 KiB. GTK rather than Qt because the
# Qt backend would drag in a Qt runtime this image deliberately dropped.
dnf_install xdg-desktop-portal-gtk

# Battery and power state for the bar. 476 KiB on a laptop. upower is what
# waybar and friends query; nothing else here provides it.
dnf_install upower

# Other Utils (System)
#
# The Qt/KDE applications that used to live here are gone -- qt5ct, kvantum,
# kvantum-data, kvantum-qt5, kde-partitionmanager, keepassxc and gwenview.
# Measured: 560 MB installed across 178 packages, ~252 MB of the compressed
# layer. They are installed as Flatpaks or from Nix instead, which keeps them
# out of /usr and out of every image upgrade.
#
# lxpolkit stays: it is GTK, not Qt, and it is the authentication agent the
# session actually uses -- 15-desktop-base.sh installs polkit for it.
# filezilla has been removed and is managed as a Flatpak/Nix package like the
# Qt apps above.
dnf_install lxpolkit

# General networking utility (nc). Kept: it was only ever grouped with the
# virtualization block below, and costs almost nothing on its own.
dnf_install nmap-ncat

# For Virtualization
#
# TODO: archived. 417 MB installed / ~188 MB compressed / 207 packages -- the
# largest single item left in this image by a wide margin.
#
# It is all-or-nothing: qemu-kvm is the mass, and measured on its own it saves
# 0 MB because whichever other virt package remains drags qemu back in.
# Removing just the daemon saves 21 MB, just the clients 24 MB, guestfs 84 MB.
# Only removing the lot gets the 417 MB.
#
# MOVING THIS TO NIX IS VIABLE for qemu and the client tools: /dev/kvm is
# mode 0666 via a udev rule systemd ships in the base
#   KERNEL=="kvm", GROUP="kvm", MODE="0666"
# so a user-level qemu from Nix gets KVM with no group membership and nothing
# installed here. OVMF firmware would come from Nix too; the base has none.
#
# WHAT CANNOT move to Nix: libvirtd as a SYSTEM daemon. Determinate Nix on a
# bootc host cannot install systemd system units -- home-manager manages user
# units only -- so qemu:///system is unavailable and you would be limited to
# qemu:///session, losing bridged networking and system storage pools.
#
# IMPACT WHILE ARCHIVED: this removes virtualization from the IMAGE, i.e. you
# cannot run VMs from inside the booted system. It has NO effect on building
# or booting this image from a host that has libvirt -- tools/build-vm.sh,
# including `--run`, uses the HOST's virt-install and works unchanged.
#dnf_install \
#  libvirt-daemon-config-network \
#  libvirt-daemon-kvm \
#  python3-libguestfs \
#  guestfs-tools \
#  virt-install \
#  virt-viewer \
#  qemu-kvm \
#  virt-top

# Waydroid: Android apps in an LXC container on this kernel. 24 packages,
# 13 MiB installed, 5 MiB to download -- waydroid and waydroid-selinux
# (1.6.3-2.fc45), lxc/lxc-libs/lxc-templates/lxcfs, dnsmasq for the container
# bridge, libgbinder/libglibutil/python3-gbinder for the binder IPC bindings,
# python3-dbus/python3-gobject/python3-cairo for the session service, and
# rsync/wget2/unbound-libs/gnutls-dane/hiredis/xxhash-libs/dns-root-data
# pulled in transitively. Measured with `dnf install --assumeno waydroid`.
#
# WHY THIS IS IN THE IMAGE, against the rule the rest of this repo follows:
# `waydroid container start` has to be root. It brings up a privileged LXC
# container, mounts binderfs, loop-mounts the Android system and vendor
# images, and builds the waydroid0 bridge with dnsmasq and NAT. There is no
# per-user mode -- no equivalent of qemu:///session -- so the daemon is a
# system service by construction.
#
# That is the same wall libvirtd hit in the archived block above: Determinate
# Nix on a bootc host cannot install systemd SYSTEM units, and home-manager
# manages user units only. The Nix-only route would mean hand-written root
# units in /etc and no waydroid-selinux policy -- and SELinux here is
# Enforcing, so the policy is not optional.
#
# The kernel side needs nothing at all. Fedora 45 ships the Rust binder
# driver built in (CONFIG_ANDROID_BINDER_IPC_RUST=y, devices
# "binder,hwbinder,vndbinder"), and `grep binder /proc/filesystems` shows
# `nodev binder` on 7.3.8-300.fc45. No DKMS, no kernel argument, no module to
# load. The RPM also ships dev-binderfs.mount, which its service Wants=.
#
# The service ships DISABLED (30-services.sh) and is started on demand by
# D-Bus activation, not by hand. `ujust setup-waydroid init` does the
# one-time image download.
#
# KNOWN BUG, worth knowing before you rely on it: the Rust binder driver has
# an ENOSPC defect -- waydroid/waydroid#2422, still open -- where transfers
# over roughly 1 MB fail and take the container down. Reported against Arch
# kernels so far, not confirmed here.
dnf_install waydroid

# For the greeter. greetd replaces SDDM on this variant; the terminal greeter
# is patched tuigreet 0.11.2 built in the Containerfile's tuigreet-build stage
# (Fedora ships apognu/tuigreet 0.9.1, which has no matrix/wallpaper support).
# So the Fedora `tuigreet` RPM is deliberately NOT installed here. tuigreet
# reads /usr/share/wayland-sessions, so the "Hyprland (NixGL)" entry this image
# ships stays selectable exactly as before.
# util-linux is explicit because the wrapper starts tuigreet as greetd with
# /usr/bin/setpriv; it is already in fedora-bootc, but without it there is no
# themed greeter and the plain one runs as root.
dnf_install greetd util-linux

# en_US.UTF-8. fedora-bootc ships glibc-minimal-langpack, which provides only
# C, C.utf8 and POSIX and no locale archive at all -- so every shell prints
#   sh: warning: setlocale: LC_ALL: cannot change locale (en_US.UTF-8)
# because the dotfiles set LANG/LC_ALL to en_US.UTF-8 and ssh forwards LC_*
# from the client. 5.7 MiB for working locales. Note this is unrelated to
# 45-slim.sh, which only strips message catalogs under /usr/share/locale and
# deliberately keeps en, en_*, C and POSIX.
dnf_install glibc-langpack-en

# A monospace font the dotfiles actually ask for. The base already provides
# one -- adwaita-mono-fonts, which `fc-match monospace` resolves to -- so this
# is not about having *a* mono font. Every terminal, bar and launcher config
# in the dotfiles names "JetBrainsMono", and before `install-home-manager`
# runs there is no Nix profile to supply it. 2.3 MiB.
dnf_install jetbrains-mono-fonts

# Emoji. There was no emoji font of any kind, so `fc-match emoji` fell back
# to Noto Sans -- a text face with no emoji coverage -- and every TUI that
# draws one got tofu. Nerd Font *icons* were fine throughout (those come
# from the Nix profile and resolve to JetBrainsMonoNLNerdFont); it is only
# the emoji range that had nothing behind it.
#
# Bazzite shipped this as part of its desktop set, which is why it only
# showed up after the rebase. Colour rather than monochrome, 2 MiB vs
# 544 KiB, because a monochrome fallback still looks broken next to the
# coloured glyphs these tools expect.
dnf_install google-noto-color-emoji-fonts

# No Qt runtime is installed any more. It existed only for the Qt/KDE apps
# removed above; with those gone, qt6-qtdeclarative/qtwayland/qtsvg have
# nothing to serve. Qt apps from Flatpak or Nix bring their own Qt.
#
# If a Qt application is ever added back to the image, qt6-qtwayland must be
# listed explicitly alongside it: nothing *links* it -- it is a runtime
# platform plugin loaded by name -- and this build runs with
# install_weak_deps=False, so omitting it silently forces Xwayland.

# Thermal safety net under cpu-power.service, the CPU power policy.
dnf_install thermald

# Replace iwd with wpa_supplicant (enabled in 30-services.sh)
dnf_install wpa_supplicant

# Tailscale. 50.5 MiB installed for two binaries -- the second largest single
# install in this file, behind iwlwifi-mvm-firmware's 62.7 MiB.
#
# WHY THE IMAGE AND NOT NIX: tailscaled is a system daemon. It needs
# CAP_NET_ADMIN to bring up the tailscale0 TUN device, it owns
# /run/tailscale/tailscaled.sock for the whole machine, and the node identity
# lives in /var/lib/tailscale so the machine stays logged in across image
# upgrades. Same wall chrony and libvirtd hit above: Determinate Nix on a bootc
# host cannot install system units, and home-manager manages user units only.
#
# This does NOT break the no-third-party-repos rule at the top of this file.
# Fedora packages it -- tailscale-1.102.5-1.fc45, from fedora proper, not from
# pkgs.tailscale.com.
#
# Nothing else is needed from this repo. The packaged unit declares
# StateDirectory/CacheDirectory/RuntimeDirectory, so /var/lib/tailscale,
# /var/cache/tailscale and /run/tailscale are created on start; its
# `(iptables or nftables)` dependency is already satisfied by the base's
# iptables-nft; and it already orders itself After=wpa_supplicant.service,
# which matters on THIS image specifically, because the line right above
# chose wpa_supplicant over iwd. See the Fedora bug linked in the unit.
#
# Enabled in 30-services.sh. One step per machine that no image can do for
# you, because it needs an auth key:
#
#   sudo tailscale up
#
# KTailctl is the GUI and is not in the image. It is a (currently commented
# out) entry in the dotfiles' programs/flatpak.nix `flatpak.apps`.
dnf_install tailscale

# --- things the ublue base used to provide -------------------------------
#
# fedora-bootc is upstream Fedora's minimal bootable base: no ublue tooling,
# no RPMFusion, and only half of F45's firmware set. Re-add what this image
# actually depends on.

# ujust is reimplemented in system_files/usr/bin/ujust on top of plain `just`;
# 25-ujust.sh aggregates the recipes.
#
# flatpak is kept although no recipe drives it any more (install-custom-flatpaks
# and its lists are gone -- see the NOTE in 60-custom.just). It has to come from
# the image rather than from Nix: the dotfiles module that replaced the recipe,
# programs/flatpak.nix, resolves the binary with
# `PATH="$PATH:/usr/bin" command -v flatpak`, and its --system installs under
# /var/lib/flatpak are only runnable by the runtime that made them.
dnf_install just flatpak

# git-core, not git: the `install-dotfiles` recipe runs `git clone`, and
# fedora-bootc ships no git at all (ublue's bases did).
# git-core provides the binary for 29 MB / 1 package; full `git` costs 49 MB
# and 7 packages for porcelain nothing here uses.
dnf_install git-core

# CRITICAL: fedora-bootc ships ~309 MB of firmware against F45's full 620 MB,
# and iwlwifi-mvm-firmware is among the omissions. This machine's wireless is
# an Intel CNVi [8086:02f0] on the iwlwifi driver, so without this the laptop
# boots with NO WIFI -- and on a bootc system there is no network left to fix
# it from. 65.7 MB against a ~2 GB base saving.
#
# Also absent upstream and NOT re-added here: qcom-firmware (175.8 MB),
# mrvlprestera-firmware (74.7 MB), qed-firmware -- none match this hardware.
# Check `lspci -nn` before deploying this image to a different machine.
dnf_install iwlwifi-mvm-firmware

# The other two thirds of working wifi, found the hard way: the image booted on
# real hardware with the iwlwifi driver loaded, the AX201 detected and
# QuZ-a0-hr-b0-77.ucode loaded -- and still no wifi at all.
#
#   NetworkManager-wifi  ships libnm-device-plugin-wifi.so. Without it
#                        NetworkManager cannot manage a wifi device AT ALL.
#                        The interface appears and is simply ignored.
#   wireless-regdb       ships /usr/lib/firmware/regulatory.db. Without it
#                        cfg80211 has no regulatory domain, so the card may
#                        not transmit on any channel.
#
# Neither is pulled in transitively here, and that is the trap: in Fedora
# NetworkManager-wifi is a *Recommends of gnome-control-center*, and
# wireless-regdb a Recommends of iwd. Bazzite got both through its desktop
# stack; an image with no control center and no iwd gets neither, and plain
# `NetworkManager` installs happily without the wifi plugin.
#
# 279 KiB for the pair. Same class of bug as the qt6-qtwayland note above: a
# runtime plugin loaded by name, which nothing links, so its absence is
# silent until the feature is used.
dnf_install NetworkManager-wifi wireless-regdb

# NOTE: no fingerprint login, deliberately. fprintd and fprintd-pam were in the
# image from 04041ea to 0637940 for the laptop's ELAN 04f3:0c03, which is a
# swipe sensor. libfprint's `elan` driver failed most scans on it with
# "Calibration failed!" or "protocol error with the device" (fprintd's journal,
# 2026-12-18), so the greeter took several attempts before it fell back to the
# password. The driver calibrates at the start of every scan, there is nothing
# to tune, and re-enrolling does not help. Removed rather than kept half-working.
# A machine that ran `authselect enable-feature with-fingerprint` should run
# `sudo authselect disable-feature with-fingerprint`, or every sudo logs
# "unable to dlopen pam_fprintd.so".

# Boot splash. plymouth's bgrt theme redraws the vendor logo the firmware left
# in the ACPI BGRT table, and puts spinner/watermark.png under it. That PNG is
# ours: system_files/usr/share/plymouth/themes/spinner/watermark.png. Bazzite
# does the same thing. 50-initramfs.sh puts it all in the initramfs.
dnf_install plymouth plymouth-system-theme

semodule_defer_finish
trap - EXIT
