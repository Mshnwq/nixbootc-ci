#!/usr/bin/env bash
# Convert JetBrains Mono, the font the dotfiles use, into GRUB's .pf2 bitmap
# fonts for the GRUB theme (grub-theme in /usr/libexec/mshnwq-os).
#
# grub2-tools-extra (grub2-mkfont, freetype) and the font package live only in
# this throwaway stage. The final image gets the .pf2 files, a names.txt with
# the name GRUB knows each one by, and the font's licence.
set -euo pipefail

dnf5 install -y \
  --setopt=install_weak_deps=False \
  --setopt=tsflags=nodocs \
  grub2-tools-extra jetbrains-mono-fonts

src=/usr/share/fonts/jetbrains-mono-fonts
out=/out
mkdir -p "$out"

# ASCII, Latin-1, arrows and box drawing: what a boot menu shows. Fewer glyphs
# make smaller files for GRUB to read from /boot.
range=0x20-0x7E,0xA0-0xFF,0x2190-0x21FF,0x2500-0x257F

# file  source  size
fonts=(
  "regular-16 JetBrainsMono-Regular.otf 16"
  "regular-24 JetBrainsMono-Regular.otf 24"
  "bold-32 JetBrainsMono-Bold.otf 32"
)

: > "$out/names.txt"
for f in "${fonts[@]}"; do
  read -r name file size <<<"$f"
  grub2-mkfont -s "$size" -r "$range" -o "$out/$name.pf2" "$src/$file" 2>/dev/null
  # A .pf2 starts with FILE (4 bytes) PFF2 and then the NAME section: the
  # name GRUB's theme.txt has to use. grub2-mkfont picks the style word itself.
  [[ "$(head -c 16 "$out/$name.pf2" | tail -c 8)" == "PFF2NAME" ]] || {
    echo "build-grub-fonts.sh: $name.pf2 does not start with a NAME section" >&2
    exit 1
  }
  len=$(od -An -tu1 -j16 -N4 "$out/$name.pf2" | awk '{ print $1*16777216 + $2*65536 + $3*256 + $4 }')
  # Bytes 21..20+len. Not `tail -c +21 | head -c len`: head exits as soon as
  # it has len bytes, tail then dies of SIGPIPE if it is still writing, and
  # under pipefail that is exit 141 (seen in shadow run 50402681224).
  font_name=$(head -c "$(( 20 + len ))" "$out/$name.pf2" | tail -c "$len" | tr -d '\0')
  [[ "$font_name" =~ ^[A-Za-z0-9\ ]+\ $size$ ]] || {
    echo "build-grub-fonts.sh: unexpected font name '$font_name' in $name.pf2" >&2
    exit 1
  }
  printf '%s\t%s\n' "$name" "$font_name" >> "$out/names.txt"
done

cp /usr/share/licenses/jetbrains-mono-fonts/OFL.txt "$out/OFL.txt"
cat "$out/names.txt"
