package helder.engine.ui;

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
		// (every tag's activation behaviour: a checkbox's, a label's, a summary's, a form's buttons')
		helder.engine.dom.HtmlActivation.use();
		// (the cascade's styles move as their transitions and animations say)
		helder.engine.ui.box.DocumentView.motions = v -> new helder.engine.ui.box.Motions(v);
		helder.engine.ui.svg.SvgTree.texts = (tree, el) -> new helder.engine.ui.svg.SvgText(tree, el).shapes();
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
		helder.engine.ui.box.DocumentView.motions = v -> new helder.engine.ui.box.Motions(v);
		if (Page.opener != null) return;
		modular = true;
		Page.openWorld(modules);
	}

	// (the user agent's sheet, the modules' and style attributes: no <style> to read)
	static function modules(d:helder.engine.dom.Document, media:helder.engine.css.CssMedia.CssMediaContext, _):helder.engine.ui.box.DocumentStyles {
		links();
		return new helder.engine.ui.box.CascadeStyles(helder.engine.css.CssCascade.themed(d, [helder.engine.css.CssUserAgentParts.sheet], {media: media, attributes: true}));
	}

	static function cascade(d:helder.engine.dom.Document, media:helder.engine.css.CssMedia.CssMediaContext, o:helder.engine.ui.box.DocumentView.DocumentViewOptions):helder.engine.ui.box.DocumentStyles {
		links();
		// (the document's own <style> and <link> sheets too, after the user agent's, as a browser has them)
		return new helder.engine.ui.box.CascadeStyles(helder.engine.css.CssCascade.styles(d, {
			// (a quirks mode document's: html.css and its quirks, HTML §15.3's, whole)
			userAgent: d.mode == helder.engine.dom.DocumentMode.Quirks ? helder.engine.css.CssUserAgent.sheet(true) : helder.engine.css.CssUserAgentParts.sheet,
			media: media,
			url: o?.url,
			load: o?.load,
			loadBytes: o?.loadBytes,
			// (HTML's presentational hints: an img's width and height, a table's bgcolor and align, as a browser's)
			hints: true
		}));
	}

	// (the controls of a subtree's elements that have none yet: platform-native UA Shadow DOM
	// on open-world cascade documents; closed-world CompiledStyles pages keep ReplacedContent alone)
	static function controls(n:helder.engine.dom.Node) {
		var doc:Null<helder.engine.dom.Document> = n.nodeType == helder.engine.dom.Node.DOCUMENT_NODE ? cast n : n.ownerDocument;
		var page = doc == null ? null : Page.of(doc);
		if (page != null && Std.isOfType(page.view.styles, CompiledStyles)) {
			closedControls(n);
			return;
		}
		var attached = helder.engine.ui.controls.PlatformControls.attach(n);
		if (attached && page != null && Std.isOfType(page.view.styles, helder.engine.ui.box.CascadeStyles)) page.view.controlled(n);
	}

	// (what a control's computed style says of it: its appearance, its accent colour)
	static function settle(nodes:Array<helder.engine.dom.Node>) {
		for (n in nodes) {
			if (!n.isConnected) continue;
			var doc:helder.engine.dom.Document = n.nodeType == helder.engine.dom.Node.DOCUMENT_NODE ? cast n : n.ownerDocument;
			var page = Page.of(doc);
			if (page == null || !Std.isOfType(page.view.styles, helder.engine.ui.box.CascadeStyles)) continue;
			helder.engine.ui.controls.PlatformControls.syncSubtree(n, (cast page.view.styles : helder.engine.ui.box.CascadeStyles).css);
		}
	}

	static function closedControls(n:helder.engine.dom.Node) {
		if (n.nodeType != helder.engine.dom.Node.ELEMENT_NODE && n.nodeType != helder.engine.dom.Node.DOCUMENT_NODE) return;
		if (n.nodeType == helder.engine.dom.Node.ELEMENT_NODE) {
			var el:helder.engine.dom.Element = cast n;
			if (el.namespaceURI == "http://www.w3.org/1999/xhtml" && helder.engine.ui.box.ReplacedContent.of(el) == null) switch el.localName {
				case "input" | "textarea": helder.engine.ui.controls.TextControl.attach(el);
				case "select": helder.engine.ui.controls.SelectControl.attach(el);
				case _:
			}
		}
		var c = n.firstChild;
		while (c != null) {
			closedControls(c);
			c = c.nextSibling;
		}
	}

	static function links() {
		// (HTML's user agent sheet in parts, each installed with what makes its tag: CssUserAgentParts)
		helder.engine.css.CssUserAgentParts.base();
		// (every tag's part and what they need: elements made by the DOM's own calls, the document's html and
		// body, styled as HTML styles them)
		helder.engine.css.CssUserAgentParts.everything();
		// (every layout a sheet can ask for)
		helder.engine.ui.flow.TableFlow.use();
		helder.engine.ui.flow.GridFlow.use();
		helder.engine.ui.flow.FramesetFlow.use();
		helder.engine.ui.box.DocumentView.useCounters();
		// (fixed and sticky boxes held as they scroll)
		Page.useMovers();
		// (an input, a textarea, a select its control however it was made: parsed, the DOM's own calls)
		helder.engine.ui.box.DocumentView.controls = controls;
		helder.engine.ui.box.DocumentView.settle = settle;
		// (a background's image, colour glyphs on a CPU canvas: what a sheet may show)
		helder.engine.ui.box.DocumentView.useImages();
		helder.engine.ui.box.BoxPainter.useColours();
		helder.engine.ui.box.DocumentAccess.useNames();
	}
}
