#!/bin/sh
# Boot straight into KOReader: it starts as soon as Nickel's process exists and replaces it; Nickel comes back on exit.
export PATH=/sbin:/bin:/usr/sbin:/usr/bin:/usr/local/Kobo
DIR=/mnt/onboard/.adds/koboot
KO=/mnt/onboard/.adds/koreader
LOG="$DIR/koboot.log"
CRASHES="$DIR/crashes"

log() { echo "$(cut -d' ' -f1 /proc/uptime) $*" >> "$LOG"; }
# A white band across the middle of Nickel's screen: bold title, smaller line under it.
banner() {
	band="top=786,left=0,width=1404,height=300"
	"$KO/fbink" -q -b -k "$band"
	"$KO/fbink" -q -b -m -t "regular=$KO/fonts/noto/NotoSerif-Bold.ttf,size=16,top=850" "$1"
	[ -n "$2" ] && "$KO/fbink" -q -b -m -t "regular=$KO/fonts/noto/NotoSerif-Regular.ttf,size=11,top=970" "$2"
	"$KO/fbink" -q -s "$band"
} >/dev/null 2>&1

[ -f "$LOG" ] && tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
log "boot"

if [ -e "$DIR/SKIP" ]; then
	log "skip flag set"
	exit 0
fi

failed=$(cat "$CRASHES" 2>/dev/null)
failed=${failed:-0}
if [ "$failed" -ge 2 ]; then
	log "skipped: $failed starts never reached a clean run"
	banner "KOReader autostart paused" "Two starts failed. Turn it back on in the menu."
	exit 0
fi

i=0
until pidof nickel >/dev/null; do
	i=$((i + 1))
	[ $i -gt 1200 ] && { log "no nickel, giving up"; exit 0; }
	usleep 100000
done
log "nickel up"

if pgrep -f reader.lua >/dev/null; then
	log "KOReader already running"
	exit 0
fi

# KOReader starts the moment Nickel exists, not after its home screen: koreader.sh takes the env it needs from
# Nickel's process (set by rcS before Nickel starts), stops Nickel and its helpers, and starts Nickel again on
# exit. Nickel has not opened its DB yet this early, so stopping it cannot hurt the DB. A firmware update wipes
# the rootfs launcher, so the first boot after one (DB migration) always runs plain Nickel.
# The boot spinner is stopped first: rcS started it, Nickel would have, and it would keep drawing over KOReader.
pkill -f /etc/init.d/on-animator.sh
killall pickel-imx pickel 2>/dev/null
# Nickel also turns off the LED the boot left blinking; same writes as KOReader's _NTXChargingLEDToggle(false).
LIT=/sys/devices/platform/pmic_light.1/lit
[ -e "$LIT" ] || LIT=/sys/devices/platform/ntx_led/lit
[ -e "$LIT" ] && for ch in 3 4 5; do echo "ch $ch" > "$LIT"; echo "cur 1" > "$LIT"; echo "dc 0" > "$LIT"; done
echo $((failed + 1)) > "$CRASHES"
sync
log "start KOReader directly (attempt $((failed + 1)))"
cd "$KO" || exit 0
setsid ./koreader.sh </dev/null >/dev/null 2>&1 &

# A start counts as clean once KOReader has stayed up for 30 s.
up=0
i=0
while [ $i -lt 90 ]; do
	i=$((i + 1))
	sleep 1
	if pgrep -f reader.lua >/dev/null; then
		up=$((up + 1))
	else
		up=0
	fi
	if [ $up -ge 30 ]; then
		rm -f "$CRASHES"
		sync
		log "clean run"
		exit 0
	fi
done
log "KOReader not up for 30 s; failure count kept"
