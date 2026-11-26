import haxe.DynamicAccess;
import helder.css.CssGrammars;
import helder.css.CssTerm;
import helder.css.CssValues;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// helder.css's values against WPT's cases (fixtures/values.json) and
// css-parsing-tests' colours (fixtures/colors), natively (bun run test css):
// each case is required to pass unless values-manifest.json's `pending`
// gives why; a pending case that passes fails the run too, until BLESS=1
// requires it. BLESS=1 writes the pending cases (a reason kept while the
// case still fails) and the counts in tests/css/README.md; SHOW=1 prints
// each failure.
//
// valid: the value parses and serializes to the expected text (any of a
// list; numbers within the row's epsilon); invalid: it doesn't parse;
// computed: it parses and computes to the expected text (no layout, the
// default context: 16px fonts, an 800x600 viewport, black); inherits: the
// table's inherited flag, the initial value computed; colors: the colour
// computed, or rejected where the expected is null.
class CssValuesCheck {
	static final here = "tests/css";
	static final rows = new Array<{key:String, module:String, ok:Bool, got:String, why:String, want:String}>();
	static var want = "";

	static function main() {
		var bless = Sys.getEnv("BLESS") == "1", show = Sys.getEnv("SHOW") == "1";
		var manifestFile = '$here/values-manifest.json';
		var manifest:Dynamic = FileSystem.exists(manifestFile) ? haxe.Json.parse(File.getContent(manifestFile)) : {schema: 1, pending: {}};
		// (the manifest groups its cases by why; a case's own detail is the check's, SHOW=1)
		var groups:DynamicAccess<Array<String>> = manifest.pending;
		var pending = new Map<String, String>();
		for (why => keys in groups) for (k in keys) pending.set(k, why);
		var values:Dynamic = haxe.Json.parse(File.getContent('$here/fixtures/values.json'));
		var props:DynamicAccess<DynamicAccess<Array<Array<Dynamic>>>> = values.properties;
		var names = props.keys();
		names.sort(Reflect.compare);
		for (name in names) {
			var p = CssGrammars.property(name);
			var module = p == null ? "css-variables-1" : p.module;
			var kinds = props.get(name);
			for (r in kinds.get("valid") ?? []) valid(name, module, r);
			for (r in kinds.get("invalid") ?? []) invalid(name, module, r);
			for (r in kinds.get("computed") ?? []) computed(name, module, r);
			for (r in kinds.get("shorthand") ?? []) add('shorthand $name: ${r[0]}', module, false, "", "shorthand: longhands not expanded yet; its longhands' values");
			for (r in kinds.get("inherits") ?? []) inherits(name, module, r);
		}
		var colorFiles = [for (f in FileSystem.readDirectory('$here/fixtures/colors')) if (f.endsWith(".json")) f];
		colorFiles.sort(Reflect.compare);
		for (f in colorFiles) {
			var pairs:Array<Dynamic> = haxe.Json.parse(File.getContent('$here/fixtures/colors/$f'));
			var k = 0;
			while (k + 1 < pairs.length) {
				color(f, pairs[k], pairs[k + 1]);
				k += 2;
			}
		}

		var failures = [], fixed = [], next = new Map<String, String>();
		var counts = new Map<String, {pass:Int, pending:Int}>();
		for (r in rows) {
			var c = counts.get(r.module) ?? {pass: 0, pending: 0};
			counts.set(r.module, c);
			var reason = pending.get(r.key);
			if (r.ok) {
				c.pass++;
				if (reason != null) fixed.push(r.key);
			} else {
				c.pending++;
				next.set(r.key, reason ?? r.why.split("; ")[0]);
				if (reason == null) failures.push('${r.key}: ${r.why}');
			}
			if (show && !r.ok) Sys.println('  ${r.key}: ${r.why}${r.want != "" ? " (want " + r.want + ")" : ""}');
		}
		var modules = [for (m in counts.keys()) m];
		modules.sort(Reflect.compare);
		var pass = 0, total = 0;
		for (m in modules) {
			pass += counts[m].pass;
			total += counts[m].pass + counts[m].pending;
		}
		Sys.println('css values: $pass of $total cases pass, ${total - pass} pending; ${failures.length} required failing, ${fixed.length} pending passing');
		if (bless) {
			var byWhy = new Map<String, Array<String>>();
			for (k => why in next) {
				if (!byWhy.exists(why)) byWhy.set(why, []);
				byWhy[why].push(k);
			}
			var whys = [for (w in byWhy.keys()) w];
			whys.sort(Reflect.compare);
			var b = new StringBuf();
			b.add('{\n\t"schema": 1,\n\t"pending": {\n');
			for (n in 0...whys.length) {
				var keys = byWhy[whys[n]];
				keys.sort(Reflect.compare);
				b.add('\t\t${haxe.Json.stringify(whys[n])}: [\n');
				for (j in 0...keys.length) b.add('\t\t\t${haxe.Json.stringify(keys[j])}${j + 1 < keys.length ? "," : ""}\n');
				b.add('\t\t]${n + 1 < whys.length ? "," : ""}\n');
			}
			b.add('\t}\n}\n');
			File.saveContent(manifestFile, b.toString());
			report(modules, counts, next);
			return;
		}
		for (f in failures.slice(0, 40)) Sys.println('  required: $f');
		for (f in fixed.slice(0, 40)) Sys.println('  passes, still pending (BLESS=1): $f');
		if (failures.length > 0 || fixed.length > 0) Sys.exit(1);
	}

	static function add(key:String, module:String, ok:Bool, got:String, why:String) {
		var k = key, n = 2;
		while (seen.exists(k)) k = '$key #${n++}';
		seen.set(k, true);
		rows.push({key: k, module: module, ok: ok, got: got, why: why, want: want});
		want = "";
	}

	static final seen = new Map<String, Bool>();

	static function valid(name:String, module:String, r:Array<Dynamic>) {
		var custom = name == "--*";
		var prop:String = custom ? r[0] : name, value:String = r[custom ? 1 : 0], expected:Dynamic = r[custom ? 2 : 1], eps:Null<Float> = r[custom ? 4 : 3];
		var key = 'valid $prop: $value';
		var v = CssValues.parse(prop, value);
		if (v == null) return add(key, module, false, "", reason(prop, value, "rejected"));
		var got = CssValues.serialize(prop, v);
		want = haxe.Json.stringify(expected ?? value);
		var ok = matches(got, expected ?? value, eps);
		add(key, module, ok, got, ok ? "" : reason(prop, value, 'serializes as ${haxe.Json.stringify(got)}'));
	}

	static function invalid(name:String, module:String, r:Array<Dynamic>) {
		var custom = name == "--*";
		var prop:String = custom ? r[0] : name, value:String = r[custom ? 1 : 0];
		var v = CssValues.parse(prop, value);
		add('invalid $prop: $value', module, v == null, "", v == null ? "" : reason(prop, value, 'accepted as ${haxe.Json.stringify(CssValues.serialize(prop, v))}'));
	}

	static function computed(name:String, module:String, r:Array<Dynamic>) {
		var custom = name == "--*";
		var prop:String = custom ? r[0] : name, value:String = r[custom ? 1 : 0], expected:Dynamic = r[custom ? 2 : 1], eps:Null<Float> = r[custom ? 4 : 3];
		var key = 'computed $prop: $value';
		var v = CssValues.parse(prop, value);
		if (v == null) return add(key, module, false, "", reason(prop, value, "rejected"));
		var got = CssValues.compute(prop, v);
		if (got == null) return add(key, module, false, "", "computed: not without the cascade or layout; no computed value");
		want = haxe.Json.stringify(expected ?? value);
		var ok = matches(got, expected ?? value, eps);
		add(key, module, ok, got, ok ? "" : reason(prop, value, 'computes to ${haxe.Json.stringify(got)}', true));
	}

	static function inherits(name:String, module:String, r:Array<Dynamic>) {
		var p = CssGrammars.property(name);
		var key = 'inherits $name';
		if (p == null) return add(key, module, false, "", "inherits: not in the table; none");
		if (p.inherited != r[0]) return add(key, module, false, "", 'inherits: the table differs; inherited ${p.inherited}');
		var initial:Dynamic = r[1];
		if (initial == null) return add(key, module, true, "", "");
		var got = CssValues.compute(name, Wide("initial"));
		var ok = got != null && matches(got, initial, null);
		add(key, module, ok, got ?? "", ok ? "" : got == null ? 'inherits: the initial value is prose or not computed; ${haxe.Json.stringify(p.initial)}' : 'inherits: the initial value computes otherwise; ${haxe.Json.stringify(got)}');
	}

	static function color(file:String, input:String, expected:Null<String>) {
		var key = 'colors $file: $input';
		var v = CssValues.parse("color", input);
		if (expected == null)
			return add(key, "colors", v == null, "", v == null ? "" : reason("color", input, 'accepted as ${haxe.Json.stringify(CssValues.serialize("color", v))}'));
		if (v == null) return add(key, "colors", false, "", reason("color", input, "rejected"));
		var got = CssValues.compute("color", v) ?? "";
		want = expected;
		var ok = matches(got, expected, 1e-3);
		// (where css-parsing-tests and WPT disagree, WPT is the gate: it clamps lab()'s L, lch()'s C and rounds rgb())
		var why = if (ok) "" else if (~/^(ok)?l(ab|ch)\(/.match(expected) && ~/^(ok)?l(ab|ch)\(/.match(got))
			'css-parsing-tests leaves lab() and lch() unclamped (WPT: L in its range, C at least 0); computes to ${haxe.Json.stringify(got)}'
		else if (StringTools.startsWith(expected, "rgb") && near(got, expected, 0.5))
			'css-parsing-tests keeps rgb()\'s fractions (WPT: rounded); computes to ${haxe.Json.stringify(got)}'
		else reason("color", input, 'computes to ${haxe.Json.stringify(got)}', true);
		add(key, "colors", ok, got, why);
	}

	// (why a case fails, by what it needs: the first that applies, then what it got)
	static function reason(prop:String, value:String, got:String, computed = false):String {
		var p = CssGrammars.property(prop);
		var v = value.toLowerCase();
		var need = if (~/color-mix\(|\bfrom\b|light-dark\(|contrast-color\(|device-cmyk\(|alpha\(/.match(v)) "Color 5 (color-mix(), relative colours, light-dark(), contrast-color(), past checkpoint 1's Color 4)"
		else if (~/\b(sibling-index|sibling-count|random|random-item|progress|if|calc-size|anchor|anchor-size|attr|inherit|paint|color-layers)\(|--[a-z][\w-]*\(|-webkit-image-set\(/.match(v)) "drafts past checkpoint 1 (Values 5, Color 6, functions, -webkit-image-set())"
		else if (p != null && p.longhands.length > 0) "shorthand: serialized from its longhands"
		else if (computed && ~/^grid-template|^grid-auto/.match(prop)) "computed: grid tracks need layout"
		else if (computed && v.indexOf("url(") >= 0) "computed: url() made absolute against the test's document"
		else if (computed && (prop == "transform" || StringTools.startsWith(want, "\"matrix"))) "computed: transform as a matrix()"
		else if (computed && ~/currentcolor/.match(v)) "computed: currentcolor, the test's color"
		else if (computed && ~/\d(em|ex|ch|ic|cap|lh|rlh|vw|vh|vmin|vmax|cq\w*|%)\b/.match(v)) "computed: the test's own sizes (font size, containing block)"
		else "differs";
		return '$need; $got';
	}

	// The text against the expected one (or any of a list): numbers within eps when there is one.
	static function matches(got:String, expected:Dynamic, eps:Null<Float>):Bool {
		var list:Array<String> = Std.isOfType(expected, Array) ? expected : [expected];
		for (e in list) if (got == e || eps != null && near(got, e, eps)) return true;
		return false;
	}

	static function near(a:String, b:String, eps:Float):Bool {
		var num = ~/-?(\d+\.?\d*|\.\d+)(e[+-]?\d+)?/i;
		var xs = [], ys = [];
		var sa = num.map(a, m -> {
			xs.push(Std.parseFloat(m.matched(0)));
			"#";
		}), sb = num.map(b, m -> {
			ys.push(Std.parseFloat(m.matched(0)));
			"#";
		});
		if (sa != sb || xs.length != ys.length) return false;
		for (k in 0...xs.length) if (Math.abs(xs[k] - ys[k]) > eps) return false;
		return true;
	}

	static function report(modules:Array<String>, counts:Map<String, {pass:Int, pending:Int}>, next:Map<String, String>) {
		var why = new Map<String, Int>();
		for (r in next) {
			var head = r.split("; ")[0];
			why.set(head, (why.get(head) ?? 0) + 1);
		}
		var heads = [for (h in why.keys()) h];
		heads.sort((a, b) -> why[b] - why[a]);
		var b = new StringBuf();
		var pass = 0, total = 0;
		for (m in modules) {
			pass += counts[m].pass;
			total += counts[m].pass + counts[m].pending;
		}
		b.add('$pass of $total cases pass (${Math.round(pass * 1000 / total) / 10}%), ${total - pass} pending:\n\n');
		b.add("| Module | Pass | Pending |\n| --- | --- | --- |\n");
		for (m in modules) b.add('| $m | ${counts[m].pass} | ${counts[m].pending} |\n');
		b.add("\n| Pending because | Cases |\n| --- | --- |\n");
		for (h in heads) b.add('| $h | ${why[h]} |\n');
		var readme = File.getContent('$here/README.md');
		var start = readme.indexOf("<!-- values -->"), end = readme.indexOf("<!-- /values -->");
		if (start < 0 || end < 0) return;
		File.saveContent('$here/README.md', readme.substr(0, start) + "<!-- values -->\n" + b.toString() + readme.substr(end));
	}
}
