package helder.web.host;

import helder.engine.css.CssUrl;

using StringTools;

// What a page asks for first, found in its source before it is parsed:
// stylesheets (a wave at a time, those a sheet imports the next), scripts,
// the one file of each @font-face rule. A linear scan of both languages, not
// a parser: what it misses is loaded when the page asks for it.
class Preload {
	public final scripts:Array<String> = [];
	// those of the scripts that are modules
	public final modules:Array<String> = [];
	public final fonts:Array<String> = [];
	// a font file to the better one of its rule
	final better:Map<String, String>;
	final seen = new Map<String, Bool>();
	final seenModules = new Map<String, Bool>();
	final seenFonts = new Map<String, Bool>();
	final seenScripts = new Map<String, Bool>();
	var wave:Array<String> = [];

	public function new(better:Map<String, String>)
		this.better = better;

	// what relative URLs in html are against
	// (whether a page may have a meta element's Content Security Policy: any mention of one, so that nothing is
	// fetched ahead of its checks)
	public static function policied(html:String):Bool
		return html.toLowerCase().indexOf("content-security-policy") >= 0;

	public static function base(html:String, url:String):String {
		var n = html.length, pos = 0;
		while (pos < n) {
			var lt = html.indexOf("<", pos);
			if (lt < 0 || lt + 6 >= n) return url;
			var c = html.fastCodeAt(lt + 1);
			if ((c == "b".code || c == "B".code) && Scan.startsWithAsciiCI(html, lt + 2, "ase") && Scan.isAsciiSpace(html.fastCodeAt(lt + 5))) {
				var at = lt + 6, gt = html.indexOf(">", at);
				if (gt < 0) return url;
				var href = Scan.extractAttrCI(html, at, gt, "href");
				if (href != null && href != "") return CssUrl.resolve(url, href.htmlUnescape());
				pos = gt + 1;
			} else {
				pos = lt + 1;
			}
		}
		return url;
	}

	// the sheets found since the last call, at most max of them
	public function sheets(max:Int):Array<String>
		return wave.splice(0, max);

	// its <link>, <script src> (js) and <style> elements
	public function html(html:String, base:String, js:Bool) {
		var n = html.length, pos = 0;
		while (pos < n) {
			var lt = html.indexOf("<", pos);
			if (lt < 0 || lt + 5 >= n) return;
			inline function tag(name:String):Bool
				return Scan.startsWithAsciiCI(html, lt + 1, name) && Scan.isTagBoundary(html, lt + 1 + name.length);
			var c = html.fastCodeAt(lt + 1) | 32;
			var link = c == "l".code && tag("link"), script = js && c == "s".code && tag("script"), style = c == "s".code && tag("style");
			if (js && c == "n".code && tag("noscript")) {
				pos = Scan.indexOfAsciiCI(html, "</noscript", lt);
				if (pos < 0) return;
				pos++;
				continue;
			}
			if (!link && !script && !style) {
				pos = lt + 1;
				continue;
			}
			var at = lt + (script ? 7 : style ? 6 : 5), gt = html.indexOf(">", at);
			if (gt < 0) return;
			pos = gt + 1;
			if (style) {
				var close = Scan.indexOfAsciiCI(html, "</style>", gt + 1);
				if (close < 0) return;
				faces(html.substring(gt + 1, close), base);
				pos = close + 8;
				continue;
			}
			var href = Scan.extractAttrCI(html, at, gt, link ? "href" : "src");
			if (href == null || href == "") continue;
			var url = CssUrl.resolve(base, href.htmlUnescape());
			if (url.startsWith("data:")) continue;
			if (script) {
				add(scripts, seenScripts, url);
				if ((Scan.extractAttrCI(html, at, gt, "type") ?? "").trim().toLowerCase() == "module") add(modules, seenModules, url);
				continue;
			}
			var rel = Scan.extractAttrCI(html, at, gt, "rel") ?? "";
			if (Scan.indexOfAsciiCI(rel, "stylesheet", 0) >= 0) add(wave, seen, url);
			else if (js && Scan.indexOfAsciiCI(rel, "modulepreload", 0) >= 0) {
				add(scripts, seenScripts, url);
				add(modules, seenModules, url);
			}
		}
	}

	// a sheet's imports and fonts
	public function css(css:String, url:String) {
		imports(css, url);
		faces(css, url);
	}

	static function add(to:Array<String>, seen:Map<String, Bool>, url:String) {
		if (seen.exists(url)) return;
		seen.set(url, true);
		to.push(url);
	}

	function imports(css:String, base:String) {
		var n = css.length, pos = 0;
		while (pos < n) {
			var at = Scan.indexOfAsciiCI(css, "@import", pos);
			if (at < 0) return;
			var i = at + 7;
			if (i >= n || !Scan.isAsciiSpace(css.fastCodeAt(i))) {
				pos = i;
				continue;
			}
			while (i < n && Scan.isAsciiSpace(css.fastCodeAt(i))) i++;
			if (Scan.startsWithAsciiCI(css, i, "url(")) {
				i += 4;
				while (i < n && Scan.isAsciiSpace(css.fastCodeAt(i))) i++;
			}
			var q = i < n ? css.fastCodeAt(i) : 0;
			if (q == "\"".code || q == "'".code) i++ else q = 0;
			var start = i;
			while (i < n) {
				var c = css.fastCodeAt(i);
				if (q != 0 ? c == q : c == ")".code || c == ";".code || Scan.isAsciiSpace(c) || c == "\"".code || c == "'".code) break;
				i++;
			}
			if (i > start) {
				var url = CssUrl.resolve(base, css.substring(start, i));
				if (!url.startsWith("data:")) add(wave, seen, url);
			}
			pos = i + 1;
		}
	}

	function faces(css:String, base:String) {
		if (Scan.indexOfAsciiCI(css, "@font-face", 0) < 0) return;
		var text = Scan.stripCssComments(css), face = ~/@font-face\s*\{([^}]*)\}/gi, pos = 0;
		while (face.matchSub(text, pos)) {
			var block = face.matched(1), p = face.matchedPos();
			pos = p.pos + p.len;
			var best:Null<String> = null, rank = 0, urls = [];
			for (raw in Scan.cssUrls(block)) {
				var r = FontUrl.rank(raw);
				if (r == 0) continue;
				var url = CssUrl.resolve(base, raw.trim());
				urls.push(url);
				if (r > rank) {
					rank = r;
					best = url;
				}
			}
			if (best == null) continue;
			better.remove(best);
			add(fonts, seenFonts, best);
			for (u in urls) if (u != best && !seenFonts.exists(u) && !better.exists(u)) better.set(u, best);
		}
	}
}
