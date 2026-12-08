import helder.engine.css.CssCascade;
import helder.engine.dom.Dom;
import helder.engine.dom.Element;
import helder.engine.ui.access.HtmlAccess;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// The accessibility tree's computation (helder.engine.ui.access.HtmlAccess) against
// WPT's accname/, wai-aria/ and html-aam/ (bin/wpt), read statically: each
// element with data-expectedrole or data-expectedlabel, its computed role
// or name; a role list a script assigns (AriaUtils.assignAndVerifyRolesByRoleNames).
// Scripts are not run: a case a script sets up is pending. The cases that
// pass are aria-manifest.json's (BLESS=1: written); one of them failing fails.
//
//   AriaCheck <wpt> [--bless]
class AriaCheck {
	static function main() {
		var wpt = Sys.args()[0] ?? "bin/wpt", bless = Sys.args().contains("--bless");
		var cases:Array<{id:String, ok:Bool, got:String, want:String}> = [];
		for (dir in ["accname", "wai-aria", "html-aam"])
			for (f in files('$wpt/$dir')) check(wpt, f, cases);
		var passed = [for (c in cases) if (c.ok) c.id];
		var known:Array<String> = FileSystem.exists(MANIFEST) ? haxe.Json.parse(File.getContent(MANIFEST)) : [];
		var lost = [for (k in known) if (passed.indexOf(k) < 0) k];
		var byDir = new Map<String, {pass:Int, all:Int}>();
		for (c in cases) {
			var d = c.id.split("/").slice(0, 1).join("/") + "/" + c.id.split(":")[1];
			var e = byDir.get(d) ?? {pass: 0, all: 0};
			e.all++;
			if (c.ok) e.pass++;
			byDir.set(d, e);
		}
		var keys = [for (k in byDir.keys()) k];
		keys.sort(Reflect.compare);
		for (k in keys) Sys.println(k.rpad(" ", 20) + ' ${byDir.get(k).pass} of ${byDir.get(k).all}');
		if (Sys.getEnv("VERBOSE") != null) for (c in cases) if (!c.ok) Sys.println('FAIL ${c.id}: ${haxe.Json.stringify(c.got)}, expected ${haxe.Json.stringify(c.want)}');
		Sys.println('aria: ${passed.length} of ${cases.length} pass');
		if (bless) {
			passed.sort(Reflect.compare);
			File.saveContent(MANIFEST, haxe.Json.stringify(passed, null, "\t") + "\n");
			Sys.println('aria: $MANIFEST written');
		} else if (lost.length > 0) {
			for (l in lost) Sys.println('aria: FAIL (passed before) $l');
			Sys.exit(1);
		}
	}

	static inline var MANIFEST = "tests/access/aria-manifest.json";

	static function files(dir:String):Array<String> {
		var out = [];
		for (f in FileSystem.readDirectory(dir)) {
			var p = '$dir/$f';
			if (FileSystem.isDirectory(p)) {
				if (f != "manual" && f != "scripts" && f != "tools") out = out.concat(files(p));
			} else if (f.endsWith(".html")) out.push(p);
		}
		out.sort(Reflect.compare);
		return out;
	}

	static function check(wpt:String, file:String, cases:Array<{id:String, ok:Bool, got:String, want:String}>) {
		var text = File.getContent(file);
		if (text.indexOf("data-expected") < 0 && text.indexOf("assignAndVerifyRolesByRoleNames") < 0) return;
		var doc = Dom.parse(text);
		var access = new HtmlAccess(new helder.engine.ui.box.CascadeStyles(CssCascade.styles(doc, {hints: true})));
		var name = file.substr(wpt.length + 1);
		var k = 0;
		for (e in doc.getElementsByTagName("*")) {
			var el:Element = cast e;
			var label = el.getAttribute("data-testname") ?? Std.string(k);
			var r = el.getAttribute("data-expectedrole");
			if (r != null) {
				var got = access.role(el);
				cases.push({id: '$name:role:$label#${k}', ok: got == r, got: got, want: r});
			}
			var l = el.getAttribute("data-expectedlabel");
			if (l != null) {
				var got = access.name(el);
				cases.push({id: '$name:name:$label#${k}', ok: got == l.trim(), got: got, want: l});
			}
			// (verifyGenericRolesBySelector: generic, none or nothing)
			if (r == null && l == null && el.hasAttribute("data-testname") && text.indexOf("verifyGenericRolesBySelector") >= 0 && el.className.indexOf("ex-generic") >= 0) {
				var got = access.role(el);
				cases.push({id: '$name:role:$label#${k}', ok: got == "generic" || got == "none", got: got, want: "generic"});
			}
			k++;
		}
		var lists = ~/assignAndVerifyRolesByRoleNames\(\[([^\]]*)\]/;
		var at = 0;
		while (lists.matchSub(text, at)) {
			for (q in quoted(lists.matched(1))) {
				var el = doc.createElement("div");
				el.setAttribute("role", q);
				el.appendChild(doc.createTextNode("x"));
				doc.body.appendChild(el);
				var got = access.role(el);
				cases.push({id: '$name:role:$q', ok: got == q, got: got, want: q});
			}
			var p = lists.matchedPos();
			at = p.pos + p.len;
		}
	}

	static function quoted(s:String):Array<String> {
		var out = [], re = ~/["']([a-z-]+)["']/;
		var at = 0;
		while (re.matchSub(s, at)) {
			out.push(re.matched(1));
			var p = re.matchedPos();
			at = p.pos + p.len;
		}
		return out;
	}
}
