package helder.engine.ui.draw;

// What a display list records on its own (DisplayList.node, entry): its
// place in the last recording, the frames it was drawn and painted in. A
// document's paint layers' owners, to come
class Drawn {
	public var drawn = false;
	public var drawnAt = -1;
	public var paintedAt = -1;
	public var entry = -1;

	public function new() {}
}
