import helder.ui.*;
import helder.ui.draw.*;
import helder.view.*;

// The CPU's canvas (helder.ui.draw.soft) timed against the GPU on the same
// scenes (DrawFrame: HELDER_SOFT=1 for the CPU's): a frame painted and
// read back, the scene laid out once before, the least of RUNS frames
// (the first one, glyphs rasterized and images taken, printed apart):
//   SoftBench
// the sample UI.
class SoftBench {
	static inline var RUNS = 20;

	static function main() {
		for (f in ["src/helder/text/fonts/Inter.ttf"])
			helder.text.SystemFonts.get().add(sys.io.File.getBytes(f));
		var out = [];
		function scene(name:String, w:Int, h:Int, scale:Float, build:Ui->Void) {
			var ui = new Ui(new helder.ui.EngineText(), w, h);
			ui.scale = scale;
			build(ui);
			ui.update();
			Clock.finish();
			ui.update();
			var f = new DrawFrame(Math.round(w * scale), Math.round(h * scale));
			f.scale = scale;
			f.groups = true;
			var t0 = haxe.Timer.stamp();
			var px = f.draw(ui);
			var first = haxe.Timer.stamp() - t0, best = 1e9;
			for (i in 0...RUNS) {
				var t = haxe.Timer.stamp();
				f.draw(ui, px);
				best = Math.min(best, haxe.Timer.stamp() - t);
			}
			out.push('$name ${Math.round(w * scale)}x${Math.round(h * scale)}: ${ms(best)} ms (first ${ms(first)})');
			Sys.println('SoftBench ($f): ${out[out.length - 1]}');
			f.dispose();
		}
		scene("sample", 480, 320, 1, ui -> Sample.build(ui.root));
	}

	static function ms(s:Float):Float
		return Math.round(s * 10000) / 10;
}
