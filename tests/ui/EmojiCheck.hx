import haxe.io.Bytes;
import helder.gfx.*;
import helder.core.*;
import helder.app.os.*;
import helder.engine.ui.*;
import helder.app.ui.*;
import helder.engine.ui.draw.*;
import helder.web.image.*;
import helder.web.image.png.PngDecoder;

// Colour emoji drawn by helder.engine.ui.draw headless (Noto Color Emoji's bitmaps:
// a heart with VS16, a thumbs up with a skin tone, a flag;
// bun run test ui-draw) against emoji.png, Chromium drawing the same at the same
// place (emoji-ref.mjs): a pixel matches within TOLERANCE, at most MAX_OFF
// of them may not. Where the system has another colour emoji font instead
// (Apple Color Emoji's sbix bitmaps on macOS, Segoe UI Emoji's COLR layers
// on Windows: CI), the same text must come out in colour (no golden
// image). Without any it says so and passes.
//   EmojiCheck <emoji.png> <out.png>
class EmojiCheck {
	static inline var W = 200;
	static inline var H = 64;
	static inline var TOLERANCE = 48;
	static inline var MAX_OFF = 0.02;

	static function main() {
		var args = Sys.args();
		var text = new helder.engine.ui.EngineText();
		var family = "";
		for (f in ["Noto Color Emoji", "Apple Color Emoji", "Segoe UI Emoji"]) {
			var face = helder.engine.text.SystemFonts.get().match(f);
			if (family == "" && face != null && face.family == f && face.hasColor) family = f;
		}
		if (family == "") {
			Sys.println("EmojiCheck: no colour emoji font, skipped");
			return;
		}
		var f = new DrawFrame(W, H);
		var p = text.layout("❤️\u{1F44D}\u{1F3FD}\u{1F1E7}\u{1F1EA}", new Font(family, 32, 400, false, 1.25), Math.NaN);
		// (the first line's top at 10: its baseline at 41)
		var pixels = f.paint(c -> c.text(p, 10, 10, W, Left, Color.BLACK));
		f.dispose();
		sys.io.File.saveBytes(args[1], Png.encode(pixels, W, H));
		var golden = family == "Noto Color Emoji";
		var want = golden ? PngDecoder.decode(sys.io.File.getBytes(args[0])) : {width: W, height: H, rgba: pixels};
		var diff = ImageDiff.of(pixels, want.rgba, W, H, TOLERANCE), colored = 0;
		for (i in 0...W * H) {
			// (a colour: channels apart)
			var r0 = pixels.get(4 * i), g0 = pixels.get(4 * i + 1), b0 = pixels.get(4 * i + 2);
			if (Math.max(r0, Math.max(g0, b0)) - Math.min(r0, Math.min(g0, b0)) > 80) colored++;
		}
		var ok = diff.within(MAX_OFF) && colored > 300;
		Sys.println('EmojiCheck: $family: ${ok ? "ok" : "FAILED"} (' + (golden ? '$diff; ' : "") + '$colored coloured)');
		Sys.exit(ok ? 0 : 1);
	}
}
