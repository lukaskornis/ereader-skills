#!/bin/sh
# Self-heal for KOReader changes made over Wi-Fi. ink arms it before a change and commits once SSH and a
# screenshot work again. An uncommitted change is undone here, with no Mac and no network: by a timer, or at
# the next boot if the device restarted in the meantime.
#   guard.sh arm SECS PATH...   snapshot PATHs (relative to KOReader) unless already armed, revert after SECS
#   guard.sh commit             keep the change
#   guard.sh heal [WHY]         revert now: quarantine the change, restore the snapshot, Wi-Fi and SSH up, restart
#   guard.sh boot               run once per boot (koboot launcher): heal an uncommitted change
#   guard.sh net                Wi-Fi and SSH up, falling back to every saved network
#   guard.sh keep               from boot on: while ink is in use, bring Wi-Fi and SSH back when lost
#   guard.sh status
DIR=$(cd "$(dirname "$0")" && pwd)
KO=$(dirname "$DIR")/koreader
GOOD=$DIR/good
PENDING=$DIR/pending
LOG=$DIR/guard.log
KEEP_PID=/tmp/guard-keep.pid
DEV=$DIR/dev
DEV_WINDOW_MIN=60
WIFI_OFF=$DIR/wifi-off
NET_LOCK=/tmp/guard-net.lock
SSH_PORT=2222

log() { echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG"; }
is_kobo() { [ -e /mnt/onboard/.kobo ]; }
reader_pid() { pgrep -f '[r]eader.lua' | head -1; }

snapshot() {
	rm -rf "$GOOD"
	mkdir -p "$GOOD/files"
	for p in "$@"; do
		echo "$p" >> "$GOOD/paths"
		[ -e "$KO/$p" ] || continue
		mkdir -p "$GOOD/files/$(dirname "$p")"
		cp -r "$KO/$p" "$GOOD/files/$p"
	done
	sync
}

cmd_arm() {
	secs=$1
	shift
	# A second arm before a commit keeps the first snapshot: it is the last state ink reached over SSH.
	[ -f "$PENDING" ] || snapshot "$@"
	id=$$
	echo "$id $secs" > "$PENDING"
	sync
	log "armed $secs s: $*"
	setsid /bin/sh "$0" watch "$id" "$secs" </dev/null >/dev/null 2>&1 &
	echo armed
}

# The timer counts sleeps, not clock time: the clock may jump when the network comes back.
cmd_watch() {
	id=$1
	left=$2
	while [ "$left" -gt 0 ]; do
		sleep 5
		left=$((left - 5))
		[ "$(cut -d' ' -f1 "$PENDING" 2>/dev/null)" = "$id" ] || exit 0
	done
	cmd_heal "no commit within $2 s"
}

cmd_commit() {
	rm -f "$PENDING"
	sync
	log "committed"
	echo committed
}

stop_reader() {
	p=$(reader_pid)
	[ -n "$p" ] || return 0
	tr '\0' '\n' < "/proc/$p/environ" | grep -E '^(DBUS_SESSION_BUS_ADDRESS|NICKEL_HOME|WIFI_MODULE|LANG|INTERFACE|PRODUCT|PLATFORM|KO_DONT_GRAB_INPUT)=' > /tmp/guard-koenv
	grep -q KO_DONT_GRAB_INPUT /tmp/guard-koenv && cp /tmp/guard-koenv /tmp/ink-koenv
	# The launcher loop first, so KOReader's exit tail can't reboot or restart Nickel.
	for q in $(pgrep -f '[/]tmp/koreader.sh') $(pgrep -f '[/]var/tmp/koreader.sh'); do kill -KILL "$q"; done
	kill -TERM "$p"
	i=0
	while [ -n "$(reader_pid)" ] && [ $i -lt 50 ]; do usleep 100000; i=$((i + 1)); done
	for q in $(pgrep -f '[r]eader.lua'); do kill -KILL "$q"; done
	echo was-running
}

start_reader() {
	if is_kobo; then
		killall kfmon 2>/dev/null
		(cd "$KO" && { [ -f /tmp/ink-koenv ] && export $(cat /tmp/ink-koenv); setsid sh ./koreader.sh </dev/null >/dev/null 2>&1 & })
	elif [ -f /mnt/us/documents/KOReader.sh ]; then
		setsid sh /mnt/us/documents/KOReader.sh </dev/null >/dev/null 2>&1 &
	fi
}

restore() {
	q=$DIR/quarantine/$(date +%Y%m%d-%H%M%S)
	mkdir -p "$q"
	while read -r p; do
		[ -n "$p" ] || continue
		if [ -e "$KO/$p" ]; then
			mkdir -p "$q/$(dirname "$p")"
			mv "$KO/$p" "$q/$p"
		fi
		[ -e "$GOOD/files/$p" ] || continue
		mkdir -p "$KO/$(dirname "$p")"
		cp -r "$GOOD/files/$p" "$KO/$p"
	done < "$GOOD/paths"
	echo "$q"
}

cmd_heal() {
	[ -f "$GOOD/paths" ] || { log "heal: no snapshot"; echo "no snapshot"; return 1; }
	why=${1:-asked}
	was=$(stop_reader)
	q=$(restore)
	rm -f "$PENDING"
	echo "Reverted the last change ($why). It is kept in $q." > "$DIR/notice"
	sync
	log "healed ($why): change kept in $q"
	cmd_net
	[ -n "$was" ] && start_reader
	echo "healed: $why"
}

cmd_boot() {
	[ -f "$PENDING" ] || return 0
	q=$(restore)
	rm -f "$PENDING"
	echo "Reverted the last change (device restarted before it was confirmed). It is kept in $q." > "$DIR/notice"
	sync
	log "healed at boot: change kept in $q"
}

wifi_up() { ip -4 addr show "$IFACE" 2>/dev/null | grep -q 'inet '; }
wpa_done() { wpa_cli -i "$IFACE" status 2>/dev/null | grep -q '^wpa_state=COMPLETED'; }
ssh_up() { [ -f /tmp/dropbear_koreader.pid ] && kill -0 "$(cat /tmp/dropbear_koreader.pid)" 2>/dev/null; }

# enable-wifi.sh needs WIFI_MODULE; at boot only the running KOReader has it.
load_env() {
	[ -f /tmp/guard-koenv ] && export $(cat /tmp/guard-koenv)
	[ -f /tmp/ink-koenv ] && export $(cat /tmp/ink-koenv)
	p=$(reader_pid)
	[ -n "$p" ] && export $(tr '\0' '\n' < "/proc/$p/environ" | grep -E '^(WIFI_MODULE|INTERFACE|PLATFORM|PRODUCT)=')
	IFACE=${INTERFACE:-eth0}
}

# KOReader keeps the networks joined from its own menu in settings/network.lua, never in the conf; added in memory.
add_koreader_networks() {
	./luajit -e '
		local ok, nets = pcall(dofile, "settings/network.lua")
		if not ok or type(nets) ~= "table" then return end
		local function hex(s) return (s:gsub(".", function(c) return string.format("%02x", c:byte()) end)) end
		for _, n in pairs(nets) do
			if type(n) == "table" and n.ssid then print(hex(n.ssid) .. " " .. (n.psk or "-")) end
		end' 2>/dev/null | while read -r ssid psk; do
		id=$(wpa_cli -i "$IFACE" add_network 2>/dev/null | tail -1)
		wpa_cli -i "$IFACE" set_network "$id" ssid "$ssid" >/dev/null 2>&1
		if [ "$psk" = "-" ]; then
			wpa_cli -i "$IFACE" set_network "$id" key_mgmt NONE >/dev/null 2>&1
		else
			wpa_cli -i "$IFACE" set_network "$id" psk "$psk" >/dev/null 2>&1
		fi
		wpa_cli -i "$IFACE" enable_network "$id" >/dev/null 2>&1
	done
}

# Stock path first (enable-wifi.sh starts wpa_supplicant with its conf). The conf Nickel writes keeps only one
# network enabled (disabled=1 on the rest), and KOReader's own networks are not in it at all, so when the stock
# path fails every conf network is enabled and KOReader's are added, in memory, and a scan is forced before
# giving up. Nothing is written back to the conf.
cmd_net() {
	is_kobo || return 0
	# The timer and the keeper can both call this; a lock left by a killed run is stale after 2 minutes.
	[ -n "$(find "$NET_LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ] && rmdir "$NET_LOCK"
	mkdir "$NET_LOCK" 2>/dev/null || { log "net: already running"; return 0; }
	load_env
	if ! wifi_up || ! wpa_done; then
		cd "$KO" || { rmdir "$NET_LOCK"; return 1; }
		wpa_done || ./enable-wifi.sh >/dev/null 2>&1
		i=0
		while ! wpa_done && [ $i -lt 15 ]; do sleep 1; i=$((i + 1)); done
		if ! wpa_done; then
			log "net: preferred network failed, enabling every saved network"
			wpa_cli -i "$IFACE" enable_network all >/dev/null 2>&1
			add_koreader_networks
			wpa_cli -i "$IFACE" scan >/dev/null 2>&1
			i=0
			while ! wpa_done && [ $i -lt 30 ]; do sleep 1; i=$((i + 1)); done
		fi
		wpa_done && ./obtain-ip.sh >/dev/null 2>&1
	fi
	ssh_up || (cd "$KO" && ./dropbear -E -R -p $SSH_PORT -P /tmp/dropbear_koreader.pid -s)
	rmdir "$NET_LOCK"
	if wifi_up; then log "net: up"; else log "net: no Wi-Fi"; fi
}

# KOReader's own Wi-Fi restore (restore-wifi-async.sh) only tries the networks Nickel left enabled, so after a reboot
# or a wake it can stay off the network for good. Skipped while asleep (state-extended 1) and while KOReader is not
# running (Nickel owns Wi-Fi then). Retries back off from 1 to 8 minutes while no saved network is in range.
# Also skipped while a change is armed: rescuing Wi-Fi then would let a patch that breaks it pass ink's check.
# Acts only within DEV_WINDOW_MIN of ink's last connection (ink touches $DEV): outside development the owner's
# Wi-Fi choices stand. Wi-Fi turned off by hand in KOReader ($WIFI_OFF, written by patch-wifi-auto-off.lua) is one
# of them, during development too.
dev_active() { [ -n "$(find "$DEV" -mmin -$DEV_WINDOW_MIN 2>/dev/null)" ]; }

cmd_keep() {
	is_kobo || return 0
	if [ -f "$KEEP_PID" ] && kill -0 "$(cat "$KEEP_PID")" 2>/dev/null; then echo "keeping"; return 0; fi
	echo $$ > "$KEEP_PID"
	log "keep: started"
	echo "keeping"
	down=0
	wait=60
	while :; do
		# Outside the dev window nothing is checked, so it wakes rarely; the first check after ink touches the
		# marker comes within 2 min, well before the 60 s down timer would have acted anyway.
		if dev_active; then sleep 15; else sleep 120; fi
		if ! dev_active || [ -z "$(reader_pid)" ] || [ -f "$PENDING" ] || [ -f "$WIFI_OFF" ] ||
			[ "$(cat /sys/power/state-extended 2>/dev/null)" = 1 ]; then
			down=0
			continue
		fi
		load_env
		if wifi_up && wpa_done && ssh_up; then down=0; wait=60; continue; fi
		down=$((down + 15))
		[ $down -ge $wait ] || continue
		log "keep: Wi-Fi or SSH down for $down s"
		cmd_net
		down=0
		[ $wait -lt 480 ] && wait=$((wait * 2))
	done
}

cmd_status() {
	if [ -f "$PENDING" ]; then echo "armed"; else echo "idle"; fi
	tail -n 3 "$LOG" 2>/dev/null
}

[ -f "$LOG" ] && [ "$(wc -l < "$LOG")" -gt 300 ] && tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
cmd=$1
[ $# -gt 0 ] && shift
case "$cmd" in
	arm) cmd_arm "$@" ;;
	watch) cmd_watch "$@" ;;
	commit) cmd_commit ;;
	heal) cmd_heal "$@" ;;
	boot) cmd_boot ;;
	net) cmd_net ;;
	keep) cmd_keep ;;
	status) cmd_status ;;
	*) echo "usage: guard.sh arm SECS PATH... | commit | heal [WHY] | boot | net | keep | status"; exit 2 ;;
esac
