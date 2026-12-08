package helder.engine.ui.flow;

import helder.engine.css.CssTerm;
import helder.engine.ui.box.BoxRare;
import helder.engine.ui.box.Fragments;
import helder.engine.ui.box.Len.Lens;

@:structInit
class AnchorRect {
	public var x:Float;
	public var y:Float;
	public var w:Float;
	public var h:Float;
}

// CSS Anchor Positioning Level 1: collects laid-out `anchor-name` boxes in a
// containing block's coordinate space and resolves `anchor()` / `anchor-size()`
// functions for absolutely/fixed positioned elements.
class Anchors {
	// Walk fragments under `owner` (and root 0 if different) to collect all
	// laid-out boxes declaring `anchor-name`, expressed relative to (originX, originY).
	public static function collect(frags:Fragments, owner:Int, originX:Float, originY:Float):Map<String, AnchorRect> {
		var map = new Map<String, AnchorRect>();
		function walk(id:Int) {
			if (id < 0) return;
			var b = frags.box(id);
			if (b != null && b.style.hasAnchorName) {
				var names = b.style.rare.anchorNames;
				if (names != null) {
					var abs = frags.absolute(id);
					var rect:AnchorRect = {
						x: abs.x - originX,
						y: abs.y - originY,
						w: frags.width(id),
						h: frags.height(id)
					};
					for (n in names) map.set(n, rect);
				}
			}
			var child = frags.first(id);
			while (child >= 0) {
				walk(child);
				child = frags.next(child);
			}
		}
		walk(0);
		if (owner > 0) walk(owner);
		return map;
	}

	// Resolve an inset property (side: 0=top, 1=right, 2=bottom, 3=left) whose terms
	// contain `anchor()` or `anchor-size()`.
	public static function resolveInset(terms:Array<CssTerm>, side:Int, defaultAnchor:Null<String>, anchors:Map<String, AnchorRect>, cbw:Float, cbh:Float,
			rtl:Bool):Float {
		var t = unwrap(terms);
		if (t == null) return Math.NaN;
		return switch t {
			case Func("anchor", args): evalAnchor(args, side, defaultAnchor, anchors, cbw, cbh, rtl);
			case Func("anchor-size", args): evalAnchorSize(args, side == 1 || side == 3, defaultAnchor, anchors, cbw, cbh);
			case _: Math.NaN;
		}
	}

	// Resolve a sizing property (width/height/min-*/max-*) whose terms contain `anchor-size()`.
	public static function resolveSize(terms:Array<CssTerm>, horizontal:Bool, defaultAnchor:Null<String>, anchors:Map<String, AnchorRect>, cbw:Float,
			cbh:Float):Float {
		var t = unwrap(terms);
		if (t == null) return Math.NaN;
		return switch t {
			case Func("anchor-size", args): evalAnchorSize(args, horizontal, defaultAnchor, anchors, cbw, cbh);
			case _: Math.NaN;
		}
	}

	static function unwrap(terms:Array<CssTerm>):Null<CssTerm> {
		for (t in terms) switch t {
			case Func("anchor" | "anchor-size", _): return t;
			case Part(_, inner):
				var found = unwrap(inner);
				if (found != null) return found;
			case _:
		}
		return null;
	}

	static function splitComma(args:Array<CssTerm>):AnchorArgs {
		var main:Array<CssTerm> = [];
		var fallback:Null<Array<CssTerm>> = null;
		for (t in args) {
			if (fallback != null) {
				fallback.push(t);
			} else if (t.match(Delim(","))) {
				fallback = [];
			} else {
				main.push(t);
			}
		}
		return {main: main, fallback: fallback};
	}

	static function flattenTerms(ts:Array<CssTerm>, out:Array<CssTerm>) {
		for (t in ts) switch t {
			case Part(_, inner): flattenTerms(inner, out);
			case _: out.push(t);
		}
	}

	static function evalFallback(fb:Null<Array<CssTerm>>, basis:Float):Float {
		if (fb == null || fb.length == 0) return Math.NaN;
		var flat:Array<CssTerm> = [];
		flattenTerms(fb, flat);
		return Lens.resolve(BoxRare.toLen(flat), basis, Math.NaN);
	}

	static function evalAnchor(args:Array<CssTerm>, side:Int, defaultAnchor:Null<String>, anchors:Map<String, AnchorRect>, cbw:Float, cbh:Float,
			rtl:Bool):Float {
		var parts = splitComma(args);
		var flat:Array<CssTerm> = [];
		flattenTerms(parts.main, flat);
		var name:Null<String> = defaultAnchor;
		var anchorSide:Null<String> = null;
		var pct = Math.NaN;
		for (t in flat) switch t {
			case Ident(n):
				name = n;
			case Keyword(k):
				anchorSide = k;
			case Percentage(p):
				pct = p;
			case _:
		}
		var vertical = side == 0 || side == 2;
		var basis = vertical ? cbh : cbw;
		var rect = name != null ? anchors.get(name) : null;
		if (rect == null) return evalFallback(parts.fallback, basis);

		if (vertical) {
			var pos = if (!Math.isNaN(pct)) {
				rect.y + rect.h * (pct / 100);
			} else switch anchorSide {
				case "top" | "start" | "self-start": rect.y;
				case "bottom" | "end" | "self-end": rect.y + rect.h;
				case "center": rect.y + rect.h * 0.5;
				case "inside": side == 0 ? rect.y : rect.y + rect.h;
				case "outside": side == 0 ? rect.y + rect.h : rect.y;
				case _: return evalFallback(parts.fallback, basis);
			}
			return side == 0 ? pos : cbh - pos;
		} else {
			var pos = if (!Math.isNaN(pct)) {
				rtl ? (rect.x + rect.w) - rect.w * (pct / 100) : rect.x + rect.w * (pct / 100);
			} else switch anchorSide {
				case "left": rect.x;
				case "right": rect.x + rect.w;
				case "start" | "self-start": rtl ? rect.x + rect.w : rect.x;
				case "end" | "self-end": rtl ? rect.x : rect.x + rect.w;
				case "center": rect.x + rect.w * 0.5;
				case "inside": side == 3 ? rect.x : rect.x + rect.w;
				case "outside": side == 3 ? rect.x + rect.w : rect.x;
				case _: return evalFallback(parts.fallback, basis);
			}
			return side == 3 ? pos : cbw - pos;
		}
	}

	static function evalAnchorSize(args:Array<CssTerm>, horizontal:Bool, defaultAnchor:Null<String>, anchors:Map<String, AnchorRect>, cbw:Float,
			cbh:Float):Float {
		var parts = splitComma(args);
		var flat:Array<CssTerm> = [];
		flattenTerms(parts.main, flat);
		var name:Null<String> = defaultAnchor;
		var dim:Null<String> = null;
		for (t in flat) switch t {
			case Ident(n): name = n;
			case Keyword(k): dim = k;
			case _:
		}
		var basis = horizontal ? cbw : cbh;
		var rect = name != null ? anchors.get(name) : null;
		if (rect == null) return evalFallback(parts.fallback, basis);
		if (dim == null) dim = horizontal ? "width" : "height";
		return switch dim {
			case "width" | "inline" | "self-inline": rect.w;
			case "height" | "block" | "self-block": rect.h;
			case _: evalFallback(parts.fallback, basis);
		}
	}
}

@:structInit private class AnchorArgs {
	public var main:Array<CssTerm>;
	public var fallback:Null<Array<CssTerm>>;
}
