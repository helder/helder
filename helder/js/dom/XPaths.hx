package helder.js.dom;

import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Node;
import helder.engine.dom.XPath;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (an XPathResult's: its type and value; an iterator's place, and the document's version it was made at)
class XResult {
	public final type:Int;
	public final value:Value;
	public final nodes:Array<Node>;
	public var next = 0;
	public final doc:Null<Document>;
	public final version:Int;

	public function new(type, value, nodes, doc:Null<Document>) {
		this.type = type;
		this.value = value;
		this.nodes = nodes;
		this.doc = doc;
		version = doc == null ? 0 : @:privateAccess doc.version;
	}
}

// (an XPathExpression's: the parsed expression)
class XExpression {
	public final xpath:XPath;

	public function new(xpath)
		this.xpath = xpath;
}

// (XPathEvaluator's: none)
class XEvaluator {
	public function new() {}
}

// XPath as a script sees it (DOM's XPath, the WHATWG's interfaces over
// XPath 1.0: helder.engine.dom.XPath): document.evaluate, createExpression
// and createNSResolver, XPathEvaluator, XPathExpression and XPathResult
// with its ten result types (an iterator invalid once the document
// changes, a snapshot kept).
@:access(helder.js.Builtins)
class XPaths {
	static final TYPES = ["ANY_TYPE", "NUMBER_TYPE", "STRING_TYPE", "BOOLEAN_TYPE", "UNORDERED_NODE_ITERATOR_TYPE", "ORDERED_NODE_ITERATOR_TYPE",
		"UNORDERED_NODE_SNAPSHOT_TYPE", "ORDERED_NODE_SNAPSHOT_TYPE", "ANY_UNORDERED_NODE_TYPE", "FIRST_ORDERED_NODE_TYPE"];

	public static function setup() {
		var r = iface("XPathResult", null);
		for (i in 0...TYPES.length) constant(r, TYPES[i], i);
		inline function res(t:Dynamic):XResult
			return self(t, XResult);
		attr(r, "resultType", t -> int(res(t).type));
		attr(r, "numberValue", t -> {
			var x = res(t);
			if (x.type != 1) error("TypeError", "The result type is not NUMBER_TYPE.");
			return XPath.num(x.value);
		});
		attr(r, "stringValue", t -> {
			var x = res(t);
			if (x.type != 2) error("TypeError", "The result type is not STRING_TYPE.");
			return XPath.str(x.value);
		});
		attr(r, "booleanValue", t -> {
			var x = res(t);
			if (x.type != 3) error("TypeError", "The result type is not BOOLEAN_TYPE.");
			return XPath.bool(x.value);
		});
		attr(r, "singleNodeValue", t -> {
			var x = res(t);
			if (x.type != 8 && x.type != 9) error("TypeError", "The result type is not a single node type.");
			return wrap(x.nodes.length > 0 ? x.nodes[0] : null);
		});
		attr(r, "invalidIteratorState", t -> {
			var x = res(t);
			return (x.type == 4 || x.type == 5) && stale(x);
		});
		attr(r, "snapshotLength", t -> {
			var x = res(t);
			if (x.type != 6 && x.type != 7) error("TypeError", "The result type is not a snapshot type.");
			return int(x.nodes.length);
		});
		op(r, "iterateNext", 0, (t, _) -> {
			var x = res(t);
			if (x.type != 4 && x.type != 5) error("TypeError", "The result type is not an iterator type.");
			if (stale(x)) throw new DOMException("The document has changed since this result was returned.", "InvalidStateError");
			return x.next < x.nodes.length ? wrap(x.nodes[x.next++]) : null;
		});
		op(r, "snapshotItem", 1, (t, a) -> {
			var x = res(t);
			if (x.type != 6 && x.type != 7) error("TypeError", "The result type is not a snapshot type.");
			var i = ulong(a[0]);
			return wrap(i < x.nodes.length ? x.nodes[i] : null);
		});

		var e = iface("XPathExpression", null);
		op(e, "evaluate", 1, (t, a) -> result(self(t, XExpression).xpath, a[0], arg(a, 1)));

		var ev = iface("XPathEvaluator", null, 0, (_, nt) -> new JsDom(protoFor(nt, "XPathEvaluator"), new XEvaluator()));
		for (p in [ev, proto("Document")]) {
			op(p, "evaluate", 2, (t, a) -> result(XPath.parse(str(a[0]), resolver(arg(a, 2))), a[1], arg(a, 3)));
			op(p, "createExpression", 1, (t, a) -> new JsDom(proto("XPathExpression"), new XExpression(XPath.parse(str(a[0]), resolver(arg(a, 1))))));
			op(p, "createNSResolver", 1, (t, a) -> a[0]);
		}
	}

	// (the expression evaluated at a node, as the type asked for: ANY_TYPE its own kind)
	static function result(x:XPath, node:Dynamic, type:Dynamic):Dynamic {
		var n = of(node, Node, "Node");
		var want = absent(type) || type == null ? 0 : Std.int(toUint32(type)) & 0xFFFF;
		if (want > 9) throw new DOMException("The result type is not one XPathResult has.", "NotSupportedError");
		var v = x.evaluate(n);
		var nodes = switch v {
			case Nodes(list): list;
			case _: null;
		}
		if (want == 0) want = nodes != null ? 4 : switch v {
			case Num(_): 1;
			case Str(_): 2;
			case _: 3;
		}
		if (want >= 4 && nodes == null) error("TypeError", "The result is not a node-set.");
		var value = switch want {
			case 1: Num(XPath.num(v));
			case 2: Str(XPath.str(v));
			case 3: Bool(XPath.bool(v));
			case _: v;
		}
		var doc = n.nodeType == Node.DOCUMENT_NODE ? (cast n : Document) : n.ownerDocument;
		return new JsDom(proto("XPathResult"), new XResult(want, value, nodes ?? [], doc));
	}

	static function stale(x:XResult):Bool
		return x.doc != null && @:privateAccess x.doc.version != x.version;

	// (a namespace resolver: a function, an object's lookupNamespaceURI, or a node's)
	static function resolver(r:Dynamic):Null<String->Null<String>> {
		if (r == null || absent(r)) return null;
		if (!isObject(r)) return error("TypeError", "The resolver is not an object.");
		return prefix -> {
			try {
				var v = isCallable(r) ? call1(r, undef(), prefix) : {
					var f = getNamed(r, "lookupNamespaceURI");
					if (!isCallable(f)) error("TypeError", "The resolver has no lookupNamespaceURI.");
					call1(f, r, prefix);
				}
				v == null || absent(v) ? null : str(v);
			} catch (e:Dynamic) {
				Dom.report(e);
				null;
			}
		};
	}
}
