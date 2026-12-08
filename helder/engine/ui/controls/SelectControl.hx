package helder.engine.ui.controls;

import helder.core.Color;

import helder.engine.canvas.Painter;
import helder.engine.dom.Element;
import helder.engine.dom.HTMLOptionElement;
import helder.engine.dom.HTMLSelectElement;
import helder.engine.dom.TopLayer;
import helder.engine.ui.box.ReplacedContent;

// A <select>'s content, a drop-down as macOS draws one: the selected
// option's label and a chevron, as wide as its widest option. Its
// activation (a click, Space, Enter, Alt+Down) opens its options in the
// top layer: an auto popover of a row each, under the select (placed from
// its box until anchor positioning), the selected one marked; a click on a
// row, or Up, Down and Enter, chooses (the option selected, then input and
// change at the select); Escape or a press outside closes it (the
// popover's light dismiss).
class SelectControl extends ReplacedContent {
	public final select:HTMLSelectElement;
	// the popup while it is open
	public var popup(default, null):Null<Element> = null;
	// the row the keys are on in it
	public var highlighted(default, null) = -1;

	var para:Null<Paragraph> = null;
	var laid:Null<String> = null;

	var faces = 0;
	// (the open one: the keys its)
	public static var open(default, null):Null<SelectControl> = null;

	function new(el:HTMLSelectElement) {
		select = el;
		// (a width until its options are measured, at its first paint)
		resize(60, 17);
		el.shown = () -> {
			laid = null;
			repaint();
		};
	}

	@:world.links("select")
	public static function attach(el:Element):Element {
		var s = Std.downcast(el, HTMLSelectElement);
		if (s != null && !s.hasAttribute("multiple")) ReplacedContent.set(el, new SelectControl(s));
		return el;
	}

	public static function of(el:Null<Element>):Null<SelectControl>
		return el == null ? null : Std.downcast(ReplacedContent.of(el), SelectControl);

	function font():Font {
		var page = Page.of(select.ownerDocument), boxes = page == null ? [] : page.view.boxesOf(select);
		var t = boxes.length > 0 ? boxes[0].style.text : null;
		return t == null ? new Font("sans-serif", 13.33, 400, false, 1.2) : new Font(t.families.join(","), t.size, t.weight, false, 1.2);
	}

	// (its natural width: the widest option's label and the chevron's room)
	function measure(f:Font) {
		var widest = 0.0, h = 17.0, engine = TextControl.textOf(select);
		for (o in select.options) {
			var p = engine.layout(o.label, f, Math.NaN);
			widest = Math.max(widest, p.width);
			h = p.height;
		}
		resize(Math.ceil(widest) + 22, Math.ceil(h));
	}

	public function paint(painter:Painter, x:Float, y:Float, w:Float, h:Float) {
		var up = Std.downcast(painter, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var c = up.canvas, f = font(), i = select.selectedIndex, label = i < 0 ? "" : select.options[i].label;
		var engine = TextControl.textOf(select);
		if (laid != label || para == null || faces != engine.faces()) {
			faces = engine.faces();
			measure(f);
			para = engine.layout(label, f, Math.NaN, null, 0, false, -1, -1, para);
			laid = label;
		}
		var page = Page.of(select.ownerDocument), boxes = page == null ? [] : page.view.boxesOf(select);
		var colour = boxes.length > 0 ? boxes[0].style.text.colour : 0xFF000000;
		c.pushClip(x, y, w, h, 0);
		c.text(para, x, y + (h - para.height) / 2, para.width, Left, colour);
		c.popClip();
		// (the chevron: two strokes down at the right)
		var cx = x + w - 8, cy = y + h / 2, path = new Path();
		path.moveTo(cx - 3.5, cy - 1.5);
		path.lineTo(cx, cy + 2);
		path.lineTo(cx + 3.5, cy - 1.5);
		c.path(path, null, {width: 1.5, paint: colour, cap: Round, join: Round});
	}

	override public function activate():Bool {
		show();
		return true;
	}

	override public function keyDown(k:Int, mods:Int):Bool {
		if (popup != null) return key(k);
		if (k != Key.SPACE && k != Key.ENTER && !(k == Key.DOWN && mods & helder.core.input.Mods.ALT != 0)) return false;
		show();
		return true;
	}

	// its options opened in the top layer under it
	public function show() {
		if (popup != null || select.hasAttribute("disabled")) return;
		var doc = select.ownerDocument, page = Page.of(doc);
		if (page == null) return;
		var boxes = page.view.boxesOf(select);
		if (boxes.length == 0) return;
		var id = page.view.fragmentOf(boxes[0]), at = page.view.fragments.absolute(id);
		var w = page.view.fragments.width(id), h = page.view.fragments.height(id);
		// (its rows' and its own tag: div, styled as HTML's)
		CompiledStyles.part("div");
		var theme = ControlPlatform.theme(ControlPlatform.forDocument(doc));
		var pr = theme.metrics.popupRadius;
		var p = doc.createElement("div");
		p.setAttribute("popover", "auto");
		styled(p, 'position:absolute;left:${at.x}px;top:${at.y + h + 2}px;min-width:${w}px;padding:4px 0;border-radius:${pr}px;border-width:1px',
			() -> [word("position", "absolute"), px("left", at.x), px("top", at.y + h + 2), px("min-width", w)].concat(sides("padding-", "", [4, 0, 4, 0]))
				.concat(corners(pr)).concat(sides("border-", "-width", [1, 1, 1, 1])));
		var options = select.options;
		for (k in 0...options.length) {
			var row = doc.createElement("div");
			row.textContent = options[k].label;
			row.addEventListener("click", _ -> choose(k));
			row.addEventListener("pointermove", _ -> mark(k));
			p.append(row);
		}
		p.addEventListener("toggle", e -> if ((cast e : helder.engine.dom.TopLayer.ToggleEvent).newState == "closed") closed());
		(doc.body ?? doc.documentElement).append(p);
		popup = p;
		open = this;
		ReplacedContent.modal = this;
		TopLayer.showPopover(p, select);
		mark(select.selectedIndex);
	}

	// (a row marked: the platform accent behind it, its text white)
	function mark(k:Int) {
		var p = popup;
		if (p == null) return;
		highlighted = k;
		var pal = ControlPlatform.theme(ControlPlatform.forDocument(select.ownerDocument)).light;
		var ac = pal.accentColor;
		var r = (ac >> 16) & 0xFF, g = (ac >> 8) & 0xFF, b = ac & 0xFF;
		var i = 0, row = p.firstElementChild;
		while (row != null) {
			if (i == k) styled(row, 'padding:2px 12px;background:${pal.accent};color:#fff;border-radius:4px', () -> sides("padding-", "", [2, 12, 2, 12])
				.concat([colour("background-color", r, g, b), colour("color", 255, 255, 255)])
				.concat(corners(4))) else styled(row, "padding:2px 12px", () -> sides("padding-", "", [2, 12, 2, 12]));
			row = row.nextElementSibling;
			i++;
		}
	}

	// the keys while it is open: whether they were its
	public function key(k:Int):Bool {
		var n = select.options.length;
		switch k {
			case Key.DOWN: mark(Std.int(Math.min(n - 1, highlighted + 1)));
			case Key.UP: mark(Std.int(Math.max(0, highlighted - 1)));
			case Key.ENTER | Key.SPACE: choose(highlighted);
			case Key.ESCAPE: hide();
			case _: return false;
		}
		return true;
	}

	// an option chosen: selected, input and change, the popup closed
	public function choose(k:Int) {
		var changed = k >= 0 && k != select.selectedIndex;
		if (k >= 0) select.selectedIndex = k;
		hide();
		if (!changed) return;
		helder.engine.ui.box.DomInput.fire(select, new helder.engine.dom.InputEvent("input", {bubbles: true, composed: true}));
		helder.engine.ui.box.DomInput.fire(select, new helder.engine.dom.Event("change", {bubbles: true}));
	}

	public function hide()
		if (popup != null) TopLayer.hidePopover(popup);

	// (its popup closed, by it or by light dismiss: taken out)
	function closed() {
		var p = popup;
		popup = null;
		if (open == this) open = null;
		if (ReplacedContent.modal == this) ReplacedContent.modal = null;
		highlighted = -1;
		if (p != null && p.parentNode != null) p.remove();
	}

	// (a style attribute's text, and its declarations computed for a closed world: CompiledStyles')
	static function styled(el:Element, css:String, declared:() -> Array<helder.engine.css.CssSheet.CssDeclared>) {
		CompiledStyles.declare(css, declared());
		el.setAttribute("style", css);
	}

	static function decl(name:String, t:helder.engine.css.CssTerm):helder.engine.css.CssSheet.CssDeclared
		return {property: name, id: cast helder.engine.css.CssProperties.of(name), value: Computed([t]), important: false};

	static function px(name:String, v:Float)
		return decl(name, Dimension(v, "px"));

	static function word(name:String, k:String)
		return decl(name, Keyword(k));

	static function colour(name:String, r:Int, g:Int, b:Int)
		return decl(name, Color({space: "srgb", c: [r / 255, g / 255, b / 255], alpha: 1}));

	static function sides(prefix:String, suffix:String, v:Array<Float>)
		return [for (k in 0...4) px(prefix + ["top", "right", "bottom", "left"][k] + suffix, v[k])];

	static function corners(r:Float)
		return [for (c in ["top-left", "top-right", "bottom-right", "bottom-left"]) px('border-$c-radius', r)];
}
