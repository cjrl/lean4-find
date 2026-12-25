#!/bin/sh
# Record the README's tour (doc/images/tour.gif).
#
#   doc/demo/record.sh MATHLIB
#
# MATHLIB is a checkout of Mathlib, which is only read.  Needs Xvfb, ffmpeg
# (with x11grab and drawtext), Python 3, Noto Sans, and an Emacs whose init.el
# loads evil, ivy and a Lean mode.  Nothing appears on your screen: Emacs
# runs on a virtual display.
#
# XVFB and FFMPEG name the programs if they are not on PATH.  With
# DEMO_KEEP set, the working files are left in that directory.
set -eu

mathlib=$(cd "$1" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
images=$here/../images
out=${DEMO_KEEP:-$(mktemp -d)}
display=:${DEMO_DISPLAY_NUMBER:-99}
ffmpeg=${FFMPEG:-ffmpeg}

mkdir -p "$out" "$images"
"${XVFB:-Xvfb}" "$display" -screen 0 1280x800x24 -nolisten tcp >"$out/xvfb.log" 2>&1 &
xvfb=$!
cleanup() {
  kill "$xvfb" 2>/dev/null || true
  [ -n "${DEMO_KEEP:-}" ] || rm -rf "${out:?}"
}
trap cleanup EXIT
while [ ! -e "/tmp/.X11-unix/X${display#:}" ]; do sleep 0.2; done

env -u WAYLAND_DISPLAY GDK_BACKEND=x11 \
  DISPLAY="$display" DEMO_OUT="$out" DEMO_FFMPEG="$ffmpeg" DEMO_MATHLIB="$mathlib" \
  emacs -l "$here/record-demo.el" >"$out/emacs.log" 2>&1
if [ -e "$out/error.txt" ]; then
  echo "Recording failed: $(cat "$out/error.txt")" >&2
  exit 1
fi

(cd "$out" && python3 "$here/captions.py" "$ffmpeg" tour)
"$ffmpeg" -loglevel error -y -i "$out/tour-captioned.mkv" \
  -vf "fps=12,split[a][b];[a]palettegen=stats_mode=diff:max_colors=160[p];[b][p]paletteuse=dither=none:diff_mode=rectangle" \
  -loop 0 "$images/tour.gif"
echo doc/images/tour.gif
