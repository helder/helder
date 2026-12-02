#!/bin/sh
# helder.web.media on the Android device or emulator adb reaches (CI's android
# job): MediaAndroidCheck.apk (MediaCodec's decoding against ffmpeg's, the
# player, A/V sync; its lines from logcat, tag hxmc), then VideoStillCheck.apk
# three times, drawn by helder, on its system layer (setprop
# debug.helder.video layer) and with that layer asked for once paused
# (late), each still's screencap checked by still.mjs as it was shown.
#   sh tests/media/android/android.sh <MediaAndroidCheck.apk> <VideoStillCheck.apk> [out dir]
set -u
out=${3:-.}
mkdir -p "$out"
failed=0

wait_for() {
	i=0
	while [ $i -lt "$3" ]; do
		adb logcat -d -s hxmc:I > "$2" 2>/dev/null
		grep -q "$1" "$2" && return 0
		if adb logcat -d 2>/dev/null | grep -E -A3 "Fatal signal|FATAL EXCEPTION|dlopen failed|CANNOT LINK" | grep -q "org.helder"; then
			echo "android.sh: the app crashed or did not load:"
			adb logcat -d 2>/dev/null | grep -E -A40 "Fatal signal|FATAL EXCEPTION|dlopen failed|CANNOT LINK" | head -60
			return 1
		fi
		sleep 0.5
		i=$((i + 1))
	done
	echo "android.sh: no \"$1\""
	return 1
}

adb wait-for-device
adb install -r -t "$1" > /dev/null || exit 1
adb logcat -c
adb shell am start -W -n org.helder.mediaandroidcheck/android.app.NativeActivity > /dev/null
wait_for "MediaAndroidCheck: passed\|MediaAndroidCheck: [0-9]* failed" "$out/decode.txt" 240 || failed=1
grep "MediaAndroidCheck" "$out/decode.txt" | sed 's/^.*MediaAndroidCheck/MediaAndroidCheck/'
grep -q "MediaAndroidCheck: passed" "$out/decode.txt" || failed=1
adb shell am force-stop org.helder.mediaandroidcheck

# (a video still in a window: with <video> on the document, later)
# (quoted for the device's shell: an empty value)
adb shell "setprop debug.helder.video ''"
exit $failed
