package helder.ui;

import helder.gfx.Color;

#if (hxmc.dev && !macro)
// The devtools' Ui domain (src/helder/dev/README.md), in dev builds:
// each Ui made registers here (Ui's constructor), the first one the method
// Ui.getTree with helder.dev.Agent. A snapshot is each Ui's root and
// overlay as plain data: a node's id (kept while the node is in a tree:
// the same node, the same id; not across a reload), tag, box (window
// pixels, after the last update), a few style fields and a text node's text.
class DevTree {
	// (the last few Ui made: a program has one per window)
	static inline var KEPT = 8;

	static final uis:Array<Ui> = [];
	static var ids = new haxe.ds.ObjectMap<Node, Int>();
	static var nextId = 1;

	public static function add(ui:Ui) {
		if (uis.length == 0) {
			helder.dev.Agent.method("Ui.getTree", _ -> tree());
			helder.dev.Agent.method("Ui.nodesAt", p -> nodesAt(p));
		}
		uis.push(ui);
		if (uis.length > KEPT) uis.shift();
	}

	static function tree():Dynamic
		return treeOf(uis);

	// Ui.getTree's answer of these Uis (a story host's: one screen's)
	public static function treeOf(uis:Array<Ui>):Dynamic {
		var seen = new haxe.ds.ObjectMap<Node, Int>();
		var roots = [for (ui in uis) {width: ui.width, height: ui.height, root: node(ui.root, seen), overlay: node(ui.overlay, seen)}];
		ids = seen;
		return {uis: roots};
	}

	// Ui.getTree's answer of windows' documents (Page: a story host's screen): each element a node of the
	// same shape, its box its first fragment's in the window, its style what its box style says
	public static function pageTreeOf(pages:Array<Page>):Dynamic
		return {uis: [for (p in pages) {width: p.width, height: p.height, root: element(p, p.document.documentElement), overlay: null}]};

	static var elementIds = new haxe.ds.ObjectMap<helder.dom.Node, Int>();
	static var nextElement = 1;

	static function element(p:Page, n:Null<helder.dom.Node>):Dynamic {
		if (n == null) return null;
		var id = elementIds.get(n);
		if (id == null) elementIds.set(n, id = nextElement++);
		var view = p.view, boxes = view.boxesOf(n), f = boxes.length == 0 ? -1 : view.fragmentOf(boxes[0]);
		var at = f < 0 ? {x: 0.0, y: 0.0} : view.fragments.absolute(f);
		var s = boxes.length == 0 ? null : boxes[0].style;
		var text = n.nodeType == helder.dom.Node.TEXT_NODE ? (cast n : helder.dom.Text).data : null;
		return {
			id: id,
			tag: n.nodeType == helder.dom.Node.ELEMENT_NODE ? (cast n : helder.dom.Element).localName : "#text",
			x: at.x - p.scrollX,
			y: at.y - p.scrollY,
			width: f < 0 ? 0 : view.fragments.width(f),
			height: f < 0 ? 0 : view.fragments.height(f),
			style: s == null ? null : {
				display: s.none ? "none" : s.inner == helder.ui.box.BoxStyle.FLEX ? "flex" : s.inner == helder.ui.box.BoxStyle.GRID ? "grid" : "block",
				opacity: s.opacity,
				background: color((s.backgroundColor : helder.gfx.Color)),
				color: color((s.text.colour : helder.gfx.Color)),
				fontSize: s.text.size
			},
			text: text,
			source: null,
			component: null,
			children: [for (c in n.childNodes) if (c.nodeType == helder.dom.Node.ELEMENT_NODE || c.nodeType == helder.dom.Node.TEXT_NODE) element(p, c)]
		};
	}

	// the source map's reverse lookup (NodeSources): {file, line, col} to the
	// nodes made there, {nodes: [{id, tag, source, component}]}, ids as getTree's
	static function nodesAt(p:Dynamic):Dynamic
		return nodesAtOf(uis, p);

	// Ui.nodesAt's answer in these Uis
	public static function nodesAtOf(uis:Array<Ui>, p:Dynamic):Dynamic {
		var roots = [];
		for (ui in uis) {
			roots.push(ui.root);
			roots.push(ui.overlay);
		}
		var found = NodeSources.at(roots, p.file, Std.int(p.line), p.col == null ? 1 : Std.int(p.col));
		return {nodes: [for (n in found) {id: idOf(n, ids), tag: n.tag, source: sourceOf(n), component: componentOf(n)}]};
	}

	static function idOf(n:Node, seen:haxe.ds.ObjectMap<Node, Int>):Int {
		var id = ids.get(n);
		if (id == null) id = nextId++;
		seen.set(n, id);
		return id;
	}

	static function sourceOf(n:Node):Dynamic
		return n.source == null ? null : n.source.data();

	static function componentOf(n:Node):Dynamic
		return n.sourceComponent == null ? null : n.sourceComponent.data();

	static function node(n:Node, seen:haxe.ds.ObjectMap<Node, Int>):Dynamic {
		var id = idOf(n, seen);
		var s = n.used;
		var o:Dynamic = {
			id: id,
			tag: n.tag,
			x: n.absX,
			y: n.absY,
			width: n.width,
			height: n.height,
			style: {
				display: s.none ? "none" : s.inner == helder.ui.box.BoxStyle.FLEX ? "flex" : s.inner == helder.ui.box.BoxStyle.GRID ? "grid" : "block",
				flexDirection: s.flexDirection,
				flexGrow: s.flexGrow,
				opacity: s.opacity,
				background: color((s.backgroundColor : helder.gfx.Color)),
				color: color((s.text.colour : helder.gfx.Color)),
				fontSize: s.text.size,
			},
			text: Std.isOfType(n, TextNode) ? (cast n : TextNode).text : null,
			source: sourceOf(n),
			component: componentOf(n),
			children: [for (c in n.children) node(c, seen)],
		};
		return o;
	}

	static function color(c:Color):String
		return "#" + StringTools.hex((c : Int), 8).toLowerCase();
}
#end
