package helder.ui.box;

import helder.canvas.Painter;
import helder.dom.Element;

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
	@:allow(helder.ui.box) var shown:Null<Void->Void> = null;
	@:allow(helder.ui.box) var sized:Null<Void->Void> = null;

	public abstract function paint(p:Painter, x:Float, y:Float, w:Float, h:Float):Void;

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

	static final attached = new haxe.ds.ObjectMap<Element, ReplacedContent>();

	// el's content (null: none, el as its tag has it); the document lays it out again
	public static function set(el:Element, c:Null<ReplacedContent>) {
		if (c == null) attached.remove(el) else attached.set(el, c);
		// (its box made again: the attribute's change does it)
		el.toggleAttribute("helder-replaced", c != null);
	}

	public static inline function of(el:Element):Null<ReplacedContent>
		return attached.get(el);
}
