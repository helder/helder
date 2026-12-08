import helder.engine.css.CssTerm;
import helder.engine.ui.box.Box;

// The engine keeps a gradient's drawn tile by its parsed value, another one
// each time the same markup is parsed: gradients written alike are made one
// value before a paint, whichever document they are in.
class Tiles {
	static inline var MAX = 512;

	static var terms = new Map<String, CssTerm>();
	static var count = 0;

	public static function match(root:Null<Box>) {
		if (root == null) return;
		var stack = [root];
		while (stack.length > 0) {
			var b = stack.pop(), images = b.style.background?.images;
			if (images != null) for (layer in images) if (layer[0] != null && layer[0].match(Func(_, _))) layer[0] = one(layer[0]);
			var c = b.first;
			while (c != null) {
				stack.push(c);
				c = c.next;
			}
		}
	}

	static function one(t:CssTerm):CssTerm {
		var key = Std.string(t), kept = terms.get(key);
		if (kept != null) return kept;
		if (++count > MAX) {
			terms = new Map();
			count = 1;
		}
		terms.set(key, t);
		return t;
	}
}
