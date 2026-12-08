package helder.engine.ui.box;

// The engine's work for a window's document (Page's), in ms: all told, the last, how many
class DocumentStats {
	public var restyles(default, null) = 0;
	public var restyleMs(default, null) = 0.0;
	public var lastRestyle(default, null) = 0.0;
	// what the last update redid (DocumentView.PAINT, ORDER, LAYOUT, TREE)
	public var lastRedo(default, null) = 0;
	public var layouts(default, null) = 0;
	public var layoutMs(default, null) = 0.0;
	// (what the layouts and the paints allocated, in bytes: where a garbage collector knows; else 0)
	public var layoutBytes(default, null) = 0.0;
	public var paintBytes(default, null) = 0.0;
	public var lastLayout(default, null) = 0.0;
	public var paints(default, null) = 0;
	public var paintMs(default, null) = 0.0;
	public var lastPaint(default, null) = 0.0;
	// the paints' drawings made on the CPU (gradients, odd shapes)
	public var rasters(default, null) = 0;

	public function new() {}

	public function reset() {
		restyles = layouts = paints = rasters = 0;
		restyleMs = layoutMs = paintMs = lastRestyle = lastLayout = lastPaint = layoutBytes = paintBytes = 0;
	}

	@:allow(helder.engine.ui, helder.platform) function restyled(s:Float, redo:Int) {
		restyles++;
		restyleMs += lastRestyle = s * 1000;
		lastRedo = redo;
	}

	@:allow(helder.engine.ui, helder.platform) function laid(s:Float, bytes = 0.0) {
		layouts++;
		layoutMs += lastLayout = s * 1000;
		layoutBytes += bytes;
	}

	@:allow(helder.engine.ui, helder.platform) function painted(s:Float, r:Int, bytes = 0.0) {
		paints++;
		paintMs += lastPaint = s * 1000;
		rasters += r;
		paintBytes += bytes;
	}

	@:allow(helder.engine.ui, helder.platform) static inline function bytes():Float
		return #if (target.name == "hxmc") hxmc.GcStats.bytesAllocated() #else 0 #end;
}
