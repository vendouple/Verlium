#!/usr/bin/env bash
# Run only on an isolated Linux runner. Boot a new AVD and target its serial explicitly.
set -euo pipefail
: "${ANDROID_HOME:?}" "${RUNNER_TEMP:?}"
[[ ${RUNNER_ENVIRONMENT:-} == github-hosted ]] || { echo 'Use a fresh GitHub-hosted runner'; exit 1; }
export ANDROID_AVD_HOME="$RUNNER_TEMP/verlium-avd"
mkdir -p "$ANDROID_AVD_HOME"
image='system-images;android-34;google_apis;x86_64'
emulator="$ANDROID_HOME/emulator/emulator"
tools="$ANDROID_HOME/cmdline-tools/latest/bin"
app=dev.verlium.verlium
port=5556
serial="emulator-$port"
device() { "$ANDROID_HOME/platform-tools/adb" -s "$serial" "$@"; }

fixture=android/app/src/main/res/mipmap-mdpi/ic_launcher.png
flutter build apk --debug --no-pub --target-platform android-x64 --target tool/companion_smoke.dart \
  --dart-define="SHARE_BYTES=$(wc -c < "$fixture")"
"$tools/sdkmanager" 'emulator' "$image" >/dev/null
echo no | "$tools/avdmanager" create avd -n verlium -k "$image"
if [[ ! -w /dev/kvm ]]; then
  sudo setfacl -m "u:$(id -un):rw" /dev/kvm
fi
"$emulator" -avd verlium -port "$port" -no-window -no-snapshot -no-boot-anim -no-audio \
  -gpu swiftshader_indirect -no-metrics > "$RUNNER_TEMP/emulator.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
for _ in {1..120}; do
  if ! kill -0 "$pid" 2>/dev/null; then tail -50 "$RUNNER_TEMP/emulator.log"; exit 1; fi
  if device shell getprop sys.boot_completed 2>/dev/null | grep -q 1; then break; fi
  sleep 2
done
device shell getprop sys.boot_completed | grep -q 1
device shell input keyevent 82
device install build/app/outputs/flutter-apk/app-debug.apk

wait_for_marker() {
  local log="$RUNNER_TEMP/flutter.log"
  for _ in {1..60}; do
    device logcat -d -s flutter:I AndroidRuntime:E > "$log"
    if grep -Fq 'VERLIUM_CHECK failed' "$log"; then break; fi
    if grep -Fq "VERLIUM_CHECK $1" "$log"; then echo "Verified $1"; return; fi
    sleep 1
  done
  tail -60 "$log"
  return 1
}

share() {
  device shell am start -W -a android.intent.action.SEND -t text/plain --es android.intent.extra.TEXT "$1" -p "$app"
}

# Give the app a temporary URI grant to one real file, without a broad media permission.
share_image() {
  local collection=content://media/external/images/media id uri
  device shell content insert --uri "$collection" --bind _display_name:s:VerliumShare.png --bind mime_type:s:image/png
  id=$(device shell content query --uri "$collection" --projection _id:_display_name |
    sed -nE 's/.*_id=([0-9]+), _display_name=VerliumShare\.png.*/\1/p')
  [[ $id =~ ^[0-9]+$ ]] || { echo 'Could not create the test image'; return 1; }
  uri="$collection/$id"
  device shell -T content write --uri "$uri" < "$fixture"
  device shell am start -W -n "$app/.MainActivity" -a android.intent.action.SEND -t image/png \
    -d "$uri" --grant-read-uri-permission --eu android.intent.extra.STREAM "$uri" --es android.intent.extra.TEXT image
}

# Open the actual notification so the PendingIntent, not just the action string, is exercised.
tap_notification() {
  local position
  device shell cmd statusbar expand-notifications
  for _ in {1..5}; do
    if device shell uiautomator dump --compressed /sdcard/notification.xml >/dev/null; then
      if position=$(device exec-out cat /sdcard/notification.xml | python3 -c '
import re, sys, xml.etree.ElementTree as ET
for node in ET.parse(sys.stdin).iter("node"):
    if "Verlium" in node.get("text", "") and "Quick capture" in node.get("text", ""):
        left, top, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
        print((left+right)//2, (top+bottom)//2)
        sys.exit(0)
sys.exit(1)'); then
        device shell input tap "${position% *}" "${position#* }"
        return
      fi
    fi
    sleep 1
  done
  echo 'Quick capture was not visible in the notification shade'
  return 1
}
# Cold start, followed by a second share while the first dialog is still open.
share first
wait_for_marker 'opened 1'
share second
device shell pm grant "$app" android.permission.POST_NOTIFICATIONS
device shell input keyevent BACK
wait_for_marker 'opened 2'
device shell cmd notification list | grep -F "$app|310|"
device shell run-as "$app" cat shared_prefs/widget.xml | grep -F '1 open task'
share_image
device shell input keyevent BACK
wait_for_marker 'opened 3'
device shell input keyevent BACK
tap_notification
wait_for_marker 'opened 4'
device shell input keyevent BACK
wait_for_marker passed
device shell run-as "$app" cat shared_prefs/widget.xml | grep -F 'Sign in to view tasks'
notifications=$(device shell cmd notification list)
if grep -Fq "$app|310|" <<<"$notifications"; then echo 'Shortcut still active after sign out'; exit 1; fi
