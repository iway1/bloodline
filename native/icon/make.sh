#!/bin/sh
# Draws native/icon.icns with Bloodline itself. Needs ./build and ffmpeg.
set -e
cd "$(dirname "$0")"
to=$(mktemp -d); trap 'rm -rf "$to"' EXIT
mkdir "$to/icon.iconset"
../../target/bloodline check --project .
../../target/bloodline still "$to/all.png" --project . --at 0
# macOS wants round corners, and some room around them.
inside="hypot(max(abs(X-411.5)-227,0),max(abs(Y-411.5)-227,0))"
ffmpeg -v error -i "$to/all.png" -vf "scale=824:824:flags=area,format=rgba,geq=r='r(X,Y)':g='g(X,Y)':b='b(X,Y)':a='255*clip(185.5-$inside,0,1)',pad=1024:1024:100:100:color=black@0" "$to/icon.png"
for n in 16 32 128 256 512; do
    sips -z $n $n "$to/icon.png" --out "$to/icon.iconset/icon_${n}x$n.png" >/dev/null
    sips -z $((n * 2)) $((n * 2)) "$to/icon.png" --out "$to/icon.iconset/icon_${n}x$n@2x.png" >/dev/null
done
iconutil -c icns "$to/icon.iconset" -o ../icon.icns
[ -z "$1" ] || cp "$to/icon.png" "$1"
