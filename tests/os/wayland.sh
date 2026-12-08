#!/bin/sh
# The wayland lane's runs under a headless weston (pixman, its own runtime
# directory), at scale 1 and 2: tests/os/WaylandCheck.hx.
# Then, given, the compositor's scrolling in a window (AsyncScrollWindowCheck),
# and a layer's animation while the program blocks (its --anim); the
# system's layers (WaylandLayersWindowCheck: subsurfaces) under a weston of
# their own, its kiosk shell (the window fullscreen at the output's
# corner, 400 x 300 points), at scale 1 (textured, layers, stall) and 2
# (textured, layers); a window drawn on the CPU (SoftWaylandCheck: wl_shm
# frames, the screenshot's pixels). Each run within 120 s: a hang fails it.
#   wayland.sh <WaylandCheck> <out dir> [AsyncScrollWindowCheck [WaylandLayersWindowCheck [SoftWaylandCheck]]]
set -e
test=$1; out=$2; async=$3; layers=$4; soft=$5
mkdir -p "$out"
export XDG_RUNTIME_DIR=$(mktemp -d)
export LIBGL_ALWAYS_SOFTWARE=1
status=0
for scale in 1 2; do
	sock=helder-wl-$scale
	weston --backend=headless --renderer=pixman --socket=$sock --width=1280 --height=860 --scale=$scale --debug > "$out/weston-$scale.log" 2>&1 &
	w=$!
	i=0
	while [ ! -S "$XDG_RUNTIME_DIR/$sock" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
	WAYLAND_DISPLAY=$sock timeout 120 "$test" $scale || status=1
	if [ -n "$soft" ]; then
		WAYLAND_DISPLAY=$sock timeout 120 "$soft" || status=1
	fi
	if [ -n "$async" ] && [ $scale = 1 ]; then
		WAYLAND_DISPLAY=$sock timeout 120 "$async" || status=1
		WAYLAND_DISPLAY=$sock timeout 120 "$async" --anim || status=1
	fi
	kill $w 2> /dev/null || true
	wait $w 2> /dev/null || true
	if [ -n "$layers" ]; then
		sock=helder-wl-layers-$scale
		weston --backend=headless --renderer=pixman --shell=kiosk-shell.so --socket=$sock --width=400 --height=300 --scale=$scale --debug > "$out/weston-layers-$scale.log" 2>&1 &
		w=$!
		i=0
		while [ ! -S "$XDG_RUNTIME_DIR/$sock" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
		# (textured and layers timed at scale 1 alone, stall there only)
		for m in textured layers stall; do
			[ $m = stall ] && [ $scale = 2 ] && continue
			case $m in textured) e=0 ;; stall) e=stall ;; *) e= ;; esac
			q=--quick
			[ $scale = 1 ] && [ $m != stall ] && q=
			HELDER_SYSTEM_LAYERS=$e WAYLAND_DISPLAY=$sock timeout 120 "$layers" "$out/layers-$scale" $m $q || status=1
		done
		kill $w 2> /dev/null || true
		wait $w 2> /dev/null || true
	fi
done
rm -rf "$XDG_RUNTIME_DIR"
exit $status
