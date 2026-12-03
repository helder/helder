package helder.web.streams;

// O(1)-amortized FIFO queue with per-entry sizes (WHATWG Streams Standard §8.1
// Queue-with-sizes). Uses a head index and compacts only when half the backing
// array is consumed, keeping allocations minimal.
class StreamQueue<T> {
	var items:Array<T> = [];
	var sizes:Array<Float> = [];
	var head:Int = 0;

	public var totalSize(default, null):Float = 0.0;
	public var length(get, never):Int;

	public function new() {}

	inline function get_length():Int
		return items.length - head;

	public inline function isEmpty():Bool
		return head >= items.length;

	public function enqueue(value:T, size:Float):Void {
		items.push(value);
		sizes.push(size);
		totalSize += size;
	}

	public function dequeue():T {
		var i = head++;
		var v = items[i];
		var s = sizes[i];
		items[i] = null;
		totalSize -= s;
		if (head >= items.length) {
			head = 0;
			items.resize(0);
			sizes.resize(0);
			totalSize = 0.0;
		} else {
			if (totalSize < 0.0) totalSize = 0.0;
			if (head > 64 && (head << 1) >= items.length) compact();
		}
		return v;
	}

	public inline function peek():T
		return items[head];

	public function reset():Void {
		head = 0;
		items.resize(0);
		sizes.resize(0);
		totalSize = 0.0;
	}

	function compact():Void {
		var rem = items.length - head;
		for (i in 0...rem) {
			items[i] = items[head + i];
			sizes[i] = sizes[head + i];
		}
		items.resize(rem);
		sizes.resize(rem);
		head = 0;
	}
}
