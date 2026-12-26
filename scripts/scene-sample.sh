#!/bin/bash
set -eu
d=${SIMULATOR_UDID:?Set SIMULATOR_UDID to a booted test simulator}
out=$1
mkdir -p "$out"
if [ -f "$out/started" ]; then
    echo "Choose an unused directory for each run" >&2
    exit 1
fi
date -u > "$out/started"
xcrun simctl install "$d" "$2"
for scene in ${SCENES:-plain night dem aerial}; do
 case $scene in
 still) args="-plainPreview -zs.weather.sceneEngine B -zs.weather.stillScene YES";;
 home) args="-homePreview -zs.weather.viewMode overview";;
 storm) args="-terrainPreview -terrainClean -engineB storm";;
 coast) args="-terrainPreview -terrainClean -engineB coast";;
 sunset) args="-terrainPreview -terrainClean -engineB sunset";;
 plain) args="-plainPreview -zs.weather.sceneEngine B";;
 night) args="-terrainPreview -terrainClean -engineB night";;
 aerial) args="-terrainPreview -terrainClean -engineA coast";;
 dem) args="-terrainPreview -terrainClean -engineC sunset";;
 *) echo "Unknown scene: $scene" >&2; exit 1;;
 esac
 pid=$(xcrun simctl launch --terminate-running-process "$d" com.zhisheng.weather -atmospherePreview $args | awk '{print $NF}')
 test -n "$pid"
 echo "$scene $pid"
 for i in $(seq 1 "${SAMPLES:-20}"); do
 sleep 5
 date +%s >> "$out/$scene.time"
 ps -p "$pid" -o %cpu=,rss= >> "$out/$scene.txt"
 if [ "$i" = 6 ]; then
   xcrun simctl io "$d" screenshot "$out/$scene-early.png"
 fi
 if [ "$i" = "${SAMPLES:-20}" ]; then
   xcrun simctl io "$d" screenshot "$out/$scene.png"
   sips -Z 800 "$out/$scene.png" --out "$out/$scene-sm.png" >/dev/null
 fi
 done
done
xcrun simctl terminate "$d" com.zhisheng.weather
date -u > "$out/finished"
