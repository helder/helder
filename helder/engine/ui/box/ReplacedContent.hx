package helder.engine.ui.box;

import helder.engine.canvas.Painter;
import helder.engine.dom.Element;

// What a program draws in a document: an element's content as a replaced
// element's, as a <canvas>'s or a <video>'s is (a scene, sprites, a video,
// a web view): its natural size (NaN: none, the element's CSS size alone),
// drawn into its content box on the painter (a window's: UiPainter, whose
// canvas takes GPU textures). Pointer and key events reach the element as
// DOM events. Attached to an element with set; repaint asks the documents
// showing it to draw it again, resized to lay it out again.
abstract class ReplacedContent {
	public var width(default, null) = Math.NaN;
	public var height(default, null) = Math.NaN;

	// (what shows it: its view's, DocumentView.paint's)
	@:allow(helder.engine.ui.box) var shown:Null<Void->Void> = null;
	@:allow(helder.engine.ui.box) var sized:Null<Void->Void> = null;

	public abstract function paint(p:Painter, x:Float, y:Float, w:Float, h:Float):Void;

	// ---- a control's interaction with its element (Page's: those a program makes linked alone)

	// a key while its element is focused: whether it took it
	public function keyDown(key:Int, mods:Int):Bool
		return false;

	// its activation (a click, Space): whether it has one
	public function activate():Bool
		return false;

	// text typed while focused, an input method's composition ("": none)
	public function typed(text:String):Bool
		return false;

	public function compose(text:String) {}

	// a press at x, y (the document's: Shift extending), the drag after it: whether it took them
	public function press(x:Float, y:Float, extend:Bool):Bool
		return false;

	public function drag(x:Float, y:Float) {}

	// release after a press taken by this content: true suppresses the parent document's click
	public function release(x:Float, y:Float, button:Int):Bool
		return false;

	// pointer movement over this content (document coords) and leave
	public function move(x:Float, y:Float) {}

	public function leave() {}

	// cursor over this content (null: the element's CSS cursor)
	public function cursor():Null<helder.core.input.Cursor>
		return null;

	// a wheel or trackpad scroll at x, y (the document's): whether it took it
	public function wheel(x:Float, y:Float, dx:Float, dy:Float, eased:Bool, mods:Int, phase:Int, momentum:Int):Bool
		return false;

	// its element focused or not
	public function focus(on:Bool) {}

	// its selection's text (copy; null: none of its own), cut out, the clipboard's text pasted in
	public function copyText():Null<String>
		return null;

	public function cut() {}

	public function paste(text:String):Bool
		return false;

	// its text and selection, an input method's surrounding text (null: none), whether it has lines
	public function textState():Null<{text:String, start:Int, end:Int, multiline:Bool}>
		return null;

	// an input method's edit of start...end (UTF-16), its selection set
	public function replaceRange(start:Int, end:Int, text:String) {}

	public function selectRange(start:Int, end:Int) {}

	// the caret in the document (an input method's place; null: none)
	public function caretRect():Null<{x:Float, y:Float, width:Float, height:Float}>
		return null;

	// the one that takes the keys first (an open popup's: a select's)
	public static var modal:Null<ReplacedContent> = null;

	// drawn again at the next frame
	public function repaint()
		if (shown != null) shown();

	// another natural size: laid out again
	public function resize(w:Float, h:Float) {
		if (w == width && h == height) return;
		width = w;
		height = h;
		if (sized != null) sized();
	}

	// el's content (null: none, el as its tag has it); the document lays it out again
	public static function set(el:Element, c:Null<ReplacedContent>) {
		var old = of(el);
		@:privateAccess el.replaced = c;
		// (its box made again: the attribute's change does it; quiet, where its box is yet to be made)
		if (quiet) return;
		// (always mutate the attribute value when attaching content so a quiet clear beforehand never skips box rebuild)
		if (c != null) {
			if (el.hasAttribute("helder-replaced")) el.setAttribute("helder-replaced", el.getAttribute("helder-replaced") == "" ? "1" : "")
			else el.setAttribute("helder-replaced", "");
		} else {
			el.removeAttribute("helder-replaced");
		}
	}

	// (set while content is given to elements whose boxes are not made yet: no box made again for it, DocumentView's
	// controls before its tree, an inserted node's before its splice)
	@:noCompletion public static var quiet = false;

	public static inline function of(el:Element):Null<ReplacedContent>
		return @:privateAccess el.replaced;
}
