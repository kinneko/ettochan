#!/bin/sh
# SPDX-License-Identifier: MIT (br2-jarvis)
# Copy the Jarvis backend models from a PC to a Module LLM running the br2-jarvis image.
#
#   tools/push-models.sh [options] <host>
#     --tinyswallow <file.deb | dir>  TinySwallow-1.5B for AX630C: the llm-model-tinyswallow-1.5b-ax630c
#                                     .deb, or a directory holding its files (qwen2_*.axmodel, tokenizer/ ...)
#     --tinyswallow-download          download it from Hugging Face (taoki/TinySwallow-1.5B-Instruct-w8a16,
#                                     pinned commit; same files as the .deb) and check every sha256
#     --haas <dir>                    Haas-ja-v1.5 converted for AX630C (haas-enc1-3.axmodel, dec.bin, ...)
#     --haas-download                 download it from the releases of ettochan (639 MB) and check every sha256
#     --work <dir>                    scratch directory on the PC (default: ./work/push-models)
#     --user <name>                   ssh user (default: root)
#
# The files go to /opt/jarvis/models/<model>/ on the device, then `jarvis-models verify` runs there
# and the services are restarted. Needs ssh, tar, sha256sum (and dpkg-deb for a .deb, curl for download).
set -eu
TS_REPO=taoki/TinySwallow-1.5B-Instruct-w8a16
TS_REV=955b1da660f4e4b2818c94ff2a8b71fad4bd5713
TS_DIR=TinySwallow-1.5B-Instruct-ax630c
HAAS_URL=${HAAS_URL:-https://github.com/kinneko/ettochan/releases/download/haas-ja-v1.5-ax630c-1}
DEST=/opt/jarvis/models
TS="" TS_DL=0 HAAS="" HAAS_DL=0 PUSHED="" WORK=./work/push-models USER_=root HOST=""

usage() { sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --tinyswallow) TS=$2; shift 2 ;;
    --tinyswallow-download) TS_DL=1; shift ;;
    --haas) HAAS=$2; shift 2 ;;
    --haas-download) HAAS_DL=1; shift ;;
    --work) WORK=$2; shift 2 ;;
    --user) USER_=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option $1" >&2; usage ;;
    *) HOST=$1; shift ;;
  esac
done
[ -n "$HOST" ] || usage
[ -n "$TS" ] || [ $TS_DL = 1 ] || [ -n "$HAAS" ] || [ $HAAS_DL = 1 ] || { echo "nothing to copy" >&2; usage; }
mkdir -p "$WORK"
SSH="ssh $USER_@$HOST"

# push <local dir> <model name>: stream the directory as tar (busybox tar on the device)
push() {
  echo "copying $1 -> $HOST:$DEST/$2"
  $SSH "rm -rf $DEST/$2.tmp && mkdir -p $DEST/$2.tmp"
  tar -C "$1" -cf - . | $SSH "tar -xf - -C $DEST/$2.tmp && rm -rf $DEST/$2 && mv $DEST/$2.tmp $DEST/$2"
}

HERE=$(cd "$(dirname "$0")/.." && pwd)
MANIFEST="$HERE/package/jarvis-models/src/models.sha256"

if [ $TS_DL = 1 ]; then
  TS="$WORK/tinyswallow"; mkdir -p "$TS/tokenizer"
  grep ' tinyswallow-1.5b-ax630c/' "$MANIFEST" | while read -r sum size path; do
    f=${path#tinyswallow-1.5b-ax630c/}
    [ -f "$TS/$f" ] && [ "$(wc -c < "$TS/$f")" -eq "$size" ] && continue
    curl -fL --retry 3 -o "$TS/$f.part" "https://huggingface.co/$TS_REPO/resolve/$TS_REV/$TS_DIR/${f#tokenizer/}"
    mv "$TS/$f.part" "$TS/$f"
  done
  grep ' tinyswallow-1.5b-ax630c/' "$MANIFEST" | awk '{sub("tinyswallow-1.5b-ax630c/", "", $3); print $1 "  " $3}' \
    | (cd "$TS" && sha256sum -c --quiet) \
    || { echo "tinyswallow: damaged download; delete the files above from $TS and try again" >&2; exit 1; }
  echo "tinyswallow: sha256 OK"
fi
if [ -n "$TS" ]; then
  if [ -f "$TS" ]; then
    rm -rf "$WORK/tinyswallow-deb"; mkdir -p "$WORK/tinyswallow-deb"
    dpkg-deb -x "$TS" "$WORK/tinyswallow-deb"
    TS="$WORK/tinyswallow-deb/opt/m5stack/data/tinyswallow-1.5b-ax630c"
  fi
  [ -f "$TS/qwen2_post.axmodel" ] || { echo "$TS: qwen2_post.axmodel not found" >&2; exit 1; }
  push "$TS" tinyswallow-1.5b-ax630c
  PUSHED="$PUSHED tinyswallow-1.5b-ax630c"
fi

if [ $HAAS_DL = 1 ]; then
  HAAS="$WORK/haas"; mkdir -p "$HAAS"
  grep ' haas-ja-v1.5-ax630c/' "$MANIFEST" | while read -r sum size path; do
    f=${path##*/}
    [ -f "$HAAS/$f" ] && [ "$(wc -c < "$HAAS/$f")" -eq "$size" ] && continue
    curl -fL --retry 3 -o "$HAAS/$f.part" "$HAAS_URL/$f"
    mv "$HAAS/$f.part" "$HAAS/$f"
  done
  grep ' haas-ja-v1.5-ax630c/' "$MANIFEST" | awk '{sub("haas-ja-v1.5-ax630c/", "", $3); print $1 "  " $3}' \
    | (cd "$HAAS" && sha256sum -c --quiet) \
    || { echo "haas: damaged download; delete the files above from $HAAS and try again" >&2; exit 1; }
  echo "haas: sha256 OK"
fi
if [ -n "$HAAS" ]; then
  [ -f "$HAAS/haas-enc3.axmodel" ] || { echo "$HAAS: haas-enc3.axmodel not found" >&2; exit 1; }
  push "$HAAS" haas-ja-v1.5-ax630c
  PUSHED="$PUSHED haas-ja-v1.5-ax630c"
fi

# verify only what was copied (the AXERA modules may still be missing on an image built
# without them: tools/push-axera-ko.sh)
v=""; for m in $PUSHED; do v="$v jarvis-models verify $m &&"; done
$SSH "$v jarvis-models restart; jarvis-models status"
