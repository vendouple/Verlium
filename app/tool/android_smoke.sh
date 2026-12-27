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

flutter build apk --debug --no-pub --target-platform android-x64 --target tool/companion_smoke.dart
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
# Cold start, followed by a second share while the first dialog is still open.
share first
wait_for_marker 'opened 1'
share second
device shell pm grant "$app" android.permission.POST_NOTIFICATIONS
device shell input keyevent BACK
wait_for_marker 'opened 2'
device shell cmd notification list | grep -F "$app|310|"
device shell run-as "$app" cat shared_prefs/widget.xml | grep -F '1 open task'
device shell input keyevent BACK
device shell am start -W -n "$app/.MainActivity" -a "$app.CAPTURE"
wait_for_marker 'opened 3'
device shell input keyevent BACK
wait_for_marker passed
device shell run-as "$app" cat shared_prefs/widget.xml | grep -F 'Sign in to view tasks'
notifications=$(device shell cmd notification list)
if grep -Fq "$app|310|" <<<"$notifications"; then echo 'Shortcut still active after sign out'; exit 1; fi
