#!/bin/sh
# SPDX-License-Identifier: MIT
# br2-jarvis post-build. Unlike the M5Stack post-build.sh, this does NOT
# unpack soc.tar.gz / opt.tar.gz into the rootfs; the needed AXERA files
# come from the axera-npu-runtime package only.
set -e
TARGET_DIR="$1"
rm -rf "${TARGET_DIR}/boot"
