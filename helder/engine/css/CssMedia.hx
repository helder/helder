package helder.engine.css;

import helder.core.css.Css;
import helder.core.css.CssCalc;
import helder.core.css.CssValue;

import helder.core.css.CssToken;

using StringTools;

// What @media and media="" queries are evaluated against: a printed page.
// width and height: the page's (px; the viewport's for vw and vh too),
// resolution in dppx; color: bits per component (0: monochrome).
@:structInit
class CssMediaContext {
	public var type:String;
	public var width:Float;
	public var height:Float;
	public var resolution:Null<Float> = null;
	public var color:Null<Int> = null;
	// prefers-color-scheme's: light (the default) or dark
	public var scheme:Null<String> = null;
	// the device's input and the user's preferences (null: a printed page's, no hover, no pointer, no preference)
	public var prefs:Null<CssMediaPrefs> = null;
	// (what a query's relative lengths are against: a query container's, else the initial font's)
	public var calc:Null<CssCalcContext> = null;
	// (a query container's custom property: whether it has the value, null any)
	public var declared:Null<(name:String, value:Null<Array<CssValue>>) -> Bool> = null;
	// (a style range's operand as a number and its type, a custom property's the container's)
	public var numeric:Null<(value:Array<CssValue>) -> Null<CssQuantity>> = null;
	// (a value with a query container's var(), env() and attr() replaced; null: one can't be)
	public var substitute:Null<(value:Array<CssValue>) -> Null<Array<CssValue>>> = null;
}

// What a window's device and settings say (Media Queries 4 §7, 5 §6): its
// primary pointer's and any pointer's (fine, coarse, none) and hovering
// (hover, none), and the system's accessibility settings
typedef CssMediaPrefs = {
	pointer:String,
	anyPointer:String,
	hover:String,
	anyHover:String,
	reducedMotion:Bool,
	// no-preference, more, less or custom
	contrast:String,
	forcedColors:Bool,
	invertedColors:Bool,
	// scripts run (the scripting feature: enabled, else none)
	?scripting:Bool
}

// A media query list (Media Queries 4): parsed from component values,
// evaluated against a context. Types, `not` and `only`, `and`, `or`,
// `not` of a condition, features in plain and range form (`(width >=
// 600px)`, `(400px < width < 800px)`; a discrete feature in the plain
// form alone, one of its keywords); an unknown feature, one with a value it
// doesn't take, or a malformed query is false (`not` of it too, §3.2). The
// device's input and the system's preferences are the context's prefs (a
// window's: Page.prefs), else a printed page's.
class CssMedia {
	public static final PRINT:CssMediaContext = {type: "print", width: 793.7, height: 1122.5, resolution: 1, color: 8};

	final queries:Array<CssMediaQuery>;
	// (what it was parsed from)
	var source:Null<Array<CssValue>> = null;

	public function toString():String
		return source == null ? "" : Css.serialize(source);

	// an @container rule's container: the queries read its content box (within), not the viewport (matches
	// keeps the viewport's answer for what has no layout: a closed world's compiled styles)
	public var container(default, null):Null<CssContainer> = null;

	// an @container rule's other queries, between commas: each its own container, one that holds enough
	public var others(default, null):Null<Array<CssMedia>> = null;

	function new(queries:Array<CssMediaQuery>, ?container:CssContainer) {
		this.queries = queries;
		this.container = container;
	}

	// An @container rule's prelude: its name and axes, its query.
	public static function contained(prelude:Array<CssValue>):CssMedia {
		var all = CssContainer.list(prelude);
		if (all.length > 1) {
			var first = contained(all[0]);
			first.others = [for (q in all.slice(1)) contained(q)];
			first.source = prelude;
			return first;
		}
		var m = parse(CssContainer.query(prelude)), axes = CssContainer.parse(prelude);
		// (a feature no container has, anywhere in it: no container is asked, §3.1)
		var probe:CssMediaContext = {type: CONTAINER, width: 1, height: 1, declared: (_, _) -> true, numeric: _ -> {value: 1, unit: ""}, calc: PROBE};
		for (q in m.queries) if (!q.match(Condition(_)) || !known(q, probe)) axes = new CssContainer(axes.name, axes.axes | CssContainer.UNKNOWN);
		m.container = axes;
		m.source = prelude;
		return m;
	}

	// Whether an @container rule's prelude is one: a name, a condition, or both (an invalid one's rule is dropped).
	public static function containerRule(prelude:Array<CssValue>):Bool {
		for (q in CssContainer.list(prelude)) {
			var name = CssContainer.parse(q).name;
			if (name != null && CssKeyword.reserved(Css.lower(name))) return false;
			var r = new Reader(CssContainer.query(q));
			r.space();
			if (r.done() ? name == null : try {
				condition(r);
				r.end();
				false;
			} catch (e:Bad) true) return false;
		}
		return true;
	}

	static final METRICS:helder.core.css.CssFontMetrics = {ex: 8, ch: 8, cap: 8, ic: 16, lineHeight: 20};
	static final PROBE:CssCalcContext = {fontSize: 16, rootFontSize: 16, lineHeight: 20, rootLineHeight: 20, metrics: METRICS, rootMetrics: METRICS,
		viewport: {width: 1, height: 1}, container: {width: 1, height: 1}};

	static inline var CONTAINER = "container";

	static function known(q:CssMediaQuery, probe:CssMediaContext):Bool {
		function all(c:CssMediaCondition):Bool
			return switch c {
				case Unknown: false;
				case Negate(x): all(x);
				case And(xs) | Or(xs): !Lambda.exists(xs, x -> !all(x));
				// (its value known once substituted)
				case Feature(n, _, v) if (v != null && replaced(v)): cond(Feature(n, null, null), probe) != -1 || cond(Feature(n, ":", [Token(new CssToken(Number(0, true, "0"), 0, 0))]), probe) != -1;
				case _: cond(c, probe) != -1;
			}
		return switch q {
			case Condition(c): all(c);
			case _: false;
		}
	}

	// The queries against a container: its content box, its font, its custom properties.
	public function within(width:Float, height:Float, ?calc:CssCalcContext, ?declared:(name:String, value:Null<Array<CssValue>>) -> Bool,
			?numeric:(value:Array<CssValue>) -> Null<CssQuantity>, ?substitute:(value:Array<CssValue>) -> Null<Array<CssValue>>):Bool
		return matches({type: CONTAINER, width: width, height: height, calc: calc, declared: declared, numeric: numeric, substitute: substitute});

	// (a value with a var(), env() or attr())
	@:allow(helder.engine.css) static function replaced(values:Array<CssValue>):Bool
		return Lambda.exists(values, v -> switch v {
			case Function(Css.lower(_) => "var" | "env" | "attr", _, _, _): true;
			case Function(_, inner, _, _) | Block(_, inner, _): replaced(inner);
			case _: false;
		});

	// An empty list matches everything.
	public static function parse(values:Array<CssValue>):CssMedia {
		var out = [];
		for (q in split(values)) out.push(try query(new Reader(q)) catch (e:Bad) Never);
		var m = new CssMedia(out);
		m.source = values;
		return m;
	}

	public static function text(s:String):CssMedia
		return parse(Css.values(s));

	public function matches(ctx:CssMediaContext):Bool {
		if (queries.length == 0) return true;
		for (q in queries) if (eval(q, ctx)) return true;
		return false;
	}

	static function split(values:Array<CssValue>):Array<Array<CssValue>> {
		var out = [], cur = [], any = false;
		for (v in values) switch v {
			case Token(t) if (t.kind.match(Comma)):
				out.push(cur);
				cur = [];
				any = true;
			case _: cur.push(v);
		}
		if (any || [for (v in cur) if (!isSpace(v)) v].length > 0) out.push(cur);
		return out;
	}

	static function query(r:Reader):CssMediaQuery {
		r.space();
		var w = r.ident();
		if (w != null) {
			var lw = Css.lower(w);
			if (lw == "not" || lw == "only") {
				r.next();
				r.space();
				var t = r.ident();
				if (t == null) {
					if (lw == "only") throw new Bad();
					// `not (condition)`
					var c = Negate(condition(r));
					r.end();
					return Condition(c);
				}
				r.next();
				var c = rest(r);
				return Typed(Css.lower(t), lw == "not", c);
			}
			if (lw == "and" || lw == "or") throw new Bad();
			r.next();
			return Typed(lw, false, rest(r));
		}
		var c = condition(r);
		r.end();
		return Condition(c);
	}

	// (`and <condition-without-or>` after a type)
	static function rest(r:Reader):Null<CssMediaCondition> {
		r.space();
		if (r.done()) return null;
		var w = r.ident();
		if (w == null || Css.lower(w) != "and") throw new Bad();
		r.next();
		var c = condition(r, false);
		r.end();
		return c;
	}

	static function condition(r:Reader, ors = true):CssMediaCondition {
		r.space();
		var w = r.ident();
		if (w != null && Css.lower(w) == "not") {
			r.next();
			return Negate(inParens(r));
		}
		var first = inParens(r);
		r.space();
		var op = r.ident();
		if (op == null) return first;
		var l = Css.lower(op);
		if (l != "and" && (l != "or" || !ors)) throw new Bad();
		var items = [first];
		while (true) {
			r.space();
			var o = r.ident();
			if (o == null || Css.lower(o) != l) break;
			r.next();
			items.push(inParens(r));
		}
		return l == "and" ? And(items) : Or(items);
	}

	static function inParens(r:Reader):CssMediaCondition {
		r.space();
		return switch r.peek() {
			case Block(open, values, _) if (open.kind.match(OpenParen)):
				r.next();
				var inner = new Reader(values);
				inner.space();
				// (a nested condition, else a feature)
				var nested = inner.peek() != null && (inner.peek().match(Block(_.kind => OpenParen, _, _)) || inner.peek().match(Function(_, _, _, _)) && !compares(values) || inner.ident() != null && Css.lower(inner.ident()) == "not");
				if (nested) {
					var c = condition(inner);
					inner.end();
					c;
				} else try feature(values) catch (e:Bad) Unknown;
			case Function(name, values, _, _):
				// (general-enclosed: false, not invalid)
				r.next();
				Css.lower(name) == "style" ? try style(values) catch (e:Bad) Unknown : Unknown;
			case _: throw new Bad();
		}
	}

	// style(--name), style(--name: value), style of a condition on those (Conditional 5 §5.3)
	static function style(values:Array<CssValue>):CssMediaCondition {
		var r = new Reader(values);
		r.space();
		if (r.ident() == null && Lambda.exists(values, v -> delim(v) == "<" || delim(v) == ">" || delim(v) == "=")) return range(values);
		if (r.ident() == null || Css.lower(r.ident()) == "not") {
			var c = styled(condition(r));
			r.end();
			return c;
		}
		var name = r.ident();
		if (Lambda.exists(values, v -> delim(v) == "<" || delim(v) == ">" || delim(v) == "=")) return range(values);
		if (!name.startsWith("--")) throw new Bad();
		r.next();
		r.space();
		if (r.done()) return Declared(name, null);
		if (!r.peek().match(Token(_.kind => Colon))) throw new Bad();
		r.next();
		var value = r.rest();
		if (value.length > 1 && delim(value[value.length - 2]) == "!") value = value.slice(0, -2);
		if (Lambda.exists(value, v -> v.match(Token(_.kind => Semicolon)) || delim(v) == "!")) throw new Bad();
		return Declared(name, value);
	}

	static function compares(values:Array<CssValue>):Bool
		return Lambda.exists(values, v -> delim(v) == "<" || delim(v) == ">" || delim(v) == "=");

	// An @container query as its rule writes it (CSSOM): a space around and, or, not and operators, one after a colon,
	// features lowercase; what isn't known as it is.
	public static function containerText(values:Array<CssValue>):String {
		var out = [];
		for (v in items(values)) out.push(switch v {
			case Block(_.kind => OpenParen, inner, _): "(" + (nests(inner) ? containerText(inner) : featureText(inner, false)) + ")";
			case Function(Css.lower(_) => n = "style" | "scroll-state", inner, _, _): '$n(' + (nests(inner) ? containerText(inner) : featureText(inner, true)) + ")";
			case Token(_.kind => Ident(Css.lower(_) => w = "and" | "or" | "not")): w;
			case _: Css.serialize([v]);
		});
		return out.join(" ");
	}

	static function nests(inner:Array<CssValue>):Bool
		return switch items(inner)[0] {
			case Block(_.kind => OpenParen, _, _) | Token(_.kind => Ident(Css.lower(_) => "not")): true;
			case Function(_, _, _, _): !compares(inner);
			case _: false;
		}

	static function featureText(values:Array<CssValue>, style:Bool):String {
		var xs = items(values);
		function side(v:Null<Array<CssValue>>):String
			return switch v {
				case null: "";
				case [Token(_.kind => Ident(n))] if (!n.startsWith("--")): Css.lower(n);
				case _: Css.serialize(v).trim();
			}
		var name = xs.length == 0 ? null : switch xs[0] {
			case Token(_.kind => Ident(n)): n;
			case _: null;
		}
		if (compares(values)) {
			var parts = [], cur:Array<CssValue> = [], k = 0;
			while (k < values.length) {
				var op = delim(values[k++]);
				if (op != "<" && op != ">" && op != "=") {
					cur.push(values[k - 1]);
					continue;
				}
				if (op != "=" && k < values.length && delim(values[k]) == "=") {
					op += "=";
					k++;
				}
				parts.push(side(items(cur).length == 1 ? items(cur) : cur));
				parts.push(op);
				cur = [];
			}
			parts.push(side(items(cur).length == 1 ? items(cur) : cur));
			return parts.join(" ");
		}
		if (name == null) return Css.serialize(values);
		if (xs.length == 1) return side(xs);
		if (!xs[1].match(Token(_.kind => Colon)) || style && !name.startsWith("--") && !Lambda.exists(["stuck", "snapped", "scrollable", "scrolled"], n -> n == Css.lower(name))) return Css.serialize(values);
		return side([xs[0]]) + ": " + Css.serialize(values.slice(values.indexOf(xs[1]) + 1)).trim();
	}

	// (a style range: two values compared, or a third on the other side, both operators the same way)
	static function range(values:Array<CssValue>):CssMediaCondition {
		var parts = split_([for (v in values) if (!isSpace(v)) v]);
		if (parts.length != 3 && parts.length != 5 || Lambda.exists(parts, p -> Lambda.exists(p.value ?? [], v -> delim(v) == "!"))) throw new Bad();
		for (i in 0...parts.length) if ((i % 2 == 0) == (parts[i].op != null)) throw new Bad();
		var first = Compared(parts[0].value, parts[1].op, parts[2].value);
		if (parts.length == 3) return first;
		sameWay(parts[1].op, parts[3].op);
		return And([first, Compared(parts[2].value, parts[3].op, parts[4].value)]);
	}

	static function sameWay(a:String, b:String)
		if (a == "=" || a.charAt(0) != b.charAt(0)) throw new Bad();

	// (operators are delims, `<=` two of them)
	static function split_(items:Array<CssValue>):Array<RangePart> {
		var parts:Array<RangePart> = [], k = 0;
		while (k < items.length) {
			var op = delim(items[k]);
			if (op == "<" || op == ">" || op == "=") {
				k++;
				if (op != "=" && k < items.length && delim(items[k]) == "=") {
					op += "=";
					k++;
				}
				parts.push({op: op});
				continue;
			}
			var value = [];
			while (k < items.length && !["<", ">", "="].contains(delim(items[k]))) value.push(items[k++]);
			parts.push({value: value});
		}
		return parts;
	}

	// (a condition's features as the style features they are there)
	static function styled(c:CssMediaCondition):CssMediaCondition
		return switch c {
			case Feature(n, op, v): throw new Bad();
			case Negate(x): Negate(styled(x));
			case And(xs): And(xs.map(styled));
			case Or(xs): Or(xs.map(styled));
			case _: c;
		}

	// (name), (name: value), (name op value), (value op name), (value op name op value)
	static function feature(values:Array<CssValue>):CssMediaCondition {
		var items = [for (v in values) if (!isSpace(v)) v];
		if (items.length > 0 && items[0].match(Token(_.kind => Ident(_.startsWith("--") => true)))) return style(values);
		if (items.length == 1) return switch items[0] {
			case Token(_.kind => Ident(n)): Feature(Css.lower(n), null, null);
			case _: throw new Bad();
		}
		var colon = -1;
		for (k in 0...items.length) if (items[k].match(Token(_.kind => Colon))) colon = k;
		if (colon == 1) return switch items[0] {
			case Token(_.kind => Ident(n)): Feature(Css.lower(n), ":", items.slice(2));
			case _: throw new Bad();
		}
		var parts = split_(items);
		for (i in 0...parts.length) if ((i % 2 == 0) == (parts[i].op != null)) throw new Bad();
		inline function name(i:Int):Null<String>
			return switch parts[i].value {
				case [Token(_.kind => Ident(n))]: Css.lower(n);
				case _: null;
			}
		if (parts.length == 3) {
			var n = name(0);
			if (n != null) return Feature(n, parts[1].op, parts[2].value);
			n = name(2);
			if (n != null) return Feature(n, flip(parts[1].op), parts[0].value);
			throw new Bad();
		}
		if (parts.length == 5) {
			var n = name(2);
			if (n == null) throw new Bad();
			sameWay(parts[1].op, parts[3].op);
			return And([Feature(n, flip(parts[1].op), parts[0].value), Feature(n, parts[3].op, parts[4].value)]);
		}
		throw new Bad();
	}

	static function flip(op:String):String
		return switch op {
			case "<": ">";
			case "<=": ">=";
			case ">": "<";
			case ">=": "<=";
			case o: o;
		}

	static function delim(v:CssValue):Null<String>
		return switch v {
			case Token(_.kind => Delim(d)): d;
			case _: null;
		}

	// ---- evaluation

	static function eval(q:CssMediaQuery, ctx:CssMediaContext):Bool
		return switch q {
			case Never: false;
			case Typed(type, not, c):
				// (a condition unknown: the query false, `not` or not, Media Queries 4 §3.2)
				var v = c == null ? 1 : cond(c, ctx);
				if (v == -1) return false;
				var ok = (type == "all" || type == ctx.type) && v == 1;
				not ? !ok : ok;
			case Condition(c): cond(c, ctx) == 1;
		}

	// (three values: 1 true, 0 false, -1 unknown)
	static function cond(c:CssMediaCondition, ctx:CssMediaContext):Int
		return switch c {
			case Unknown: -1;
			case Negate(x):
				var v = cond(x, ctx);
				v == -1 ? -1 : 1 - v;
			case And(xs):
				var out = 1;
				for (x in xs) {
					var v = cond(x, ctx);
					if (v == 0) return 0;
					if (v == -1) out = -1;
				}
				out;
			case Or(xs):
				var out = 0;
				for (x in xs) {
					var v = cond(x, ctx);
					if (v == 1) return 1;
					if (v == -1) out = -1;
				}
				out;
			case Feature(name, op, value):
				if (value != null && ctx.substitute != null && replaced(value)) value = ctx.substitute(value) ?? return -1;
				feature_(name, op, value, ctx);
			case Compared(a, op, b):
				if (ctx.numeric == null) return -1;
				var x = ctx.numeric(a), y = ctx.numeric(b);
				if (x == null || y == null || x.unit != y.unit && !(x.value == 0 && x.unit == "" && y.unit == "px") && !(y.value == 0 && y.unit == "" && x.unit == "px")) return 0;
				compare(x.value, op, y.value) ? 1 : 0;
			case Declared(name, value): ctx.declared == null ? -1 : ctx.declared(name, value) ? 1 : 0;
		}

	static function compare(a:Float, op:String, b:Float):Bool
		return switch op {
			case "=": Math.abs(a - b) < 1e-6;
			case "<": a < b;
			case "<=": a <= b + 1e-6;
			case ">": a > b;
			case ">=": a >= b - 1e-6;
			case _: false;
		}

	static function feature_(name:String, op:Null<String>, value:Null<Array<CssValue>>, ctx:CssMediaContext):Int {
		var prefix = name.startsWith("min-") ? "min" : name.startsWith("max-") ? "max" : null;
		var base = prefix == null ? name : name.substr(4);
		// (min- and max- only in the plain form, with a value; `:` the plain form's, `=` the range form's)
		var plain = op == ":";
		if (ctx.type == CONTAINER) switch base {
			case "width" | "height" | "inline-size" | "block-size" | "aspect-ratio" | "orientation":
			case _: return -1;
		}
		if (prefix != null && !plain) return -1;
		// (a discrete feature: one of its keywords, in the plain form alone)
		var allowed = discrete(base);
		if (allowed != null && (prefix != null || op != null && !plain || plain && allowed.indexOf('|${word(value) ?? ""}|') < 0)) return -1;
		if (base == "grid" && (prefix != null || plain && number(value) != 0 && number(value) != 1)) return -1;
		var o = prefix == "min" ? ">=" : prefix == "max" ? "<=" : plain ? "=" : op;
		inline function compare(actual:Float, wanted:Null<Float>):Int
			return wanted == null ? -1 : CssMedia.compare(actual, o, wanted) ? 1 : 0;
		var resolution = ctx.resolution ?? 1, color = ctx.color ?? 8;
		return switch base {
			case "width" | "device-width" | "inline-size": o == null ? (ctx.width != 0 ? 1 : 0) : compare(ctx.width, length(value, ctx.calc));
			case "height" | "device-height" | "block-size": o == null ? (ctx.height != 0 ? 1 : 0) : compare(ctx.height, length(value, ctx.calc));
			case "aspect-ratio" | "device-aspect-ratio": o == null ? 1 : compare(ctx.width / ctx.height, ratio(value));
			// (in a boolean context true: it has no none)
			case "orientation" if (o == null): 1;
			case "orientation" if (o == "=" && prefix == null):
				var w = word(value);
				w == null ? -1 : (w == (ctx.height >= ctx.width ? "portrait" : "landscape")) ? 1 : 0;
			case "resolution" | "-webkit-device-pixel-ratio": o == null ? 1 : compare(resolution, base == "resolution" ? dppx(value) : number(value));
			case "color": o == null ? (color > 0 ? 1 : 0) : compare(color, number(value));
			case "monochrome": o == null ? (color == 0 ? 1 : 0) : compare(color == 0 ? 8 : 0, number(value));
			case "color-index": o == null ? 0 : compare(0, number(value));
			case "grid": o == null ? 0 : compare(0, number(value));
			// (the window's device, else a printed page's: no hovering, no pointer)
			case "hover" | "any-hover" | "pointer" | "any-pointer":
				var p = ctx.prefs;
				var actual = p == null ? "none" : switch base {
					case "hover": p.hover;
					case "any-hover": p.anyHover;
					case "pointer": p.pointer;
					case _: p.anyPointer;
				}
				o == null ? (actual != "none" ? 1 : 0) : keyword(value, actual);
			case "scripting" if (ctx.prefs?.scripting == true):
				o == null ? 1 : keyword(value, "enabled");
			// (a printed page: no updates, no scripts, as it is)
			case "update" | "scripting" | "overflow-inline":
				o == null ? 0 : keyword(value, "none");
			case "overflow-block": o == null ? 1 : keyword(value, "paged");
			case "prefers-color-scheme": o == null ? 1 : keyword(value, ctx.scheme ?? "light");
			// (the system's settings, else none)
			case "prefers-reduced-motion" | "prefers-contrast" | "forced-colors" | "inverted-colors":
				var p = ctx.prefs;
				var actual = switch base {
					case "prefers-reduced-motion": p != null && p.reducedMotion ? "reduce" : "no-preference";
					case "prefers-contrast": p?.contrast ?? "no-preference";
					case "forced-colors": p != null && p.forcedColors ? "active" : "none";
					case _: p != null && p.invertedColors ? "inverted" : "none";
				}
				o == null ? (actual != "none" && actual != "no-preference" ? 1 : 0) : keyword(value, actual);
			case "prefers-reduced-transparency" | "prefers-reduced-data":
				o == null ? 0 : keyword(value, "no-preference");
			case "color-gamut": o == null ? 1 : keyword(value, "srgb");
			case "dynamic-range" | "video-dynamic-range": o == null ? 1 : keyword(value, "standard");
			case "scan": o == null ? 0 : 0;
			case _: -1;
		}
	}

	// (a discrete feature's keywords, |each|, a switch not a map: nothing made when the class is)
	static function discrete(feature:String):Null<String>
		return switch feature {
			case "orientation": "|portrait|landscape|";
			case "scan": "|interlace|progressive|";
			case "update": "|none|slow|fast|";
			case "overflow-block": "|none|scroll|paged|";
			case "overflow-inline": "|none|scroll|";
			case "color-gamut": "|srgb|p3|rec2020|";
			case "dynamic-range" | "video-dynamic-range": "|standard|high|";
			case "hover" | "any-hover": "|none|hover|";
			case "pointer" | "any-pointer": "|none|coarse|fine|";
			case "scripting": "|none|initial-only|enabled|";
			case "prefers-color-scheme": "|light|dark|";
			case "prefers-reduced-motion" | "prefers-reduced-transparency" | "prefers-reduced-data": "|no-preference|reduce|";
			case "prefers-contrast": "|no-preference|more|less|custom|";
			case "forced-colors": "|none|active|";
			case "inverted-colors": "|none|inverted|";
			case _: null;
		}

	static function keyword(value:Null<Array<CssValue>>, actual:String):Int {
		var w = word(value);
		return w == null ? -1 : w == actual ? 1 : 0;
	}

	static function items(value:Null<Array<CssValue>>):Array<CssValue>
		return value == null ? [] : [for (v in value) if (!isSpace(v)) v];

	static function word(value:Null<Array<CssValue>>):Null<String>
		return switch items(value) {
			case [Token(_.kind => Ident(w))]: Css.lower(w);
			case _: null;
		}

	static function number(value:Null<Array<CssValue>>):Null<Float>
		return switch items(value) {
			case [Token(_.kind => Number(n, _, _))]: n;
			case _: null;
		}

	// (a length in px: em and rem against 16px, the initial font size)
	static function length(value:Null<Array<CssValue>>, ?calc:CssCalcContext):Null<Float> {
		if (calc == null) calc = {fontSize: 16, rootFontSize: 16};
		return switch items(value) {
			case [Token(_.kind => Number(0, _, _))]: 0;
			case [Token(_.kind => Dimension(n, _, _, unit))]:
				var c = CssCalc.canonical(n, Css.lower(unit), calc);
				c == null || c.unit != "px" ? null : c.value;
			case [v = Function(_, _, _, _)]:
				var c = CssCalc.parse(v);
				c == null ? null : switch CssCalc.simplify(c, calc) {
					case Value(x, "px"): x;
					case _: null;
				}
			case _: null;
		}
	}

	static function dppx(value:Null<Array<CssValue>>):Null<Float>
		return switch items(value) {
			case [Token(_.kind => Dimension(n, _, _, unit))]:
				var c = CssCalc.canonical(n, Css.lower(unit));
				c == null || c.unit != "dppx" ? null : c.value;
			case _: null;
		}

	static function ratio(value:Null<Array<CssValue>>):Null<Float>
		return switch items(value) {
			case [Token(_.kind => Number(a, _, _))]: a;
			case [Token(_.kind => Number(a, _, _)), Token(_.kind => Delim("/")), Token(_.kind => Number(b, _, _))]: b == 0 ? null : a / b;
			case _: null;
		}

	static function isSpace(v:CssValue):Bool
		return switch v {
			case Token(t): t.kind.match(Whitespace);
			case _: false;
		}
}

// A media query, parsed (public for CssTheme's compiled sheets)
enum CssMediaQuery {
	Never;
	// type, `not`, the condition after `and`
	Typed(type:String, not:Bool, condition:Null<CssMediaCondition>);
	Condition(c:CssMediaCondition);
}

enum CssMediaCondition {
	Feature(name:String, op:Null<String>, value:Null<Array<CssValue>>);
	Negate(c:CssMediaCondition);
	And(items:Array<CssMediaCondition>);
	Or(items:Array<CssMediaCondition>);
	// general-enclosed and unknown features
	Unknown;
	// style(--name: value), null any value
	Declared(name:String, value:Null<Array<CssValue>>);
	// style(value op value)
	Compared(a:Array<CssValue>, op:String, b:Array<CssValue>);
}

private class Bad extends haxe.Exception {
	public function new()
		super("not a media query");
}

private class Reader {
	final values:Array<CssValue>;
	var i = 0;

	public function new(values:Array<CssValue>)
		this.values = values;

	public function done():Bool
		return i >= values.length;

	public function peek():Null<CssValue>
		return i < values.length ? values[i] : null;

	public function next()
		i++;

	public function space()
		while (i < values.length && switch values[i] {
			case Token(t): t.kind.match(Whitespace);
			case _: false;
		}) i++;

	public function ident():Null<String>
		return switch peek() {
			case Token(_.kind => Ident(w)): w;
			case _: null;
		}

	// (what's left, the space around it not)
	public function rest():Array<CssValue> {
		space();
		var out = values.slice(i);
		while (out.length > 0 && out[out.length - 1].match(Token(_.kind => Whitespace))) out.pop();
		i = values.length;
		return out;
	}

	public function end() {
		space();
		if (!done()) throw new Bad();
	}
}

@:structInit
private class RangePart {
	public var op:Null<String> = null;
	public var value:Null<Array<CssValue>> = null;
}
