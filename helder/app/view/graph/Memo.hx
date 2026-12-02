package helder.app.view.graph;

// A derived value (view's README, Signals): called to read it, computed when
// first read and again when read after what it read changed; its readers
// are marked only when the result differs.
@:typescript
abstract Memo<T>(Node<T>) {
	@:allow(helder.app.view.graph) inline function new(n:Node<T>)
		this = n;

	@:op(a()) inline function read():T
		return this.read();

	// the value, not tracked
	public inline function peek():T
		return this.peek();

	@:allow(helder.app.view.graph) inline function node():Node<T>
		return this;
}
