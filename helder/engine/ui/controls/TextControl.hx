package helder.engine.ui.controls;

import helder.engine.canvas.Painter;
import helder.engine.dom.Element;
import helder.engine.dom.HTMLInputElement;
import helder.engine.dom.HTMLTextAreaElement;
import helder.engine.ui.box.ReplacedContent;

// A text field's content, an <input>'s (its text types) or a <textarea>'s:
// its value laid out in the element's font (EngineText), the placeholder
// while it is empty, the selection, the caret while focused, an input
// method's composition underlined at the caret; one line scrolled to keep
// the caret in view, several wrapped to the box. Edited by TextEdit, the
// page handing it the keys, the text typed and the pointer (Page); the
// value and the selection written back to the element, each edit an input
// event at it. Its natural size a line's height by its CSS width (an
// input), or two lines (a textarea), until its font is known.
class TextControl extends ReplacedContent {
	public final edit = new TextEdit();
	public final element:Element;
	// whether it shows the caret: its element focused (Page)
	public var focused(default, set) = false;
	// an input method's text at the caret, not yet typed
	public var composition(default, null) = "";

	var para:Null<Paragraph> = null;
	var laidText:Null<String> = null;
	var laidWidth = -1.0;
	var laidFont:Null<Font> = null;
	var scroll = 0.0;
	var writing = false;
	// (edited by the user since it took the focus: a change event when it loses it)
	var changed = false;
	// (where it was last painted: its content box, the document's coordinates)
	final at = [0.0, 0.0, 0.0, 0.0];

	var laidFaces = 0;

	static final engine = new EngineText();

	function new(el:Element) {
		element = el;
		var area = Std.downcast(el, HTMLTextAreaElement);
		edit.multiline = area != null;
		edit.secret = el.getAttribute("type") == "password";
		edit.readOnly = el.hasAttribute("readonly");
		read();
		resize(Math.NaN, edit.multiline ? 32 : 17);
		edit.onChange = edited -> {
			write();
			if (edited) {
				// (the user's edit: trusted, and its change event due when the field loses the focus)
				changed = true;
				helder.engine.ui.box.DomInput.fire(element, new helder.engine.dom.InputEvent("input", {bubbles: true, composed: true, inputType: "insertText"}));
			}
			repaint();
		};
		edit.lineAt = (i, down) -> {
			var p = para;
			if (p == null) return -1;
			var c = p.caret(i), y = down ? c.y + c.height * 1.5 : c.y - c.height * 0.5;
			return y < 0 || y > p.height ? -1 : p.hit(c.x, y);
		};
		var shown = () -> {
			if (!writing) read();
			repaint();
		};
		if (area != null) area.shown = shown else (cast el : HTMLInputElement).shown = shown;
	}

	// a text field's element made (HtmlTags' factories): its content; a checkbox's or radio's CheckControl
	@:world.links("text editing")
	public static function attach(el:Element):Element {
		var input = Std.downcast(el, HTMLInputElement);
		if (input == null || input.texty()) ReplacedContent.set(el, new TextControl(el)) else CheckControl.attach(input);
		return el;
	}

	public static function of(el:Null<Element>):Null<TextControl>
		return el == null ? null : Std.downcast(ReplacedContent.of(el), TextControl);

	// (the focus leaving after the user's edit: its change event, before blur, HTML's focus update steps)
	override public function focus(on:Bool) {
		focused = on;
		if (on) return;
		compose("");
		if (!changed) return;
		changed = false;
		helder.engine.ui.box.DomInput.fire(element, new helder.engine.dom.Event("change", {bubbles: true}));
	}

	override public function keyDown(k:Int, mods:Int):Bool
		return edit.key(k, mods);

	override public function typed(s:String):Bool {
		compose("");
		edit.insert(s);
		return true;
	}

	override public function press(x:Float, y:Float, extend:Bool):Bool {
		var i = indexAt(x, y), now = helder.engine.ui.Page.now();
		presses = presses < 3 && now - pressedAt < AGAIN_S && Math.abs(x - pressX) < SLOP && Math.abs(y - pressY) < SLOP ? presses + 1 : 1;
		pressedAt = now;
		pressX = x;
		pressY = y;
		dragging = false;
		if (extend || presses == 1) edit.select(extend ? edit.anchor : i, i) else if (presses == 2) {
			var w = edit.wordAround(i);
			edit.select(w.start, w.end);
		} else edit.selectAll();
		return true;
	}

	// (a second press selects its word, a third all of it; a hand's tremble is no drag: what the press selected, or
	// the focus it gave, kept)
	static inline var AGAIN_S = 0.5;
	static inline var SLOP = 4.0;
	var presses = 0;
	var pressedAt = -1.0;
	var pressX = 0.0;
	var pressY = 0.0;
	var dragging = false;

	override public function drag(x:Float, y:Float) {
		if (!dragging) {
			if (Math.abs(x - pressX) < SLOP && Math.abs(y - pressY) < SLOP) return;
			dragging = true;
			if (presses == 1) edit.select(indexAt(pressX, pressY), indexAt(pressX, pressY));
		}
		edit.select(edit.anchor, indexAt(x, y));
	}

	override public function textState():Null<{text:String, start:Int, end:Int, multiline:Bool}>
		return {text: edit.text, start: edit.start, end: edit.end, multiline: edit.multiline};

	override public function replaceRange(start:Int, end:Int, text:String) {
		compose("");
		edit.select(start, end);
		edit.replace(text);
	}

	override public function selectRange(start:Int, end:Int)
		edit.select(start, end);

	override public function copyText():Null<String>
		return edit.selected();

	override public function cut()
		if (!edit.readOnly) edit.replace("");

	override public function paste(s:String):Bool {
		edit.replace(s);
		return true;
	}

	function set_focused(v:Bool):Bool {
		if (v != focused) {
			focused = v;
			repaint();
		}
		return v;
	}

	// (the element's value and selection into the edit)
	function read() {
		var area = Std.downcast(element, HTMLTextAreaElement);
		if (area != null) edit.set(area.value, area.selectionStart, area.selectionEnd);
		else {
			var i:HTMLInputElement = cast element;
			edit.set(i.value, i.selectionStart, i.selectionEnd);
		}
	}

	// (the edit's back into the element)
	function write() {
		writing = true;
		var area = Std.downcast(element, HTMLTextAreaElement);
		if (area != null) {
			if (area.value != edit.text) area.value = edit.text;
			area.setSelectionRange(edit.start, edit.end);
		} else {
			var i:HTMLInputElement = cast element;
			if (i.value != edit.text) i.value = edit.text;
			i.setSelectionRange(edit.start, edit.end);
		}
		writing = false;
	}

	// an input method's composition at the caret ("": none)
	override public function compose(s:String) {
		composition = s;
		repaint();
	}

	// (its text as shown: a password's dots, the composition at the caret)
	function display():String {
		var t = edit.secret ? [for (_ in 0...edit.text.length) "•"].join("") : edit.text;
		return composition == "" ? t : t.substr(0, edit.start) + composition + t.substr(edit.end);
	}

	// the caret's rectangle in the document (an input method's place): null unless painted
	override public function caretRect():Null<{x:Float, y:Float, width:Float, height:Float}> {
		var p = para;
		if (p == null) return null;
		var c = p.caret(edit.caret + composition.length);
		return {x: at[0] + c.x - scroll, y: at[1] + top(p) + c.y, width: 1, height: c.height};
	}

	// the index under a point of the document
	public function indexAt(x:Float, y:Float):Int {
		var p = para;
		if (p == null) return edit.caret;
		return Std.int(Math.min(p.hit(x - at[0] + scroll, y - at[1] - top(p)), edit.text.length));
	}

	// (a line's top: one line centred in the box)
	inline function top(p:Paragraph):Float
		return edit.multiline ? 0 : Math.max(0, (at[3] - p.height) / 2);

	// (in the fonts of the element's page)
	public static function textOf(el:Element):EngineText {
		var view = Page.of(el.ownerDocument)?.view;
		return view == null ? engine : view.controlText ??= new EngineText(null, view.fonts);
	}

	function font():Font {
		var page = Page.of(element.ownerDocument), boxes = page == null ? [] : page.view.boxesOf(element);
		var t = boxes.length > 0 ? boxes[0].style.text : null;
		if (t == null) return new Font("sans-serif", 13.33, 400, false, 1.2);
		var lh = !Math.isNaN(t.height) && t.height > 0 && t.size > 0 ? t.height / t.size : 1.2;
		return new Font(t.families.join(","), t.size, t.weight, t.style != Normal, lh);
	}

	function colour():Int {
		var page = Page.of(element.ownerDocument), boxes = page == null ? [] : page.view.boxesOf(element);
		return boxes.length > 0 ? boxes[0].style.text.colour : 0xFF000000;
	}

	// (what a line shorter than its box leaves before it: its text-align's)
	function slack(room:Float):Float {
		var page = Page.of(element.ownerDocument), boxes = page == null ? [] : page.view.boxesOf(element);
		if (boxes.length == 0) return 0;
		var t = boxes[0].style.text;
		return switch t.align {
			case Center: room / 2;
			case Right: room;
			case End: boxes[0].style.rtl ? 0 : room;
			case Start: boxes[0].style.rtl ? room : 0;
			case _: 0;
		}
	}

	// (a placeholder's colour: its ::placeholder's, at its opacity (none: a label floats over it); half the text's where
	// no rule gives it one)
	function hint(colour:Int):Int {
		var page = Page.of(element.ownerDocument), styles = page == null ? null : page.view.styles, s = styles == null ? null : styles.pseudo(element, "placeholder");
		var own = s == null || s.text.colour == colour ? (colour & 0xFFFFFF) | (colour >>> 25 << 24) : s.text.colour;
		return s == null ? own : (own & 0xFFFFFF) | (Math.round((own >>> 24) * s.opacity) << 24);
	}

	public function paint(painter:Painter, x:Float, y:Float, w:Float, h:Float) {
		at[0] = x;
		at[1] = y;
		at[2] = w;
		at[3] = h;
		var up = Std.downcast(painter, helder.engine.ui.box.UiPainter);
		if (up == null) return;
		var c = up.canvas, f = font(), text = display(), empty = text == "";
		var placeholder = element.getAttribute("placeholder") ?? "";
		var t = empty ? placeholder : text, width = edit.multiline ? w : Math.NaN;
		var engine = textOf(element), faces = engine.faces();
		if (para == null || faces != laidFaces || t != laidText || width != laidWidth || laidFont == null || laidFont.size != f.size || laidFont.family != f.family || laidFont.lineHeight != f.lineHeight) {
			para = engine.layout(t, f, width, null, 0, false, -1, -1, para);
			laidText = t;
			laidFaces = faces;
			laidWidth = width;
			laidFont = f;
			// (one line's height its natural height: laid out again where it differs)
			if (!edit.multiline && Math.abs(para.height - height) > 0.5) resize(Math.NaN, para.height);
		}
		var p = para, ty = y + top(p);
		// (one line: the caret kept in view)
		if (!edit.multiline) {
			var cx = p.caret(edit.caret + composition.length).x;
			if (cx - scroll > w - 2) scroll = cx - w + 2;
			if (cx - scroll < 0) scroll = cx;
			if (p.width - scroll < w) scroll = p.width > w ? p.width - w : -slack(w - p.width);
		} else scroll = 0;
		c.pushClip(x, y, w, h, 0);
		var ox = x - scroll;
		if (!empty && edit.start != edit.end && composition == "") {
			var selColor = ControlPlatform.theme(ControlPlatform.forDocument(element.ownerDocument)).light.selectionColor;
			for (r in p.selection(edit.start, edit.end)) c.rect(ox + r.x, ty + r.y, r.width, p.caret(edit.start).height, 0, selColor, 0, 0);
		}
		var colour = colour();
		c.text(p, ox, ty, edit.multiline ? w : p.width, Left, empty ? hint(colour) : colour);
		// (the composition underlined)
		if (composition != "") for (r in p.selection(edit.start, edit.start + composition.length))
			c.rect(ox + r.x, ty + r.y + p.baseline + 2, r.width, 1, 0, colour, 0, 0);
		if (focused && edit.start == edit.end) {
			var k = p.caret(empty ? 0 : edit.caret + composition.length);
			c.rect(ox + k.x, ty + k.y, 1, k.height, 0, colour, 0, 0);
		}
		c.popClip();
	}
}
