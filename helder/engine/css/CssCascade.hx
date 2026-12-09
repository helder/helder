package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.Encoding;

import helder.engine.css.CssMedia;
import helder.engine.css.CssSheet;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot;

using StringTools;

typedef CssCascadeOptions = {
	// what @media is evaluated against (CssMedia.PRINT: an A4 page)
	?media:CssMediaContext,
	// what vw, vh, vmin and vmax resolve against; default: on print, the
	// first page's area (Paged Media 3 §3.2.3: @page's size and margins,
	// which @media doesn't see), else the media's size
	?viewport:{width:Float, height:Float},
	// a <link>'s or @import's text by its absolute URL; null: not loaded
	?load:(url:String) -> Null<String>,
	// a <link>'s or @import's bytes and optional transport charset
	?loadBytes:CssSheetLoader,
	// the document's URL, what links and url() resolve against
	?url:String,
	// the user agent's sheet (default: HTML's rendering rules and print's, CssUserAgent)
	?userAgent:CssSheet,
	?user:Array<CssSheet>,
	// author sheets after the document's own
	?author:Array<CssSheet>,
	// HTML's presentational hints (bgcolor, align, width...), as WeasyPrint's -p
	?hints:Bool,
	// false: no style-sharing cache, every element matched (the cache's checks)
	?share:Bool,
	// false: disable parallel selector pre-matching on large trees (default: true)
	?parallel:Bool
}

// A document's computed style: its sheets (the user agent's, the user's,
// then its <style> and <link rel=stylesheet> elements', in tree order,
// the CSS modules' loaded (CssModule), and `author`'s), its style
// attributes, cascaded per element.
//
//   var styles = CssCascade.styles(doc, {load: url -> files.get(url)});
//   styles.computed(el).text("margin-top");        // "16px"
//   styles.computed(el, "before").get("content");  // terms
class CssCascade {
	// Optional hook installed by CSSOM so live <style> mutations (insertRule/deleteRule/disabled/media)
	// feed directly into CssCascade without coupling helder/engine/css to CssOm.
	@:noCompletion public static var styleOverride:Null<Element->Null<StyleSheetData>> = null;

	public static function styles(doc:Document, ?options:CssCascadeOptions):CssStyles {
		@:privateAccess CssComputing.printArea = s -> (cast s : CssStyles).pageStyle(0, null, false, false).area();
		CssResolver.rereads();
		var o = options ?? {};
		var sheets:Array<CssTreeSheet> = [];
		sheets.push({sheet: o.userAgent ?? CssUserAgent.sheet(doc.mode == Quirks), media: null});
		for (s in o.user ?? []) sheets.push({sheet: s, media: null});
		var styleCache = new haxe.ds.ObjectMap<Element, {text:String, sheet:CssSheet}>();
		var docSheets = documentSheets(doc, o, styleCache);
		for (s in docSheets) sheets.push(s);
		for (s in CssModule.sheets()) sheets.push({sheet: s, media: null});
		for (s in o.author ?? []) sheets.push({sheet: s, media: null});
		var hints = o.hints == true;
		// (SVG's presentation attributes always; HTML's hints when asked)
		var declared = hints ? el -> {
			var html = CssHints.declarations(el), svg = CssHints.presentation(el);
			svg.length == 0 ? html : html.length == 0 ? svg : html.concat(svg);
		} : CssHints.presentation;
		var base = baseUrl(doc, o.url);
		var sheetOptions:CssSheetOptions = {url: base, load: o.load, loadBytes: o.loadBytes, encoding: doc.characterSet};
		var styles = @:privateAccess new CssStyles(doc, sheets, o.media ?? CssMedia.PRINT, CssSheet.attribute, declared, hints ? CssUserAgent.hints() : null,
			sr -> shadowSheets(sr, o, styleCache), list -> adoptedSheets(list, sheetOptions));
		@:privateAccess styles.docSheetStart = 1 + (o.user == null ? 0 : o.user.length);
		@:privateAccess styles.docSheetCount = docSheets.length;
		@:privateAccess styles.docSheetLoader = () -> documentSheets(doc, o, styleCache);
		@:privateAccess styles.sharing = o.share != false;
		@:privateAccess styles.parallel = o.parallel != false;
		@:privateAccess styles.viewportSize = o.viewport;
		@:privateAccess styles.fixedViewport = o.viewport != null;
		return styles;
	}

	// A document's styles from these sheets alone (CssTheme's, compiled at
	// build time), then the CSS modules' (CssModule): no user agent's sheet
	// but one passed, no <style> or <link>, no style attribute, nothing
	// parsed, so a program styled only so links no CSS tokenizer or parser.
	// var() is substituted as ever.
	// attributes: style attributes read, as CssInline has them (markup's literals compiled, others where a parser is linked)
	public static function themed(doc:Document, sheets:Array<CssSheet>, ?options:{?media:CssMediaContext, ?share:Bool, ?attributes:Bool}):CssStyles {
		var all:Array<CssTreeSheet> = [for (s in sheets.concat(CssModule.sheets())) {sheet: s, media: null}];
		var styles = @:privateAccess new CssStyles(doc, all, options?.media ?? CssMedia.PRINT, options?.attributes == true ? CssInline.declarations : null, null);
		@:privateAccess styles.sharing = options?.share != false;
		return styles;
	}

	// The document's own sheets, in tree order, each with its media attribute's query.
	public static function documentSheets(doc:Document, ?options:CssCascadeOptions,
			?cache:haxe.ds.ObjectMap<Element, {text:String, sheet:CssSheet}>):Array<CssTreeSheet> {
		var o = options ?? {};
		var out:Array<CssTreeSheet> = [];
		var base = baseUrl(doc, o.url);
		var sheetOptions:CssSheetOptions = {url: base, load: o.load, loadBytes: o.loadBytes, encoding: doc.characterSet};
		collectTreeSheets(doc.documentElement, doc, doc, base, o, sheetOptions, out, cache);
		return out;
	}

	static var based:Null<{doc:Document, version:Int, url:Null<String>, base:Null<String>}> = null;

	// A shadow root's own sheets (<style>, <link rel=stylesheet>, and adoptedStyleSheets), in tree order.
	public static function shadowSheets(root:ShadowRoot, ?options:CssCascadeOptions,
			?cache:haxe.ds.ObjectMap<Element, {text:String, sheet:CssSheet}>):Array<CssTreeSheet> {
		var o = options ?? {};
		var out:Array<CssTreeSheet> = [];
		var doc = root.ownerDocument;
		if (doc == null) return out;
		// (worked out once while the document stays as it is: a walk of it where it has no <base>, for each root)
		var version = @:privateAccess doc.version;
		if (based == null || based.doc != doc || based.version != version || based.url != o.url)
			based = {doc: doc, version: version, url: o.url, base: baseUrl(doc, o.url)};
		var base = based.base;
		var sheetOptions:CssSheetOptions = {url: base, load: o.load, loadBytes: o.loadBytes, encoding: doc.characterSet};
		collectTreeSheets(root.firstChild, root, doc, base, o, sheetOptions, out, cache);
		for (s in adoptedSheets(root.adoptedStyleSheets, sheetOptions)) out.push(s);
		return out;
	}

	static function collectTreeSheets(start:Null<Node>, root:Node, doc:Document, base:Null<String>, o:CssCascadeOptions, sheetOptions:CssSheetOptions,
			out:Array<CssTreeSheet>, ?cache:haxe.ds.ObjectMap<Element, {text:String, sheet:CssSheet}>) {
		var n = start;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (el.namespaceURI == HTML || el.namespaceURI == SVG) {
					var media = el.getAttribute("media");
					var m = media == null ? null : CssMedia.text(media);
					switch el.localName {
						case "style":
							var type = el.getAttribute("type");
							if ((type == null || type == "" || Css.lower(type) == "text/css") && !blockedSheet(el, null)) {
								var data = styleOverride != null ? styleOverride(el) : null;
								if (data != null) {
									if (!data.disabled) {
										if (data.parsed == null || data.parsedVersion != data.version) {
											data.parsed = CssSheet.parse(data.cssText, Author, sheetOptions);
											data.parsedVersion = data.version;
										}
										var om = data.media != "" ? CssMedia.text(data.media) : null;
										out.push({sheet: (cast data.parsed : CssSheet), media: om, owner: el});
									}
								} else {
									var txt = el.textContent;
									var cacheable = txt.indexOf("@import") < 0 && txt.indexOf("@IMPORT") < 0;
									var parsed:CssSheet;
									if (cacheable) {
										var hit = cache != null ? cache.get(el) : null;
										if (hit == null) hit = inlineStyleCache.get(el);
										if (hit != null && hit.text == txt) {
											parsed = hit.sheet;
										} else {
											var k = inlineKey(base, txt);
											var cached = parsedInlineCache.get(k);
											if (cached != null) {
												parsed = cached;
											} else {
												parsed = CssSheet.parse(txt, Author, sheetOptions);
												if (parsedInlineCacheCount >= INLINE_CACHE_MAX) {
													parsedInlineCache.clear();
													parsedInlineCacheCount = 0;
												}
												parsedInlineCache.set(k, parsed);
												parsedInlineCacheCount++;
											}
											if (cache != null) cache.set(el, {text: txt, sheet: parsed});
										}
									} else {
										parsed = CssSheet.parse(txt, Author, sheetOptions);
									}
									out.push({sheet: parsed, media: m, owner: el});
								}
							}
						case "link" if (el.namespaceURI == HTML):
							var rel = " " + Css.lower(el.getAttribute("rel") ?? "").replace("\t", " ").replace("\n", " ") + " ";
							var href = el.getAttribute("href");
							if (rel.indexOf(" stylesheet ") >= 0 && rel.indexOf(" alternate ") < 0 && href != null && href != "" && !el.hasAttribute("disabled")
								&& (o.load != null || o.loadBytes != null)) {
								var url = CssUrl.resolve(base, href);
								if (blockedSheet(el, url)) {
									n = next(n, root);
									continue;
								}
								var charset = el.getAttribute("charset");
								var encoding = (charset == null ? null : Encoding.get(charset)) ?? doc.characterSet;
								var sheet = CssSheet.fromUrl(url, Author, {load: o.load, loadBytes: o.loadBytes, encoding: encoding});
								if (sheet != null) out.push({sheet: sheet, media: m, owner: el});
							}
						case _:
					}
				}
			}
			n = next(n, root);
		}
	}

	// (Content Security Policy's style-src, where the document has one)
	static inline function blockedSheet(el:Element, url:Null<String>):Bool
		return el.ownerDocument.csp != null && helder.engine.dom.Policies.sheet != null && helder.engine.dom.Policies.sheet(el, url);

	static function adoptedSheets(list:Array<Dynamic>, sheetOptions:CssSheetOptions):Array<CssTreeSheet> {
		var out:Array<CssTreeSheet> = [];
		for (item in list) {
			if (Std.isOfType(item, CssSheet)) {
				out.push({sheet: (cast item : CssSheet), media: null});
			} else if (Std.isOfType(item, StyleSheetData)) {
				var data:StyleSheetData = cast item;
				if (data.disabled) continue;
				if (data.parsed == null || data.parsedVersion != data.version) {
					data.parsed = CssSheet.parse(data.cssText, Author, sheetOptions);
					data.parsedVersion = data.version;
				}
				var m = data.media != "" ? CssMedia.text(data.media) : null;
				out.push({sheet: (cast data.parsed : CssSheet), media: m});
			}
		}
		return out;
	}

	static final inlineStyleCache = new haxe.ds.ObjectMap<Element, {text:String, sheet:CssSheet}>();
	static inline var INLINE_CACHE_MAX = 64;
	static final parsedInlineCache = new Map<String, CssSheet>();
	static var parsedInlineCacheCount = 0;

	static inline function hash1(s:String):Int {
		var h = 0x811c9dc5;
		for (i in 0...s.length) {
			h ^= StringTools.fastCodeAt(s, i);
			h = (h * 16777619) | 0;
		}
		return h;
	}

	static inline function hash2(s:String):Int {
		var h = 5381;
		for (i in 0...s.length) h = (((h << 5) + h) ^ StringTools.fastCodeAt(s, i)) | 0;
		return h;
	}

	static inline function inlineKey(base:Null<String>, txt:String):String
		return (base ?? "") + "\x00" + txt.length + ":" + hash1(txt) + ":" + hash2(txt);

	public static function clearInlineStyleCache():Void {
		inlineStyleCache.clear();
		parsedInlineCache.clear();
		parsedInlineCacheCount = 0;
	}
	static inline var HTML = "http://www.w3.org/1999/xhtml";
	static inline var SVG = "http://www.w3.org/2000/svg";

	// (the document's base: its first <base href>, against its URL)
	public static function baseUrl(doc:Document, url:Null<String>):Null<String> {
		if (doc.nodeFlags & Node.FLAG_BASE == 0) return url;
		var n:Null<Node> = doc.documentElement;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var el:Element = cast n;
				if (el.localName == "base" && el.namespaceURI == HTML && el.hasAttribute("href")) return CssUrl.resolve(url, el.getAttribute("href"));
			}
			n = next(n, doc);
		}
		return url;
	}

	static function next(n:Node, root:Node):Null<Node> {
		if (n.firstChild != null) return n.firstChild;
		while (n != root && n != null) {
			if (n.nextSibling != null) return n.nextSibling;
			n = n.parentNode;
		}
		return null;
	}
}
