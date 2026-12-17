#!/bin/sh
# Meizu 17 Pro (m2091) battery / charger helper.
# Usage: m2091-batt-bypass.sh {list|status|bypass on|off|limit N|watch}
PSY=/sys/class/power_supply

smb5_is_online() {
	[ -r "$PSY/smb5/online" ] && [ "$(cat "$PSY/smb5/online")" = 1 ]
}

# sysfs lists the selector as e.g. "[auto] inhibit-charge" / "[inhibit-charge] auto"
smb5_current_mode() {
	raw=$(cat "$PSY/smb5/charge_behaviour" 2>/dev/null)
	case "$raw" in
	*"[inhibit-charge]"*) echo inhibit-charge ;;
	*"[auto]"*) echo auto ;;
	*) echo "$raw" ;;
	esac
}

case "$1" in
list)
	for d in "$PSY"/*; do
		[ -d "$d" ] || continue
		echo "== $(basename "$d")"
		for f in type online status capacity voltage_now current_now temp \
			 charge_behaviour charge_control_end_threshold; do
			[ -r "$d/$f" ] && echo "  $f: $(cat "$d/$f" 2>/dev/null)"
		done
	done
	;;
status)
	echo "battery:"
	for f in status capacity voltage_now current_now temp; do
		[ -r "$PSY/battery/$f" ] && echo "  $f: $(cat "$PSY/battery/$f")"
	done
	echo "smb5 charger:"
	for f in online status charge_behaviour current_max voltage_now; do
		[ -r "$PSY/smb5/$f" ] && echo "  $f: $(cat "$PSY/smb5/$f")"
	done
	;;
bypass)
	case "$2" in
	on)
		[ -w "$PSY/smb5/charge_behaviour" ] || { echo "no smb5 psy"; exit 1; }
		echo inhibit-charge > "$PSY/smb5/charge_behaviour"
		;;
	off)
		[ -w "$PSY/smb5/charge_behaviour" ] || { echo "no smb5 psy"; exit 1; }
		echo auto > "$PSY/smb5/charge_behaviour"
		;;
	*)
		echo "usage: $0 bypass on|off"; exit 2
		;;
	esac
	[ -r "$PSY/smb5/charge_behaviour" ] && cat "$PSY/smb5/charge_behaviour"
	;;
limit)
	[ -n "$2" ] || { echo "usage: $0 limit N"; exit 2; }
	# Software charge limit loop: stop charging at N%, resume at N-3%.
	N=$2
	LO=$((N - 3))
	[ "$LO" -lt 0 ] && LO=0
	[ -w "$PSY/smb5/charge_behaviour" ] || { echo "no smb5 psy"; exit 1; }
	while :; do
		cap=$(cat "$PSY/battery/capacity" 2>/dev/null || echo 0)
		on=$(cat "$PSY/smb5/online" 2>/dev/null || echo 0)
		cur=$(smb5_current_mode)
		if [ "$on" = 1 ] && [ "$cap" -ge "$N" ] && [ "$cur" = auto ]; then
			echo inhibit-charge > "$PSY/smb5/charge_behaviour"
			echo "$(date '+%T') cap=$cap -> inhibit-charge"
		elif [ "$cur" = inhibit-charge ] && [ "$cap" -le "$LO" ]; then
			echo auto > "$PSY/smb5/charge_behaviour"
			echo "$(date '+%T') cap=$cap -> auto"
		fi
		sleep 10
	done
	;;
watch)
	while :; do
		printf '%s cap=%s cur=%s bat_cur=%s bev=%s\n' \
			"$(date '+%T')" \
			"$(cat "$PSY/battery/capacity" 2>/dev/null)" \
			"$(cat "$PSY/battery/current_now" 2>/dev/null)" \
			"$(cat "$PSY/battery/status" 2>/dev/null)" \
			"$(smb5_current_mode)" \
			"$(cat "$PSY/smb5/voltage_now" 2>/dev/null)"
		sleep 2
	done
	;;
*)
	echo "usage: $0 {list|status|bypass on|off|limit N|watch}"
	exit 2
	;;
esac
