package helder.engine.ui.box;

import helder.core.css.CssValue;
import helder.engine.css.CssComputing;
import helder.engine.css.CssGroup;
import helder.engine.css.CssStyle;

// Per-document bump/free-list arena for layout objects (Box, CssBoxStyle, CssStyle).
//
// Allocates from bounded free-lists and tracks live allocations in flat arrays so
// DocumentView.releaseLayout() and DocumentView.navigated() can bulk-clear and
// recycle objects in O(N) without leaking stale references or pinning high-water
// memory after navigating from a large page to a small one.
//
// Closed-world tree-shaking: CssBoxStyle and CssStyle pools are allocated lazily
// through callbacks only when open-world cascade code calls allocBoxStyle() or
// allocCssStyle(), so closed-world apps never link CssBoxStyle or CssStyle.
class LayoutArena {
	// Default high-water caps kept warm across same-document relayouts/recascades.
	public static inline var DEFAULT_MAX_BOXES = 4096;
	public static inline var DEFAULT_MAX_STYLES = 1024;
	public static inline var DEFAULT_MAX_CSS_STYLES = 1024;

	// Bounded caps retained after cross-document navigation so a huge page never
	// pins thousands of idle boxes/styles once navigated to a small page.
	public static inline var NAV_MAX_BOXES = 512;
	public static inline var NAV_MAX_STYLES = 256;
	public static inline var NAV_MAX_CSS_STYLES = 256;

	public var maxBoxes:Int;
	public var maxStyles:Int;
	public var maxCssStyles:Int;

	final boxFree:Array<Box> = [];
	final boxLive:Array<Box> = [];

	// Optional style-pool hooks populated only when open-world style pooling is used.
	var boxStylePool:Null<BoxStylePool> = null;
	var cssStylePool:Null<CssStylePool> = null;
	var releaseBoxStylesFn:Null<() -> Void> = null;
	var detachBoxStylesFn:Null<() -> Void> = null;
	var trimBoxStylesFn:Null<(Int) -> Void> = null;
	var dropBoxStylesFn:Null<() -> Void> = null;
	var releaseCssStylesFn:Null<() -> Void> = null;
	var detachCssStylesFn:Null<() -> Void> = null;
	var trimCssStylesFn:Null<(Int) -> Void> = null;
	var dropCssStylesFn:Null<() -> Void> = null;

	// Telemetry counters for verification and diagnostics.
	public var boxesAllocated(default, null) = 0;
	public var boxesReused(default, null) = 0;
	public var stylesAllocated(default, null) = 0;
	public var stylesReused(default, null) = 0;
	public var cssStylesAllocated(default, null) = 0;
	public var cssStylesReused(default, null) = 0;

	public var pooledBoxes(get, never):Int;
	public var liveBoxes(get, never):Int;
	public var pooledStyles(get, never):Int;
	public var liveStyles(get, never):Int;
	public var pooledCssStyles(get, never):Int;
	public var liveCssStyles(get, never):Int;

	inline function get_pooledBoxes():Int
		return boxFree.length;

	inline function get_liveBoxes():Int
		return boxLive.length;

	inline function get_pooledStyles():Int
		return boxStylePool == null ? 0 : boxStylePool.free.length;

	inline function get_liveStyles():Int
		return boxStylePool == null ? 0 : boxStylePool.live.length;

	inline function get_pooledCssStyles():Int
		return cssStylePool == null ? 0 : cssStylePool.free.length;

	inline function get_liveCssStyles():Int
		return cssStylePool == null ? 0 : cssStylePool.live.length;

	public function new(maxBoxes = DEFAULT_MAX_BOXES, maxStyles = DEFAULT_MAX_STYLES, maxCssStyles = DEFAULT_MAX_CSS_STYLES) {
		this.maxBoxes = maxBoxes < 0 ? 0 : maxBoxes;
		this.maxStyles = maxStyles < 0 ? 0 : maxStyles;
		this.maxCssStyles = maxCssStyles < 0 ? 0 : maxCssStyles;
	}

	// ---- Box allocation & bulk release

	public function allocBox(kind:BoxKind, style:BoxStyle, ?source:{}, ?pseudo:String):Box {
		boxesAllocated++;
		var b:Box;
		if (boxFree.length > 0) {
			b = boxFree.pop();
			b.reset(kind, style, source, pseudo);
			boxesReused++;
		} else {
			b = new Box(kind, style, source, pseudo);
		}
		boxLive.push(b);
		return b;
	}

	// Bulk-clear every live Box and return up to maxBoxes to the free-list.
	public function releaseBoxes() {
		var cap = maxBoxes < 0 ? 0 : maxBoxes;
		for (i in 0...boxLive.length) {
			var b = boxLive[i];
			b.clear();
			if (boxFree.length < cap) boxFree.push(b);
		}
		boxLive.resize(0);
	}

	// Trim the Box free-list to at most cap entries.
	public function trimBoxes(?cap:Int) {
		var limit = cap == null ? maxBoxes : (cap < 0 ? 0 : cap);
		if (limit > maxBoxes) limit = maxBoxes;
		if (boxFree.length > limit) {
			for (i in limit...boxFree.length) boxFree[i] = null;
			boxFree.resize(limit);
		}
	}

	// ---- CssBoxStyle allocation & bulk release (open-world cascade)

	public function allocBoxStyle(css:CssStyle, anonymous = false):CssBoxStyle {
		var pool = boxStylePool;
		if (pool == null) {
			pool = boxStylePool = new BoxStylePool();
			releaseBoxStylesFn = () -> pool.release(maxStyles);
			detachBoxStylesFn = () -> pool.detach();
			trimBoxStylesFn = limit -> pool.trim(limit < maxStyles ? limit : maxStyles);
			dropBoxStylesFn = () -> pool.dropAll();
		}
		stylesAllocated++;
		var s:CssBoxStyle;
		if (pool.free.length > 0) {
			s = pool.free.pop();
			s.reset(css, anonymous);
			stylesReused++;
		} else {
			s = new CssBoxStyle(css, anonymous);
		}
		pool.live.push(s);
		return s;
	}

	// ---- CssStyle allocation & bulk release (open-world cascade / direct pooling)

	public function allocCssStyle(styles:CssComputing, groups:Array<CssGroup>, customs:Map<String, Null<Array<CssValue>>>):CssStyle {
		var pool = cssStylePool;
		if (pool == null) {
			pool = cssStylePool = new CssStylePool();
			releaseCssStylesFn = () -> pool.release(maxCssStyles);
			detachCssStylesFn = () -> pool.detach();
			trimCssStylesFn = limit -> pool.trim(limit < maxCssStyles ? limit : maxCssStyles);
			dropCssStylesFn = () -> pool.dropAll();
		}
		cssStylesAllocated++;
		var s:CssStyle;
		if (pool.free.length > 0) {
			s = pool.free.pop();
			@:privateAccess s.reset(styles, groups, customs);
			cssStylesReused++;
		} else {
			s = @:privateAccess new CssStyle(styles, groups, customs);
		}
		pool.live.push(s);
		return s;
	}

	// Bulk-clear and recycle all live styles (CssBoxStyle and CssStyle) up to their caps.
	public function releaseStyles() {
		if (releaseBoxStylesFn != null) releaseBoxStylesFn();
		if (releaseCssStylesFn != null) releaseCssStylesFn();
	}

	// Detach live style tracking without clearing objects (used when active transitions
	// or animations may still reference previous BoxStyle instances).
	public function detachStyles() {
		if (detachBoxStylesFn != null) detachBoxStylesFn();
		if (detachCssStylesFn != null) detachCssStylesFn();
	}

	// Bulk-clear and recycle all live boxes and styles.
	public function release() {
		releaseBoxes();
		releaseStyles();
	}

	// Release all live objects and shrink free-lists to bounded high-water caps.
	public function trim(?boxCap:Int, ?styleCap:Int, ?cssStyleCap:Int) {
		release();
		trimBoxes(boxCap);
		if (trimBoxStylesFn != null) trimBoxStylesFn(styleCap == null ? maxStyles : (styleCap < 0 ? 0 : styleCap));
		if (trimCssStylesFn != null) trimCssStylesFn(cssStyleCap == null ? maxCssStyles : (cssStyleCap < 0 ? 0 : cssStyleCap));
	}

	// Release all live objects and empty all free-lists completely.
	public function dropAll() {
		releaseBoxes();
		for (i in 0...boxFree.length) boxFree[i] = null;
		boxFree.resize(0);
		if (dropBoxStylesFn != null) dropBoxStylesFn();
		if (dropCssStylesFn != null) dropCssStylesFn();
	}
}

private class BoxStylePool {
	public final free:Array<CssBoxStyle> = [];
	public final live:Array<CssBoxStyle> = [];

	public function new() {}

	public function release(cap:Int) {
		var limit = cap < 0 ? 0 : cap;
		for (i in 0...live.length) {
			var s = live[i];
			s.clear();
			if (free.length < limit) free.push(s);
		}
		live.resize(0);
	}

	public function detach() {
		live.resize(0);
	}

	public function trim(cap:Int) {
		var limit = cap < 0 ? 0 : cap;
		if (free.length > limit) {
			for (i in limit...free.length) free[i] = null;
			free.resize(limit);
		}
	}

	public function dropAll() {
		release(0);
		for (i in 0...free.length) free[i] = null;
		free.resize(0);
	}
}

private class CssStylePool {
	public final free:Array<CssStyle> = [];
	public final live:Array<CssStyle> = [];

	public function new() {}

	public function release(cap:Int) {
		var limit = cap < 0 ? 0 : cap;
		for (i in 0...live.length) {
			var s = live[i];
			@:privateAccess s.clear();
			if (free.length < limit) free.push(s);
		}
		live.resize(0);
	}

	public function detach() {
		live.resize(0);
	}

	public function trim(cap:Int) {
		var limit = cap < 0 ? 0 : cap;
		if (free.length > limit) {
			for (i in limit...free.length) free[i] = null;
			free.resize(limit);
		}
	}

	public function dropAll() {
		release(0);
		for (i in 0...free.length) free[i] = null;
		free.resize(0);
	}
}
