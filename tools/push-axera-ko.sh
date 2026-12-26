#!/bin/sh
# SPDX-License-Identifier: MIT (br2-jarvis)
# Install the AXERA NPU kernel modules on a Module LLM whose br2-jarvis image was built
# without them (BR2_PACKAGE_AXERA_NPU_RUNTIME_KMODS=n).
#
#   tools/push-axera-ko.sh [--soc <soc.tar.gz>] [--work <dir>] [--user <name>] <host>
#     --soc <file>    use this soc.tar.gz instead of downloading it
#     --work <dir>    scratch directory on the PC (default: ./work/push-axera-ko)
#     --user <name>   ssh user (default: root)
#
# The modules (ax_sys, ax_cmm, ax_pool, ax_base, ax_npu.ko) come from the M5Stack release
# that axera-npu-runtime uses (LLM_buildroot-external-m5stack v0.0.0, soc.tar.gz). The
# archive and every module are checked against pinned sha256 sums, the modules go to
# /usr/lib/axera/ko on the device, then the NPU loader and the services are restarted.
# Needs ssh, tar, sha256sum, curl (unless --soc is given).
set -eu
SOC_URL=https://github.com/m5stack/LLM_buildroot-external-m5stack/releases/download/v0.0.0/soc.tar.gz
SOC_SHA256=8f97a53a899f29a441125fbe3718ac190eff5390940ef93feb76ad3760cf6f5c
KO_DEST=/usr/lib/axera/ko
SOC="" WORK=./work/push-axera-ko USER_=root HOST=""

usage() { sed -n '3,16p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --soc) SOC=$2; shift 2 ;;
    --work) WORK=$2; shift 2 ;;
    --user) USER_=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option $1" >&2; usage ;;
    *) HOST=$1; shift ;;
  esac
done
[ -n "$HOST" ] || usage
HERE=$(cd "$(dirname "$0")/.." && pwd)
KO_MANIFEST="$HERE/package/axera-npu-runtime/files/axera-ko.sha256"
mkdir -p "$WORK"

if [ -z "$SOC" ]; then
  SOC="$WORK/soc.tar.gz"
  if ! echo "$SOC_SHA256  $SOC" | sha256sum -c --quiet 2>/dev/null; then
    curl -fL --retry 3 -o "$SOC.part" "$SOC_URL"
    mv "$SOC.part" "$SOC"
  fi
fi
echo "$SOC_SHA256  $SOC" | sha256sum -c --quiet || { echo "$SOC: sha256 mismatch" >&2; exit 1; }

KO="$WORK/ko"
rm -rf "$KO"; mkdir -p "$KO"
awk '{print "./ko/" $3}' "$KO_MANIFEST" | xargs tar -xzf "$SOC" -C "$WORK"
awk '{print $1 "  " $3}' "$KO_MANIFEST" | (cd "$KO" && sha256sum -c) || { echo "module sha256 mismatch" >&2; exit 1; }

echo "copying AXERA kernel modules -> $HOST:$KO_DEST"
SSH="ssh $USER_@$HOST"
$SSH "rm -rf $KO_DEST.tmp && mkdir -p $KO_DEST.tmp"
tar -C "$KO" -cf - . | $SSH "tar -xf - -C $KO_DEST.tmp && chown -R root:root $KO_DEST.tmp && chmod 644 $KO_DEST.tmp/*.ko && mkdir -p $KO_DEST && mv $KO_DEST.tmp/*.ko $KO_DEST/ && rmdir $KO_DEST.tmp"
$SSH "jarvis-models verify axera-ko && jarvis-models restart; jarvis-models status"
