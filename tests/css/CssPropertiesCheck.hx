import haxe.DynamicAccess;
import helder.core.css.Css;
import helder.engine.css.CssCascade;
import helder.engine.css.CssSheet;
import helder.engine.css.CssSyntax;
import helder.engine.dom.Dom;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// @property and registered custom properties against WPT's
// css-properties-values-api (fixtures/properties.json, import-properties.mjs):
// each @property's descriptors as CSSOM reads them (an invalid syntax or
// inherits ignored, * and true; an invalid initial-value dropping the rule),
// a registered property's computed value on an element (none where the
// rule isn't), and registerProperty()'s syntax and initial value checks.
// A case is required unless properties-manifest.json's `pending` says why.
class CssPropertiesCheck {
	static final here = "tests/css";

	static function main() {
		var bless = Sys.getEnv("BLESS") == "1";
		var data:Dynamic = haxe.Json.parse(File.getContent('$here/fixtures/properties.json'));
		var manifestFile = '$here/properties-manifest.json';
		var manifest:Dynamic = FileSystem.exists(manifestFile) ? haxe.Json.parse(File.getContent(manifestFile)) : {schema: 1, pending: {}};
		var pending = new Map<String, String>();
		var groups:DynamicAccess<Array<String>> = manifest.pending ?? {};
		for (why => keys in groups) for (k in keys) pending.set(k, why);
		var pass = 0, failures = [], fixed = [], next = new Map<String, String>(), seen = new Map<String, Bool>();
		var cases:Array<Dynamic> = data.cases;
		for (c in cases) {
			var key = keyOf(c);
			if (seen.exists(key)) continue;
			seen.set(key, true);
			var why = try check(c) catch (e:Dynamic) 'threw $e';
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
		Sys.println('css properties: $pass of $total cases pass, ${total - pass} pending; ${failures.length} required failing, ${fixed.length} pending passing');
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

	static function keyOf(c:Dynamic):String
		return switch (c.kind : String) {
			case "descriptor": 'descriptor ${c.descriptor}: ${c.specified} ${haxe.Json.stringify(c.others)}';
			case "applied": 'applied ${c.syntax} | ${c.initial} | ${c.inherits}';
			case _: 'register ${c.syntax} | ${c.initial}';
		}

	// (null when the case holds; else why not)
	static function check(c:Dynamic):Null<String> {
		switch (c.kind : String) {
			case "descriptor":
				// (as the test's helper writes the rule: syntax, initial-value, inherits, those given)
				var given:DynamicAccess<Dynamic> = {};
				var others:DynamicAccess<Dynamic> = c.others;
				for (k => v in others) given[k] = v;
				given[c.descriptor] = c.specified;
				var text = "@property --x {";
				for (d in ["syntax", "initial-value", "inherits"]) if (given.exists(d)) text += '$d:${Std.string(given[d])};';
				var rule = property(text + "}");
				var expected:Dynamic = c.expected;
				if (expected == null && c.descriptor == "initial-value") return rule == null ? null : "a rule";
				if (rule == null) return "no rule";
				var got:Dynamic = switch (c.descriptor : String) {
					case "syntax": rule.syntax;
					case "inherits": rule.inherits;
					case _: rule.initial == null ? null : Css.serialize(rule.initial).trim();
				}
				if (expected == null) expected = c.descriptor == "syntax" ? "*" : true;
				return got == expected ? null : 'got ${haxe.Json.stringify(got)}';
			case "applied":
				var text = "@property --x {";
				if (c.syntax != null) text += 'syntax:"${c.syntax}";';
				if (c.initial != null) text += 'initial-value:${c.initial};';
				if (c.inherits != null) text += 'inherits:${c.inherits};';
				var doc = Dom.parse('<!doctype html><style>$text}</style><div id=outer><div id=target></div></div>');
				var got = CssCascade.styles(doc).computed(doc.getElementById("target")).text("--x");
				return got == c.expected ? null : 'got ${haxe.Json.stringify(got)}';
			case _:
				var ok = CssSyntax.registrable(c.syntax, c.initial == null ? null : Css.values(c.initial));
				return ok == c.valid ? null : ok ? "registered" : "not registered";
		}
	}

	static function property(text:String):Null<CssPropertyRule> {
		for (r in CssSheet.parse(text, Author).rules) switch r {
			case Property(p): return p;
			case _:
		}
		return null;
	}
}
