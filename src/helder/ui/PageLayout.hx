package helder.ui;

import haxe.ds.ObjectMap;
import helder.dom.DocumentLayout;
import helder.dom.Node;
import helder.ui.box.BoxTree;
import helder.ui.box.Fragments;

// A Page's layout as its document's script reads it (DocumentLayout): each
// node's border boxes from the last layout's fragments, less the page's
// scroll; the window's size, scale and scheme
class PageLayout implements DocumentLayout {
	final page:Page;
	var made:Null<ObjectMap<Node, Array<Array<Float>>>> = null;
	var madeFor = -1.0;
	var madeRoot = -2;

	public function new(page:Page)
		this.page = page;

	public function rects(node:Node):Array<Array<Float>> {
		var view = page.view;
		// (made again once a frame, or after a new layout)
		if (made == null || madeFor != Page.now() || madeRoot != view.root) {
			made = new ObjectMap();
			madeFor = Page.now();
			madeRoot = view.root;
			if (view.root >= 0) visit(view.fragments, view.root, -page.scrollX, -page.scrollY);
		}
		return [for (r in made.get(node) ?? []) r.copy()];
	}

	function visit(f:Fragments, id:Int, x:Float, y:Float) {
		x += f.x(id);
		y += f.y(id);
		var kind = f.kind(id);
		if (kind != Fragments.LINE) {
			var b = f.box(id);
			var n = BoxTree.nodeOf(b);
			if (n != null && b.pseudo == null) {
				var list = made.get(n);
				if (list == null) made.set(n, list = []);
				list.push([x, y, f.width(id), f.height(id)]);
			}
		}
		var c = f.first(id);
		while (c >= 0) {
			visit(f, c, x, y);
			c = f.next(c);
		}
	}

	public function computed(el:helder.dom.Element, property:String):Null<String> {
		// (its box's style: what shows, a transition's values in it; else the cascade's)
		var s:Null<helder.ui.box.BoxStyle> = null;
		for (b in page.view.boxesOf(el)) if (b.pseudo == null) {
			s = b.style;
			break;
		}
		if (s == null && page.view.styles != null) s = page.view.styles.cached(el);
		var css = s == null ? null : s.css;
		return css == null ? null : css.text(property);
	}

	public function viewport()
		return {width: page.width, height: page.height, scale: page.scale, dark: page.dark};
}
