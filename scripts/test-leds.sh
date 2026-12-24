#!/usr/bin/env bash
set -euo pipefail

LED_CLASS_DIR=${LED_CLASS_DIR:-/sys/class/leds}

LED_LABELS=(battery-green battery-red wwan-green wwan-red wifi-green wifi-red)
LED_GPIOS=(114 115 31 9 7 6)
# Prefer color:function names from the corrected tree; accept names from older trees.
LED_SYSFS_NAMES=(green:battery red:battery green:wan red:wan green:wlan red:wlan)
LED_OLD_SYSFS_NAMES=(red: green: green:_1 green:_2 blue: blue:_1)
LED_OLD_NODES=(red red-sec green green-sec blue blue-sec)
LED_PATHS=()
SAVED_BRIGHTNESS=()
SAVED_TRIGGER=()

find_led_path() {
    local node=$1
    local sysfs_name=$2
    local old_sysfs_name=$3
    local old_node=$4
    local path name

    for name in "$sysfs_name" "$old_sysfs_name"; do
        if [[ -d "$LED_CLASS_DIR/$name" ]]; then
            printf '%s\n' "$LED_CLASS_DIR/$name"
            return 0
        fi
    done

    for path in "$LED_CLASS_DIR"/*; do
        [[ -d "$path" ]] || continue
        name=${path##*/}
        name=${name//_/-}
        if [[ "$name" == "$node" || "$name" == "$old_node" ]]; then
            printf '%s\n' "$path"
            return 0
        fi
    done
    return 1
}

if [[ ! -d "$LED_CLASS_DIR" ]]; then
    printf 'LED sysfs directory not found: %s\n' "$LED_CLASS_DIR" >&2
    exit 1
fi

for ((i = 0; i < ${#LED_LABELS[@]}; i++)); do
    node=${LED_LABELS[i]}
    if ! path=$(find_led_path "$node" "${LED_SYSFS_NAMES[i]}" \
        "${LED_OLD_SYSFS_NAMES[i]}" "${LED_OLD_NODES[i]}"); then
        printf 'Could not find LED "%s" under %s.\nAvailable entries:\n' \
            "$node" "$LED_CLASS_DIR" >&2
        for path in "$LED_CLASS_DIR"/*; do
            [[ -d "$path" ]] && printf '  %s\n' "${path##*/}" >&2
        done
        exit 1
    fi
    if [[ ! -r "$path/brightness" || ! -w "$path/brightness" ]]; then
        printf 'LED brightness is not readable and writable: %s (run with sudo)\n' \
            "$path" >&2
        exit 1
    fi

    LED_PATHS+=("$path")
    SAVED_BRIGHTNESS+=("$(<"$path/brightness")")
    if [[ -r "$path/trigger" ]]; then
        trigger=$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$path/trigger")
        if [[ -z "$trigger" ]]; then
            printf 'Could not determine active trigger for %s\n' "$path" >&2
            exit 1
        fi
        SAVED_TRIGGER+=("$trigger")
    else
        SAVED_TRIGGER+=("")
    fi
    if [[ -e "$path/trigger" && ( ! -r "$path/trigger" || ! -w "$path/trigger" ) ]]; then
        printf 'LED trigger is not readable and writable: %s (run with sudo)\n' \
            "$path" >&2
        exit 1
    fi
done

restore_leds() {
    local status=$?
    local i path

    trap - EXIT INT TERM
    for ((i = 0; i < ${#LED_PATHS[@]}; i++)); do
        path=${LED_PATHS[i]}
        if [[ -n "${SAVED_TRIGGER[i]}" && -w "$path/trigger" ]]; then
            if ! printf '%s\n' "${SAVED_TRIGGER[i]}" > "$path/trigger"; then
                printf 'Failed to restore trigger for %s\n' "${LED_LABELS[i]}" >&2
                status=1
            fi
        fi
        if ! printf '%s\n' "${SAVED_BRIGHTNESS[i]}" > "$path/brightness"; then
            printf 'Failed to restore brightness for %s\n' "${LED_LABELS[i]}" >&2
            status=1
        fi
    done
    exit "$status"
}

trap restore_leds EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for path in "${LED_PATHS[@]}"; do
    if [[ -w "$path/trigger" ]]; then
        printf 'none\n' > "$path/trigger"
    fi
    printf '0\n' > "$path/brightness"
done

printf 'Each LED will light individually. Press Enter after identifying it; Ctrl-C restores the original states.\n'
for ((i = 0; i < ${#LED_PATHS[@]}; i++)); do
    path=${LED_PATHS[i]}
    if [[ -r "$path/max_brightness" ]]; then
        brightness=$(<"$path/max_brightness")
    else
        brightness=1
    fi
    printf '%s\n' "$brightness" > "$path/brightness"
    printf '[%d/%d] %s (GPIO %s, sysfs name: %s) is ON.\n' \
        "$((i + 1))" "${#LED_PATHS[@]}" "${LED_LABELS[i]}" \
        "${LED_GPIOS[i]}" "${path##*/}"
    read -r -p 'Press Enter to turn it off and continue...' _
    printf '0\n' > "$path/brightness"
done

printf 'LED test complete; restoring the original LED states.\n'
