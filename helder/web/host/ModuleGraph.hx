package helder.web.host;

import helder.engine.dom.Element;
import helder.js.eval.Modules;

// The modules a page's import, found from their source, so that they are
// fetched a wave at a time and not one by one as each is linked
@:access(helder.js.eval.Modules)
class ModuleGraph {
	static inline var MAX = 200;

	final allowed:String->Bool;
	final seen = new Map<String, Bool>();
	var count = 0;
	var wave:Array<String> = [];

	public function new(?urls:Array<String>, ?allowed:String->Bool) {
		this.allowed = allowed ?? _ -> true;
		if (urls != null) for (u in urls) add(u);
	}

	// a page's module scripts
	public function scripts(elements:Array<Element>, base:String)
		for (i => el in elements) {
			if (el.hasAttribute("src")) try add(Realm.moduleUrl(el, base, i)) catch (_:Dynamic) {}
			else scan(el.textContent ?? "", base);
		}

	function add(url:String) {
		if (count >= MAX || seen.exists(url) || !Remote.is(url) || !allowed(url)) return;
		seen.set(url, true);
		if (Modules.registry.exists(url)) return;
		count++;
		wave.push(url);
	}

	// what code at url imports
	public function scan(code:String, url:String)
		for (spec in Scan.specifiers(code)) {
			var to = try Modules.resolve(spec, url) catch (_:Dynamic) null;
			if (to != null) add(to);
		}

	// those found since the last call
	public function next():Array<String> {
		var now = wave;
		wave = [];
		return now;
	}
}
