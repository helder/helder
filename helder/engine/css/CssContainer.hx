package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssValue;

import helder.engine.css.CssTerm;

// An @container rule's container (Conditional 5 §3.1): the name it asks
// for, if any, and the axes its query reads (INLINE: width, inline-size;
// BLOCK: height, block-size; both: aspect-ratio, orientation). The query
// itself is the rule's CssMedia, evaluated against the container's content
// box (CssMedia.within). The query container is the nearest flat-tree
// ancestor whose container-name has the name and whose container-type
// gives those axes (size both, inline-size the inline one).
//
//   var c = CssContainer.parse(Css.values("card (width >= 400px)"));
//   c.name;                          // "card"
//   c.accepts(style.terms(ContainerType), style.terms(ContainerName));
class CssContainer {
	public static inline var INLINE = 1;
	public static inline var BLOCK = 2;
	// (a feature no container has: none is the one it asks for)
	public static inline var UNKNOWN = 4;
	// (a style() query: any element is its container)
	public static inline var STYLE = 8;
	// (a length in a container unit)
	public static inline var UNITS = 16;
	// (an attr())
	public static inline var ATTRIBUTES = 32;

	public final name:Null<String>;
	public final axes:Int;

	public function new(name:Null<String>, axes:Int) {
		this.name = name;
		this.axes = axes;
	}

	// The name before the query, and the axes its features read.
	public static function parse(prelude:Array<CssValue>):CssContainer {
		var name = null, k = 0;
		while (k < prelude.length && space(prelude[k])) k++;
		if (k < prelude.length) switch prelude[k] {
			case Token(_.kind => Ident(w)) if (!RESERVED.contains(Css.lower(w))): name = w;
			case _:
		}
		return new CssContainer(name, reads(prelude));
	}

	// A rule's queries: one or more between commas.
	public static function list(prelude:Array<CssValue>):Array<Array<CssValue>> {
		var out = [[]];
		for (v in prelude) if (v.match(Token(_.kind => Comma))) out.push([]) else out[out.length - 1].push(v);
		return out;
	}

	// The query without the name: what CssMedia parses.
	public static function query(prelude:Array<CssValue>):Array<CssValue> {
		var k = 0;
		while (k < prelude.length && space(prelude[k])) k++;
		if (k < prelude.length) switch prelude[k] {
			case Token(_.kind => Ident(w)) if (!RESERVED.contains(Css.lower(w))): return prelude.slice(k + 1);
			case _:
		}
		return prelude;
	}

	// Whether an element of this container-type and container-name is a container this asks for.
	public function accepts(type:Array<CssTerm>, names:Array<CssTerm>):Bool {
		if (name != null && !Lambda.exists(names, t -> t.match(Ident(_) | Keyword(_)) && word(t) == name)) return false;
		var sizes = axes & (INLINE | BLOCK);
		return axes & UNKNOWN == 0 && (sizes == 0 ? name != null || axes & STYLE != 0 : gives(type) & sizes == sizes);
	}

	// The axes an element of this container-type gives: INLINE, BLOCK, both or none.
	public static function gives(type:Array<CssTerm>):Int {
		var out = 0;
		for (t in type) switch t {
			case Keyword("size"): out |= INLINE | BLOCK;
			case Keyword("inline-size"): out |= INLINE;
			case _:
		}
		return out;
	}

	static function word(t:CssTerm):String
		return switch t {
			case Ident(w) | Keyword(w): w;
			case _: "";
		}

	// (the size features a query names, through nested conditions)
	static function reads(values:Array<CssValue>):Int {
		var out = 0;
		for (v in values) switch v {
			case Token(_.kind => Ident(w)):
				var n = Css.lower(w);
				if (StringTools.startsWith(n, "min-") || StringTools.startsWith(n, "max-")) n = n.substr(4);
				out |= switch n {
					case "width" | "inline-size": INLINE;
					case "height" | "block-size": BLOCK;
					case "aspect-ratio" | "orientation": INLINE | BLOCK;
					case _: 0;
				}
			case Function(name, inner, _, _) if (Css.lower(name) == "style"): out |= STYLE | (reads(inner) & (UNITS | ATTRIBUTES));
			case Token(_.kind => Dimension(_, _, _, unit)): if (StringTools.startsWith(Css.lower(unit), "cq")) out |= UNITS;
			case Function(name, _, _, _) if (Css.lower(name) == "attr"): out |= ATTRIBUTES;
			case Block(_, inner, _) | Function(_, inner, _, _): out |= reads(inner);
			case _:
		}
		return out;
	}

	static function space(v:CssValue):Bool
		return v.match(Token(_.kind => Whitespace));

	public static inline function isReserved(name:String):Bool
		return RESERVED.contains(Css.lower(name));

	static final RESERVED = "not and or none".split(" ");
}
