import haxe.DynamicAccess;
import helder.engine.css.CssMedia;
import sys.FileSystem;
import sys.io.File;

// Media features against WPT's css/mediaqueries (fixtures/mediaqueries.json,
// import-mediaqueries.mjs): each query known or unknown as its test says
// (known: `q, not all and q` matches), in a desktop window's context (a mouse
// that hovers, the system's preferences at their defaults). A case is
// required unless mediaqueries-manifest.json's `pending` says why.
class CssMediaCheck {
	static final here = "tests/css";
	static final DESKTOP:CssMediaContext = {
		type: "screen",
		width: 800,
		height: 600,
		resolution: 1,
		color: 8,
		scheme: "light",
		prefs: {
			pointer: "fine",
			anyPointer: "fine",
			hover: "hover",
			anyHover: "hover",
			reducedMotion: false,
			contrast: "no-preference",
			forcedColors: false,
			invertedColors: false
		}
	};

	static function main() {
		var bless = Sys.getEnv("BLESS") == "1";
		var data:Dynamic = haxe.Json.parse(File.getContent('$here/fixtures/mediaqueries.json'));
		var manifestFile = '$here/mediaqueries-manifest.json';
		var manifest:Dynamic = FileSystem.exists(manifestFile) ? haxe.Json.parse(File.getContent(manifestFile)) : {schema: 1, pending: {}};
		var pending = new Map<String, String>();
		var groups:DynamicAccess<Array<String>> = manifest.pending ?? {};
		for (why => keys in groups) for (k in keys) pending.set(k, why);
		var pass = 0, failures = [], fixed = [], next = new Map<String, String>(), seen = new Map<String, Bool>();
		var cases:Array<Dynamic> = data.cases;
		for (c in cases) {
			var key:String = c.query;
			if (seen.exists(key)) continue;
			seen.set(key, true);
			var why = try check(c.query, c.known) catch (e:Dynamic) 'threw $e';
			var reason = pending.get(key);
			if (why == null) {
				pass++;
				if (reason != null) fixed.push(key);
			} else {
				next.set(key, reason ?? why);
				if (reason == null) failures.push('$key: $why');
			}
		}
		var total = Lambda.count(seen);
		Sys.println('css media queries: $pass of $total cases pass, ${total - pass} pending; ${failures.length} required failing, ${fixed.length} pending passing');
		if (bless) {
			var by = new Map<String, Array<String>>();
			for (k => w in next) {
				if (!by.exists(w)) by.set(w, []);
				by[w].push(k);
			}
			var ws = [for (w in by.keys()) w];
			ws.sort(Reflect.compare);
			var b = new StringBuf();
			b.add('{\n\t"schema": 1,\n\t"pending": {\n');
			for (i in 0...ws.length) {
				var ks = by[ws[i]];
				ks.sort(Reflect.compare);
				b.add('\t\t${haxe.Json.stringify(ws[i])}: [\n');
				for (j in 0...ks.length) b.add('\t\t\t${haxe.Json.stringify(ks[j])}${j + 1 < ks.length ? "," : ""}\n');
				b.add('\t\t]${i + 1 < ws.length ? "," : ""}\n');
			}
			b.add('\t}\n}\n');
			File.saveContent(manifestFile, b.toString());
			return;
		}
		for (f in failures) Sys.println('  required: $f');
		for (f in fixed) Sys.println('  passes, still pending (BLESS=1): $f');
		if (failures.length > 0 || fixed.length > 0) Sys.exit(1);
	}

	// (null when the query is known or unknown as the test says; else why not)
	static function check(query:String, known:Bool):Null<String> {
		var is = CssMedia.text('$query, not all and $query').matches(DESKTOP);
		return is == known ? null : is ? "known" : "unknown";
	}
}
