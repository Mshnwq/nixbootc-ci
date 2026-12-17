#!/usr/bin/env bash
# Things bazzite provided for free that a bare ublue base does not ship.
#
# This stage exists only on the minimal-image branch. base-main has no desktop
# at all -- no GL drivers, no portals, no Xwayland, no fonts -- so an SDDM +
# Hyprland session would come up broken without these. Everything here is a
# dependency of the session actually working, not a preference.
set -xeuo pipefail

# tsflags=nodocs drops %doc, man and info pages: measured 63.4 MB installed
# (~29 MB compressed) across this package set, with no functional loss.
# %license files are NOT affected -- modern RPM keeps them under nodocs,
# which matters because this image is published publicly.
#
# dnf_install only collects names; the one transaction at the end of this file
# installs them. A transaction per call cost ~70s of repeated solving, scriptlets
# and triggers for the same package set.
packages=()
dnf_install() { packages+=("$@"); }

# GL. NixGL wraps the *system* driver, so Hyprland-from-Nix needs mesa present
# on the host image even though Hyprland itself comes from Nix.
#
# mesa-vulkan-drivers (187.8 MB installed, the largest single package this
# image pulled) is deliberately NOT installed: aquamarine renders with OpenGL
# ES, and Bazzite's gaming stack -- the usual Vulkan consumer -- went with the
# base swap. Add it back if something in the Nix closure turns out to need it.
dnf_install mesa-dri-drivers

# X11 apps under a Wayland compositor.
dnf_install xorg-x11-server-Xwayland

# Portal frontend only. The GTK backend is gone: Hyprland from Nix brings
# xdg-desktop-portal-hyprland, and with pavucontrol/blueman archived nothing
# else pulls GTK, so the backend stopped being effectively free.
#
# KNOWN TRADE-OFF: xdg-desktop-portal-hyprland implements ScreenCast,
# Screenshot and GlobalShortcuts but NOT FileChooser. File dialogs therefore
# depend on a portal backend coming from Nix/home-manager. If file pickers
# break in Flatpak apps, this is why -- either add a backend on the Nix side
# or restore xdg-desktop-portal-gtk here.
dnf_install xdg-desktop-portal

# Audio. Bazzite ships a full pipewire stack; base-main does not.
dnf_install pipewire-pulseaudio wireplumber

# Authentication agent backend for lxpolkit.
dnf_install polkit

# One base font, so GUI applications have something to fall back on rather
# than rendering boxes. liberation-sans-fonts is 1.7 MB and covers Latin,
# Greek, Cyrillic and Hebrew -- a better single font than cantarell (0.5 MB,
# narrow UI face) and far smaller than what was here before.
#
# TODO: archived -- google-noto-sans-fonts (45.2 MB) and dejavu-sans-fonts
# (5.8 MB). Noto was the single largest font by a wide margin. Restore Noto if
# you need CJK, Arabic or other wide script coverage that Liberation lacks.
#
# NOTE: no MONOSPACE font ships here any more. Terminal emulators need one,
# but a Hyprland setup declares its own (typically a Nerd Font) through
# home-manager, so it should come from Nix. If terminals render boxes, that
# is why -- add liberation-mono-fonts (1.2 MB) or declare it on the Nix side.
dnf_install liberation-sans-fonts
#dnf_install google-noto-sans-fonts dejavu-sans-fonts

dnf5 install -y \
  --setopt=install_weak_deps=False \
  --setopt=tsflags=nodocs \
  "${packages[@]}"
