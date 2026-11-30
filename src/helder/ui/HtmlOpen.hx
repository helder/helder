package helder.ui;

// The open world: a window's document shown by the engine's cascade
// (DocumentNode: HTML's user agent sheet, the CSS modules' sheets, style
// attributes parsed), linked by what makes styles known only when the
// program runs (a style made then, an element by a name made then,
// innerHTML, a CSS module StyleModule can't hold), which call use as they
// run: from then on windows' documents are the engine's, those shown
// already too. A program without any of them shows its elements as
// helder.ui nodes (HtmlNodes) and links no cascade.
class HtmlOpen {
	public static function use()
		if (Ui.opener == null) Ui.openWorld(page);

	static function page(doc:helder.dom.Document):Node {
		// (HTML's user agent sheet in parts, each installed with what makes its tag: CssUserAgentParts)
		helder.css.CssUserAgentParts.base();
		var cascade = (d, media, _) -> helder.css.CssCascade.themed(d, [helder.css.CssUserAgentParts.sheet], {media: media, attributes: true});
		var counters = s -> helder.ui.box.DocumentView.counted != null ? helder.ui.box.DocumentView.counted(s) : new helder.css.CssNoCounters();
		return new helder.ui.box.DocumentNode(doc, cascade, {contexts: helder.ui.flow.Contexts.used(), counters: counters});
	}
}
