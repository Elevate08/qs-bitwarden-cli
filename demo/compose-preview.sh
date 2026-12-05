#!/usr/bin/env bash
# Compose preview.png from the captured screenshots.
#
# preview.png is the image the README opens with and the one the Omarchy
# plugin marketplace shows, so it has to read at thumbnail size: a big title,
# one line of tagline, a pill badge, and a few panels -- a hero vault list and
# the screens that say what the release added -- each with rounded corners, a
# soft accent glow and a short caption. Run demo/capture.sh first, then this.
#
#   ./demo/compose-preview.sh [screenshot-dir] [output]
#
# Everything it reads is fixture data by construction -- capture.sh only ever
# runs against demo/bin/bw and demo/fixtures.json -- so nothing here can put a
# real vault into a published image.
#
# Wording can be tried without editing the file:
#   QSBW_BADGE='Omarchy 4.6 Supported' QSBW_VERSION='v2.0' ./demo/compose-preview.sh
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHOTS="${1:-$REPO/docs/screenshots}"
OUT="${2:-$REPO/preview.png}"

command -v magick >/dev/null || { echo "missing required tool: magick" >&2; exit 1; }

# The palette of the previews before this one: near-black ground, amber accent.
BG='#060400'
ACCENT='#F2A502'
INK='#F6EFE3'      # title
MUTED='#B9AE9C'    # tagline
CAPTION='#E9B43C'  # panel captions: the accent, a touch lighter on black
GLOW_A='#2B1D03'   # the ground's amber glows, top left and bottom right
GLOW_B='#1A1202'

TITLE="${QSBW_TITLE:-Bitwarden Vault Plugin}"
TAGLINE="${QSBW_TAGLINE:-Your vault, SSH keys and CLI secrets, one keystroke away.}"
BADGE="${QSBW_BADGE:-Omarchy 4.6 Supported}"
VERSION="${QSBW_VERSION:-v2.0}"

# ImageMagick's names for the faces (`magick -list font`), not fontconfig's.
FONT_TITLE="${QSBW_FONT_TITLE:-Adwaita-Sans-ExtraBold}"
FONT_TEXT="${QSBW_FONT_TEXT:-Adwaita-Sans-Medium}"
FONT_LABEL="${QSBW_FONT_LABEL:-Adwaita-Sans-Bold}"

W=1920            # page width; the height follows from the panels
MARGIN=84         # page edge to content
GUTTER=44         # between columns and between stacked panels
RADIUS=22         # panel corners
GLOW=70           # room around each panel for its glow and shadow
HERO_W=760        # the vault list
CAP_H=46          # caption line above each panel

# The one screenshot: the vault list with an item open beside it.
HERO_SHOT="${QSBW_HERO:-01-vault-list}"
HERO_CAP="Your vault, with website icons"
FEAT_GAP=96       # hero to feature list
FEAT_X=$((MARGIN + HERO_W + FEAT_GAP))
FEAT_W=$((W - MARGIN - FEAT_X))

# title|description|new, top to bottom: what 2.0 added first, then the basics.
FEATURES=(
  "Secrets for the terminal|Vault values in a command's environment, after you approve.|new"
  "Unlock on request|A locked vault asks to be unlocked first, even over SSH.|new"
  "Quick Access|A centered launcher with search filters, from anywhere.|new"
  "Watchtower|Finds reused and weak passwords and guides the change.|new"
  "Side-by-side items|The list and an item together, with website icons.|new"
  "Send and Large Type|Share any item, or spell a password out on screen.|new"
  "SSH agent|Your vault's SSH keys, each signature approved.|"
  "Auto-type and 2FA|Types a login into any window, then its TOTP code.|"
)

for f in "$FONT_TITLE" "$FONT_TEXT" "$FONT_LABEL"; do
  grep -qx "  Font: $f" <<<"$(magick -list font)" || {
    echo "magick does not know the font '$f'; pick one from \`magick -list font\`." >&2
    exit 1
  }
done

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

# card <shot> <width> <out>
#
# The panel with rounded corners, a hairline accent stroke, a soft accent glow
# and a dark drop shadow, on a transparent canvas GLOW px larger on every side.
# The screenshot's own square accent border is shaved off first: left on, it
# is the old look under the new frame.
card() {
  local src="$1" w="$2" out="$3" h
  magick "$src" -shave 3x3 -resize "${w}x" +repage "$work/p.png"
  h="$(magick identify -format '%h' "$work/p.png")"
  magick -size "${w}x${h}" xc:none -fill white \
    -draw "roundrectangle 0,0 $((w - 1)),$((h - 1)) $RADIUS,$RADIUS" "$work/mask.png"
  magick "$work/p.png" "$work/mask.png" -alpha off -compose CopyOpacity -composite "$work/rounded.png"
  local cw=$((w + 2 * GLOW)) ch=$((h + 2 * GLOW))
  magick -size "${cw}x${ch}" xc:none \
    \( "$work/mask.png" -fill "$ACCENT" -colorize 100 -background none -gravity center \
       -extent "${cw}x${ch}" -channel A -evaluate multiply 0.30 +channel -blur 0x26 \) -composite \
    \( "$work/mask.png" -fill black -colorize 100 -background none -gravity center \
       -extent "${cw}x${ch}" -channel A -evaluate multiply 0.85 +channel -blur 0x14 \
       -geometry +0+12 \) -composite \
    "$work/rounded.png" -gravity center -geometry +0+0 -composite \
    -fill none -stroke "${ACCENT}73" -strokewidth 2 \
    -draw "roundrectangle $GLOW,$GLOW $((GLOW + w - 1)),$((GLOW + h - 1)) $RADIUS,$RADIUS" \
    "$out"
}

# caption <text> <out>: a small accent dot and the caption, on transparent.
caption() {
  magick -background none -fill "$CAPTION" -font "$FONT_LABEL" -pointsize 25 \
    -kerning 0.6 label:"$1" "$work/cap-text.png"
  local th; th="$(magick identify -format '%h' "$work/cap-text.png")"
  magick -size 22x"$th" xc:none -fill "$ACCENT" -draw "circle 7,$((th / 2)) 7,$((th / 2 - 6))" \
    "$work/cap-text.png" +append "$2"
}

# column <x> <width> <entries...>: lays a column out from the top of the panel
# area, appending "x y file" lines to $work/layout for the final composite.
column() {
  local x="$1" w="$2"; shift 2
  local y=0 e name cap n=0
  for e in "$@"; do
    name="${e%%:*}"; cap="${e#*:}"
    if [ ! -f "$SHOTS/$name.png" ]; then echo "  missing $name.png, leaving it out" >&2; continue; fi
    n=$((n + 1))
    caption "$cap" "$work/cap-$name.png"
    echo "$x $y $work/cap-$name.png caption" >> "$work/layout"
    y=$((y + CAP_H))
    card "$SHOTS/$name.png" "$w" "$work/card-$name.png"
    echo "$((x - GLOW)) $((y - GLOW)) $work/card-$name.png card" >> "$work/layout"
    y=$((y + $(magick identify -format '%h' "$work/card-$name.png") - 2 * GLOW + GUTTER))
  done
  echo $((y - GUTTER)) >> "$work/heights"
}

: > "$work/layout"; : > "$work/heights"
[ -f "$SHOTS/$HERO_SHOT.png" ] || { echo "missing $SHOTS/$HERO_SHOT.png; run demo/capture.sh" >&2; exit 1; }
column "$MARGIN" "$HERO_W" "$HERO_SHOT:$HERO_CAP"
HERO_H="$(cat "$work/heights")"

# feature <title> <description> <new> <out>: an accent dot, the title (with a
# small NEW chip for what 2.0 added) and a wrapped line of description.
feature() {
  magick -background none -fill "$INK" -font "$FONT_LABEL" -pointsize 36 label:"$1" -trim +repage "$work/ft.png"
  if [ "$3" = new ]; then
    magick -background none -fill "$ACCENT" -font "$FONT_LABEL" -pointsize 19 -kerning 1.5 \
      label:"NEW" -trim +repage "$work/chip-t.png"
    local cw ch; cw=$(( $(magick identify -format '%w' "$work/chip-t.png") + 22 ))
    ch=$(( $(magick identify -format '%h' "$work/chip-t.png") + 14 ))
    magick -size "${cw}x${ch}" xc:none -fill "${ACCENT}26" -stroke "${ACCENT}B0" -strokewidth 2 \
      -draw "roundrectangle 1,1 $((cw - 2)),$((ch - 2)) $((ch / 2)),$((ch / 2))" \
      "$work/chip-t.png" -gravity center -composite "$work/chip.png"
    magick "$work/ft.png" \( -size 16x1 xc:none \) "$work/chip.png" -background none -gravity center +append "$work/ft.png"
  fi
  magick -background none -fill "$MUTED" -font "$FONT_TEXT" -pointsize 27 -interline-spacing 4 \
    -size "$((FEAT_W - 44))x" caption:"$2" "$work/fd.png"
  magick "$work/ft.png" \( -size 1x10 xc:none \) "$work/fd.png" -background none -gravity west -append "$work/fb.png"
  local th; th="$(magick identify -format '%h' "$work/ft.png")"
  magick -size "44x$th" xc:none -fill "$ACCENT" -draw "circle 9,$((th / 2)) 9,$((th / 2 - 8))" \
    "$work/fdot.png"
  magick "$work/fdot.png" "$work/fb.png" -background none -gravity north +append "$4"
}
parts=(); i=0
for f in "${FEATURES[@]}"; do
  IFS='|' read -r ftitle fdesc fnew <<<"$f"
  feature "$ftitle" "$fdesc" "$fnew" "$work/feat-$i.png"
  [ "$i" -gt 0 ] && parts+=( \( -size 1x30 xc:none \) )
  parts+=("$work/feat-$i.png"); i=$((i + 1))
done
magick -background none "${parts[@]}" -gravity west -append "$work/features.png"
FEATS_H="$(magick identify -format '%h' "$work/features.png")"
# Centred on the screenshot (below its caption), or the screenshot on the list.
SHOT_TOP=$CAP_H
if [ "$FEATS_H" -gt $((HERO_H - SHOT_TOP)) ]; then
  echo "  warning: the feature list is taller than the screenshot" >&2
fi
FEAT_Y=$(( SHOT_TOP + ( (HERO_H - SHOT_TOP) - FEATS_H ) / 2 ))
[ "$FEAT_Y" -lt 0 ] && FEAT_Y=0
echo "$FEAT_X $FEAT_Y $work/features.png caption" >> "$work/layout"
PANELS_H=$(( HERO_H > FEAT_Y + FEATS_H ? HERO_H : FEAT_Y + FEATS_H ))

# --- the header -------------------------------------------------------------
magick -background none -fill "$INK" -font "$FONT_TITLE" -pointsize 96 -kerning -1.5 \
  label:"$TITLE" -trim +repage "$work/title.png"
magick -background none -fill "$MUTED" -font "$FONT_TEXT" -pointsize 36 \
  label:"$TAGLINE" -trim +repage "$work/tagline.png"

# pill <text> <filled|outline> <out>
pill() {
  local text="$1" style="$2" out="$3" fg bg stroke
  if [ "$style" = filled ]; then fg="$BG"; bg="$ACCENT"; stroke="$ACCENT"
  else fg="$ACCENT"; bg="${ACCENT}1F"; stroke="${ACCENT}B0"; fi
  magick -background none -fill "$fg" -font "$FONT_LABEL" -pointsize 34 -kerning 0.3 \
    label:"$text" -trim +repage "$work/pill-text.png"
  local tw th pw ph
  tw="$(magick identify -format '%w' "$work/pill-text.png")"
  th="$(magick identify -format '%h' "$work/pill-text.png")"
  local dot=0; [ "$style" = filled ] && dot=34
  pw=$((tw + 64 + dot)); ph=$((th + 34))
  magick -size "${pw}x${ph}" xc:none -fill "$bg" -stroke "$stroke" -strokewidth 3 \
    -draw "roundrectangle 1,1 $((pw - 2)),$((ph - 2)) $((ph / 2)),$((ph / 2))" \
    "$work/pill-bg.png"
  if [ "$style" = filled ]; then
    # A check mark in a dark disc: "supported", readable before the words are.
    local cx=$((32 + 12)) cy=$((ph / 2))
    magick "$work/pill-bg.png" -fill "$BG" -stroke none -draw "circle $cx,$cy $((cx + 15)),$cy" \
      -fill none -stroke "$ACCENT" -strokewidth 4 \
      -draw "polyline $((cx - 7)),$cy $((cx - 2)),$((cy + 6)) $((cx + 8)),$((cy - 6))" \
      "$work/pill-bg.png"
  fi
  magick "$work/pill-bg.png" "$work/pill-text.png" -geometry "+$((32 + dot))+17" -composite "$out"
}
pill "$BADGE" filled "$work/badge.png"
pill "$VERSION" outline "$work/version.png"

# Title and tagline on the left; version chip and badge stacked on the right.
TOP=78
TITLE_H="$(magick identify -format '%h' "$work/title.png")"
TAG_Y=$((TOP + TITLE_H + 30))
TAG_H="$(magick identify -format '%h' "$work/tagline.png")"
HEADER_BOTTOM=$((TAG_Y + TAG_H))
BADGE_W="$(magick identify -format '%w' "$work/badge.png")"
BADGE_H="$(magick identify -format '%h' "$work/badge.png")"
VER_W="$(magick identify -format '%w' "$work/version.png")"
# The badge's right edge lines up with the last column's; its top with the title's.
BADGE_X=$((W - MARGIN - BADGE_W))
BADGE_Y=$((TOP - 4))
VER_X=$((W - MARGIN - VER_W))
VER_Y=$((BADGE_Y + BADGE_H + 18))
TITLE_W="$(magick identify -format '%w' "$work/title.png")"
if [ $((MARGIN + TITLE_W + 40)) -gt "$BADGE_X" ]; then
  echo "  warning: the title runs into the badge; shorten one of them" >&2
fi

PANELS_Y=$((HEADER_BOTTOM + 70))
H=$((PANELS_Y + PANELS_H + MARGIN))

# --- the ground -------------------------------------------------------------
# Near-black with two faint amber glows, top left behind the title and bottom
# right behind the panels: depth without a texture that fights the panels.
# Opaque gradients that end in the ground colour, combined with lighten, so
# no gradient's edge can show as a seam.
magick -size "${W}x${H}" xc:"$BG" \
  \( -size 2200x2200 radial-gradient:"$GLOW_A-$BG" \) -geometry -700-1000 -compose lighten -composite \
  \( -size 2000x2000 radial-gradient:"$GLOW_B-$BG" \) -geometry +$((W - 1000))+$((H - 900)) -compose lighten -composite \
  -compose over \
  "$work/title.png" -geometry "+$MARGIN+$TOP" -composite \
  "$work/tagline.png" -geometry "+$((MARGIN + 3))+$TAG_Y" -composite \
  "$work/badge.png" -geometry "+$BADGE_X+$BADGE_Y" -composite \
  "$work/version.png" -geometry "+$VER_X+$VER_Y" -composite \
  "$work/page.png"

# A hairline under the header, fading out to the right.
magick -size "2x$((W - 2 * MARGIN))" gradient:"${ACCENT}90-${ACCENT}00" -rotate -90 "$work/rule.png"
magick "$work/page.png" "$work/rule.png" -geometry "+$MARGIN+$((HEADER_BOTTOM + 34))" -composite "$work/page.png"

# Cards first, then captions, so a glow never dims a caption.
cards=(); caps=()
while read -r x y f kind; do
  if [ "$kind" = card ]; then cards+=("$f" -geometry "+$x+$((y + PANELS_Y))" -composite)
  else caps+=("$f" -geometry "+$x+$((y + PANELS_Y))" -composite); fi
done < "$work/layout"
magick "$work/page.png" "${cards[@]}" "${caps[@]}" -depth 8 -strip "$OUT"

magick identify "$OUT"
