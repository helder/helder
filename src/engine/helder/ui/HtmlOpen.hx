package helder.ui;

// The open world: a window's document styled by the cascade (HTML's user
// agent sheet, the CSS modules' sheets, style attributes parsed), linked
// by what makes styles known only when the program runs (a style made
// then, an element by a name made then, innerHTML, a CSS module
// a closed world can't hold: CompiledSheet), which call use as they run: from then on
// windows' documents are styled by it, those shown already too. A program
// without any of them has its styles compiled (CompiledStyles) and links
// no cascade. The document's own <style> and <link> sheets are read where
// what runs can make them (use); a CSS module alone reads none, links no
// parser of sheets.
class HtmlOpen {
	@:world.links("the cascade, every tag")
	@:world.opens("the cascade")
	public static function use() {
		// (the cascade's styles ease as their transitions say)
		helder.ui.box.DocumentView.motions = v -> new helder.ui.box.Transitions(v);
		// (opened by a module alone before: its documents' sheets read from now on)
		if (Page.opener == null || modular) {
			modular = false;
			Page.openWorld(cascade);
		}
	}

	static var modular = false;

	// (a CSS module's rules only the cascade holds, and why: CssModule's)
	@:world.opens("a CSS module only the cascade holds")
	public static function module(why:String) {
		helder.ui.box.DocumentView.motions = v -> new helder.ui.box.Transitions(v);
		if (Page.opener != null) return;
		modular = true;
		Page.openWorld(modules);
	}

	// (the user agent's sheet, the modules' and style attributes: no <style> to read)
	static function modules(d:helder.dom.Document, media:helder.css.CssMedia.CssMediaContext, _):helder.ui.box.DocumentStyles {
		links();
		return new helder.ui.box.CascadeStyles(helder.css.CssCascade.themed(d, [helder.css.CssUserAgentParts.sheet], {media: media, attributes: true}));
	}

	static function cascade(d:helder.dom.Document, media:helder.css.CssMedia.CssMediaContext, o:helder.ui.box.DocumentView.DocumentViewOptions):helder.ui.box.DocumentStyles {
		links();
		// (the document's own <style> and <link> sheets too, after the user agent's, as a browser has them)
		return new helder.ui.box.CascadeStyles(helder.css.CssCascade.styles(d, {
			// (a quirks mode document's: html.css and its quirks, HTML §15.3's, whole)
			userAgent: d.mode == helder.dom.DocumentMode.Quirks ? helder.css.CssUserAgent.sheet(true) : helder.css.CssUserAgentParts.sheet,
			media: media,
			url: o?.url,
			load: o?.load,
			loadBytes: o?.loadBytes,
			// (HTML's presentational hints: an img's width and height, a table's bgcolor and align, as a browser's)
			hints: true
		}));
	}

	// (the controls of a subtree's elements that have none yet)
	static function controls(n:helder.dom.Node) {
		if (n.nodeType != helder.dom.Node.ELEMENT_NODE && n.nodeType != helder.dom.Node.DOCUMENT_NODE) return;
		if (n.nodeType == helder.dom.Node.ELEMENT_NODE) {
			var el:helder.dom.Element = cast n;
			if (el.namespaceURI == "http://www.w3.org/1999/xhtml" && helder.ui.box.ReplacedContent.of(el) == null) switch el.localName {
				case "input" | "textarea": helder.ui.controls.TextControl.attach(el);
				case "select": helder.ui.controls.SelectControl.attach(el);
				case _:
			}
		}
		var c = n.firstChild;
		while (c != null) {
			controls(c);
			c = c.nextSibling;
		}
	}

	static function links() {
		// (HTML's user agent sheet in parts, each installed with what makes its tag: CssUserAgentParts)
		helder.css.CssUserAgentParts.base();
		// (every tag's part and what they need: elements made by the DOM's own calls, the document's html and
		// body, styled as HTML styles them)
		helder.css.CssUserAgentParts.everything();
		// (every layout a sheet can ask for)
		helder.ui.flow.TableFlow.use();
		helder.ui.flow.GridFlow.use();
		helder.ui.box.DocumentView.useCounters();
		// (fixed and sticky boxes held as they scroll)
		Page.useMovers();
		// (an input, a textarea, a select its control however it was made: parsed, the DOM's own calls)
		helder.ui.box.DocumentView.controls = controls;
		// (a background's image, colour glyphs on a CPU canvas: what a sheet may show)
		helder.ui.box.DocumentView.useImages();
		helder.ui.box.BoxPainter.useColours();
		helder.ui.box.DocumentAccess.useNames();
	}
}
