package helder.engine.dom;

using StringTools;

// XPath 1.0 (W3C) over helder.engine.dom: an expression parsed once
// (XPath.parse: its tokens disambiguated as section 3.7 says), evaluated
// against a context node: node-sets in document order, numbers, strings
// and booleans with their conversions and comparisons, every axis but
// namespace's, the core function library, and HTML's rule for HTML
// documents (a name test without a prefix matches an HTML element's local
// name ASCII case-insensitively, in the HTML namespace).
class XPath {
	final root:Expr;

	function new(root)
		this.root = root;

	// an expression (a DOMException SyntaxError where it is none); resolve: a prefix's namespace
	public static function parse(text:String, ?resolve:String->Null<String>):XPath
		return new XPath(new Parser(text, resolve).all());

	public function evaluate(context:Node):Value
		return eval(root, {node: context, position: 1, size: 1});

	static function eval(e:Expr, c:Context):Value
		return switch e {
			case Or(a, b): Bool(bool(eval(a, c)) || bool(eval(b, c)));
			case And(a, b): Bool(bool(eval(a, c)) && bool(eval(b, c)));
			case Compare(op, a, b): Bool(compare(op, eval(a, c), eval(b, c)));
			case Arith(op, a, b):
				var x = num(eval(a, c)), y = num(eval(b, c));
				Num(switch op {
					case "+": x + y;
					case "-": x - y;
					case "*": x * y;
					case "div": x / y;
					case _: x % y;
				});
			case Negate(a): Num(-num(eval(a, c)));
			case Union(a, b):
				var x = eval(a, c), y = eval(b, c);
				switch [x, y] {
					case [Nodes(p), Nodes(q)]: Nodes(order(p.concat(q)));
					case _: throw new DOMException("The operands of | are not node-sets.", "TypeError");
				}
			case Path(start, absolute, steps):
				var set:Array<Node> = if (start != null) switch eval(start, c) {
					case Nodes(n): n;
					case _: throw new DOMException("A path's start is not a node-set.", "TypeError");
				} else if (absolute) {
					if (c.node.nodeType == Node.ATTRIBUTE_NODE) {
						var r = rootOf(c.node);
						r == null ? [] : [r];
					} else [c.node.getRootNode()];
				} else [c.node];
				for (s in steps) set = step(set, s);
				Nodes(set);
			case Filter(base, preds):
				switch eval(base, c) {
					case Nodes(n):
						var list = n;
						for (p in preds) list = filter(list, p, false);
						Nodes(list);
					case _: throw new DOMException("A predicate on what is not a node-set.", "TypeError");
				}
			case Literal(s): Str(s);
			case Number(f): Num(f);
			case Call(name, args): call(name, args, c);
		}

	static function rootOf(n:Node):Null<Node> {
		var a:Attr = cast n;
		return a.ownerElement == null ? null : a.ownerElement.getRootNode();
	}

	// (a step from each node: its axis's nodes the test matches, filtered by the predicates in the axis's order)
	static function step(from:Array<Node>, s:Step):Array<Node> {
		var out:Array<Node> = [];
		for (n in from) {
			var list = [for (m in axis(s.axis, n)) if (test(s.test, m, s.axis)) m];
			for (p in s.preds) list = filter(list, p, reverse(s.axis));
			for (m in list) out.push(m);
		}
		return from.length > 1 || reverse(s.axis) ? order(out) : out;
	}

	static function reverse(axis:String):Bool
		return axis == "ancestor" || axis == "ancestor-or-self" || axis == "preceding" || axis == "preceding-sibling";

	// (a predicate: a number its position, else its boolean; positions in the axis's direction)
	static function filter(list:Array<Node>, p:Expr, reversed:Bool):Array<Node> {
		var out = [], size = list.length;
		var seq = reversed ? [for (i in 0...size) list[size - 1 - i]] : list;
		for (i in 0...size) {
			var v = eval(p, {node: seq[i], position: i + 1, size: size});
			var keep = switch v {
				case Num(f): f == i + 1;
				case _: bool(v);
			}
			if (keep) out.push(seq[i]);
		}
		if (reversed) out.reverse();
		return out;
	}

	static function axis(name:String, n:Node):Array<Node> {
		var out:Array<Node> = [];
		switch name {
			case "child":
				var c = n.firstChild;
				while (c != null) {
					out.push(c);
					c = c.nextSibling;
				}
			case "descendant" | "descendant-or-self":
				if (name == "descendant-or-self") out.push(n);
				var d = n.firstChild;
				while (d != null) {
					out.push(d);
					d = Node.following(d, n);
				}
			case "parent":
				var p = parentOf(n);
				if (p != null) out.push(p);
			case "ancestor" | "ancestor-or-self":
				if (name == "ancestor-or-self") out.push(n);
				var p = parentOf(n);
				while (p != null) {
					out.push(p);
					p = p.parentNode;
				}
				out.reverse();
			case "following-sibling":
				if (n.nodeType != Node.ATTRIBUTE_NODE) {
					var s = n.nextSibling;
					while (s != null) {
						out.push(s);
						s = s.nextSibling;
					}
				}
			case "preceding-sibling":
				if (n.nodeType != Node.ATTRIBUTE_NODE) {
					var s = n.previousSibling;
					while (s != null) {
						out.unshift(s);
						s = s.previousSibling;
					}
				}
			case "following":
				var start = n.nodeType == Node.ATTRIBUTE_NODE ? (cast n : Attr).ownerElement : n;
				if (start != null) {
					var r = start.getRootNode();
					var f = n.nodeType == Node.ATTRIBUTE_NODE ? Node.following(start, r) : Node.skip(start, r);
					while (f != null) {
						out.push(f);
						f = Node.following(f, r);
					}
				}
			case "preceding":
				var start = n.nodeType == Node.ATTRIBUTE_NODE ? (cast n : Attr).ownerElement : n;
				if (start != null) {
					var r = start.getRootNode(), ancestors = [];
					var p = start.parentNode;
					while (p != null) {
						ancestors.push(p);
						p = p.parentNode;
					}
					var m:Null<Node> = r;
					while (m != null && m != start) {
						if (m != r && ancestors.indexOf(m) < 0) out.push(m);
						m = Node.following(m, r);
					}
				}
			case "attribute":
				if (n.nodeType == Node.ELEMENT_NODE) for (a in (cast n : Element).attrList()) if (a.namespaceURI != Namespaces.XMLNS) out.push(a);
			case "self":
				out.push(n);
			case _:
		}
		return out;
	}

	static function parentOf(n:Node):Null<Node>
		return n.nodeType == Node.ATTRIBUTE_NODE ? (cast n : Attr).ownerElement : n.parentNode;

	static function test(t:Test, n:Node, axis:String):Bool
		return switch t {
			case AnyNode: true;
			case TextNode: n.nodeType == Node.TEXT_NODE || n.nodeType == Node.CDATA_SECTION_NODE;
			case CommentNode: n.nodeType == Node.COMMENT_NODE;
			case Instruction(target): n.nodeType == Node.PROCESSING_INSTRUCTION_NODE && (target == null || (cast n : ProcessingInstruction).target == target);
			case Name(ns, local):
				// (the axis's principal node type: an attribute's, else an element's)
				var principal = axis == "attribute" ? Node.ATTRIBUTE_NODE : Node.ELEMENT_NODE;
				if (n.nodeType != principal) return false;
				var nodeNs:Null<String>, nodeLocal:String;
				if (principal == Node.ATTRIBUTE_NODE) {
					nodeNs = (cast n : Attr).namespaceURI;
					nodeLocal = (cast n : Attr).localName;
				} else {
					nodeNs = (cast n : Element).namespaceURI;
					nodeLocal = (cast n : Element).localName;
				}
				if (local == "*") return ns == null ? true : nodeNs == ns;
				// (HTML: an unprefixed name an HTML element's or its attribute's, ASCII case-insensitive)
				if (ns == null && n.doc.isHTML) {
					if (principal == Node.ELEMENT_NODE && nodeNs == Namespaces.HTML) return nodeLocal == Names.lower(local);
					if (principal == Node.ATTRIBUTE_NODE && nodeNs == null) {
						var owner = (cast n : Attr).ownerElement;
						if (owner != null && owner.namespaceURI == Namespaces.HTML) return nodeLocal == Names.lower(local);
					}
				}
				nodeNs == ns && nodeLocal == local;
		}

	// (document order, once each)
	static function order(nodes:Array<Node>):Array<Node> {
		var out = [];
		for (n in nodes) if (out.indexOf(n) < 0) out.push(n);
		haxe.ds.ArraySort.sort(out, (a, b) -> a == b ? 0 : a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING != 0 ? -1 : 1);
		return out;
	}

	// ---- the core function library

	static function call(name:String, args:Array<Expr>, c:Context):Value {
		function arg(i:Int):Value
			return eval(args[i], c);
		function need(min:Int, max:Int)
			if (args.length < min || args.length > max) throw new DOMException('$name() takes ${min == max ? '$min' : '$min to $max'} arguments.', "TypeError");
		function nodes(i:Int):Array<Node>
			return switch arg(i) {
				case Nodes(n): n;
				case _: throw new DOMException('$name()\'s argument is not a node-set.', "TypeError");
			}
		function strArg(i:Int):String
			return i < args.length ? str(arg(i)) : stringValue(c.node);
		return switch name {
			case "last": need(0, 0); Num(c.size);
			case "position": need(0, 0); Num(c.position);
			case "count": need(1, 1); Num(nodes(0).length);
			case "id":
				need(1, 1);
				var ids = switch arg(0) {
					case Nodes(n): [for (x in n) for (w in words(stringValue(x))) w];
					case v: words(str(v));
				}
				var doc = c.node.nodeType == Node.DOCUMENT_NODE ? (cast c.node : Document) : c.node.ownerDocument;
				Nodes(order([for (i in ids) if (doc != null && doc.getElementById(i) != null) (doc.getElementById(i) : Node)]));
			case "local-name" | "namespace-uri" | "name":
				need(0, 1);
				var n = args.length == 0 ? [c.node] : nodes(0);
				if (n.length == 0) return Str("");
				var x = n[0];
				Str(switch x.nodeType {
					case Node.ELEMENT_NODE:
						var e:Element = cast x;
						name == "local-name" ? e.localName : name == "namespace-uri" ? e.namespaceURI ?? "" : e.qualifiedName();
					case Node.ATTRIBUTE_NODE:
						var a:Attr = cast x;
						name == "local-name" ? a.localName : name == "namespace-uri" ? a.namespaceURI ?? "" : a.name;
					case Node.PROCESSING_INSTRUCTION_NODE: name == "namespace-uri" ? "" : (cast x : ProcessingInstruction).target;
					case _: "";
				});
			case "string": need(0, 1); Str(strArg(0));
			case "concat":
				if (args.length < 2) throw new DOMException("concat() takes at least 2 arguments.", "TypeError");
				Str([for (i in 0...args.length) str(arg(i))].join(""));
			case "starts-with": need(2, 2); Bool(str(arg(0)).startsWith(str(arg(1))));
			case "contains": need(2, 2); Bool(str(arg(0)).indexOf(str(arg(1))) >= 0);
			case "substring-before":
				need(2, 2);
				var s = str(arg(0)), i = s.indexOf(str(arg(1)));
				Str(i < 0 ? "" : s.substr(0, i));
			case "substring-after":
				need(2, 2);
				var s = str(arg(0)), t = str(arg(1)), i = s.indexOf(t);
				Str(i < 0 ? "" : s.substr(i + t.length));
			case "substring":
				need(2, 3);
				var s = str(arg(0)), from = round(num(arg(1)));
				var to = args.length > 2 ? from + round(num(arg(2))) : Math.POSITIVE_INFINITY;
				var b = new StringBuf();
				for (i in 0...s.length) if (i + 1 >= from && i + 1 < to) b.add(s.charAt(i));
				Str(b.toString());
			case "string-length": need(0, 1); Num(strArg(0).length);
			case "normalize-space": need(0, 1); Str(words(strArg(0)).join(" "));
			case "translate":
				need(3, 3);
				var s = str(arg(0)), from = str(arg(1)), to = str(arg(2)), b = new StringBuf();
				for (i in 0...s.length) {
					var k = from.indexOf(s.charAt(i));
					if (k < 0) b.add(s.charAt(i)) else if (k < to.length) b.add(to.charAt(k));
				}
				Str(b.toString());
			case "boolean": need(1, 1); Bool(bool(arg(0)));
			case "not": need(1, 1); Bool(!bool(arg(0)));
			case "true": need(0, 0); Bool(true);
			case "false": need(0, 0); Bool(false);
			case "lang":
				need(1, 1);
				var want = Names.lower(str(arg(0))), n:Null<Node> = c.node, found:Null<String> = null;
				while (n != null && found == null) {
					if (n.nodeType == Node.ELEMENT_NODE) found = (cast n : Element).getAttributeNS(Namespaces.XML, "lang") ?? (cast n : Element).getAttribute("lang");
					n = parentOf(n);
				}
				var l = Names.lower(found ?? "");
				Bool(found != null && (l == want || l.startsWith(want + "-")));
			case "number": need(0, 1); Num(args.length == 0 ? toNumber(stringValue(c.node)) : num(arg(0)));
			case "sum": need(1, 1); Num(Lambda.fold(nodes(0), (x, a) -> a + toNumber(stringValue(x)), 0.0));
			case "floor": need(1, 1); Num(Math.ffloor(num(arg(0))));
			case "ceiling": need(1, 1); Num(Math.fceil(num(arg(0))));
			case "round": need(1, 1); Num(round(num(arg(0))));
			case _: throw new DOMException('The function $name() is not XPath\'s.', "SyntaxError");
		}
	}

	static function round(f:Float):Float
		return Math.isNaN(f) || !Math.isFinite(f) ? f : Math.ffloor(f + 0.5);

	static function words(s:String):Array<String>
		return [for (w in ~/[ \t\r\n]+/g.split(s)) if (w != "") w];

	// ---- values

	public static function stringValue(n:Node):String
		return switch n.nodeType {
			case Node.ATTRIBUTE_NODE: (cast n : Attr).value;
			case Node.TEXT_NODE | Node.CDATA_SECTION_NODE | Node.COMMENT_NODE | Node.PROCESSING_INSTRUCTION_NODE: (cast n : CharacterData).data;
			case _:
				var b = new StringBuf(), d = n.firstChild;
				while (d != null) {
					if (d.nodeType == Node.TEXT_NODE || d.nodeType == Node.CDATA_SECTION_NODE) b.add((cast d : CharacterData).data);
					d = Node.following(d, n);
				}
				b.toString();
		}

	public static function str(v:Value):String
		return switch v {
			case Str(s): s;
			case Num(f): numText(f);
			case Bool(b): b ? "true" : "false";
			case Nodes(n): n.length == 0 ? "" : stringValue(n[0]);
		}

	public static function num(v:Value):Float
		return switch v {
			case Num(f): f;
			case Bool(b): b ? 1 : 0;
			case _: toNumber(str(v));
		}

	public static function bool(v:Value):Bool
		return switch v {
			case Bool(b): b;
			case Num(f): f != 0 && !Math.isNaN(f);
			case Str(s): s != "";
			case Nodes(n): n.length > 0;
		}

	// (a string's number: optional whitespace, an optional -, digits with one optional point; else NaN)
	static function toNumber(s:String):Float {
		var t = s.trim();
		return ~/^-?([0-9]+(\.[0-9]*)?|\.[0-9]+)$/.match(t) ? Std.parseFloat(t) : Math.NaN;
	}

	static function numText(f:Float):String {
		if (Math.isNaN(f)) return "NaN";
		if (!Math.isFinite(f)) return f > 0 ? "Infinity" : "-Infinity";
		if (f == Math.ffloor(f) && Math.abs(f) < 1e21) {
			var s = Std.string(f);
			var e = s.indexOf(".");
			return e < 0 ? (s == "-0" ? "0" : s) : s.substr(0, e);
		}
		return Std.string(f);
	}

	// (= != < <= > >= between values, a node-set's each node's string-value against the other)
	static function compare(op:String, a:Value, b:Value):Bool {
		switch [a, b] {
			case [Nodes(x), Nodes(y)]:
				for (p in x) for (q in y) if (atom(op, Str(stringValue(p)), Str(stringValue(q)))) return true;
				return false;
			case [Nodes(x), _]:
				for (p in x) if (atom(op, convert(Str(stringValue(p)), b), b)) return true;
				return false;
			case [_, Nodes(y)]:
				for (q in y) if (atom(op, a, convert(Str(stringValue(q)), a))) return true;
				return false;
			case _: return atom(op, a, b);
		}
	}

	static function convert(v:Value, like:Value):Value
		return switch like {
			case Num(_): Num(num(v));
			case Bool(_): Bool(bool(v));
			case _: v;
		}

	static function atom(op:String, a:Value, b:Value):Bool {
		if (op == "=" || op == "!=") {
			var eq = switch [a, b] {
				case [Bool(_), _] | [_, Bool(_)]: bool(a) == bool(b);
				case [Num(_), _] | [_, Num(_)]: num(a) == num(b);
				case _: str(a) == str(b);
			}
			return op == "=" ? eq : !eq;
		}
		var x = num(a), y = num(b);
		return switch op {
			case "<": x < y;
			case "<=": x <= y;
			case ">": x > y;
			case _: x >= y;
		}
	}
}

@:structInit
class Context {
	public var node:Node;
	public var position:Int;
	public var size:Int;
}

@:structInit
class Step {
	public var axis:String;
	public var test:Test;
	public var preds:Array<Expr>;
}

enum Value {
	Nodes(n:Array<Node>);
	Num(f:Float);
	Str(s:String);
	Bool(b:Bool);
}

enum Test {
	AnyNode;
	TextNode;
	CommentNode;
	Instruction(target:Null<String>);
	Name(ns:Null<String>, local:String);
}

enum Expr {
	Or(a:Expr, b:Expr);
	And(a:Expr, b:Expr);
	Compare(op:String, a:Expr, b:Expr);
	Arith(op:String, a:Expr, b:Expr);
	Negate(a:Expr);
	Union(a:Expr, b:Expr);
	Path(start:Null<Expr>, absolute:Bool, steps:Array<Step>);
	Filter(base:Expr, preds:Array<Expr>);
	Literal(s:String);
	Number(f:Float);
	Call(name:String, args:Array<Expr>);
}

// (XPath 1.0's grammar, by recursive descent over its tokens)
private class Parser {
	final tokens:Array<String> = [];
	final resolve:Null<String->Null<String>>;
	var at = 0;

	static final AXES = ("ancestor ancestor-or-self attribute child descendant descendant-or-self following following-sibling namespace"
		+ " parent preceding preceding-sibling self").split(" ");

	public function new(text:String, resolve) {
		this.resolve = resolve;
		lex(text);
	}

	static function fail(why:String):Dynamic
		throw new DOMException("The string is not a valid XPath expression: " + why, "SyntaxError");

	// (the tokens: a * or an NCName an operator after anything but @, ::, (, [, , or an operator)
	function lex(s:String) {
		var i = 0;
		inline function prevOperand():Bool {
			if (tokens.length == 0) return false;
			var p = tokens[tokens.length - 1];
			return !(p == "@" || p == "::" || p == "(" || p == "[" || p == "," || p == "/" || p == "//" || p == "|" || p == "+" || p == "-" || p == "="
				|| p == "!=" || p == "<" || p == "<=" || p == ">" || p == ">=" || p == " and" || p == " or" || p == " mod" || p == " div" || p == " *");
		}
		while (i < s.length) {
			var c = s.charAt(i);
			if (c == " " || c == "\t" || c == "\n" || c == "\r") {
				i++;
				continue;
			}
			var two = s.substr(i, 2);
			if (two == "//" || two == "::" || two == ".." || two == "!=" || two == "<=" || two == ">=") {
				tokens.push(two);
				i += 2;
				continue;
			}
			if (c == "\"" || c == "'") {
				var end = s.indexOf(c, i + 1);
				if (end < 0) fail("an unterminated string");
				tokens.push("\x01" + s.substring(i + 1, end));
				i = end + 1;
				continue;
			}
			if (~/[0-9.]/.match(c)) {
				var r = ~/^([0-9]+(\.[0-9]*)?|\.[0-9]+)/;
				if (r.match(s.substr(i))) {
					tokens.push("\x02" + r.matched(0));
					i += r.matched(0).length;
					continue;
				}
				tokens.push(".");
				i++;
				continue;
			}
			if (c == "*") {
				tokens.push(prevOperand() ? " *" : "*");
				i++;
				continue;
			}
			if (c == "$") {
				fail("variables are not supported");
			}
			if ("()[]@,|+-=<>/".indexOf(c) >= 0) {
				tokens.push(c);
				i++;
				continue;
			}
			var name = qname(s, i);
			if (name == "") fail("an unexpected character " + c);
			// (a name after an operand: an operator name)
			if (prevOperand() && (name == "and" || name == "or" || name == "mod" || name == "div")) tokens.push(" " + name) else tokens.push(name);
			i += name.length;
		}
	}

	// (a QName at i: an NCName, then : and an NCName or *; "" where none starts)
	static function qname(s:String, i:Int):String {
		var j = ncname(s, i);
		if (j == i) return "";
		if (j < s.length && s.charAt(j) == ":") {
			if (j + 1 < s.length && s.charAt(j + 1) == "*") return s.substring(i, j + 2);
			var k = ncname(s, j + 1);
			if (k > j + 1) return s.substring(i, k);
		}
		return s.substring(i, j);
	}

	static function ncname(s:String, i:Int):Int {
		var len = s.length;
		if (i >= len) return i;
		var c = s.charCodeAt(i), step = 1;
		if (c >= 0xD800 && c <= 0xDBFF && i + 1 < len) {
			var lo = s.charCodeAt(i + 1);
			if (lo >= 0xDC00 && lo <= 0xDFFF) {
				c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
				step = 2;
			}
		}
		if (!nameStart(c)) return i;
		var j = i + step;
		while (j < len) {
			c = s.charCodeAt(j);
			step = 1;
			if (c >= 0xD800 && c <= 0xDBFF && j + 1 < len) {
				var lo = s.charCodeAt(j + 1);
				if (lo >= 0xDC00 && lo <= 0xDFFF) {
					c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
					step = 2;
				}
			}
			if (!nameStart(c) && !nameChar(c)) break;
			j += step;
		}
		return j;
	}

	static function nameStart(c:Int):Bool
		return c >= "a".code && c <= "z".code || c >= "A".code && c <= "Z".code || c == "_".code
			|| c >= 0xC0 && c <= 0xD6 || c >= 0xD8 && c <= 0xF6 || c >= 0xF8 && c <= 0x2FF
			|| c >= 0x370 && c <= 0x37D || c >= 0x37F && c <= 0x1FFF || c >= 0x200C && c <= 0x200D
			|| c >= 0x2070 && c <= 0x218F || c >= 0x2C00 && c <= 0x2FEF || c >= 0x3001 && c <= 0xD7FF
			|| c >= 0xF900 && c <= 0xFDCF || c >= 0xFDF0 && c <= 0xFFFD || c >= 0x10000 && c <= 0xEFFFF;

	static function nameChar(c:Int):Bool
		return c >= "0".code && c <= "9".code || c == ".".code || c == "-".code || c == 0xB7
			|| c >= 0x300 && c <= 0x36F || c >= 0x203F && c <= 0x2040;

	inline function peek(k = 0):Null<String>
		return at + k < tokens.length ? tokens[at + k] : null;

	function take(t:String) {
		if (peek() != t) fail('expected $t, found ${peek() ?? "the end"}');
		at++;
	}

	public function all():Expr {
		var e = or();
		if (at < tokens.length) fail("an unexpected " + peek());
		return e;
	}

	function or():Expr {
		var e = and();
		while (peek() == " or") {
			at++;
			e = Or(e, and());
		}
		return e;
	}

	function and():Expr {
		var e = equality();
		while (peek() == " and") {
			at++;
			e = And(e, equality());
		}
		return e;
	}

	function equality():Expr {
		var e = relational();
		while (peek() == "=" || peek() == "!=") {
			var op = tokens[at++];
			e = Compare(op, e, relational());
		}
		return e;
	}

	function relational():Expr {
		var e = additive();
		while (peek() == "<" || peek() == "<=" || peek() == ">" || peek() == ">=") {
			var op = tokens[at++];
			e = Compare(op, e, additive());
		}
		return e;
	}

	function additive():Expr {
		var e = multiplicative();
		while (peek() == "+" || peek() == "-") {
			var op = tokens[at++];
			e = Arith(op, e, multiplicative());
		}
		return e;
	}

	function multiplicative():Expr {
		var e = unary();
		while (peek() == " *" || peek() == " div" || peek() == " mod") {
			var op = StringTools.trim(tokens[at++]);
			e = Arith(op, e, unary());
		}
		return e;
	}

	function unary():Expr {
		if (peek() == "-") {
			at++;
			return Negate(unary());
		}
		var e = path();
		while (peek() == "|") {
			at++;
			e = Union(e, path());
		}
		return e;
	}

	// (a path: a filter expression and steps after it, or a location path)
	function path():Expr {
		var t = peek();
		if (t == null) return fail("an expression missing");
		var primary = t.charAt(0) == "\x01" || t.charAt(0) == "\x02" || t == "(" || peek(1) == "(" && !isNodeType(t) && !AXES.contains(t) && t != "@";
		if (primary) {
			var e = this.primary();
			var preds = [];
			while (peek() == "[") preds.push(predicate());
			if (preds.length > 0) e = Filter(e, preds);
			if (peek() == "/" || peek() == "//") return Path(e, false, steps());
			return e;
		}
		if (t == "/") {
			at++;
			var n = peek();
			// (/ alone: the root)
			if (n == null || !startsStep(n)) return Path(null, true, []);
			return Path(null, true, steps(true));
		}
		if (t == "//") return Path(null, true, steps());
		return Path(null, false, steps(true));
	}

	static function isNodeType(t:String):Bool
		return t == "node" || t == "text" || t == "comment" || t == "processing-instruction";

	static function startsStep(t:String):Bool
		return t == "." || t == ".." || t == "@" || t == "*" || t.charAt(0) != "\x01" && t.charAt(0) != "\x02" && nameStart(t.charCodeAt(0));

	// (steps, the first given unless a / or // comes first)
	function steps(first = false):Array<Step> {
		var out = [];
		if (first) out.push(step());
		while (peek() == "/" || peek() == "//") {
			if (tokens[at++] == "//") out.push({axis: "descendant-or-self", test: AnyNode, preds: []});
			out.push(step());
		}
		return out;
	}

	function step():Step {
		var t = peek();
		if (t == ".") {
			at++;
			return {axis: "self", test: AnyNode, preds: []};
		}
		if (t == "..") {
			at++;
			return {axis: "parent", test: AnyNode, preds: []};
		}
		var axis = "child";
		if (t == "@") {
			at++;
			axis = "attribute";
		} else if (peek(1) == "::") {
			if (!AXES.contains(t)) fail("no axis " + t);
			axis = t;
			at += 2;
		}
		var test = nodeTest();
		var preds = [];
		while (peek() == "[") preds.push(predicate());
		return {axis: axis, test: test, preds: preds};
	}

	function nodeTest():Test {
		var t = peek();
		if (t == null) return fail("a node test missing");
		at++;
		if (t == "*") return Name(null, "*");
		if (isNodeType(t) && peek() == "(") {
			at++;
			var target:Null<String> = null;
			if (t == "processing-instruction" && peek() != null && peek().charAt(0) == "\x01") target = tokens[at++].substr(1);
			take(")");
			return switch t {
				case "node": AnyNode;
				case "text": TextNode;
				case "comment": CommentNode;
				case _: Instruction(target);
			}
		}
		if (t.charAt(0) == "\x01" || t.charAt(0) == "\x02" || !nameStart(t.charCodeAt(0))) fail("a node test expected, found " + t);
		var colon = t.indexOf(":");
		if (colon < 0) return Name(null, t);
		var prefix = t.substr(0, colon), ns = resolve == null ? null : resolve(prefix);
		if (ns == null) throw new DOMException("The prefix " + prefix + " has no namespace.", "NamespaceError");
		return Name(ns, t.substr(colon + 1));
	}

	function predicate():Expr {
		take("[");
		var e = or();
		take("]");
		return e;
	}

	function primary():Expr {
		var t = tokens[at++];
		if (t.charAt(0) == "\x01") return Literal(t.substr(1));
		if (t.charAt(0) == "\x02") return Number(Std.parseFloat(t.substr(1)));
		if (t == "(") {
			var e = or();
			take(")");
			return e;
		}
		take("(");
		var args = [];
		if (peek() != ")") {
			args.push(or());
			while (peek() == ",") {
				at++;
				args.push(or());
			}
		}
		take(")");
		return Call(t, args);
	}
}
