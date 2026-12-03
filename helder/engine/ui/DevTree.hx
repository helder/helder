package helder.engine.ui;

import helder.core.Color;

#if (hxmc.dev && !macro)
// The devtools' Ui domain (helder/core/dev/README.md), in dev builds: each
// window's document (Page) registers here, the first one the methods
// Ui.getTree and Ui.nodesAt with helder.core.dev.Agent. A snapshot is each
// document's elements as plain data: an id (kept while the element lives;
// not across a reload), tag, box (window pixels, after the last update), a
// few style fields and a text's text. Where markup wrote an element is not
// kept yet: nodesAt finds none.
class DevTree {
	// (the last few made: a program has one per window)
	static inline var KEPT = 8;

	static final pages:Array<Page> = [];

	public static function add(page:Page) {
		if (pages.length == 0) {
			helder.core.dev.Agent.method("Ui.getTree", _ -> pageTreeOf(pages));
			helder.core.dev.Agent.method("Ui.nodesAt", _ -> ({nodes: []} : Dynamic));
		}
		pages.push(page);
		if (pages.length > KEPT) pages.shift();
	}

	// Ui.getTree's answer of windows' documents (a story host's screen): each element a node, its box its
	// first fragment's in the window, its style what its box style says
	public static function pageTreeOf(pages:Array<Page>):Dynamic
		return {uis: [for (p in pages) {width: p.width, height: p.height, root: element(p, p.document.documentElement), overlay: null}]};

	static var elementIds = new haxe.ds.ObjectMap<helder.engine.dom.Node, Int>();
	static var nextElement = 1;

	static function element(p:Page, n:Null<helder.engine.dom.Node>):Dynamic {
		if (n == null) return null;
		var id = elementIds.get(n);
		if (id == null) elementIds.set(n, id = nextElement++);
		var view = p.view, boxes = view.boxesOf(n), f = boxes.length == 0 ? -1 : view.fragmentOf(boxes[0]);
		var at = f < 0 ? {x: 0.0, y: 0.0} : view.fragments.absolute(f);
		var s = boxes.length == 0 ? null : boxes[0].style;
		var text = n.nodeType == helder.engine.dom.Node.TEXT_NODE ? (cast n : helder.engine.dom.Text).data : null;
		return {
			id: id,
			tag: n.nodeType == helder.engine.dom.Node.ELEMENT_NODE ? (cast n : helder.engine.dom.Element).localName : "#text",
			x: at.x - p.scrollX,
			y: at.y - p.scrollY,
			width: f < 0 ? 0 : view.fragments.width(f),
			height: f < 0 ? 0 : view.fragments.height(f),
			style: s == null ? null : {
				display: s.none ? "none" : s.inner == helder.engine.ui.box.BoxStyle.FLEX ? "flex" : s.inner == helder.engine.ui.box.BoxStyle.GRID ? "grid" : "block",
				opacity: s.opacity,
				background: color((s.backgroundColor : helder.core.Color)),
				color: color((s.text.colour : helder.core.Color)),
				fontSize: s.text.size
			},
			text: text,
			source: null,
			component: null,
			children: [for (c in n.childNodes) if (c.nodeType == helder.engine.dom.Node.ELEMENT_NODE || c.nodeType == helder.engine.dom.Node.TEXT_NODE) element(p, c)]
		};
	}

	static function color(c:Color):String
		return "#" + StringTools.hex((c : Int), 8).toLowerCase();
}
#end
