package helder.js.dom;

import helder.core.dev.Agent;
import helder.engine.css.CssMatcher;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.js.Values;
import helder.js.dom.Bind.JsDom;
import helder.js.eval.Inspector;

// The devtools' DOM domain, its first slice: what Puppeteer's and
// Playwright's element handles and clicks need (getDocument, querySelector,
// describeNode, resolveNode, requestNode, getBoxModel, getContentQuads,
// scrollIntoViewIfNeeded, focus, getOuterHTML). A node's id is its
// backendNodeId too, kept while the node lives. The Elements panel (the
// tree's changes as they happen, editing, styles) is a later slice.
@:access(helder.js.dom.Dom)
class DomAgent {
	static var installed = false;

	public static function install() {
		if (installed) return;
		installed = true;
		Inspector.node = o -> Std.isOfType(o, JsDom) && Std.isOfType((cast o : JsDom).target, Node) ? name((cast o : JsDom).target) : null;
		Agent.handle("DOM.enable", (_, _) -> Agent.ok());
		Agent.handle("DOM.disable", (_, _) -> Agent.ok());
		Agent.handle("DOM.getDocument", (p, s) -> {root: json(document(s), p.depth ?? 1)});
		Agent.handle("DOM.requestChildNodes", (p, s) -> {
			var n = find(p), depth:Int = p.depth ?? 1;
			var list = [], c = n.firstChild;
			while (c != null) {
				list.push(json(c, depth < 0 ? -1 : depth - 1));
				c = c.nextSibling;
			}
			Agent.event("DOM.setChildNodes", {parentId: id(n), nodes: list}, s.target);
			return Agent.ok();
		});
		Agent.handle("DOM.querySelector", (p, _) -> {
			var found = CssMatcher.query(Nodes.selectors(p.selector), byId(p.nodeId), scope(byId(p.nodeId)));
			return {nodeId: found.length > 0 ? id(found[0]) : 0};
		});
		Agent.handle("DOM.querySelectorAll", (p, _) -> {
			nodeIds: [for (n in CssMatcher.query(Nodes.selectors(p.selector), byId(p.nodeId), scope(byId(p.nodeId)))) id(n)]
		});
		Agent.handle("DOM.describeNode", (p, _) -> {node: json(find(p), p.depth ?? 0)});
		Agent.handle("DOM.resolveNode", (p, _) -> {object: Inspector.remote(Dom.object(find(p)), p.objectGroup)});
		Agent.handle("DOM.requestNode", (p, _) -> {nodeId: id(find(p))});
		Agent.handle("DOM.pushNodesByBackendIdsToFrontend", (p, _) -> {nodeIds: p.backendNodeIds});
		Agent.handle("DOM.getContentQuads", (p, _) -> {
			var q = quads(find(p));
			if (q.length == 0) throw new RpcError(-32000, "Could not compute content quads.");
			return {quads: q};
		});
		Agent.handle("DOM.getBoxModel", (p, _) -> {
			var n = find(p), q = quads(n);
			if (q.length == 0) throw new RpcError(-32000, "Could not compute box model.");
			var r = (n.ownerDocument?.host?.rects(n) ?? [])[0];
			// (one box: content, padding, border and margin alike for now)
			return {model: {content: q[0], padding: q[0], border: q[0], margin: q[0], width: r[2], height: r[3]}};
		});
		Agent.handle("DOM.scrollIntoViewIfNeeded", (p, _) -> {
			var n = find(p);
			if (Std.isOfType(n, Element)) n.ownerDocument?.host?.scrollIntoView(cast n, "center", "center", false);
			return {};
		});
		Agent.handle("DOM.focus", (p, _) -> {
			var n = find(p);
			if (Std.isOfType(n, Element)) (cast n : Element).focus();
			return {};
		});
		Agent.handle("DOM.getOuterHTML", (p, _) -> {
			var n = find(p);
			return {outerHTML: Std.isOfType(n, Element) ? (cast n : Element).outerHTML : n.textContent ?? ""};
		});
	}

	static function document(s:Session):Document {
		var d:Null<Document> = s.target?.document;
		return d ?? Dom.document;
	}

	public static inline function id(n:Node):Int
		return Agent.nodeId(n);

	static function byId(i:Dynamic):Node {
		var n:Null<Node> = i == null ? null : Agent.node(Std.int(i));
		if (n == null) throw new RpcError(-32000, "Could not find node with given id");
		return n;
	}

	// (a node by nodeId, backendNodeId or objectId)
	static function find(p:Dynamic):Node {
		if (p.nodeId != null) return byId(p.nodeId);
		if (p.backendNodeId != null) return byId(p.backendNodeId);
		if (p.objectId != null) {
			var o:Dynamic = Inspector.object(p.objectId);
			if (Std.isOfType(o, JsDom) && Std.isOfType((cast o : JsDom).target, Node)) return (cast o : JsDom).target;
			throw new RpcError(-32000, "Object id doesn't reference a Node");
		}
		throw new RpcError(-32000, "Either nodeId, backendNodeId or objectId must be specified");
	}

	static function scope(n:Node):Null<Element>
		return n.nodeType == Node.ELEMENT_NODE ? cast n : null;

	// (a node's border boxes as quads, in the viewport's CSS pixels)
	static function quads(n:Node):Array<Array<Float>> {
		var rects = n.ownerDocument?.host?.rects(n) ?? [];
		return [for (r in rects) if (r[2] > 0 || r[3] > 0) [r[0], r[1], r[0] + r[2], r[1], r[0] + r[2], r[1] + r[3], r[0], r[1] + r[3]]];
	}

	static function name(n:Node):String {
		if (Std.isOfType(n, Element)) {
			var e:Element = cast n;
			var s = e.localName, i = e.getAttribute("id"), cls = e.getAttribute("class");
			if (i != null && i != "") s += "#" + i;
			if (cls != null) for (c in cls.split(" ")) if (c != "") s += "." + c;
			return s;
		}
		return n.nodeName;
	}

	static function json(n:Node, depth:Int):Dynamic {
		var count = 0, c = n.firstChild;
		while (c != null) {
			count++;
			c = c.nextSibling;
		}
		var i = id(n);
		var o:Dynamic = {nodeId: i, backendNodeId: i, nodeType: n.nodeType, nodeName: n.nodeName, localName: Std.isOfType(n, Element) ? (cast n : Element).localName : "",
			nodeValue: n.nodeValue ?? "", childNodeCount: count};
		if (Std.isOfType(n, Element)) {
			var e:Element = cast n, attrs = [];
			for (a in e.getAttributeNames()) {
				attrs.push(a);
				attrs.push(e.getAttribute(a) ?? "");
			}
			o.attributes = attrs;
		}
		if (Std.isOfType(n, Document)) {
			var t = Lambda.find(Agent.list(), x -> x.document == n);
			var url = t?.url ?? "";
			o.documentURL = url;
			o.baseURL = url;
			o.xmlVersion = "";
			if (t != null) o.frameId = t.id;
		}
		if (depth != 0 && count > 0) {
			var kids = [], c = n.firstChild;
			while (c != null) {
				kids.push(json(c, depth < 0 ? -1 : depth - 1));
				c = c.nextSibling;
			}
			o.children = kids;
		}
		return o;
	}
}
