#!/bin/sh
# SPDX-License-Identifier: MIT (br2-jarvis)
# Install this PC's adb key on a Module LLM running the br2-jarvis image.
#
#   tools/push-adbkey.sh [--key <adbkey>] [--user <name>] <host>
#     --key <file>    adb private key to install (default: ~/.android/adbkey; <file>.pub
#                     is copied too)
#     --user <name>   ssh user (default: root)
#
# Why: thinklet-tether.sh drives the THINKLET with adb from the Module LLM. The THINKLET
# (user build, no screen) only accepts adb keys it has already authorised, and a fresh
# image creates a new key of its own on first use. Installing the key of a PC that the
# THINKLET already trusts avoids the on-screen "Allow USB debugging?" prompt.
#
# The key is a secret: it is never part of the image or of this repository. It goes to
# /root/.android/adbkey (mode 600) on the device only.
set -eu
KEY=$HOME/.android/adbkey USER_=root HOST=""
usage() { sed -n '3,15p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --key) KEY=$2; shift 2 ;;
    --user) USER_=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option $1" >&2; usage ;;
    *) HOST=$1; shift ;;
  esac
done
[ -n "$HOST" ] || usage
[ -r "$KEY" ] && [ -r "$KEY.pub" ] || { echo "need $KEY and $KEY.pub" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/.android"
cp "$KEY" "$tmp/.android/adbkey"
cp "$KEY.pub" "$tmp/.android/adbkey.pub"
chmod 700 "$tmp/.android"; chmod 600 "$tmp/.android/adbkey"; chmod 644 "$tmp/.android/adbkey.pub"

tar cf - -C "$tmp" .android | ssh "$USER_@$HOST" '
  set -e
  umask 077
  mkdir -p /root/.android
  tar xf - -C /root
  chown -R root:root /root/.android
  # restart the adb server used by thinklet-tether.sh so that it picks up the key
  ANDROID_ADB_SERVER_PORT=5038 adb kill-server 2>/dev/null || true
  ls -la /root/.android
'
echo "installed $(sed -e "s/.* //" "$KEY.pub") key on $HOST"
