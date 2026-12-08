import helder.core.dev.Keep;
import helder.gfx.*;
import helder.core.*;
import helder.app.os.*;
import hxmc.Platform;

// helder dev's host without a dev server (helder/tools/cli/README.md, "The dev loop";
// bun run test dev-host: tests/os/dev/dev-host.mjs, the builds shared libraries
// run by helder.tools.dev.DevHost): built as the app
// (-D devhost_version=1, -D hxmc.dev-host) and as dylibs of later versions
// (-D hxmc.shared, 2, 3), which the running build hands over to in turn
// (HXMC_DEV_NEXT, a second after its first frame: Hot). Each build draws the
// cube and prints its version, a count kept across builds (keep: the
// snapshot), the process and the host's view: the same process and view,
// the count one more each time.
class DevHostCheck {
	static function main() {
		var version = haxe.macro.Compiler.getDefine("devhost_version");
		var state = keep("state", () -> {n: 0});
		state.n++;
		var w = new Window({title: "DevHostCheck", width: 320, height: 240});
		var device = Device.create(w.surface);
		var cube = new Cube(device);
		var start = Sys.time(), frames = 0;
		App.run(() -> {
			var enc = device.beginFrame();
			if (enc == null) return;
			cube.draw(enc, Scene.ANGLE + (Sys.time() - start) * 0.5);
			device.endFrame();
			frames++;
			if (frames == 10) {
				// (the window's view: iOS, macOS; the HWND: Windows; the X11 window: Linux)
				var view = helder.core.dev.Hosted.get(Platform.os() == 2 ? helder.core.dev.Hosted.UI_WINDOW : Platform.os() == 0 ? helder.core.dev.Hosted.X11_WINDOW : helder.core.dev.Hosted.UI_VIEW);
				Sys.println('DevHostCheck: v$version n=${state.n} pid=${helder.core.dev.Hosted.pid()} view=${haxe.Int64.toStr(view.toI64())} ${device.width}x${device.height}');
			}
		}, e -> {});
	}
}
