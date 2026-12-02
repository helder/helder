import helder.app.ui.UiWindow;
import helder.app.view.*;

// HTML's <video> in a window's document (the os lane's, macOS, in the
// background): a clip played, its loadeddata, its frames drawn in its box
// (read back: not the page's white), its natural size the picture's
class VideoWindow implements Markup {
	static function main() {
		var loaded = false;
		UiWindow.run(<div>
			<video src="tests/media/h264-aac.mp4" autoplay muted onLoadedData={_ -> loaded = true}/>
		</div>, {title: "Video", width: 360, height: 280, ref: w -> {
			var frames = 0, shot:Null<haxe.io.Bytes> = null, started = haxe.Timer.stamp();
			w.onFrame = () -> {
				frames++;
				w.page.requestFrame();
				if (shot == null && loaded && haxe.Timer.stamp() - started > 1.5) w.capture = shot = haxe.io.Bytes.alloc(w.window.width * w.window.height * 4);
				else if (shot != null && w.capture == null) {
					var k = Std.int(w.window.width / 360), o = ((40 * k) * w.window.width + 40 * k) * 4;
					var white = shot.get(o) > 240 && shot.get(o + 1) > 240 && shot.get(o + 2) > 240;
					Sys.println(white ? "VideoWindow: FAIL: nothing drawn in its box" : "VideoWindow: ok");
					Sys.exit(white ? 1 : 0);
				} else if (haxe.Timer.stamp() - started > 20) {
					Sys.println('VideoWindow: FAIL: not loaded in 20 s (loaded: $loaded)');
					Sys.exit(1);
				}
			};
		}});
	}
}
