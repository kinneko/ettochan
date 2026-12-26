#!/bin/sh
# SPDX-License-Identifier: MIT (br2-jarvis)
# THINKLET の USB テザリングを見張り、切れていたら thinklet-tether.service で有効にし直す (thinklet-tether-watch.timer から 30 秒ごと)
THINKLET_IP=192.168.42.129
MY_ADDR=192.168.42.200
log() { echo "thinklet-tether-watch: $*"; }
# spoken status (jarvis-status): announced only when it changes
link() { command -v jarvis-link >/dev/null 2>&1 && jarvis-link "$1"; return 0; }

# THINKLET (05c6:90b8 / 05c6:9024) が USB に見えない (外れている、電源オフ) なら何もしない
thinklet_present() {
  for d in /sys/bus/usb/devices/*; do
    [ -r "$d/idVendor" ] || continue
    [ "$(cat "$d/idVendor")" = 05c6 ] || continue
    case "$(cat "$d/idProduct")" in 90b8|9024) return 0 ;; esac
  done
  return 1
}
thinklet_present || { link down; exit 0; }   # unplugged: "connection lost" if it was up
# 有効化の処理中なら任せる
case "$(systemctl is-active thinklet-tether.service)" in activating|reloading) exit 0 ;; esac

alive() { ip -4 addr show rndis0 2>/dev/null | grep -q "inet $MY_ADDR/" && ping -c1 -w2 "$THINKLET_IP" >/dev/null 2>&1; }
alive && { link up; exit 0; }
sleep 3
alive && { link up; exit 0; }

# ModuleLLM 側の rndis0 にアドレスが無ければ付け直す (systemd-networkd, 60-rndis0.network)
if ip link show rndis0 >/dev/null 2>&1 && ! ip -4 addr show rndis0 | grep -q "inet $MY_ADDR/"; then
  log "rndis0 has no $MY_ADDR, reconfiguring"
  networkctl reconfigure rndis0 >/dev/null 2>&1
  sleep 2
  alive && { link up; exit 0; }
fi

log "tethering down (rndis0: $(ip -4 -br addr show rndis0 2>/dev/null || echo none)), starting thinklet-tether.service"
link down
systemctl --no-block start thinklet-tether.service
