#!/usr/bin/env bash
set -euo pipefail

LED_SYSFS_DIR=${LED_SYSFS_DIR:-/sys/class/leds}
WIFI_INTERFACE=${WIFI_INTERFACE:-wlan0}
POLL_INTERVAL=${POLL_INTERVAL:-5}

LED_NAMES=(battery-green battery-red wwan-green wwan-red wifi-green wifi-red)
LED_SYSFS_NAMES=(green:battery red:battery green:wan red:wan green:wlan red:wlan)
LED_OLD_SYSFS_NAMES=(red: green: green:_1 green:_2 blue: blue:_1)
LED_PATHS=()

if [[ ! "$POLL_INTERVAL" =~ ^[1-9][0-9]*$ ]]; then
    printf 'POLL_INTERVAL must be a positive integer\n' >&2
    exit 1
fi

if [[ ! -d "$LED_SYSFS_DIR" ]]; then
    printf 'LED sysfs directory not found: %s\n' "$LED_SYSFS_DIR" >&2
    exit 1
fi

for ((i = 0; i < ${#LED_NAMES[@]}; i++)); do
    path=
    for name in "${LED_SYSFS_NAMES[i]}" "${LED_OLD_SYSFS_NAMES[i]}"; do
        if [[ -d "$LED_SYSFS_DIR/$name" ]]; then
            path="$LED_SYSFS_DIR/$name"
            break
        fi
    done
    if [[ -z "$path" ]]; then
        printf 'LED "%s" not found under %s\n' "${LED_NAMES[i]}" \
            "$LED_SYSFS_DIR" >&2
        exit 1
    fi
    if [[ ! -r "$path/brightness" || ! -w "$path/brightness" || \
          ! -r "$path/max_brightness" ]]; then
        printf 'LED brightness controls unavailable: %s\n' "$path" >&2
        exit 1
    fi
    LED_PATHS+=("$path")
done

set_led() {
    local index=$1
    local enabled=$2
    local path=${LED_PATHS[index]}
    local brightness=0
    local current

    if (( enabled )); then
        brightness=$(<"$path/max_brightness")
        if [[ ! "$brightness" =~ ^[0-9]+$ || "$brightness" -eq 0 ]]; then
            printf 'Invalid max_brightness for %s: %s\n' \
                "${LED_NAMES[index]}" "$brightness" >&2
            return 1
        fi
    fi

    current=$(<"$path/brightness")
    if [[ "$current" != "$brightness" ]]; then
        printf '%s\n' "$brightness" > "$path/brightness"
    fi
}

for path in "${LED_PATHS[@]}"; do
    if [[ -w "$path/trigger" ]]; then
        printf 'none\n' > "$path/trigger"
    fi
done

last_modem_error=
last_wifi_error=
last_reported_state=

while true; do
    battery_ready=0
    if systemctl is-active --quiet ssh.service; then
        battery_ready=1
    fi

    wwan_green=0
    wwan_red=0
    if modem_list=$(mmcli --list-modems 2>/dev/null); then
        modem_id=$(printf '%s\n' "$modem_list" \
            | sed -n 's#^[[:space:]]*/org/freedesktop/ModemManager1/Modem/\([0-9][0-9]*\).*#\1#p' \
            | head -n 1)
        if [[ -n "$modem_id" ]]; then
            if modem_info=$(mmcli --modem="$modem_id" --output-keyvalue 2>/dev/null); then
                modem_state=$(printf '%s\n' "$modem_info" \
                    | awk -F ': ' '$1 == "modem.generic.state" { print $2; exit }')
                failed_reason=$(printf '%s\n' "$modem_info" \
                    | awk -F ': ' '$1 == "modem.generic.state-failed-reason" { print $2; exit }')
                if [[ -z "$modem_state" ]]; then
                    wwan_red=1
                    if [[ "$last_modem_error" != "ModemManager returned no modem state" ]]; then
                        printf 'openstick-led-status: ModemManager returned no modem state\n' >&2
                        last_modem_error="ModemManager returned no modem state"
                    fi
                elif [[ "$failed_reason" != "sim-missing" && \
                      ( "$modem_state" == "registered" || "$modem_state" == "connected" ) ]]; then
                    wwan_green=1
                    last_modem_error=
                else
                    wwan_red=1
                    last_modem_error=
                fi
            else
                wwan_red=1
                if [[ "$last_modem_error" != "Could not query modem state" ]]; then
                    printf 'openstick-led-status: Could not query modem state; showing WAN red\n' >&2
                    last_modem_error="Could not query modem state"
                fi
            fi
        else
            last_modem_error=
        fi
    else
        if [[ "$last_modem_error" != "ModemManager is unavailable" ]]; then
            printf 'openstick-led-status: ModemManager is unavailable\n' >&2
            last_modem_error="ModemManager is unavailable"
        fi
    fi

    wifi_ready=0
    if wifi_state=$(nmcli --get-values GENERAL.STATE device show "$WIFI_INTERFACE" 2>/dev/null); then
        wifi_state=${wifi_state%% *}
        if [[ "$wifi_state" =~ ^[0-9]+$ ]]; then
            wifi_state_number=$((10#$wifi_state))
            if (( wifi_state_number >= 30 && wifi_state_number < 120 )); then
                wifi_ready=1
            fi
            last_wifi_error=
        else
            if [[ "$last_wifi_error" != "NetworkManager returned an invalid Wi-Fi device state" ]]; then
                printf 'openstick-led-status: NetworkManager returned an invalid Wi-Fi device state for %s\n' \
                    "$WIFI_INTERFACE" >&2
                last_wifi_error="NetworkManager returned an invalid Wi-Fi device state"
            fi
        fi
    else
        if [[ "$last_wifi_error" != "Could not read Wi-Fi device state" ]]; then
            printf 'openstick-led-status: Could not read Wi-Fi device state for %s\n' \
                "$WIFI_INTERFACE" >&2
            last_wifi_error="Could not read Wi-Fi device state"
        fi
    fi

    set_led 0 "$battery_ready"
    set_led 1 0
    set_led 2 "$wwan_green"
    set_led 3 "$wwan_red"
    set_led 4 "$wifi_ready"
    set_led 5 0

    state="battery=$battery_ready wwan-green=$wwan_green wwan-red=$wwan_red wifi=$wifi_ready"
    if [[ "$state" != "$last_reported_state" ]]; then
        printf 'openstick-led-status: %s\n' "$state"
        last_reported_state=$state
    fi

    sleep "$POLL_INTERVAL"
done
