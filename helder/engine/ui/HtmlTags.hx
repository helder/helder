package helder.engine.ui;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;

// HtmlRenderer's element factories (Renders' element_<tag>): each tag that
// has a part of HTML's user agent sheet installs it (CssUserAgentParts) and
// what its rules need, then makes the element: markup's literal tags link
// only their own.
@:hxmc.memo
class HtmlTags {
	static final TABLES = ["table", "caption", "colgroup", "col", "thead", "tbody", "tfoot", "tr", "td", "th"];
	// (list items' markers: ListCounters' in a closed world; summary's and details' the cascade's counters)
	static final LISTS = ["ol", "ul", "li", "menu", "dir"];
	static final COUNTED = [];
	// (tags that show an image: decoders linked; tags whose styles only the cascade has: the world opened)
	static final IMAGES = ["img", "picture", "input", "object", "embed", "video"];
	static final OPENS = ["svg", "style", "link", "math"];
	// (HTML's elements: those of no part made by a factory too, linking nothing else)
	static final HTML = "a abbr address area article aside audio b base bdi bdo blockquote body br button canvas caption cite code col colgroup data datalist dd del details dfn dialog div dl dt em embed fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 head header hgroup hr html i iframe img input ins kbd label legend li link main map mark menu meta meter nav noscript object ol optgroup option output p picture pre progress q rp rt ruby s samp script search section select slot small source span strong style sub summary sup table tbody td template textarea tfoot th thead time title tr track u ul var video wbr".split(" ");

	public static function build():Array<Field> {
		var fields = Context.getBuildFields(), pos = Context.currentPos();
		helder.engine.ui.World.watch();
		var parts = helder.engine.css.CssUserAgentParts.split();
		var tags = [for (t in parts.keys()) if (t != "" && ~/^[a-z][a-z0-9]*$/.match(t)) t];
		for (t in HTML) if (tags.indexOf(t) < 0) tags.push(t);
		for (t in helder.engine.ui.Html.SVG.keys()) if (tags.indexOf(t) < 0) tags.push(t);
		for (tag in tags) {
			var body = parts.exists(tag) ? [macro helder.engine.css.CssUserAgentParts.install($v{tag}), macro helder.engine.ui.CompiledStyles.part($v{tag})] : [];
			if (TABLES.contains(tag)) body.push(macro helder.engine.ui.flow.TableFlow.use());
			if (LISTS.contains(tag)) body.push(macro helder.engine.ui.ListCounters.use());
			if (COUNTED.contains(tag)) body.push(macro helder.engine.ui.box.DocumentView.useCounters());
			if (tag == "summary" || tag == "details") body.push(macro helder.engine.ui.ListCounters.use());
			if (IMAGES.contains(tag)) body.push(macro helder.engine.ui.box.DocumentView.useImages());
			if (OPENS.contains(tag)) body.push(macro helder.engine.ui.HtmlOpen.use());
			// (a label's, a summary's and a form's buttons' clicks: HTML's activation behaviours)
			if (tag == "label" || tag == "summary" || tag == "form") body.push(macro helder.engine.dom.HtmlActivation.use());
			// (HTML's <video>: its content a player's, helder.web.media's)
			if (tag == "video") body.push(macro return helder.engine.media.ui.Video.attach(cast doc().createElement("video")));
			// (a text field's: its content an edited text, helder.engine.ui.controls')
			else if (tag == "input" || tag == "textarea") body.push(macro return helder.engine.ui.controls.TextControl.attach(cast doc().createElement($v{tag})));
			else if (tag == "select") body.push(macro return helder.engine.ui.controls.SelectControl.attach(cast doc().createElement("select")));
			else if (helder.engine.ui.Html.SVG.exists(tag)) body.push(macro return doc().createElementNS(helder.engine.ui.Html.SVG_NS, $v{tag}));
			else body.push(macro return doc().createElement($v{tag}));
			fields.push({
				name: "element_" + tag,
				access: [APublic, AStatic],
				kind: FFun({args: [], ret: macro :helder.engine.dom.Node, expr: macro $b{body}}),
				// (a tag only the cascade styles: where markup names it, the world opened)
				meta: OPENS.contains(tag) ? [{name: ":world.opens", params: [macro $v{'<$tag>'}], pos: pos}] : [],
				pos: pos
			});
		}
		return fields;
	}
}
#end
