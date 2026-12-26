#!/bin/sh
# Compiles and renders one 3D film in the background, for app/films.blood:
#
#     film.sh <this folder> <the film> <name> <where it goes, without .mp4> <width> <height> <fps>
#
# First comes a small, coarse draft, <out>.draft.mp4, so that there's something to look at. Then <out>.mp4.
# <out>.progress says how far it is. If the film can't be compiled, this ends with 1 and says why.
set -e
# One at a time, also when an export wants the same film as an open editor. The lock goes away with whoever holds it.
[ -n "$BLOODLINE_TURN" ] || BLOODLINE_TURN=1 exec /usr/bin/lockf -k "$1/vendor/films.lock" "$0" "$@"
root=$1 src=$2 name=$3 out=$4 w=$5 h=$6 fps=$7
shot=$root/vendor/films
# The editor's clips compile with settings of their own. A film uses Bloodshot's.
unset BLOOD_CACHE_DIR BLOOD_DAEMON
# Somebody else may have made it while this one waited.
[ -s "$out.mp4" ] && exit 0
say() { printf '%s' "$1" > "$out.progress"; }
say compiling
# Blood can't build a film in a workspace that has the editor in it. On a Mac this copy takes no room of its own.
if [ ! -d "$shot" ]; then
    rm -rf "$shot".new.*
    cp -Rc "$root/vendor/bloodshot" "$shot.new.$$"
    (cd "$shot.new.$$" && rm -rf app bl target && git checkout -qf -- workspace.blood)
    mv "$shot.new.$$" "$shot"
fi
blood=$(ls -d "$shot"/.toolchain/*/bin/blood | head -1)
code=$shot/src/examples/flagship/$name.blood
trap 'rm -f "$code" "$out.bin" "$out".part.* "$out".draft.part.* "$out.progress"' EXIT
# A film that was left behind, by a computer that was switched off, would be compiled along with this one.
rm -f "$shot"/src/examples/flagship/bl_*.blood
sed "s/^namespace .*/namespace bloodshot.$name/" "$src" > "$code"
cd "$shot"
"$blood" build "bloodshot.$name.main" -o "$out.bin" > "$out.said" 2>&1 || { cat "$out.said"; rm -f "$out.said"; exit 1; }
rm -f "$code" "$out.said"

even() { echo $(($1 / $2 / 2 * 2)); }
render() { # <what to call it> <file> <options>
    what=$1 to=$2; shift 2
    "$out.bin" "$@" --scale 1 --no-verify -o "$to.part.mp4" 2>&1 | while IFS= read -r line; do
        case $line in *"render: frame"*"%"*) p=${line#*(}; say "$what ${p%%%*}%" ;; esac
        echo "$line"
    done > "$out.log"
    [ -s "$to.part.mp4" ] || { echo "It compiles, but doesn't render:"; tail -5 "$out.log"; rm -f "$out.log"; exit 1; }
    mv "$to.part.mp4" "$to.mp4"; rm -f "$out.log"
}
if [ "$w" -gt 640 ]; then
    say draft
    export BLOODSHOT_SPP=8; render draft "$out.draft" --size "$(even "$w" 4)x$(even "$h" 4)" --fps 30; unset BLOODSHOT_SPP
fi
say "in full"
render "in full" "$out" --size "${w}x$h" --fps "$fps"
