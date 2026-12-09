package helder.web.host;

import helder.engine.css.CssUrl;

using StringTools;

typedef StreamPreloadCallback = (url:String, kind:String, isModule:Bool) -> Void;

// Incremental, chunk-boundary-safe HTML speculative preload scanner.
// Discovers <base href>, <link rel="stylesheet|preload|modulepreload">, <script src>,
// and hero <img src> as HTML chunks arrive over the network, while skipping
// <!-- comments --> and rawtext bodies (<script>, <style>, <title>, <textarea>).
class StreamPreload {
	public static inline var MAX_IMAGES = 16;
	static inline var MAX_TAG_LEN = 8192;

	static inline var S_DATA = 0;
	static inline var S_TAG = 1;
	static inline var S_COMMENT = 2;
	static inline var S_RAW_SCRIPT = 3;
	static inline var S_RAW_STYLE = 4;
	static inline var S_RAW_TITLE = 5;
	static inline var S_RAW_TEXTAREA = 6;
	static inline var S_RAW_NOSCRIPT = 8;
	static inline var S_SKIP_TAG = 7;

	public var base(default, null):String;

	final docUrl:String;
	final js:Bool;
	final onResource:StreamPreloadCallback;
	var held = false;
	final seen = new Map<String, Bool>();

	var baseExplicit = false;
	var imageCount = 0;

	var state:Int = S_DATA;
	var carry:String = "";
	var tagBuf = new StringBuf();
	var tagLen = 0;
	var tagQuote = 0;

	public function new(url:String, js:Bool, onResource:StreamPreloadCallback) {
		this.docUrl = url;
		this.base = url.split("#")[0];
		this.js = js;
		this.onResource = onResource;
	}

	// Update initial base URL (e.g. after HTTP redirects) if no <base href> was seen yet.
	public function setBase(url:String):Void {
		if (!baseExplicit && url != null && url != "") base = url.split("#")[0];
	}

	public function push(chunk:String):Void {
		if (chunk == null || chunk.length == 0) return;
		var s = carry.length > 0 ? carry + chunk : chunk;
		carry = "";
		var n = s.length;
		var pos = 0;

		while (pos < n) {
			switch state {
				case S_DATA:
					var lt = s.indexOf("<", pos);
					if (lt < 0) return;
					if (lt + 1 >= n) {
						carry = "<";
						return;
					}
					var c1 = s.fastCodeAt(lt + 1);
					if (c1 == "!".code) {
						if (lt + 4 > n) {
							carry = s.substr(lt);
							return;
						}
						if (s.fastCodeAt(lt + 2) == "-".code && s.fastCodeAt(lt + 3) == "-".code) {
							state = S_COMMENT;
							pos = lt + 4;
							continue;
						}
						state = S_SKIP_TAG;
						tagQuote = 0;
						pos = lt + 2;
					} else if (c1 == "/".code || c1 == "?".code) {
						state = S_SKIP_TAG;
						tagQuote = 0;
						pos = lt + 2;
					} else if (isAsciiAlpha(c1)) {
						state = S_TAG;
						tagBuf = new StringBuf();
						tagLen = 0;
						tagQuote = 0;
						pos = lt + 1;
					} else {
						pos = lt + 1;
					}

				case S_TAG:
					var i = pos;
					var closed = false;
					while (i < n) {
						var c = s.fastCodeAt(i);
						if (tagQuote != 0) {
							if (c == tagQuote) tagQuote = 0;
						} else if (c == 34 || c == 39) {
							tagQuote = c;
						} else if (c == ">".code) {
							if (tagLen < MAX_TAG_LEN) {
								var take = i - pos;
								if (tagLen + take > MAX_TAG_LEN) take = MAX_TAG_LEN - tagLen;
								tagBuf.addSub(s, pos, take);
							}
							var tag = tagBuf.toString();
							tagBuf = new StringBuf();
							tagLen = 0;
							tagQuote = 0;
							state = S_DATA;
							pos = i + 1;
							closed = true;
							handleTag(tag);
							break;
						}
						i++;
					}
					if (!closed) {
						if (tagLen < MAX_TAG_LEN) {
							var take = n - pos;
							if (tagLen + take > MAX_TAG_LEN) take = MAX_TAG_LEN - tagLen;
							tagBuf.addSub(s, pos, take);
							tagLen += take;
						}
						return;
					}

				case S_SKIP_TAG:
					var i = pos;
					var closed = false;
					while (i < n) {
						var c = s.fastCodeAt(i);
						if (tagQuote != 0) {
							if (c == tagQuote) tagQuote = 0;
						} else if (c == 34 || c == 39) {
							tagQuote = c;
						} else if (c == ">".code) {
							state = S_DATA;
							pos = i + 1;
							closed = true;
							break;
						}
						i++;
					}
					if (!closed) return;

				case S_COMMENT:
					var end = s.indexOf("-->", pos);
					if (end >= 0) {
						state = S_DATA;
						pos = end + 3;
					} else {
						var rem = n - pos;
						var keep = rem >= 2 ? 2 : rem;
						carry = s.substr(n - keep, keep);
						return;
					}

				case S_RAW_SCRIPT | S_RAW_STYLE | S_RAW_TITLE | S_RAW_TEXTAREA | S_RAW_NOSCRIPT:
					var needle = switch state {
						case S_RAW_SCRIPT: "</script";
						case S_RAW_STYLE: "</style";
						case S_RAW_TITLE: "</title";
						case S_RAW_NOSCRIPT: "</noscript";
						default: "</textarea";
					};
					var found = false;
					while (pos < n) {
						var idx = Scan.indexOfAsciiCI(s, needle, pos);
						if (idx < 0) {
							var rem = n - pos;
							var keep = rem >= needle.length ? needle.length : rem;
							carry = s.substr(n - keep, keep);
							return;
						}
						var after = idx + needle.length;
						if (after >= n) {
							carry = s.substr(idx);
							return;
						}
						if (Scan.isTagBoundary(s, after)) {
							if (s.fastCodeAt(after) == ">".code) {
								state = S_DATA;
								pos = after + 1;
							} else {
								state = S_SKIP_TAG;
								tagQuote = 0;
								pos = after;
							}
							found = true;
							break;
						}
						pos = after;
					}
					if (!found) return;
			}
		}
	}

	function handleTag(tag:String):Void {
		var n = tag.length;
		var nameEnd = 0;
		while (nameEnd < n) {
			var c = tag.fastCodeAt(nameEnd);
			if (Scan.isAsciiSpace(c) || c == "/".code) break;
			nameEnd++;
		}
		if (nameEnd == 0) return;

		switch nameEnd {
			case 3:
				if (Scan.startsWithAsciiCI(tag, 0, "img")) {
					if (imageCount >= MAX_IMAGES) return;
					var src = Scan.extractAttrCI(tag, nameEnd, n, "src");
					if (src == null || src.trim() == "") return;
					var loading = Scan.extractAttrCI(tag, nameEnd, n, "loading");
					if (loading != null && loading.trim().toLowerCase() == "lazy") return;
					var srcset = Scan.extractAttrCI(tag, nameEnd, n, "srcset");
					if (srcset != null && srcset.trim() != "") return;
					if (emit(src, "Image", false)) imageCount++;
				}
			case 4:
				if (Scan.startsWithAsciiCI(tag, 0, "link")) {
					var rel = Scan.extractAttrCI(tag, nameEnd, n, "rel");
					var href = Scan.extractAttrCI(tag, nameEnd, n, "href");
					if (rel == null || href == null || href.trim() == "") return;
					handleLink(rel, href, tag, nameEnd, n);
				} else if (Scan.startsWithAsciiCI(tag, 0, "meta")) {
					// (a meta element's Content Security Policy: what follows it not fetched ahead, its checks then the
					// document's, as it loads)
					var equiv = Scan.extractAttrCI(tag, nameEnd, n, "http-equiv");
					if (equiv != null && equiv.trim().toLowerCase() == "content-security-policy") held = true;
				} else if (Scan.startsWithAsciiCI(tag, 0, "base")) {
					if (baseExplicit) return;
					var href = Scan.extractAttrCI(tag, nameEnd, n, "href");
					if (href == null) return;
					var clean = href.htmlUnescape().trim();
					if (clean != "") {
						base = CssUrl.resolve(base, clean);
						baseExplicit = true;
					}
				}
			case 5:
				if (Scan.startsWithAsciiCI(tag, 0, "style")) {
					state = S_RAW_STYLE;
				} else if (Scan.startsWithAsciiCI(tag, 0, "title")) {
					state = S_RAW_TITLE;
				}
			case 6:
				if (Scan.startsWithAsciiCI(tag, 0, "script")) {
					state = S_RAW_SCRIPT;
					if (!js) return;
					var src = Scan.extractAttrCI(tag, nameEnd, n, "src");
					if (src == null || src.trim() == "") return;
					var typ = (Scan.extractAttrCI(tag, nameEnd, n, "type") ?? "").trim().toLowerCase();
					if (isJsScriptType(typ)) emit(src, "Script", typ == "module");
				}
			case 8:
				if (Scan.startsWithAsciiCI(tag, 0, "textarea")) {
					state = S_RAW_TEXTAREA;
				} else if (js && Scan.startsWithAsciiCI(tag, 0, "noscript")) {
					state = S_RAW_NOSCRIPT;
				}
			case _:
		}
	}

	function handleLink(rel:String, href:String, tag:String, start:Int, end:Int):Void {
		var isStylesheet = false;
		var isAlternate = false;
		var isPreload = false;
		var isModulePreload = false;
		var i = 0;
		var rn = rel.length;
		while (i < rn) {
			while (i < rn && Scan.isAsciiSpace(rel.fastCodeAt(i))) i++;
			var tokStart = i;
			while (i < rn && !Scan.isAsciiSpace(rel.fastCodeAt(i))) i++;
			var tokLen = i - tokStart;
			if (tokLen == 10 && Scan.startsWithAsciiCI(rel, tokStart, "stylesheet")) isStylesheet = true;
			else if (tokLen == 9 && Scan.startsWithAsciiCI(rel, tokStart, "alternate")) isAlternate = true;
			else if (tokLen == 7 && Scan.startsWithAsciiCI(rel, tokStart, "preload")) isPreload = true;
			else if (tokLen == 13 && Scan.startsWithAsciiCI(rel, tokStart, "modulepreload")) isModulePreload = true;
		}
		if (isStylesheet && !isAlternate) {
			emit(href, "Stylesheet", false);
		} else if (isModulePreload) {
			if (js) emit(href, "Script", true);
		} else if (isPreload) {
			var asAttr = (Scan.extractAttrCI(tag, start, end, "as") ?? "").trim().toLowerCase();
			switch asAttr {
				case "style": emit(href, "Stylesheet", false);
				case "script": if (js) emit(href, "Script", false);
				case "font": emit(href, "Font", false);
				case "image": emit(href, "Image", false);
				case _: emit(href, "Other", false);
			}
		}
	}

	function emit(rawUrl:String, kind:String, isModule:Bool):Bool {
		if (held) return false;
		var clean = rawUrl.htmlUnescape().trim();
		if (clean == "") return false;
		var low = clean.substr(0, 11).toLowerCase();
		if (low.startsWith("data:") || low.startsWith("blob:") || low.startsWith("javascript:") || low.startsWith("about:") || clean.startsWith("#")) return false;
		var resolved = CssUrl.resolve(base, clean);
		if (!Remote.is(resolved)) return false;
		if (resolved.startsWith("file:") && !docUrl.startsWith("file:")) return false;
		if (seen.exists(resolved)) return false;
		seen.set(resolved, true);
		onResource(resolved, kind, isModule);
		return true;
	}

	static inline function isAsciiAlpha(c:Int):Bool
		return (c >= 65 && c <= 90) || (c >= 97 && c <= 122);

	static function isJsScriptType(typ:String):Bool {
		if (typ == "" || typ == "module") return true;
		var semi = typ.indexOf(";");
		var mime = semi >= 0 ? typ.substr(0, semi).trim() : typ;
		return mime == "text/javascript" || mime == "application/javascript" || mime == "application/ecmascript" || mime == "text/ecmascript"
			|| mime == "application/x-javascript" || mime == "text/javascript1.0" || mime == "text/javascript1.1" || mime == "text/javascript1.2"
			|| mime == "text/javascript1.3" || mime == "text/javascript1.4" || mime == "text/javascript1.5";
	}
}
