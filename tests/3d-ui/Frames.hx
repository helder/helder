import helder.app.ui.UiWindow;

// A window's frame read back after a few, checked, the run ended: what the
// window checks of 3d-ui share
class Frames {
	public static function check(f:(px:haxe.io.Bytes, width:Int) -> Array<{what:String, ok:Bool}>):UiWindow->Void
		return w -> {
			var frames = 0;
			w.onFrame = () -> {
				frames++;
				w.page.requestFrame();
				if (frames == 3) w.capture = last = haxe.io.Bytes.alloc(w.window.width * w.window.height * 4);
				else if (frames == 4) {
					var failed = 0;
					for (c in f(last, w.window.width))
						if (!c.ok) {
							failed++;
							Sys.println('FAIL: ${c.what}');
						}
					Sys.println(failed == 0 ? "ok" : '$failed failed');
					Sys.exit(failed == 0 ? 0 : 1);
				}
			};
		};

	static var last:haxe.io.Bytes = haxe.io.Bytes.alloc(0);

	static function at(px:haxe.io.Bytes, w:Int, x:Int, y:Int):Array<Int> {
		var k = Std.int(w / 240);
		var o = ((y * k) * w + x * k) * 4;
		return [px.get(o), px.get(o + 1), px.get(o + 2)];
	}

	public static function white(px:haxe.io.Bytes, w:Int, x:Int, y:Int):Bool {
		var c = at(px, w, x, y);
		return c[0] > 240 && c[1] > 240 && c[2] > 240;
	}

	public static function red(px:haxe.io.Bytes, w:Int, x:Int, y:Int):Bool {
		var c = at(px, w, x, y);
		return c[0] > 200 && c[1] < 60 && c[2] < 60;
	}

	public static function bright(px:haxe.io.Bytes, w:Int, x:Int, y:Int):Bool {
		var c = at(px, w, x, y);
		return c[0] + c[1] + c[2] > 300;
	}
}
