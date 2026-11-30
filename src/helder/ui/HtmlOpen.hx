package helder.ui;

// The open world: a window's document styled by the cascade (HTML's user
// agent sheet, the CSS modules' sheets, style attributes parsed), linked
// by what makes styles known only when the program runs (a style made
// then, an element by a name made then, innerHTML, a CSS module
// StyleModule can't hold), which call use as they run: from then on
// windows' documents are styled by it, those shown already too. A program
// without any of them has its styles compiled (CompiledStyles) and links
// no cascade.
class HtmlOpen {
	public static function use()
		if (Ui.opener == null) Ui.openWorld(cascade);

	static function cascade(d:helder.dom.Document, media:helder.css.CssMedia.CssMediaContext, _):helder.ui.box.DocumentStyles {
		// (HTML's user agent sheet in parts, each installed with what makes its tag: CssUserAgentParts)
		helder.css.CssUserAgentParts.base();
		// (a background's image, colour glyphs on a CPU canvas: what a sheet may show)
		helder.ui.box.DocumentView.useImages();
		helder.ui.box.BoxPainter.useColours();
		helder.ui.box.DocumentAccess.useNames();
		return new helder.ui.box.CascadeStyles(helder.css.CssCascade.themed(d, [helder.css.CssUserAgentParts.sheet], {media: media, attributes: true}));
	}
}
