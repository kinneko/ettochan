#!/bin/sh
# SPDX-License-Identifier: MIT (br2-jarvis)
# Fetch the pinned Buildroot and M5Stack trees and build the image.
#
#   tools/build.sh [--work <dir>] [make target ...]
#     --work <dir>    where everything goes (default: ./work/build; about 20 GB)
#
# Without a target: configure, build, collect the licences (make legal-info). The image is <dir>/output/M5_LLM_buildroot_<date>.axp.
# With targets (menuconfig, jarvis-talk-rebuild, ...): run only those in <dir>/output.
set -eu
BR_URL=https://github.com/bootlin/buildroot.git
BR_REV=9dd5bf3591044bd958f955ea2eb545ca926256b2
M5_URL=https://github.com/m5stack/LLM_buildroot-external-m5stack.git
M5_REV=31c0a84fa3cd0099d6725db49958139a7b7d5001
WORK=./work/build
usage() { sed -n '3,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
case "${1:-}" in
  --work) [ $# -ge 2 ] || usage; WORK=$2; shift 2 ;;
  -h|--help) usage ;;
esac
HERE=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$WORK"; WORK=$(cd "$WORK" && pwd)

fetch() {   # <dir> <url> <commit>
  [ -d "$1/.git" ] || git init -q "$1"
  [ "$(git -C "$1" rev-parse -q --verify HEAD 2>/dev/null)" = "$3" ] && return
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" checkout -q --detach FETCH_HEAD
}
fetch "$WORK/buildroot" $BR_URL $BR_REV
fetch "$WORK/m5stack" $M5_URL $M5_REV

# The makefiles of the M5Stack kernel and U-Boot keep their tarballs in <output>/../dl, so all downloads go there.
export BR2_DL_DIR="$WORK/dl"
mkdir -p "$BR2_DL_DIR" "$WORK/output"
cd "$WORK/buildroot"
M="make O=$WORK/output"
[ -f "$WORK/output/.config" ] || $M BR2_EXTERNAL="$WORK/m5stack:$HERE" jarvis_module_llm_defconfig
if [ $# -gt 0 ]; then exec $M "$@"; fi
$M
$M legal-info
ls -l "$WORK"/output/*.axp
