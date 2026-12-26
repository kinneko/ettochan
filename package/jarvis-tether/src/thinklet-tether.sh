#!/bin/sh
# SPDX-License-Identifier: MIT (br2-jarvis)
# THINKLET (Android 8.1) を USB 接続されたら RNDIS テザリングを有効にする
# ModuleLLM 側は udev で rndis0 に命名、systemd-networkd (60-rndis0.network) で 192.168.42.200/24
export ANDROID_ADB_SERVER_PORT=5038   # 5037 を避ける (ModuleLLM 側で adbd を動かす場合と衝突しないように)
TETHER_IP_PREFIX=192.168.42.
log() { echo "thinklet-tether: $*"; }
# spoken status (jarvis-status): up / fail, announced only when it changes
link() { command -v jarvis-link >/dev/null 2>&1 && jarvis-link "$1"; return 0; }
fail() { log "$1"; link fail; exit "${2:-1}"; }
sh_() { timeout 15 adb shell "$@" 2>/dev/null | tr -d "\r"; }

# (an adb key the THINKLET has not authorised also ends here: tools/push-adbkey.sh)
if ! timeout 60 adb wait-for-usb-device; then fail "THINKLET not found" 0; fi
# USB 接続の端末に固定 (再列挙中に一時的に複数見えると adb reverse 等が失敗するため)
ANDROID_SERIAL=$(adb devices -l | awk '$2=="device" && / usb:/ {print $1; exit}')
[ -n "$ANDROID_SERIAL" ] && export ANDROID_SERIAL && log "device $ANDROID_SERIAL"

# 起動完了待ち (最大 3 分)
i=0
while [ "$(sh_ getprop sys.boot_completed)" != 1 ]; do
  i=$((i+1)); [ $i -gt 36 ] && fail "boot not completed"
  sleep 5
done

# Wi-Fi adb (port 5555) を有効化。adbd が再起動して USB が再列挙されテザリングが外れるため先に行う
# (再列挙で udev からもう一度起動されるが、port=5555 なのでここはスキップされる)
if [ "$(sh_ getprop service.adb.tcp.port)" != 5555 ]; then
  log "enable adb tcpip 5555"
  timeout 15 adb tcpip 5555 || true
  sleep 3
  timeout 60 adb wait-for-usb-device || fail "device lost after tcpip"
fi

cfg=$(sh_ getprop sys.usb.config)
case "$cfg" in
  *rndis*) log "usb config already $cfg" ;;
  *) log "usb config $cfg -> rndis"
     sh_ svc usb setFunction rndis || true
     sleep 3
     timeout 60 adb wait-for-usb-device || fail "device lost after setFunction" ;;
esac

i=0
while :; do
  if sh_ ip -4 addr show rndis0 | grep -q "inet $TETHER_IP_PREFIX"; then
    log "tethering up: $(sh_ ip -4 -br addr show rndis0)"
    link up
    exit 0
  fi
  i=$((i+1)); [ $i -gt 10 ] && fail "tethering failed"
  log "enable tethering (try $i)"
  sh_ service call connectivity 33 i32 1 s16 com.android.shell || true   # setUsbTethering (Android 8.1)
  sleep 3
done
