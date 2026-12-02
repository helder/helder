package helder.engine.ui.draw;


// A subtree painted into a display list of its own (Ui.paint), kept from
// frame to frame while nothing it paints changes: a scroller's content,
// below its clip and above its scroll translation, so that a scroll only
// moves where it is drawn; a node whose transform or opacity moves, so
// that only they change; the window's tree, the root, holding the others.
// A scroller's is recorded over what is seen and a viewport each way,
// recorded again once a scroll goes past that. On the GPU a layer that
// holds no other and draws nothing anew each frame is drawn from tiles of
// its own (Renderer.layerTiles), kept while it is unchanged.
class Layer {
	// its node (null: the root's), and whether it is that scroller's content
	public final node:Null<Drawn>;
	public final scroll:Bool;
	public final list = new DisplayList();
	// (the layer whose list holds it)
	@:allow(helder.engine.ui, helder.platform) var parent:Null<Layer> = null;
	// (what it paints changed; recorded again each frame: what it paints asks for frames, or moves on its own)
	@:allow(helder.engine.ui, helder.platform) var dirty = true;
	@:allow(helder.engine.ui, helder.platform) var volatile = false;
	// (what it was recorded over, in its coordinates; the window's state then: Ui.paintKey)
	@:allow(helder.engine.ui, helder.platform) var x0 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var y0 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var x1 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var y1 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var key = -1;
	// (what was seen of it as it was last walked: what it is recorded over reaches past it)
	@:allow(helder.engine.ui, helder.platform) var seenX0 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var seenY0 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var seenX1 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var seenY1 = 0.0;
	// (the paint it was last recorded in)
	@:allow(helder.engine.ui, helder.platform) var recordedAt = -1;
	// (under visibility hidden where it was recorded, and in its parent's list now)
	@:allow(helder.engine.ui, helder.platform) var hidden = false;
	@:allow(helder.engine.ui, helder.platform) var hiddenIn = false;
	// (bumped as what it shows changes: recorded again, a layer it holds moved; its tiles' then)
	@:allow(helder.engine.ui, helder.platform) var stamp = 0;
	// (bumped only as what it paints changes, not as it is recorded over more: tiles drawn before stand)
	@:allow(helder.engine.ui, helder.platform) var content = 0;
	// (what changed when content was last bumped from damagedFrom: rectangles
	// x0, y0, x1, y1 in its coordinates, its tiles outside them kept; null: all of it)
	@:allow(helder.engine.ui, helder.platform) var damage:Null<Array<Float>> = null;
	@:allow(helder.engine.ui, helder.platform) var damagedFrom = -1;
	// (its sticky nodes' scrollers and their offsets as recorded: recorded again when they scroll)
	@:allow(helder.engine.ui, helder.platform) final sticky:Array<Drawn> = [];
	@:allow(helder.engine.ui, helder.platform) final stuck:Array<Float> = [];
	// (the paint it last moved in: a scroll, a transform, an opacity; its offsets then)
	@:allow(helder.engine.ui, helder.platform) var movedAt = -1000;
	@:allow(helder.engine.ui, helder.platform) var lastX = 0.0;
	@:allow(helder.engine.ui, helder.platform) var lastY = 0.0;
	// (it moved in the last few paints: its tiles drawn where they fall, not drawn again)
	@:allow(helder.engine.ui, helder.platform) var moving = false;
	// (its tiles drawn so since it last rested: paints asked for until it rests, which draws them again)
	@:allow(helder.engine.ui, helder.platform) var snapped = false;
	// (a scroller's background under its content, opaque, where nothing
	// else is (no image, no inset shadow; 0: not so): its tiles drawn over it)
	@:allow(helder.engine.ui, helder.platform) var backdrop = 0;
	// (what an animated node's layer paints, before its transform: its tiles')
	@:allow(helder.engine.ui, helder.platform) var bx0 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var by0 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var bx1 = 0.0;
	@:allow(helder.engine.ui, helder.platform) var by1 = 0.0;
	// (the record it was last recorded in: Ui.ticks then, what its nodes' entries are of)
	@:allow(helder.engine.ui, helder.platform) var tick = -1;
	// (where it was last drawn, for a window kept between frames (Ui.paint's
	// damage): its matrix to the window, its opacity, the window's pixels it
	// covered; a scroller's scrollbars as drawn then)
	@:allow(helder.engine.ui, helder.platform) final drawn:Array<Float> = [];
	@:allow(helder.engine.ui, helder.platform) var bars:Null<DisplayList> = null;

	// (a scroller's, as its host drew it, for the compositor: its offsets
	// x, y; how far it scrolls along x, y; its thumbs' tracks (start,
	// length) and lengths along x, then y; its clip (x0, y0, x1, y1) in the
	// coordinates of the content it is in; how far it may scroll from its
	// offsets and still show what it was recorded over, back and on along x, then y;
	// whether its offsets are the host's own since its last frame, 1, or the compositor's, 0)
	@:allow(helder.engine.ui, helder.platform) final frame:Array<Float> = [for (_ in 0...19) 0.0];

	// where what it draws can be in its parent's list (x0, y0, x1, y1): a scroller's view, a mover's travel
	// (LayerSplit's unit box: what its parent draws after it there is drawn over it, DisplayList.split)
	public var reach = [-1e9, -1e9, 1e9, 1e9];

	public function new(node:Null<Drawn>, scroll:Bool) {
		this.node = node;
		this.scroll = scroll;
	}

	// whether it covers x0, y0, x1, y1 as recorded
	@:allow(helder.engine.ui, helder.platform) inline function covers(x0:Float, y0:Float, x1:Float, y1:Float):Bool
		return x0 >= this.x0 && y0 >= this.y0 && x1 <= this.x1 && y1 <= this.y1;

	// (what it shows changed: its tiles', its parents' too)
	@:allow(helder.engine.ui, helder.platform) function bump() {
		var l = this;
		while (l != null) {
			l.stamp++;
			l = l.parent;
		}
	}

	// whether it can be drawn from tiles: it holds no layer, or what it draws is split among those it holds (below
	// them tiles), and draws nothing anew each frame
	@:allow(helder.engine.ui, helder.platform) inline function tiled():Bool
		return !volatile && (list.layers == 0 || list.places != null) && list.live == 0 && list.length > 0;
}
