package helder.ui;

// The open world: a window's document styled by the cascade (HTML's user
// agent sheet, the CSS modules' sheets, style attributes parsed), linked
// by what makes styles known only when the program runs (a style made
// then, an element by a name made then, innerHTML, a CSS module
// a closed world can't hold: CompiledSheet), which call use as they run: from then on
// windows' documents are styled by it, those shown already too. A program
// without any of them has its styles compiled (CompiledStyles) and links
// no cascade.
class HtmlOpen {
	@:world.links("the cascade, every tag")
	@:world.opens("the cascade")
	public static function use() {
		// (the cascade's styles ease as their transitions say)
		helder.ui.box.DocumentView.motions = v -> new helder.ui.box.Transitions(v);
		if (Page.opener == null) Page.openWorld(cascade);
	}

	// (a CSS module's rules only the cascade holds, and why: CssModule's)
	@:world.opens("a CSS module only the cascade holds")
	public static function module(why:String)
		use();

	static function cascade(d:helder.dom.Document, media:helder.css.CssMedia.CssMediaContext, o:helder.ui.box.DocumentView.DocumentViewOptions):helder.ui.box.DocumentStyles {
		// (HTML's user agent sheet in parts, each installed with what makes its tag: CssUserAgentParts)
		helder.css.CssUserAgentParts.base();
		// (every tag's part and what they need: elements made by the DOM's own calls, the document's html and
		// body, styled as HTML styles them)
		helder.css.CssUserAgentParts.everything();
		// (every layout a sheet can ask for)
		helder.ui.flow.TableFlow.use();
		helder.ui.flow.GridFlow.use();
		helder.ui.box.DocumentView.useCounters();
		// (a background's image, colour glyphs on a CPU canvas: what a sheet may show)
		helder.ui.box.DocumentView.useImages();
		helder.ui.box.BoxPainter.useColours();
		helder.ui.box.DocumentAccess.useNames();
		// (the document's own <style> and <link> sheets too, after the user agent's, as a browser has them)
		return new helder.ui.box.CascadeStyles(helder.css.CssCascade.styles(d, {
			userAgent: helder.css.CssUserAgentParts.sheet,
			media: media,
			url: o?.url,
			load: o?.load,
			loadBytes: o?.loadBytes
		}));
	}
}
