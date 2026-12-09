package helder.js.dom;

import helder.engine.css.CssMatcher;
import helder.engine.css.CssReads;
import helder.engine.css.CssSelector;
import helder.core.url.Url;
import helder.engine.dom.Attr as DomAttr;
import helder.engine.dom.AttrIndex;
import helder.engine.dom.Tags;
import helder.engine.dom.CDATASection;
import helder.engine.dom.CharacterData;
import helder.engine.dom.Comment;
import helder.engine.dom.DOMException;
import helder.engine.dom.DOMImplementation;
import helder.engine.dom.DOMTokenList;
import helder.engine.dom.Document;
import helder.engine.dom.DocumentFragment;
import helder.engine.dom.DocumentType;
import helder.engine.dom.Element;
import helder.engine.dom.EventTarget;
import helder.engine.dom.EventTarget.TargetRare;
import helder.engine.dom.HTMLCollection;
import helder.engine.dom.NamedNodeMap;
import helder.engine.dom.Node;
import helder.engine.dom.NodeList;
import helder.engine.dom.NodeFilter;
import helder.engine.dom.NodeFilter.Traversal;
import helder.engine.dom.NodeIterator;
import helder.engine.dom.TreeBuilder;
import helder.engine.dom.TreeWalker;
import helder.engine.dom.NodeOrString;
import helder.engine.dom.ProcessingInstruction;
import helder.engine.dom.Text;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import helder.js.eval.jit.SlotsJit;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Struct;
#end

private class FastSel {
	public var kind = 0;
	public var a = "";
	public var b = "";
	public var c = "";
	public var d = "";
	public var e = "";
	public var tagId = 0;
	public var attrId = 0;
	public var ci = false;

	public function new() {}
}

// Node and its kinds, the collections and DOMImplementation as a script
// sees them (DOM 4), with selectors (querySelector, matches, closest)
@:access(helder.engine.dom.Node)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Document)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.CharacterData)
@:access(helder.engine.dom.DOMTokenList)
@:access(helder.js.Builtins)
class Nodes {
	static inline var CLASS_LIST_KEY = "\x00classList";
	static var tokenListProto:Null<JsObject> = null;
	// (>0 while innerHTML/outerHTML/insertAdjacentHTML is inserting parsed fragment nodes: HTML spec suppresses <script> execution)
	public static var suppressScripts = 0;
	public static var mounting = false;

	static inline function isAsciiWs(c:Int):Bool
		return c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D;

	static function containsRawToken(raw:String, token:String):Bool {
		var tlen = token.length;
		var rlen = raw.length;
		if (tlen == 0 || rlen < tlen) return false;
		for (i in 0...tlen)
			if (isAsciiWs(StringTools.fastCodeAt(token, i))) return false;
		var pos = raw.indexOf(token);
		while (pos >= 0) {
			var beforeOk = pos == 0 || isAsciiWs(StringTools.fastCodeAt(raw, pos - 1));
			var end = pos + tlen;
			var afterOk = end == rlen || isAsciiWs(StringTools.fastCodeAt(raw, end));
			if (beforeOk && afterOk) return true;
			pos = raw.indexOf(token, pos + 1);
		}
		return false;
	}

	static inline function joinTokens(set:Array<String>):String {
		var n = set.length;
		if (n == 0) return "";
		if (n == 1) return set[0];
		return set.join(" ");
	}

	static inline function validateToken(token:String) {
		if (token == "") throw new DOMException("an empty token", "SyntaxError");
		for (i in 0...token.length)
			if (isAsciiWs(StringTools.fastCodeAt(token, i))) throw new DOMException("a token with white space", "InvalidCharacterError");
	}
	static inline function node(t:Dynamic):Node
		return self(t, Node);

	static inline function element(t:Dynamic):Element
		return self(t, Element);

	static inline function nodeArg(v:Dynamic):Node
		return of(v, Node, "Node");

	static function nodes(a:Array<Dynamic>):Array<NodeOrString>
		return [for (v in a) Std.isOfType(v, JsDom) && Std.isOfType((v : JsDom).target, Node) ? ((v : JsDom).target : Node) : (str(v) : NodeOrString)];

	static function undefined(_:Dynamic):Dynamic
		return undef();

	#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
	@:hxmc.unsafe(gc) static function registerJitDomLayout():Void {
		var tDom = Mem.typeIndexOf(JsDom);
		var tNode = Mem.typeIndexOf(Node);
		var tEl = Mem.typeIndexOf(Element);
		var offTarget = Struct.fieldOffset((null : JsDom), "target");
		var offRare = Struct.fieldOffset((null : EventTarget), "rare");
		var offScript = Struct.fieldOffset((null : TargetRare), "script");
		var offType = Struct.fieldOffset((null : Node), "nodeType");
		var offIc = Struct.fieldOffset((null : Element), "_icState");
		SlotsJit.registerDomLayout(tDom, tNode, tEl, offTarget, offRare, offScript, offType, offIc);
	}

	@:hxmc.unsafe(gc) static inline function tagDom(g:JsFunction, kind:Int, off:Int):Void {
		g.domKind = kind;
		g.domOff = kind == SlotsJit.DOM_INT ? SlotsJit.domIntOffset(off) : off;
	}
	#end

	public static function setup() {
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		registerJitDomLayout();
		#end
		Document.resolveUrl = (href, base) -> {
			var u = Url.parse(href, Url.parse(base));
			return u == null ? null : u.href();
		};
		var n = iface("Node", "EventTarget");
		var names = ["ELEMENT_NODE", "ATTRIBUTE_NODE", "TEXT_NODE", "CDATA_SECTION_NODE", "ENTITY_REFERENCE_NODE", "ENTITY_NODE",
			"PROCESSING_INSTRUCTION_NODE", "COMMENT_NODE", "DOCUMENT_NODE", "DOCUMENT_TYPE_NODE", "DOCUMENT_FRAGMENT_NODE", "NOTATION_NODE"];
		for (i in 0...names.length) constant(n, names[i], i + 1);
		var positions = ["DISCONNECTED", "PRECEDING", "FOLLOWING", "CONTAINS", "CONTAINED_BY", "IMPLEMENTATION_SPECIFIC"];
		for (i in 0...positions.length) constant(n, "DOCUMENT_POSITION_" + positions[i], 1 << i);
		var gNodeType = readAttr(n, "nodeType", t -> int(node(t).nodeType));
		readAttr(n, "nodeName", t -> node(t).nodeName);
		readAttr(n, "baseURI", t -> node(t).nodeType == Node.DOCUMENT_NODE ? (cast node(t) : Document).baseUrl() : node(t).ownerDocument?.baseUrl() ?? "about:blank");
		readAttr(n, "isConnected", t -> node(t).isConnected);
		var gOwnerDoc = readAttr(n, "ownerDocument", t -> wrapNode(node(t).ownerDocument));
		plainOp(n, "getRootNode", 0, (t, a) -> wrapNode(node(t).getRootNode(memberBool(dict(arg(a, 0)), "composed"))));
		var gParentNode = readAttr(n, "parentNode", t -> wrapNode(node(t).parentNode));
		var gParentEl = readAttr(n, "parentElement", t -> wrapNode(node(t).parentElement));
		plainOp(n, "hasChildNodes", 0, (t, _) -> node(t).hasChildNodes());
		readAttr(n, "childNodes", t -> wrap(node(t).childNodes));
		var gFirstChild = readAttr(n, "firstChild", t -> wrapNode(node(t).firstChild));
		var gLastChild = readAttr(n, "lastChild", t -> wrapNode(node(t).lastChild));
		var gPrevSib = readAttr(n, "previousSibling", t -> wrapNode(node(t).previousSibling));
		var gNextSib = readAttr(n, "nextSibling", t -> wrapNode(node(t).nextSibling));
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		tagDom(gNodeType, SlotsJit.DOM_INT, Struct.fieldOffset((null : Node), "nodeType"));
		tagDom(gOwnerDoc, SlotsJit.DOM_OWNER_DOC, Struct.fieldOffset((null : Node), "doc"));
		tagDom(gParentNode, SlotsJit.DOM_NODE, Struct.fieldOffset((null : Node), "parentNode"));
		tagDom(gParentEl, SlotsJit.DOM_PARENT_EL, Struct.fieldOffset((null : Node), "parentNode"));
		tagDom(gFirstChild, SlotsJit.DOM_NODE, Struct.fieldOffset((null : Node), "firstChild"));
		tagDom(gLastChild, SlotsJit.DOM_NODE, Struct.fieldOffset((null : Node), "lastChild"));
		tagDom(gPrevSib, SlotsJit.DOM_NODE, Struct.fieldOffset((null : Node), "previousSibling"));
		tagDom(gNextSib, SlotsJit.DOM_NODE, Struct.fieldOffset((null : Node), "nextSibling"));
		#end
		fastAttr(n, "nodeValue", t -> node(t).nodeValue, (t, v) -> node(t).nodeValue = v == null || absent(v) ? "" : str(v));
		n.setOwn("textContent", new Accessor(
			Builtins.native("get textContent", 0, (t, _, _) -> {
				if (!Std.isOfType(t, JsDom)) return error("TypeError", "Illegal invocation");
				var raw = (cast t : JsDom).target;
				if (!Std.isOfType(raw, Node)) return error("TypeError", "Illegal invocation");
				var nd:Node = cast raw;
				return switch nd.nodeType {
					case Node.ELEMENT_NODE | Node.DOCUMENT_FRAGMENT_NODE:
						var first = nd.firstChild;
						if (first == null) ""
						else if (first.nextSibling == null && (first.nodeType == Node.TEXT_NODE || first.nodeType == Node.CDATA_SECTION_NODE))
							(cast first : CharacterData).value
						else
							nd.textContent;
					case Node.TEXT_NODE | Node.CDATA_SECTION_NODE | Node.COMMENT_NODE | Node.PROCESSING_INSTRUCTION_NODE:
						(cast nd : CharacterData).value;
					case Node.ATTRIBUTE_NODE:
						(cast nd : DomAttr).value;
					case _:
						null;
				};
			}),
			Builtins.native("set textContent", 1, (t, a, _) -> {
				try {
					var nd = node(t);
					var v = arg(a, 0);
					var s = v == null || absent(v) ? "" : str(v);
					switch nd.nodeType {
						case Node.ELEMENT_NODE | Node.DOCUMENT_FRAGMENT_NODE:
							var first = nd.firstChild;
							if (s == "") {
								if (first != null) nd.textContent = "";
							} else if (first != null && first.nextSibling == null && first.nodeType == Node.TEXT_NODE && first.script == null
								&& Node.record == null && Node.leaving == null
								&& (nd.rare == null || (nd.rare.shadow == null && nd.rare.slotting == null))
								&& (first.rare == null || first.rare.slotting == null)
								&& nd.doc.ranges.length == 0 && nd.doc.iterators.length == 0 && nd.doc.selects == 0
								&& (nd.nodeType != Node.ELEMENT_NODE || {
									var ln = (cast nd : Element).localName;
									ln != "textarea" && ln != "script" && ln != "style" && ln != "option" && ln != "slot";
								})) {
								var cd:CharacterData = cast first;
								cd.v = s;
								cd.lazyFrom = -1;
								nd.doc.version++;
								if (nd.doc.observer != null) nd.doc.observer.dataChanged(cd);
							} else {
								nd.textContent = s;
							}
						case Node.TEXT_NODE | Node.CDATA_SECTION_NODE | Node.COMMENT_NODE | Node.PROCESSING_INSTRUCTION_NODE:
							(cast nd : CharacterData).data = s;
						case Node.ATTRIBUTE_NODE:
							(cast nd : DomAttr).value = s;
						case _:
					}
				} catch (e:DOMException) {
					if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
					return throw Bind.toError(e);
				}
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return undef();
			})
		), 0);
		op(n, "normalize", 0, (t, _) -> {
			node(t).normalize();
			return undef();
		});
		op(n, "cloneNode", 0, (t, a) -> cloning != null ? cloning(node(t), bool(arg(a, 0))) : wrap(node(t).cloneNode(bool(arg(a, 0)))));
		op(n, "isEqualNode", 1, (t, a) -> node(t).isEqualNode(of(a[0], Node, "Node", true)));
		plainOp(n, "isSameNode", 1, (t, a) -> node(t).isSameNode(of(a[0], Node, "Node", true)));
		plainOp(n, "compareDocumentPosition", 1, (t, a) -> int(node(t).compareDocumentPosition(nodeArg(a[0]))));
		plainOp(n, "contains", 1, (t, a) -> node(t).contains(of(a[0], Node, "Node", true)));
		op(n, "lookupPrefix", 1, (t, a) -> node(t).lookupPrefix(strOrNull(a[0])));
		op(n, "lookupNamespaceURI", 1, (t, a) -> node(t).lookupNamespaceURI(prefix(a[0])));
		op(n, "isDefaultNamespace", 1, (t, a) -> node(t).isDefaultNamespace(prefix(a[0])));
		op(n, "insertBefore", 2, (t, a) -> wrapNode(node(t).insertBefore(nodeArg(a[0]), of(a[1], Node, "Node", true))));
		op(n, "appendChild", 1, (t, a) -> wrapNode(node(t).appendChild(nodeArg(a[0]))));
		op(n, "replaceChild", 2, (t, a) -> wrapNode(node(t).replaceChild(nodeArg(a[0]), nodeArg(a[1]))));
		op(n, "removeChild", 1, (t, a) -> wrapNode(node(t).removeChild(nodeArg(a[0]))));

		var d = iface("Document", "Node", 0, (_, nt) -> {
			var doc = new Document();
			var o = new JsDom(protoFor(nt, "Document"), doc);
			if (Dom.docLocation != null) o.setOwn("location", Dom.docLocation, Attr.LOCKED);
			doc.script = o;
			return o;
		});
		for (name in Events.GLOBAL_HANDLERS) Events.handler(d, name, name.substr(2));
		for (name in Events.POINTER_HANDLERS) Events.handler(d, name, name.substr(2));
		iface("HTMLDocument", "Document");
		iface("XMLDocument", "Document");
		inline function doc(t:Dynamic):Document
			return self(t, Document);
		attr(d, "implementation", t -> wrap(doc(t).implementation));
		attr(d, "URL", t -> doc(t).url);
		attr(d, "documentURI", t -> doc(t).url);
		var domains = new haxe.ds.ObjectMap<Document, String>();
		attr(d, "domain", t -> {
			var dc = doc(t);
			var custom = domains.get(dc);
			if (custom != null) return custom;
			var u = helder.core.url.Url.parse(dc.url);
			if (u == null || u.host == null) return "";
			if (u.scheme != "http" && u.scheme != "https" && u.scheme != "ws" && u.scheme != "wss" && u.scheme != "ftp") return "";
			return u.host;
		}, (t, v) -> {
			var dc = doc(t);
			var cur = domains.get(dc);
			if (cur == null) {
				var u = helder.core.url.Url.parse(dc.url);
				if (u == null || u.host == null || (u.scheme != "http" && u.scheme != "https" && u.scheme != "ws" && u.scheme != "wss" && u.scheme != "ftp"))
					throw new DOMException("Failed to set the 'domain' property on 'Document': Assignment is forbidden for opaque origins.", "SecurityError");
				cur = u.host;
			}
			var next = helder.engine.dom.Names.lower(str(v));
			if (next == "") throw new DOMException("Failed to set the 'domain' property on 'Document': '' is not a valid domain.", "SecurityError");
			if (next == cur || (cur.length > next.length && cur.substr(cur.length - next.length - 1) == "." + next))
				domains.set(dc, next);
			else
				throw new DOMException("Failed to set the 'domain' property on 'Document': '" + next + "' is not a suffix of '" + cur + "'.", "SecurityError");
		});
		attr(d, "compatMode", t -> doc(t).compatMode);
		attr(d, "characterSet", t -> doc(t).characterSet);
		attr(d, "charset", t -> doc(t).characterSet);
		attr(d, "inputEncoding", t -> doc(t).characterSet);
		attr(d, "contentType", t -> doc(t).contentType);
		attr(d, "doctype", t -> wrapNode(doc(t).doctype));
		attr(d, "documentElement", t -> wrapNode(doc(t).documentElement));
		op(d, "getElementsByTagName", 1, (t, a) -> wrap(doc(t).getElementsByTagName(str(a[0]))));
		op(d, "getElementsByTagNameNS", 2, (t, a) -> wrap(doc(t).getElementsByTagNameNS(ns(a[0]), str(a[1]))));
		op(d, "getElementsByClassName", 1, (t, a) -> wrap(doc(t).getElementsByClassName(str(a[0]))));
		op(d, "getElementsByName", 1, (t, a) -> wrap(doc(t).getElementsByName(str(a[0]))));
		op(d, "createElement", 1, (t, a) -> {
			var name = str(a[0]);
			var opts:Dynamic = arg(a, 1);
			// (a defined custom element's name or explicit customElementRegistry: handled by CustomElements)
			if (creating != null) {
				var made:Dynamic = creating(doc(t), name, null, opts, false, helder.engine.dom.Namespaces.HTML);
				if (made != null) return made;
			}
			return wrapNode(doc(t).createElement(name));
		});
		op(d, "createElementNS", 2, (t, a) -> {
			var n = ns(a[0]);
			var qname = str(a[1]);
			var opts:Dynamic = arg(a, 2);
			if (creating != null) {
				if (qname.length > 0 && StringTools.fastCodeAt(qname, 0) != "-".code && qname != "xmlns"
					&& isSimpleIdent(qname, 0, qname.length) && n != helder.engine.dom.Namespaces.XMLNS) {
					var made:Dynamic = creating(doc(t), qname, null, opts, true, n);
					if (made != null) return made;
				} else {
					var parts = helder.engine.dom.Names.extract(n, qname, true);
					var made:Dynamic = creating(doc(t), parts[2], parts[1], opts, true, parts[0]);
					if (made != null) return made;
				}
			}
			return wrapNode(doc(t).createElementNS(n, qname));
		});
		plainOp(d, "createDocumentFragment", 0, (t, _) -> wrapNode(doc(t).createDocumentFragment()));
		plainOp(d, "createTextNode", 1, (t, a) -> wrapNode(doc(t).createTextNode(str(a[0]))));
		op(d, "createCDATASection", 1, (t, a) -> wrapNode(doc(t).createCDATASection(str(a[0]))));
		plainOp(d, "createComment", 1, (t, a) -> wrapNode(doc(t).createComment(str(a[0]))));
		op(d, "createProcessingInstruction", 2, (t, a) -> wrapNode(doc(t).createProcessingInstruction(str(a[0]), str(a[1]))));
		op(d, "importNode", 1, (t, a) -> {
			var src = nodeArg(a[0]);
			var opts = arg(a, 1);
			if (importing != null) return importing(doc(t), src, opts);
			var deep = isObject(opts) ? !memberBool(opts, "selfOnly") : bool(opts);
			return wrap(doc(t).importNode(src, deep));
		});
		op(d, "adoptNode", 1, (t, a) -> wrap(doc(t).adoptNode(nodeArg(a[0]))));
		op(d, "createAttribute", 1, (t, a) -> wrap(doc(t).createAttribute(str(a[0]))));
		op(d, "createAttributeNS", 2, (t, a) -> wrap(doc(t).createAttributeNS(ns(a[0]), str(a[1]))));
		op(d, "createRange", 0, (t, _) -> wrap(doc(t).createRange()));
		op(d, "createNodeIterator", 1, (t, a) -> {
			var f = arg(a, 2);
			var it = doc(t).createNodeIterator(nodeArg(a[0]), absent(arg(a, 1)) ? NodeFilter.SHOW_ALL : ulong(a[1]), filter(f));
			it.given = f == null || absent(f) ? null : f;
			return traversal(it, "NodeIterator");
		});
		op(d, "createTreeWalker", 1, (t, a) -> {
			var f = arg(a, 2);
			var w = doc(t).createTreeWalker(nodeArg(a[0]), absent(arg(a, 1)) ? NodeFilter.SHOW_ALL : ulong(a[1]), filter(f));
			w.given = f == null || absent(f) ? null : f;
			return traversal(w, "TreeWalker");
		});
		op(d, "createEvent", 1, (t, a) -> Dom.createEvent(str(a[0])));
		plainOp(d, "getElementById", 1, (t, a) -> wrapNode(doc(t).getElementById(str(a[0]))));
		readAttr(d, "head", t -> wrapNode(doc(t).head));
		readAttr(d, "body", t -> wrapNode(doc(t).body));
		op(d, "elementFromPoint", 2, (t, a) -> {
			var all = doc(t).host?.elementsAt(helder.js.Seed.numeric(a[0]), helder.js.Seed.numeric(a[1])) ?? [];
			return all.length > 0 ? wrap(all[0]) : null;
		});
		op(d, "elementsFromPoint", 2, (t, a) -> array([for (e in doc(t).host?.elementsAt(helder.js.Seed.numeric(a[0]), helder.js.Seed.numeric(a[1])) ?? []) wrap(e)]));
		attr(d, "title", t -> doc(t).title, (t, v) -> doc(t).title = str(v));
		attr(d, "defaultView", t -> wrap(doc(t).defaultView));
		attr(d, "readyState", t -> doc(t).readyState);
		attr(d, "referrer", t -> {
			doc(t);
			return "";
		});
		attr(d, "visibilityState", t -> {
			doc(t);
			return "visible";
		});
		attr(d, "hidden", t -> {
			doc(t);
			return false;
		});
		attr(d, "lastModified", t -> {
			doc(t);
			return "";
		});
		function docCollection(name:String, key:String, pred:Element->Bool) {
			attr(d, name, t -> {
				var dc = doc(t);
				var o:JsObject = wrap(dc);
				var c = o.getOwn(key);
				if (c != null) return c;
				var x = wrap(@:privateAccess new HTMLCollection(dc, false, pred));
				o.setOwn(key, x, Attr.HIDDEN);
				return x;
			});
		}
		// (compared with === by libraries, which take undefined for it where there is none)
		attr(d, "all", t -> {
			var dc = doc(t);
			var o:JsObject = wrap(dc);
			var c:Dynamic = o.getOwn("\x00docAll");
			if (c == null) o.setOwn("\x00docAll", c = new Seed.Undefined(wrap(@:privateAccess new HTMLCollection(dc, false, _ -> true))), Attr.HIDDEN);
			return c;
		});
		docCollection("scripts", "\x00docScripts", e -> e.ns == Element.HTML && e.localName == "script");
		docCollection("images", "\x00docImages", e -> e.ns == Element.HTML && e.localName == "img");
		docCollection("links", "\x00docLinks", e -> e.ns == Element.HTML && (e.localName == "a" || e.localName == "area") && e.hasAttribute("href"));
		docCollection("embeds", "\x00docEmbeds", e -> e.ns == Element.HTML && e.localName == "embed");
		docCollection("plugins", "\x00docEmbeds", e -> e.ns == Element.HTML && e.localName == "embed");
		docCollection("anchors", "\x00docAnchors", e -> e.ns == Element.HTML && e.localName == "a" && e.hasAttribute("name"));
		attr(d, "activeElement", t -> wrap(doc(t).activeElement));
		attr(d, "currentScript", t -> doc(t) == Dom.currentScript?.ownerDocument ? wrap(Dom.currentScript) : null);
		// (a document shown in no window, or in one not focused: false)
		op(d, "hasFocus", 0, (t, _) -> doc(t).defaultView != null || doc(t).host != null);
		function isHtmlDocument(t:Dynamic, dc:Document):Bool {
			if (dc.isHTML || dc.contentType == "text/html") return true;
			// Browsing-context documents (e.g. iframe.contentDocument created via `new Document()`
			// by Iframes) carry an own `location` accessor distinct from
			// `Dom.docLocation`; promote them to HTML documents so `write()`/`open()`/`close()` work.
			if (Std.isOfType(t, JsObject)) {
				var loc = (cast t : JsObject).getOwn("location");
				if (loc != null && loc != Dom.docLocation) {
					dc.isHTML = true;
					dc.contentType = "text/html";
					return true;
				}
			}
			return false;
		}
		function writeTo(t:Dynamic, a:Array<Dynamic>, newline:Bool):Dynamic {
			var dc = doc(t);
			if (!isHtmlDocument(t, dc)) throw new DOMException("Only HTML documents support " + (newline ? "writeln" : "write") + "().", "InvalidStateError");
			var buf = new StringBuf();
			for (v in a) buf.add(str(v));
			if (newline) buf.add("\n");
			var html = buf.toString();
			if (html == "") return undef();
			var cur = Dom.currentScript;
			if (cur != null && cur.ownerDocument == dc && cur.parentNode != null && cur.parentNode.nodeType != Node.DOCUMENT_NODE) {
				cur.insertAdjacentHTML("beforebegin", html);
			} else {
				var writer = writing != null ? writing(dc) : null;
				var target = dc.body ?? dc.documentElement;
				if (writer != null) writer.write(html);
				else if (target != null) {
					target.insertAdjacentHTML("beforeend", html);
				} else {
					var parsed = helder.engine.dom.Dom.parse(html, null, true, dc.scripting);
					dc.mode = parsed.mode;
					while (parsed.firstChild != null) {
						var child = parsed.firstChild;
						if (child.nodeType == Node.DOCUMENT_TYPE_NODE && dc.doctype != null) {
							parsed.removeChild(child);
							continue;
						}
						dc.appendChild(dc.adoptNode(child));
					}
				}
			}
			return undef();
		}
		op(d, "write", 0, (t, a) -> writeTo(t, a, false));
		op(d, "writeln", 0, (t, a) -> writeTo(t, a, true));
		op(d, "open", 0, (t, _) -> {
			if (!isHtmlDocument(t, doc(t))) throw new DOMException("Only HTML documents support open().", "InvalidStateError");
			if (writing != null) writing(doc(t));
			return t;
		});
		op(d, "close", 0, (t, _) -> {
			if (!isHtmlDocument(t, doc(t))) throw new DOMException("Only HTML documents support close().", "InvalidStateError");
			if (written != null) written(doc(t));
			return undef();
		});
		parentNode(d);

		var dt = iface("DocumentType", "Node");
		attr(dt, "name", t -> self(t, DocumentType).name);
		attr(dt, "publicId", t -> self(t, DocumentType).publicId);
		attr(dt, "systemId", t -> self(t, DocumentType).systemId);
		childNode(dt);

		var f = iface("DocumentFragment", "Node", 0, (_, nt) -> {
			var frag = Dom.here().createDocumentFragment();
			var o = new JsDom(protoFor(nt, "DocumentFragment"), frag);
			frag.script = o;
			return o;
		});
		op(f, "getElementById", 1, (t, a) -> wrap(self(t, DocumentFragment).getElementById(str(a[0]))));
		parentNode(f);

		var e = iface("Element", "Node");
		var gNsUri = readAttr(e, "namespaceURI", t -> element(t).namespaceURI);
		readAttr(e, "prefix", t -> element(t).prefix);
		var gLocalName = readAttr(e, "localName", t -> element(t).localName);
		readAttr(e, "tagName", t -> element(t).tagName);
		var gId = fastAttr(e, "id", t -> element(t).id, (t, v) -> element(t).id = str(v));
		var gClassName = fastAttr(e, "className", t -> element(t).className, (t, v) -> element(t).className = str(v));
		#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
		tagDom(gNsUri, SlotsJit.DOM_EL_STR, Struct.fieldOffset((null : Element), "namespaceURI"));
		tagDom(gLocalName, SlotsJit.DOM_EL_STR, Struct.fieldOffset((null : Element), "localName"));
		tagDom(gId, SlotsJit.DOM_EL_CACHED_STR, Struct.fieldOffset((null : Element), "_cachedId"));
		tagDom(gClassName, SlotsJit.DOM_EL_CACHED_STR, Struct.fieldOffset((null : Element), "_cachedClass"));
		#end
		e.setOwn("classList", new Accessor(
			Builtins.native("get classList", 0, (t, _, _) -> {
				if (Std.isOfType(t, JsDom)) {
					var o:JsDom = cast t;
					if (Std.isOfType(o.target, Element)) {
						var cached = o.getOwn(CLASS_LIST_KEY);
						if (cached != null) return cached;
						var list = (cast o.target : Element).classList;
						var w:Dynamic = list.script;
						if (w == null) {
							w = new JsDom(tokenListProto ?? proto("DOMTokenList"), list, true);
							list.script = w;
						}
						o.setOwn(CLASS_LIST_KEY, w, Attr.HIDDEN);
						return w;
					}
				}
				return error("TypeError", "Illegal invocation");
			}),
			Builtins.native("set classList", 1, (t, a, _) -> {
				try {
					element(t).classList.value = str(arg(a, 0));
				} catch (e:DOMException) {
					if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
					return throw Bind.toError(e);
				}
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return undef();
			})
		), 0);
		fastAttr(e, "slot", t -> element(t).slot, (t, v) -> element(t).slot = str(v));
		plainOp(e, "hasAttributes", 0, (t, _) -> element(t).hasAttributes());
		readAttr(e, "attributes", t -> wrap(element(t).attributes));
		plainOp(e, "getAttributeNames", 0, (t, _) -> array(cast element(t).getAttributeNames()));
		plainOp(e, "getAttribute", 1, (t, a) -> element(t).getAttribute(str(a[0])));
		plainOp(e, "getAttributeNS", 2, (t, a) -> element(t).getAttributeNS(ns(a[0]), str(a[1])));
		op(e, "setAttribute", 2, (t, a) -> {
			var el = element(t), k = str(a[0]), v = str(a[1]);
			el.setAttribute(k, v);
			if (k.length > 2 && (StringTools.fastCodeAt(k, 0) | 32) == "o".code && (StringTools.fastCodeAt(k, 1) | 32) == "n".code)
				Events.attrChanged(el, helder.engine.dom.Names.lower(k), v);
			return undef();
		});
		op(e, "setAttributeNS", 3, (t, a) -> {
			element(t).setAttributeNS(ns(a[0]), str(a[1]), str(a[2]));
			return undef();
		});
		op(e, "removeAttribute", 1, (t, a) -> {
			var el = element(t), k = str(a[0]);
			el.removeAttribute(k);
			if (k.length > 2 && (StringTools.fastCodeAt(k, 0) | 32) == "o".code && (StringTools.fastCodeAt(k, 1) | 32) == "n".code)
				Events.attrChanged(el, helder.engine.dom.Names.lower(k), null);
			return undef();
		});
		op(e, "removeAttributeNS", 2, (t, a) -> {
			element(t).removeAttributeNS(ns(a[0]), str(a[1]));
			return undef();
		});
		op(e, "toggleAttribute", 1, (t, a) -> element(t).toggleAttribute(str(a[0]), absent(arg(a, 1)) ? null : bool(a[1])));
		plainOp(e, "hasAttribute", 1, (t, a) -> element(t).hasAttribute(str(a[0])));
		plainOp(e, "hasAttributeNS", 2, (t, a) -> element(t).hasAttributeNS(ns(a[0]), str(a[1])));
		op(e, "getAttributeNode", 1, (t, a) -> wrap(element(t).getAttributeNode(str(a[0]))));
		op(e, "getAttributeNodeNS", 2, (t, a) -> wrap(element(t).getAttributeNodeNS(ns(a[0]), str(a[1]))));
		op(e, "setAttributeNode", 1, (t, a) -> wrap(element(t).setAttributeNode(of(a[0], DomAttr, "Attr"))));
		op(e, "setAttributeNodeNS", 1, (t, a) -> wrap(element(t).setAttributeNodeNS(of(a[0], DomAttr, "Attr"))));
		op(e, "removeAttributeNode", 1, (t, a) -> wrap(element(t).removeAttributeNode(of(a[0], DomAttr, "Attr"))));
		op(e, "closest", 1, (t, a) -> wrapNode(closestMatch(element(t), str(a[0]))));
		op(e, "matches", 1, (t, a) -> matchesSelector(element(t), str(a[0])));
		op(e, "webkitMatchesSelector", 1, (t, a) -> matchesSelector(element(t), str(a[0])));
		op(e, "getElementsByTagName", 1, (t, a) -> wrap(element(t).getElementsByTagName(str(a[0]))));
		op(e, "getElementsByTagNameNS", 2, (t, a) -> wrap(element(t).getElementsByTagNameNS(ns(a[0]), str(a[1]))));
		op(e, "getElementsByClassName", 1, (t, a) -> wrap(element(t).getElementsByClassName(str(a[0]))));
		op(e, "insertAdjacentElement", 2, (t, a) -> wrap(element(t).insertAdjacentElement(str(a[0]), of(a[1], Element, "Element"))));
		op(e, "insertAdjacentText", 2, (t, a) -> {
			element(t).insertAdjacentText(str(a[0]), str(a[1]));
			return undef();
		});
		attr(e, "innerHTML", t -> element(t).innerHTML, (t, v) -> {
			suppressScripts++;
			try element(t).innerHTML = v == null ? "" : str(v) catch (err:Dynamic) {
				suppressScripts--;
				throw err;
			}
			suppressScripts--;
		});
		attr(e, "outerHTML", t -> element(t).outerHTML, (t, v) -> {
			suppressScripts++;
			try element(t).outerHTML = v == null ? "" : str(v) catch (err:Dynamic) {
				suppressScripts--;
				throw err;
			}
			suppressScripts--;
		});
		for (p in ARIA_STRINGS) {
			final attrName = p == "role" ? "role" : "aria-" + p.substr(4).toLowerCase();
			attr(e, p, t -> element(t).getAttribute(attrName), (t, v) -> {
				if (v == null || absent(v)) element(t).removeAttribute(attrName) else element(t).setAttribute(attrName, str(v));
			});
		}
		ElementReflection.setup();
		ElementReflection.single(e, "ariaActiveDescendantElement", "aria-activedescendant");
		for (pair in ARIA_ELEMENT_LISTS) ElementReflection.list(e, pair[0], pair[1]);
		parentNode(e);
		childNode(e);
		siblings(e);

		var h = iface("HTMLElement", "Element", 0, (a, nt) -> constructing == null ? error("TypeError", "Illegal constructor") : constructing(nt, "HTMLElement"));
		reflect(h, "title");
		reflect(h, "lang");
		reflect(h, "dir");
		attr(h, "hidden", t -> element(t).hasAttribute("hidden"), (t, v) -> {
			if (bool(v)) element(t).setAttribute("hidden", "") else element(t).removeAttribute("hidden");
		});
		op(h, "click", 0, (t, _) -> {
			Dom.click(element(t));
			return undef();
		});

		Editing.setup();
		attr(h, "popover", t -> {
			var v = helder.engine.dom.TopLayer.popoverState(element(t));
			return v;
		}, (t, v) -> {
			if (v == null) element(t).removeAttribute("popover") else element(t).setAttribute("popover", str(v));
		});
		op(h, "showPopover", 0, (t, _) -> {
			element(t).showPopover();
			return undef();
		});
		op(h, "hidePopover", 0, (t, _) -> {
			element(t).hidePopover();
			return undef();
		});
		op(h, "togglePopover", 0, (t, a) -> {
			var f = arg(a, 0);
			var force:Null<Bool> = absent(f) ? null : isObject(f) ? (absent(member(f, "force")) ? null : bool(member(f, "force"))) : bool(f);
			return element(t).togglePopover(force);
		});
		attr(h, "inert", t -> element(t).hasAttribute("inert"), (t, v) -> {
			if (bool(v)) element(t).setAttribute("inert", "") else element(t).removeAttribute("inert");
		});
		for (name in Events.GLOBAL_HANDLERS) Events.handler(h, name, name.substr(2));
		for (name in Events.POINTER_HANDLERS) Events.handler(h, name, name.substr(2));
		for (name in Dom.HTML_INTERFACES) {
			final ifaceName = name;
			iface(ifaceName, "HTMLElement", 0, (a, nt) -> constructing == null ? error("TypeError", "Illegal constructor") : constructing(nt, ifaceName));
		}
		for (ifaceName in ["HTMLBodyElement", "HTMLFrameSetElement"]) {
			var p = proto(ifaceName);
			for (name in Events.WINDOW_FORWARDED) Events.forwardHandler(p, name, name.substr(2));
		}
		attr(proto("HTMLTemplateElement"), "content", t -> wrap(self(t, helder.engine.dom.HTMLTemplateElement).content));
		var dialog = proto("HTMLDialogElement");
		inline function dlg(t:Dynamic):helder.engine.dom.HTMLDialogElement
			return self(t, helder.engine.dom.HTMLDialogElement);
		attr(dialog, "open", t -> dlg(t).open, (t, v) -> dlg(t).open = bool(v));
		attr(dialog, "returnValue", t -> dlg(t).returnValue, (t, v) -> dlg(t).returnValue = str(v));
		op(dialog, "show", 0, (t, _) -> {
			dlg(t).show();
			return undef();
		});
		op(dialog, "showModal", 0, (t, _) -> {
			dlg(t).showModal();
			return undef();
		});
		op(dialog, "close", 0, (t, a) -> {
			dlg(t).close(absent(arg(a, 0)) ? null : str(a[0]));
			return undef();
		});
		op(dialog, "requestClose", 0, (t, a) -> {
			dlg(t).requestClose(absent(arg(a, 0)) ? null : str(a[0]));
			return undef();
		});
		var baseEl = proto("HTMLBaseElement");
		attr(baseEl, "href", t -> {
			var el = element(t);
			if (!el.hasAttribute("href")) return "";
			var raw = el.getAttribute("href");
			var d = el.ownerDocument;
			var u = Url.parse(raw, Url.parse(d != null ? d.url : "about:blank"));
			return u == null ? raw : u.href();
		}, (t, v) -> element(t).setAttribute("href", helder.js.Urls.usv(v)));
		// (an SVG a's may be XLink's: Svgs gives it these members)
		function linkUrl(el:Element):Null<Url> {
			var href = el.getAttribute("href") ?? el.getAttributeNS("http://www.w3.org/1999/xlink", "href");
			if (href == null) return null;
			var d = el.ownerDocument;
			return Url.parse(href, Url.parse(d != null ? Locations.base(d) : "about:blank"), d != null ? d.characterSet : null);
		}
		function stripOpaqueSpaces(x:Url) {
			if (x.opaque == null || x.fragment != null || x.query != null) return;
			var s = x.opaque;
			while (StringTools.endsWith(s, " ")) s = s.substr(0, s.length - 1);
			x.opaque = s;
		}
		function setLink(el:Element, fn:Url->Void) {
			var u = linkUrl(el);
			if (u == null) return;
			fn(u);
			if (el.hasAttribute("href")) el.setAttribute("href", u.href()) else el.setAttributeNS("http://www.w3.org/1999/xlink", "xlink:href", u.href());
		}
		for (name in ["HTMLAnchorElement", "HTMLAreaElement"]) {
			var lp = proto(name);
			function hrefOf(t:Dynamic):String {
				var el = element(t);
				if (!el.hasAttribute("href")) return "";
				var u = linkUrl(el);
				return u == null ? el.getAttribute("href") : u.href();
			}
			attr(lp, "href", hrefOf, (t, v) -> element(t).setAttribute("href", helder.js.Urls.usv(v)));
			op(lp, "toString", 0, (t, _) -> hrefOf(t));
			attr(lp, "origin", t -> {
				var u = linkUrl(element(t));
				return u == null ? "" : u.origin();
			});
			attr(lp, "protocol", t -> {
				var u = linkUrl(element(t));
				return u == null ? ":" : u.scheme + ":";
			}, (t, v) -> setLink(element(t), u -> u.set(helder.js.Urls.usv(v) + ":", SchemeStart)));
			attr(lp, "username", t -> {
				var u = linkUrl(element(t));
				return u == null ? "" : u.username;
			}, (t, v) -> setLink(element(t), u -> if (!u.cannotHaveCredentials()) u.setUsername(helder.js.Urls.usv(v))));
			attr(lp, "password", t -> {
				var u = linkUrl(element(t));
				return u == null ? "" : u.password;
			}, (t, v) -> setLink(element(t), u -> if (!u.cannotHaveCredentials()) u.setPassword(helder.js.Urls.usv(v))));
			attr(lp, "host", t -> {
				var u = linkUrl(element(t));
				return u == null || u.host == null ? "" : u.host + (u.port != null ? ":" + u.port : "");
			}, (t, v) -> setLink(element(t), u -> if (u.opaque == null) u.set(helder.js.Urls.usv(v), Host)));
			attr(lp, "hostname", t -> {
				var u = linkUrl(element(t));
				return u == null || u.host == null ? "" : u.host;
			}, (t, v) -> setLink(element(t), u -> if (u.opaque == null) u.set(helder.js.Urls.usv(v), Hostname)));
			attr(lp, "port", t -> {
				var u = linkUrl(element(t));
				return u == null || u.port == null ? "" : Std.string(u.port);
			}, (t, v) -> setLink(element(t), u -> if (!u.cannotHaveCredentials()) {
				var s = helder.js.Urls.usv(v);
				if (s == "") u.port = null else u.set(s, Port);
			}));
			attr(lp, "pathname", t -> {
				var u = linkUrl(element(t));
				return u == null ? "" : u.pathname();
			}, (t, v) -> setLink(element(t), u -> if (u.opaque == null) {
				u.path = [];
				u.set(helder.js.Urls.usv(v), PathStart);
			}));
			attr(lp, "search", t -> {
				var u = linkUrl(element(t));
				return u == null || u.query == null || u.query == "" ? "" : "?" + u.query;
			}, (t, v) -> setLink(element(t), u -> {
				var s = helder.js.Urls.usv(v);
				if (s == "") {
					u.query = null;
					stripOpaqueSpaces(u);
					return;
				}
				u.query = "";
				u.set(StringTools.startsWith(s, "?") ? s.substr(1) : s, Query);
			}));
			attr(lp, "hash", t -> {
				var u = linkUrl(element(t));
				return u == null || u.fragment == null || u.fragment == "" ? "" : "#" + u.fragment;
			}, (t, v) -> setLink(element(t), u -> {
				var s = helder.js.Urls.usv(v);
				if (s == "") {
					u.fragment = null;
					stripOpaqueSpaces(u);
					return;
				}
				u.fragment = "";
				u.set(StringTools.startsWith(s, "#") ? s.substr(1) : s, Fragment);
			}));
		}
		iface("HTMLAudioElement", "HTMLMediaElement", 0, (a, nt) -> constructing == null ? error("TypeError", "Illegal constructor") : constructing(nt, "HTMLAudioElement"));
		iface("HTMLVideoElement", "HTMLMediaElement", 0, (a, nt) -> constructing == null ? error("TypeError", "Illegal constructor") : constructing(nt, "HTMLVideoElement"));
		Reflections.define(Reflections.PLAIN);
		var img = proto("HTMLImageElement");
		for (k => side in ["width", "height"]) attr(img, k == 0 ? "naturalWidth" : "naturalHeight", t -> {
			var el = element(t), l = ImageLoad.of(el);
			if (l != null) return int(Math.round(k == 0 ? l.width : l.height));
			var size = Frames.headless == null ? null : Frames.headless.picture(el);
			if (size != null) return int(Math.round(size[k]));
			var v = Std.parseInt(el.getAttribute(side) ?? "");
			return int(v != null && v > 0 ? v : 0);
		});
		attr(img, "complete", t -> {
			var l = ImageLoad.of(element(t));
			return l == null || l.done;
		});
		promiseOp(img, "decode", 0, (t, _) -> {
			var p = new helder.js.Promises.JsPromise(Promises.PromiseProto);
			// (its load starts once the script has run)
			Promises.enqueue(() -> {
				var l = ImageLoad.of(element(t));
				function end()
					if (l == null || l.bytes != null) Promises.resolve(p, undef()) else Promises.reject(p, toError(new DOMException("The source image cannot be decoded.", "EncodingError")));
				if (l == null || l.done) end() else l.waiting.push(end);
			});
			return p;
		});
		var origImgCtor = img.getOwn("constructor");
		@:privateAccess Builtins.constructor("Image", 0, img, (_, a, nt) -> {
			if (same(nt, undef())) return error("TypeError", "Failed to construct 'Image': Please use the 'new' operator.");
			var d = Dom.here();
			if (d == null) return error("TypeError", "No active document");
			var el = d.createElement("img");
			if (!absent(arg(a, 0))) el.setAttribute("width", Std.string(ulong(a[0])));
			if (!absent(arg(a, 1))) el.setAttribute("height", Std.string(ulong(a[1])));
			return wrap(el);
		});
		if (origImgCtor != null) img.setOwn("constructor", origImgCtor, Attr.HIDDEN);
		var scriptEl = proto("HTMLScriptElement");
		attr(scriptEl, "text", t -> element(t).textContent ?? "", (t, v) -> element(t).textContent = v == null ? "" : str(v));
		attr(scriptEl, "async", t -> element(t).forceAsync || element(t).hasAttribute("async"), (t, v) -> {
			var el = element(t);
			el.forceAsync = false;
			if (bool(v)) el.setAttribute("async", "") else el.removeAttribute("async");
		});
		var scriptCtor:JsObject = Builtins.globals.get("HTMLScriptElement");
		if (scriptCtor != null) op(scriptCtor, "supports", 1, (_, a) -> {
			var t = str(arg(a, 0));
			return t == "classic" || t == "module" || t == "importmap";
		});
		Media.setup();
		function tokenListAttr(p:JsObject, prop:String, attrName:String) {
			var slot = "\x00" + prop;
			function listOf(t:Dynamic):Dynamic {
				var el = element(t);
				var o:JsObject = wrap(el);
				var existing = o.getOwn(slot);
				if (existing != null) return existing;
				var x = wrap(@:privateAccess new DOMTokenList(el, attrName));
				o.setOwn(slot, x, Attr.HIDDEN);
				return x;
			}
			attr(p, prop, listOf, (t, v) -> {
				var tl:DOMTokenList = self(listOf(t), DOMTokenList);
				tl.value = str(v);
			});
		}
		tokenListAttr(proto("HTMLAnchorElement"), "relList", "rel");
		tokenListAttr(proto("HTMLAreaElement"), "relList", "rel");
		tokenListAttr(proto("HTMLLinkElement"), "relList", "rel");
		tokenListAttr(proto("HTMLLinkElement"), "sizes", "sizes");
		tokenListAttr(proto("HTMLIFrameElement"), "sandbox", "sandbox");
		focusing(h);
		var svg = iface("SVGElement", "Element");
		focusing(svg);
		for (name in Events.GLOBAL_HANDLERS) Events.handler(svg, name, name.substr(2));
		for (name in Events.POINTER_HANDLERS) Events.handler(svg, name, name.substr(2));
		iface("SVGGraphicsElement", "SVGElement");
		iface("SVGSVGElement", "SVGGraphicsElement");
		var svga = iface("SVGAElement", "SVGGraphicsElement");
		tokenListAttr(svga, "relList", "rel");
		var math = iface("MathMLElement", "Element");
		focusing(math);
		for (name in Events.GLOBAL_HANDLERS) Events.handler(math, name, name.substr(2));
		for (name in Events.POINTER_HANDLERS) Events.handler(math, name, name.substr(2));

		var cd = iface("CharacterData", "Node");
		inline function chars(t:Dynamic):CharacterData
			return self(t, CharacterData);
		fastAttr(cd, "data", t -> chars(t).data, (t, v) -> chars(t).data = v == null ? "" : str(v));
		readAttr(cd, "length", t -> int(chars(t).length));
		op(cd, "substringData", 2, (t, a) -> chars(t).substringData(ulong(a[0]), ulong(a[1])));
		op(cd, "appendData", 1, (t, a) -> {
			chars(t).appendData(str(a[0]));
			return undef();
		});
		op(cd, "insertData", 2, (t, a) -> {
			chars(t).insertData(ulong(a[0]), str(a[1]));
			return undef();
		});
		op(cd, "deleteData", 2, (t, a) -> {
			chars(t).deleteData(ulong(a[0]), ulong(a[1]));
			return undef();
		});
		op(cd, "replaceData", 3, (t, a) -> {
			chars(t).replaceData(ulong(a[0]), ulong(a[1]), str(a[2]));
			return undef();
		});
		childNode(cd);
		siblings(cd);

		var text = iface("Text", "CharacterData", 0, (a, nt) -> {
			var x = Dom.here().createTextNode(absent(arg(a, 0)) ? "" : str(a[0]));
			var o = new JsDom(protoFor(nt, "Text"), x);
			x.script = o;
			return o;
		});
		op(text, "splitText", 1, (t, a) -> wrap(self(t, Text).splitText(ulong(a[0]))));
		attr(text, "wholeText", t -> self(t, Text).wholeText);
		iface("CDATASection", "Text");
		var pip = iface("ProcessingInstruction", "CharacterData");
		attr(pip, "target", t -> self(t, ProcessingInstruction).target);
		iface("Comment", "CharacterData", 0, (a, nt) -> {
			var x = Dom.here().createComment(absent(arg(a, 0)) ? "" : str(a[0]));
			var o = new JsDom(protoFor(nt, "Comment"), x);
			x.script = o;
			return o;
		});

		var at = iface("Attr", "Node");
		inline function att(t:Dynamic):DomAttr
			return self(t, DomAttr);
		attr(at, "namespaceURI", t -> att(t).namespaceURI);
		attr(at, "prefix", t -> att(t).prefix);
		attr(at, "localName", t -> att(t).localName);
		attr(at, "name", t -> att(t).name);
		attr(at, "value", t -> att(t).value, (t, v) -> att(t).value = str(v));
		attr(at, "ownerElement", t -> wrap(att(t).ownerElement));
		attr(at, "specified", t -> true);

		var nl = iface("NodeList", null);
		readAttr(nl, "length", t -> int(self(t, NodeList).length));
		plainOp(nl, "item", 1, (t, a) -> wrap(self(t, NodeList).item(ulong(a[0]))));
		iterable(nl);

		var hc = iface("HTMLCollection", null);
		readAttr(hc, "length", t -> int(self(t, HTMLCollection).length));
		plainOp(hc, "item", 1, (t, a) -> wrap(self(t, HTMLCollection).item(ulong(a[0]))));
		plainOp(hc, "namedItem", 1, (t, a) -> wrap(self(t, HTMLCollection).namedItem(str(a[0]))));
		hc.setOwn(Symbols.iterator, getNamed(Builtins.ArrayProto, "values"), Attr.HIDDEN);

		var nm = iface("NamedNodeMap", null);
		inline function map(t:Dynamic):NamedNodeMap
			return self(t, NamedNodeMap);
		attr(nm, "length", t -> int(map(t).length));
		op(nm, "item", 1, (t, a) -> wrap(map(t).item(ulong(a[0]))));
		op(nm, "getNamedItem", 1, (t, a) -> wrap(map(t).getNamedItem(str(a[0]))));
		op(nm, "getNamedItemNS", 2, (t, a) -> wrap(map(t).getNamedItemNS(ns(a[0]), str(a[1]))));
		op(nm, "setNamedItem", 1, (t, a) -> wrap(map(t).setNamedItem(of(a[0], DomAttr, "Attr"))));
		op(nm, "setNamedItemNS", 1, (t, a) -> wrap(map(t).setNamedItemNS(of(a[0], DomAttr, "Attr"))));
		op(nm, "removeNamedItem", 1, (t, a) -> wrap(map(t).removeNamedItem(str(a[0]))));
		op(nm, "removeNamedItemNS", 2, (t, a) -> wrap(map(t).removeNamedItemNS(ns(a[0]), str(a[1]))));
		nm.setOwn(Symbols.iterator, getNamed(Builtins.ArrayProto, "values"), Attr.HIDDEN);

		var tl = iface("DOMTokenList", null);
		tokenListProto = tl;
		inline function tokens(t:Dynamic):DOMTokenList
			return self(t, DOMTokenList);
		attr(tl, "length", t -> int(tokens(t).length));
		op(tl, "item", 1, (t, a) -> tokens(t).item(ulong(a[0])));
		tl.setOwn("contains", Builtins.native("contains", 1, (t, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'contains' on 'DOMTokenList': 1 argument required, but only 0 present.");
			var list = tokens(t);
			var tok = str(a[0]);
			if (list.name == "class") {
				var raw = CssReads.className(list.element);
				if (raw == null || raw == "") return false;
				return CssReads.hasClass(list.element, raw, tok);
			}
			var raw = list.element.valueByNamespace(null, list.name);
			if (raw == null || raw == "") return false;
			if (list.read != null && raw == list.read) {
				var set = list.set;
				for (i in 0...set.length)
					if (set[i] == tok) return true;
				return false;
			}
			return containsRawToken(raw, tok);
		}), 0);
		tl.setOwn("add", Builtins.native("add", 0, (t, a, _) -> {
			try {
				var list = tokens(t);
				var n = a.length;
				if (n == 0) {
					var set = list.tokens();
					var raw = list.name == "class" ? CssReads.className(list.element) : list.element.valueByNamespace(null, list.name);
					if (raw != null || set.length > 0) {
						var joined = joinTokens(set);
						list.read = joined;
						list.element.setAttrValue(list.name, joined);
					}
				} else if (n == 1) {
					var tok = str(a[0]);
					validateToken(tok);
					var set = list.tokens();
					if (set.indexOf(tok) < 0) set.push(tok);
					var joined = joinTokens(set);
					list.read = joined;
					list.element.setAttrValue(list.name, joined);
				} else {
					var parsed = new Array<String>();
					for (i in 0...n) {
						var tok = str(a[i]);
						validateToken(tok);
						parsed.push(tok);
					}
					var set = list.tokens();
					for (tok in parsed)
						if (set.indexOf(tok) < 0) set.push(tok);
					var joined = joinTokens(set);
					list.read = joined;
					list.element.setAttrValue(list.name, joined);
				}
			} catch (e:DOMException) {
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return throw Bind.toError(e);
			}
			if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
			return undef();
		}), 0);
		tl.setOwn("remove", Builtins.native("remove", 0, (t, a, _) -> {
			try {
				var list = tokens(t);
				var n = a.length;
				if (n == 0) {
					var set = list.tokens();
					var raw = list.name == "class" ? CssReads.className(list.element) : list.element.valueByNamespace(null, list.name);
					if (raw != null || set.length > 0) {
						var joined = joinTokens(set);
						list.read = joined;
						list.element.setAttrValue(list.name, joined);
					}
				} else if (n == 1) {
					var tok = str(a[0]);
					validateToken(tok);
					var set = list.tokens();
					var idx = set.indexOf(tok);
					if (idx >= 0) set.splice(idx, 1);
					var raw = list.name == "class" ? CssReads.className(list.element) : list.element.valueByNamespace(null, list.name);
					if (raw != null || set.length > 0) {
						var joined = joinTokens(set);
						list.read = joined;
						list.element.setAttrValue(list.name, joined);
					}
				} else {
					var parsed = new Array<String>();
					for (i in 0...n) {
						var tok = str(a[i]);
						validateToken(tok);
						parsed.push(tok);
					}
					var set = list.tokens();
					for (tok in parsed) {
						var idx = set.indexOf(tok);
						if (idx >= 0) set.splice(idx, 1);
					}
					var raw = list.name == "class" ? CssReads.className(list.element) : list.element.valueByNamespace(null, list.name);
					if (raw != null || set.length > 0) {
						var joined = joinTokens(set);
						list.read = joined;
						list.element.setAttrValue(list.name, joined);
					}
				}
			} catch (e:DOMException) {
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return throw Bind.toError(e);
			}
			if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
			return undef();
		}), 0);
		tl.setOwn("toggle", Builtins.native("toggle", 1, (t, a, _) -> {
			if (a.length < 1) return error("TypeError", "Failed to execute 'toggle' on 'DOMTokenList': 1 argument required, but only 0 present.");
			var res = false;
			try {
				var list = tokens(t);
				var tok = str(a[0]);
				validateToken(tok);
				var hasForce = !absent(arg(a, 1));
				var forceVal = hasForce ? bool(a[1]) : false;
				var set = list.tokens();
				var idx = set.indexOf(tok);
				if (idx >= 0) {
					if (!hasForce || !forceVal) {
						set.splice(idx, 1);
						var joined = joinTokens(set);
						list.read = joined;
						list.element.setAttrValue(list.name, joined);
						res = false;
					} else {
						res = true;
					}
				} else {
					if (!hasForce || forceVal) {
						set.push(tok);
						var joined = joinTokens(set);
						list.read = joined;
						list.element.setAttrValue(list.name, joined);
						res = true;
					} else {
						res = false;
					}
				}
			} catch (e:DOMException) {
				if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
				return throw Bind.toError(e);
			}
			if (Bind.hasReactions && Bind.reactions != null) Bind.reactions();
			return res;
		}), 0);
		op(tl, "replace", 2, (t, a) -> tokens(t).replace(str(a[0]), str(a[1])));
		op(tl, "supports", 1, (t, a) -> tokens(t).supports(str(a[0])));
		attr(tl, "value", t -> tokens(t).value, (t, v) -> tokens(t).value = str(v));
		op(tl, "toString", 0, (t, _) -> tokens(t).value);
		iterable(tl);

		var nf = iface("NodeFilter", null);
		var filters = ["FILTER_ACCEPT", "FILTER_REJECT", "FILTER_SKIP"];
		for (i in 0...filters.length) constant(nf, filters[i], i + 1);
		var shows = ["SHOW_ELEMENT", "SHOW_ATTRIBUTE", "SHOW_TEXT", "SHOW_CDATA_SECTION", "SHOW_ENTITY_REFERENCE", "SHOW_ENTITY", "SHOW_PROCESSING_INSTRUCTION",
			"SHOW_COMMENT", "SHOW_DOCUMENT", "SHOW_DOCUMENT_TYPE", "SHOW_DOCUMENT_FRAGMENT", "SHOW_NOTATION"];
		for (i in 0...shows.length) constant(nf, shows[i], 1 << i);
		nf.setOwn("SHOW_ALL", 4294967295.0, Attr.READONLY | Attr.LOCKED);
		(nf.getOwn("constructor") : JsObject).setOwn("SHOW_ALL", 4294967295.0, Attr.READONLY | Attr.LOCKED);

		inline function u32(v:Int):Float
			return v < 0 ? v + 4294967296.0 : (v : Float);

		var ni = iface("NodeIterator", null);
		inline function iter(t:Dynamic):NodeIterator
			return self(t, NodeIterator);
		attr(ni, "root", t -> wrap(iter(t).root));
		attr(ni, "referenceNode", t -> wrap(iter(t).referenceNode));
		attr(ni, "pointerBeforeReferenceNode", t -> iter(t).pointerBeforeReferenceNode);
		attr(ni, "whatToShow", t -> u32(iter(t).whatToShow));
		attr(ni, "filter", t -> iter(t).given);
		op(ni, "nextNode", 0, (t, _) -> wrap(iter(t).nextNode()));
		op(ni, "previousNode", 0, (t, _) -> wrap(iter(t).previousNode()));
		op(ni, "detach", 0, (t, _) -> undef());

		var tw = iface("TreeWalker", null);
		inline function walker(t:Dynamic):TreeWalker
			return self(t, TreeWalker);
		attr(tw, "root", t -> wrap(walker(t).root));
		attr(tw, "whatToShow", t -> u32(walker(t).whatToShow));
		attr(tw, "filter", t -> walker(t).given);
		attr(tw, "currentNode", t -> wrap(walker(t).currentNode), (t, v) -> walker(t).currentNode = nodeArg(v));
		for (name in "parentNode firstChild lastChild previousSibling nextSibling previousNode nextNode".split(" ")) op(tw, name, 0, (t, _) -> {
			var w = walker(t);
			return wrap(switch name {
				case "parentNode": w.parentNode();
				case "firstChild": w.firstChild();
				case "lastChild": w.lastChild();
				case "previousSibling": w.previousSibling();
				case "nextSibling": w.nextSibling();
				case "previousNode": w.previousNode();
				case _: w.nextNode();
			});
		});

		inline function pi(t:Dynamic):ProcessingInstruction
			return self(t, ProcessingInstruction);
		op(pip, "hasAttributes", 0, (t, _) -> pi(t).hasAttributes());
		op(pip, "getAttributeNames", 0, (t, _) -> array(cast pi(t).getAttributeNames()));
		op(pip, "getAttribute", 1, (t, a) -> pi(t).getAttribute(str(a[0])));
		op(pip, "hasAttribute", 1, (t, a) -> pi(t).hasAttribute(str(a[0])));
		op(pip, "setAttribute", 2, (t, a) -> {
			pi(t).setAttribute(str(a[0]), str(a[1]));
			return undef();
		});
		op(pip, "removeAttribute", 1, (t, a) -> {
			pi(t).removeAttribute(str(a[0]));
			return undef();
		});
		op(pip, "toggleAttribute", 1, (t, a) -> pi(t).toggleAttribute(str(a[0]), absent(arg(a, 1)) ? null : bool(a[1])));

		var impl = iface("DOMImplementation", null);
		inline function imp(t:Dynamic):DOMImplementation
			return self(t, DOMImplementation);
		op(impl, "createDocumentType", 3, (t, a) -> wrap(imp(t).createDocumentType(str(a[0]), str(a[1]), str(a[2]))));
		op(impl, "createDocument", 2, (t, a) -> wrap(imp(t).createDocument(ns(a[0]), a[1] == null ? "" : str(a[1]), of(arg(a, 2), DocumentType, "DocumentType", true))));
		op(impl, "createHTMLDocument", 0, (t, a) -> wrap(imp(t).createHTMLDocument(absent(arg(a, 0)) ? null : str(a[0]))));
		op(impl, "hasFeature", 0, (t, _) -> true);
	}

	public static final ARIA_STRINGS = ("role ariaAtomic ariaAutoComplete ariaBrailleLabel ariaBrailleRoleDescription ariaBusy"
		+ " ariaChecked ariaColCount ariaColIndex ariaColIndexText ariaColSpan ariaCurrent ariaDescription ariaDisabled ariaExpanded"
		+ " ariaHasPopup ariaHidden ariaInvalid ariaKeyShortcuts ariaLabel ariaLevel ariaLive ariaModal ariaMultiLine"
		+ " ariaMultiSelectable ariaOrientation ariaPlaceholder ariaPosInSet ariaPressed ariaReadOnly ariaRelevant ariaRequired"
		+ " ariaRoleDescription ariaRowCount ariaRowIndex ariaRowIndexText ariaRowSpan ariaSelected ariaSetSize ariaSort ariaValueMax"
		+ " ariaValueMin ariaValueNow ariaValueText").split(" ");

	public static final ARIA_ELEMENT_LISTS = [
		["ariaControlsElements", "aria-controls"],
		["ariaDescribedByElements", "aria-describedby"],
		["ariaDetailsElements", "aria-details"],
		["ariaErrorMessageElements", "aria-errormessage"],
		["ariaFlowToElements", "aria-flowto"],
		["ariaLabelledByElements", "aria-labelledby"],
		["ariaOwnsElements", "aria-owns"]
	];

	// (a document opened to be written to, and closed: a frame's, Iframes)
	public static var writing:Null<Document->Null<TreeBuilder>> = null;
	public static var written:Null<Document->Void> = null;
	// (custom elements': HTMLElement/built-in constructors for defined ones, createElement/createElementNS/importNode/cloneNode hooks)
	public static var constructing:Null<(Dynamic, String) -> Dynamic> = null;
	public static var creating:Null<(Document, String, Null<String>, Dynamic, Bool, Null<String>) -> Null<Dynamic>> = null;
	public static var importing:Null<(Document, Node, Dynamic) -> Dynamic> = null;
	public static var cloning:Null<(Node, Bool) -> Dynamic> = null;

	// (a traversal's filter: a function, or an object's acceptNode, its answer an unsigned short)
	static function filter(f:Dynamic):Null<Node->Int> {
		if (f == null || absent(f)) return null;
		if (!isObject(f)) return error("TypeError", "parameter 3 is not of type 'NodeFilter'.");
		return n -> {
			var r = isCallable(f) ? call1(f, undef(), wrap(n)) : {
				var m = getNamed(f, "acceptNode");
				if (!isCallable(m)) error("TypeError", "acceptNode is not a function");
				call1(m, f, wrap(n));
			}
			return Std.int(toUint32(r)) & 0xFFFF;
		}
	}

	static function traversal(x:Traversal, name:String):Dynamic
		return x.script ?? (x.script = new JsDom(proto(name), x));

	// (a namespace argument: the empty string is null)
	static function ns(v:Dynamic):Null<String> {
		var s = strOrNull(v);
		return s == "" ? null : s;
	}

	static function prefix(v:Dynamic):Null<String>
		return ns(v);

	// 2-generation bounded cache for parsed CSS selector ASTs (avoids reparsing hot selectors)
	static inline var SELECTOR_CACHE_MAX = 256;
	static var selectorCacheCur = new Map<String, Array<CssSelector>>();
	static var selectorCachePrev = new Map<String, Array<CssSelector>>();
	static var selectorCacheCount = 0;

	public static function selectors(text:String):Array<CssSelector> {
		var cached = selectorCacheCur.get(text);
		if (cached != null) return cached;
		cached = selectorCachePrev.get(text);
		if (cached != null) {
			selectorCacheCur.set(text, cached);
			selectorCacheCount++;
			return cached;
		}
		var list = CssSelector.parse(text);
		if (list == null) throw new DOMException("'" + text + "' is not a valid selector", "SyntaxError");
		if (selectorCacheCount >= SELECTOR_CACHE_MAX) {
			selectorCachePrev = selectorCacheCur;
			selectorCacheCur = new Map();
			selectorCacheCount = 0;
		}
		selectorCacheCur.set(text, list);
		selectorCacheCount++;
		return list;
	}

	static inline function wrapNode(n:Null<Node>):Dynamic {
		if (n == null) return null;
		var s:Dynamic = n.script;
		return s != null ? s : wrap(n);
	}

	// ---- Zero-parse fast paths for common selectors (#id, .class, tag, tag.class, tag#id, .c1.c2, *, [attr], [attr="val"], and 2-part descendant A B) ----
	static inline var FAST_NONE = 0;
	static inline var FAST_ID = 1;
	static inline var FAST_CLASS = 2;
	static inline var FAST_TAG = 3;
	static inline var FAST_TAG_CLASS = 4;
	static inline var FAST_CLASS2 = 5;
	static inline var FAST_ATTR = 6;
	static inline var FAST_ATTR_EQ = 7;
	static inline var FAST_ALL = 8;
	static inline var FAST_TAG_ID = 9;
	static inline var FAST_DESC = 10;

	static final fastSelA = new FastSel();
	static final fastSelB = new FastSel();

	static inline function isIdentStart(c:Int):Bool
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || c == "_".code;

	static inline function isIdentChar(c:Int):Bool
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code || c == "-".code;

	static function isSimpleIdent(s:String, from:Int, to:Int):Bool {
		if (from >= to) return false;
		var c0 = StringTools.fastCodeAt(s, from);
		var i = from + 1;
		if (c0 == "-".code) {
			if (i >= to) return false;
			var c1 = StringTools.fastCodeAt(s, i);
			if (!isIdentStart(c1) && c1 != "-".code) return false;
			i++;
		} else if (!isIdentStart(c0)) {
			return false;
		}
		while (i < to) {
			if (!isIdentChar(StringTools.fastCodeAt(s, i))) return false;
			i++;
		}
		return true;
	}

	static function classifySimple(text:String, start:Int, end:Int, quirks:Bool, out:FastSel):Int {
		if (start >= end) return FAST_NONE;
		var c0 = StringTools.fastCodeAt(text, start);
		if (c0 == "*".code) {
			if (start + 1 != end) return FAST_NONE;
			return out.kind = FAST_ALL;
		}
		if (c0 == "#".code) {
			if (quirks || !isSimpleIdent(text, start + 1, end)) return FAST_NONE;
			out.a = text.substring(start + 1, end);
			return out.kind = FAST_ID;
		}
		if (c0 == ".".code) {
			if (quirks) return FAST_NONE;
			var dot2 = text.indexOf(".", start + 1);
			if (dot2 < 0 || dot2 >= end) {
				if (!isSimpleIdent(text, start + 1, end)) return FAST_NONE;
				out.a = text.substring(start + 1, end);
				return out.kind = FAST_CLASS;
			}
			var dot3 = text.indexOf(".", dot2 + 1);
			if (dot3 >= 0 && dot3 < end) return FAST_NONE;
			if (!isSimpleIdent(text, start + 1, dot2) || !isSimpleIdent(text, dot2 + 1, end)) return FAST_NONE;
			out.a = text.substring(start + 1, dot2);
			out.b = text.substring(dot2 + 1, end);
			return out.kind = FAST_CLASS2;
		}
		if (c0 == "[".code) {
			return classifyAttrSelector(text, start, end, "", "", 0, out);
		}
		if (isIdentStart(c0) || c0 == "-".code) {
			var i = start;
			while (i < end && isIdentChar(StringTools.fastCodeAt(text, i))) i++;
			if (!isSimpleIdent(text, start, i)) return FAST_NONE;
			if (i == end) {
				var orig = text.substring(start, end);
				var lower = helder.engine.dom.Names.lower(orig);
				out.a = orig;
				out.b = lower;
				out.tagId = Tags.id(lower);
				return out.kind = FAST_TAG;
			}
			var sep = StringTools.fastCodeAt(text, i);
			if (sep == ".".code) {
				if (quirks || !isSimpleIdent(text, i + 1, end)) return FAST_NONE;
				var orig = text.substring(start, i);
				var lower = helder.engine.dom.Names.lower(orig);
				out.a = orig;
				out.b = lower;
				out.c = text.substring(i + 1, end);
				out.tagId = Tags.id(lower);
				return out.kind = FAST_TAG_CLASS;
			}
			if (sep == "#".code) {
				if (quirks || !isSimpleIdent(text, i + 1, end)) return FAST_NONE;
				var orig = text.substring(start, i);
				var lower = helder.engine.dom.Names.lower(orig);
				out.a = orig;
				out.b = lower;
				out.c = text.substring(i + 1, end);
				out.tagId = Tags.id(lower);
				return out.kind = FAST_TAG_ID;
			}
			if (sep == "[".code) {
				var orig = text.substring(start, i);
				var lower = helder.engine.dom.Names.lower(orig);
				return classifyAttrSelector(text, i, end, orig, lower, Tags.id(lower), out);
			}
		}
		return FAST_NONE;
	}

	// Classify a selector string into a zero-parse fast kind (0 = fall back to cached CssSelector AST).
	static function classifySelector(text:String, quirks:Bool):Int {
		var len = text.length;
		var start = 0;
		while (start < len && isAsciiWs(StringTools.fastCodeAt(text, start))) start++;
		var end = len;
		while (end > start && isAsciiWs(StringTools.fastCodeAt(text, end - 1))) end--;
		if (start >= end) return FAST_NONE;
		var kind = classifySimple(text, start, end, quirks, fastSelA);
		if (kind != FAST_NONE) return kind;
		// Check 2-part descendant selector `A B` (e.g. `.todo-list li`, `[id='sizzle...'] .edit`, `tbody.x tr`)
		var i = start;
		var inBracket = false;
		var quote = 0;
		var splitA = -1;
		while (i < end) {
			var ch = StringTools.fastCodeAt(text, i);
			if (quote != 0) {
				if (ch == "\\".code) i++ else if (ch == quote) quote = 0;
			} else if (inBracket) {
				if (ch == '"'.code || ch == "'".code) quote = ch else if (ch == "]".code) inBracket = false;
			} else if (ch == "[".code) {
				inBracket = true;
			} else if (isAsciiWs(ch)) {
				splitA = i;
				break;
			}
			i++;
		}
		if (splitA <= start) return FAST_NONE;
		var bStart = splitA;
		while (bStart < end && isAsciiWs(StringTools.fastCodeAt(text, bStart))) bStart++;
		if (bStart >= end) return FAST_NONE;
		if (classifySimple(text, start, splitA, quirks, fastSelA) == FAST_NONE) return FAST_NONE;
		if (classifySimple(text, bStart, end, quirks, fastSelB) == FAST_NONE) return FAST_NONE;
		return FAST_DESC;
	}

	static function classifyAttrSelector(text:String, open:Int, end:Int, tagOrig:String, tagLower:String, tagId:Int, out:FastSel):Int {
		if (StringTools.fastCodeAt(text, end - 1) != "]".code) return FAST_NONE;
		var i = open + 1;
		var limit = end - 1;
		while (i < limit && isAsciiWs(StringTools.fastCodeAt(text, i))) i++;
		var nameStart = i;
		while (i < limit && isIdentChar(StringTools.fastCodeAt(text, i))) i++;
		if (!isSimpleIdent(text, nameStart, i)) return FAST_NONE;
		var attrOrig = text.substring(nameStart, i);
		var attrLower = helder.engine.dom.Names.lower(attrOrig);
		var attrId = attrOrig == "id" ? 1 : attrOrig == "class" ? 2 : 0;
		while (i < limit && isAsciiWs(StringTools.fastCodeAt(text, i))) i++;
		if (i == limit) {
			out.a = tagOrig;
			out.b = tagLower;
			out.c = attrOrig;
			out.e = attrLower;
			out.tagId = tagId;
			out.attrId = attrId;
			return out.kind = FAST_ATTR;
		}
		if (StringTools.fastCodeAt(text, i) != "=".code) return FAST_NONE;
		i++;
		while (i < limit && isAsciiWs(StringTools.fastCodeAt(text, i))) i++;
		if (i >= limit) return FAST_NONE;
		var q = StringTools.fastCodeAt(text, i);
		var val:String;
		if (q == '"'.code || q == "'".code) {
			i++;
			var vStart = i;
			while (i < limit && StringTools.fastCodeAt(text, i) != q) {
				var ch = StringTools.fastCodeAt(text, i);
				if (ch == "\\".code || ch == 0x0A || ch == 0x0D || ch == 0x0C) return FAST_NONE;
				i++;
			}
			if (i >= limit) return FAST_NONE;
			val = text.substring(vStart, i);
			i++;
		} else {
			var vStart = i;
			while (i < limit && isIdentChar(StringTools.fastCodeAt(text, i))) i++;
			if (!isSimpleIdent(text, vStart, i)) return FAST_NONE;
			val = text.substring(vStart, i);
		}
		while (i < limit && isAsciiWs(StringTools.fastCodeAt(text, i))) i++;
		if (i != limit) return FAST_NONE;
		out.a = tagOrig;
		out.b = tagLower;
		out.c = attrOrig;
		out.d = val;
		out.e = attrLower;
		out.tagId = tagId;
		out.attrId = attrId;
		out.ci = @:privateAccess CssMatcher.INSENSITIVE.exists(attrLower);
		return out.kind = FAST_ATTR_EQ;
	}

	static inline function matchTagFast(el:Element, orig:String, lower:String, tagId:Int, isHtmlDoc:Bool):Bool
		return el.ns == Element.HTML && isHtmlDoc ? (tagId != 0 ? el.tag == tagId : el.localName == lower) : el.localName == orig;

	// (most elements' one class is of another length)
	static inline function hasClass(el:Element, cls:String, want:String):Bool
		return cls.length == want.length ? cls == want : cls.length > want.length && (el._icState & Element.IC_SINGLE_CLASS) == 0 && CssReads.hasClass(el, cls, want);

	static inline function hasExtraAttrs(el:Element):Bool {
		var al = el.attrs;
		return if (al == null) {
			var r = el.raw;
			r != null && r.length > 0 && ((el._icState & Element.IC_DIRTY) != 0
				|| r.length > ((el._cachedId != null ? 5 : 0) + (el._cachedClass != null ? 5 : 0)));
		} else {
			al.length > 0 && ((el._icState & Element.IC_DIRTY) != 0
				|| al.length > ((el._cachedId != null ? 1 : 0) + (el._cachedClass != null ? 1 : 0)));
		};
	}

	static function matchFastSel(el:Element, sel:FastSel, isHtmlDoc:Bool):Bool {
		return switch sel.kind {
			case FAST_ID:
				CssReads.id(el) == sel.a;
			case FAST_CLASS:
				var cls = CssReads.className(el);
				cls != null && hasClass(el, cls, sel.a);
			case FAST_TAG:
				matchTagFast(el, sel.a, sel.b, sel.tagId, isHtmlDoc);
			case FAST_TAG_CLASS:
				matchTagFast(el, sel.a, sel.b, sel.tagId, isHtmlDoc) && {
					var cls = CssReads.className(el);
					cls != null && hasClass(el, cls, sel.c);
				};
			case FAST_TAG_ID:
				CssReads.id(el) == sel.c && matchTagFast(el, sel.a, sel.b, sel.tagId, isHtmlDoc);
			case FAST_CLASS2:
				var cls = CssReads.className(el);
				cls != null && hasClass(el, cls, sel.a) && CssReads.hasClass(el, cls, sel.b);
			case FAST_ALL:
				true;
			case FAST_ATTR:
				if (sel.a.length > 0 && !matchTagFast(el, sel.a, sel.b, sel.tagId, isHtmlDoc)) return false;
				var aid = sel.attrId;
				if (aid == 1) CssReads.id(el) != null
				else if (aid == 2) CssReads.className(el) != null
				else if (!hasExtraAttrs(el)) false
				else {
					var local = el.ns == Element.HTML && isHtmlDoc ? sel.e : sel.c;
					el.hasAttributeNS(null, local);
				}
			case FAST_ATTR_EQ:
				if (sel.a.length > 0 && !matchTagFast(el, sel.a, sel.b, sel.tagId, isHtmlDoc)) return false;
				var isHtml = el.ns == Element.HTML && isHtmlDoc;
				var aid = sel.attrId;
				var v = if (aid == 1) CssReads.id(el)
					else if (aid == 2) CssReads.className(el)
					else if (!hasExtraAttrs(el)) null
					else el.valueByNamespace(null, isHtml ? sel.e : sel.c);
				if (v == null) return false;
				sel.ci && isHtml ? CssReads.eqAsciiCI(v, sel.d) : v == sel.d;
			case _: false;
		};
	}

	static function matchAncestors(el:Element, anc:FastSel, isHtmlDoc:Bool):Bool {
		var p = el.parentElement;
		while (p != null) {
			if (matchFastSel(p, anc, isHtmlDoc)) return true;
			p = p.parentElement;
		}
		return false;
	}

	static function queryFirstSimple(root:Node, sel:FastSel, isHtmlDoc:Bool):Null<Element> {
		var doc = root.doc;
		switch sel.kind {
			case FAST_ID:
				var id = sel.a;
				if (root == doc) return doc.getElementById(id);
				if (root.root() == doc && !doc.hasMultipleId(id)) {
					var hit = doc.uniqueElementById(id);
					return hit != null && hit != root && root.contains(hit) ? hit : null;
				}
			case FAST_TAG_ID:
				var id = sel.c;
				if (root.root() == doc && !doc.hasMultipleId(id)) {
					var hit = doc.uniqueElementById(id);
					return hit != null && hit != root && (root == doc || root.contains(hit)) && matchTagFast(hit, sel.a, sel.b, sel.tagId, isHtmlDoc) ? hit : null;
				}
			case FAST_CLASS:
				var clsWant = sel.a;
				var n = root.firstChild;
				while (n != null) {
					if (n.nodeType == Node.ELEMENT_NODE) {
						var el:Element = cast n;
						var cls = CssReads.className(el);
						if (cls != null && hasClass(el, cls, clsWant)) return el;
					}
					n = Node.following(n, root);
				}
				return null;
			case FAST_TAG:
				var orig = sel.a, lower = sel.b, tid = sel.tagId;
				var n = root.firstChild;
				if (tid != 0 && isHtmlDoc) {
					while (n != null) {
						if (n.nodeType == Node.ELEMENT_NODE) {
							var el:Element = cast n;
							if (el.ns == Element.HTML ? el.tag == tid : el.localName == orig) return el;
						}
						n = Node.following(n, root);
					}
				} else {
					while (n != null) {
						if (n.nodeType == Node.ELEMENT_NODE && matchTagFast(cast n, orig, lower, tid, isHtmlDoc)) return cast n;
						n = Node.following(n, root);
					}
				}
				return null;
			case FAST_ALL:
				var n = root.firstChild;
				while (n != null) {
					if (n.nodeType == Node.ELEMENT_NODE) return cast n;
					n = Node.following(n, root);
				}
				return null;
			case FAST_ATTR_EQ:
				var hasTag = sel.a.length > 0, orig = sel.a, lower = sel.b, tid = sel.tagId;
				var aid = sel.attrId, attrOrig = sel.c, attrLower = sel.e, val = sel.d, ci = sel.ci;
				var index = aid == 0 && !ci && attrOrig == attrLower ? AttrIndex.of(doc, attrOrig) : null;
				if (index != null) {
					var hit = index.first(val);
					if (index.made()) {
						if (hit == null) {
							if (root == doc) return null;
						} else if ((!hasTag || matchTagFast(hit, orig, lower, tid, isHtmlDoc)) && (root == doc || hit != root && root.contains(hit))) return hit;
					}
				}
				var n = root.firstChild, walked = 0;
				while (n != null) {
					walked++;
					if (n.nodeType == Node.ELEMENT_NODE) {
						var el:Element = cast n;
						if (!hasTag || matchTagFast(el, orig, lower, tid, isHtmlDoc)) {
							var isHtml = el.ns == Element.HTML && isHtmlDoc;
							var v = if (aid == 1) CssReads.id(el)
								else if (aid == 2) CssReads.className(el)
								else if (!hasExtraAttrs(el)) null
								else el.valueByNamespace(null, isHtml ? attrLower : attrOrig);
							if (v != null && (ci && isHtml ? CssReads.eqAsciiCI(v, val) : v == val)) {
								if (index != null) index.walked(walked);
								return el;
							}
						}
					}
					n = Node.following(n, root);
				}
				if (index != null) index.walked(walked);
				return null;
			case _:
		}
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && matchFastSel(cast n, sel, isHtmlDoc)) return cast n;
			n = Node.following(n, root);
		}
		return null;
	}

	static function queryAllSimple(root:Node, sel:FastSel, isHtmlDoc:Bool):Array<Node> {
		var doc = root.doc;
		switch sel.kind {
			case FAST_ID:
				var id = sel.a;
				if (root.root() == doc && !doc.hasMultipleId(id)) {
					var hit = doc.uniqueElementById(id);
					if (hit == null || hit == root || (root != doc && !root.contains(hit))) return [];
					return [hit];
				}
			case FAST_TAG_ID:
				var id = sel.c;
				if (root.root() == doc && !doc.hasMultipleId(id)) {
					var hit = doc.uniqueElementById(id);
					if (hit == null || hit == root || (root != doc && !root.contains(hit)) || !matchTagFast(hit, sel.a, sel.b, sel.tagId, isHtmlDoc)) return [];
					return [hit];
				}
			case FAST_CLASS:
				var clsWant = sel.a;
				var out:Array<Node> = [];
				var n = root.firstChild;
				while (n != null) {
					if (n.nodeType == Node.ELEMENT_NODE) {
						var el:Element = cast n;
						var cls = CssReads.className(el);
						if (cls != null && hasClass(el, cls, clsWant)) out.push(el);
					}
					n = Node.following(n, root);
				}
				return out;
			case FAST_TAG:
				var orig = sel.a, lower = sel.b, tid = sel.tagId;
				var out:Array<Node> = [];
				var n = root.firstChild;
				if (tid != 0 && isHtmlDoc) {
					while (n != null) {
						if (n.nodeType == Node.ELEMENT_NODE) {
							var el:Element = cast n;
							if (el.ns == Element.HTML ? el.tag == tid : el.localName == orig) out.push(el);
						}
						n = Node.following(n, root);
					}
				} else {
					while (n != null) {
						if (n.nodeType == Node.ELEMENT_NODE && matchTagFast(cast n, orig, lower, tid, isHtmlDoc)) out.push(n);
						n = Node.following(n, root);
					}
				}
				return out;
			case FAST_ALL:
				var out:Array<Node> = [];
				var n = root.firstChild;
				while (n != null) {
					if (n.nodeType == Node.ELEMENT_NODE) out.push(n);
					n = Node.following(n, root);
				}
				return out;
			case _:
		}
		var out:Array<Node> = [];
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && matchFastSel(cast n, sel, isHtmlDoc)) out.push(n);
			n = Node.following(n, root);
		}
		return out;
	}

	static function queryFirstFast(root:Node, text:String):Null<Element> {
		var doc = root.doc;
		var kind = classifySelector(text, doc.mode == Quirks);
		if (kind != FAST_NONE) {
			var isHtmlDoc = doc.isHTML;
			if (kind != FAST_DESC) return queryFirstSimple(root, fastSelA, isHtmlDoc);
			// Descendant `A B`: check if root (or an ancestor) already matches A, or jump to unique #id anchor
			if (root.nodeType == Node.ELEMENT_NODE && (matchFastSel(cast root, fastSelA, isHtmlDoc) || matchAncestors(cast root, fastSelA, isHtmlDoc))) {
				return queryFirstSimple(root, fastSelB, isHtmlDoc);
			}
			if (fastSelA.kind == FAST_ID && root.root() == doc && !doc.hasMultipleId(fastSelA.a)) {
				var anchor = doc.uniqueElementById(fastSelA.a);
				if (anchor == null) return null;
				if (anchor == root || anchor.contains(root)) return queryFirstSimple(root, fastSelB, isHtmlDoc);
				if (root == doc || root.contains(anchor)) return queryFirstSimple(anchor, fastSelB, isHtmlDoc);
				return null;
			}
			var n = root.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE && matchFastSel(cast n, fastSelB, isHtmlDoc) && matchAncestors(cast n, fastSelA, isHtmlDoc)) return cast n;
				n = Node.following(n, root);
			}
			return null;
		}
		var list = selectors(text);
		var sc = scope(root);
		var n = root.firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && CssMatcher.matchesAny(list, cast n, sc)) return cast n;
			n = Node.following(n, root);
		}
		return null;
	}

	static function queryAllFast(root:Node, text:String):Array<Node> {
		var doc = root.doc;
		var kind = classifySelector(text, doc.mode == Quirks);
		if (kind != FAST_NONE) {
			var isHtmlDoc = doc.isHTML;
			if (kind != FAST_DESC) return queryAllSimple(root, fastSelA, isHtmlDoc);
			if (root.nodeType == Node.ELEMENT_NODE && (matchFastSel(cast root, fastSelA, isHtmlDoc) || matchAncestors(cast root, fastSelA, isHtmlDoc))) {
				return queryAllSimple(root, fastSelB, isHtmlDoc);
			}
			if (fastSelA.kind == FAST_ID && root.root() == doc && !doc.hasMultipleId(fastSelA.a)) {
				var anchor = doc.uniqueElementById(fastSelA.a);
				if (anchor == null) return [];
				if (anchor == root || anchor.contains(root)) return queryAllSimple(root, fastSelB, isHtmlDoc);
				if (root == doc || root.contains(anchor)) return queryAllSimple(anchor, fastSelB, isHtmlDoc);
				return [];
			}
			var out:Array<Node> = [];
			var n = root.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE && matchFastSel(cast n, fastSelB, isHtmlDoc) && matchAncestors(cast n, fastSelA, isHtmlDoc)) out.push(n);
				n = Node.following(n, root);
			}
			return out;
		}
		return cast CssMatcher.query(selectors(text), root, scope(root));
	}

	static function matchesSelector(el:Element, text:String):Bool {
		var doc = el.doc;
		var kind = classifySelector(text, doc.mode == Quirks);
		if (kind != FAST_NONE) {
			var isHtmlDoc = doc.isHTML;
			if (kind != FAST_DESC) return matchFastSel(el, fastSelA, isHtmlDoc);
			return matchFastSel(el, fastSelB, isHtmlDoc) && matchAncestors(el, fastSelA, isHtmlDoc);
		}
		return CssMatcher.matchesAny(selectors(text), el, el);
	}

	static function closestMatch(el:Element, text:String):Null<Element> {
		var doc = el.doc;
		var kind = classifySelector(text, doc.mode == Quirks);
		if (kind != FAST_NONE) {
			var isHtmlDoc = doc.isHTML;
			var at:Null<Node> = el;
			if (kind != FAST_DESC) {
				while (at != null) {
					if (at.nodeType == Node.ELEMENT_NODE && matchFastSel(cast at, fastSelA, isHtmlDoc)) return cast at;
					at = at.parentNode;
				}
				return null;
			}
			while (at != null) {
				if (at.nodeType == Node.ELEMENT_NODE && matchFastSel(cast at, fastSelB, isHtmlDoc) && matchAncestors(cast at, fastSelA, isHtmlDoc)) return cast at;
				at = at.parentNode;
			}
			return null;
		}
		var list = selectors(text);
		var at:Null<Node> = el;
		while (at != null) {
			if (at.nodeType == Node.ELEMENT_NODE && CssMatcher.matchesAny(list, cast at, el)) return cast at;
			at = at.parentNode;
		}
		return null;
	}

	// HTMLOrSVGElement's focus members: focus() and blur() as the document's focus moves (Document.moveFocus),
	// tabIndex, autofocus
	static function focusing(p:JsObject) {
		op(p, "focus", 0, (t, a) -> {
			var options:Dynamic = arg(a, 0);
			var visible:Dynamic = isObject(options) ? get(options, "focusVisible") : undef();
			element(t).focus(absent(visible) ? null : bool(visible));
			return undef();
		});
		op(p, "blur", 0, (t, _) -> {
			element(t).blur();
			return undef();
		});
		attr(p, "tabIndex", t -> int(element(t).tabIndex), (t, v) -> element(t).tabIndex = long(v));
		attr(p, "autofocus", t -> element(t).hasAttribute("autofocus"), (t, v) -> element(t).toggleAttribute("autofocus", bool(v)));
	}

	static function reflect(p:JsObject, name:String)
		fastAttr(p, name, t -> element(t).getAttribute(name) ?? "", (t, v) -> element(t).setAttribute(name, str(v)));

	// (forEach, entries, keys, values and iteration: Array.prototype's, as WebIDL's value iterators are)
	static function iterable(p:JsObject) {
		for (name in "entries keys values forEach".split(" ")) p.setOwn(name, getNamed(Builtins.ArrayProto, name), 0);
		p.setOwn(Symbols.iterator, getNamed(Builtins.ArrayProto, "values"), Attr.HIDDEN);
	}

	static function parentNode(p:JsObject) {
		readAttr(p, "children", t -> wrap(node(t).childElements()));
		readAttr(p, "firstElementChild", t -> wrapNode(Node.firstElement(node(t).firstChild, true)));
		readAttr(p, "lastElementChild", t -> wrapNode(Node.firstElement(node(t).lastChild, false)));
		readAttr(p, "childElementCount", t -> int(Node.elementCount(node(t))));
		op(p, "prepend", 0, (t, a) -> {
			Node.prependTo(node(t), nodes(a));
			return undef();
		});
		op(p, "append", 0, (t, a) -> {
			Node.appendTo(node(t), nodes(a));
			return undef();
		});
		op(p, "replaceChildren", 0, (t, a) -> {
			Node.replaceChildrenOf(node(t), nodes(a));
			return undef();
		});
		op(p, "moveBefore", 2, (t, a) -> {
			Node.moveBeforeIn(node(t), nodeArg(a[0]), of(a[1], Node, "Node", true));
			return undef();
		});
		op(p, "querySelector", 1, (t, a) -> wrapNode(queryFirstFast(node(t), str(a[0]))));
		op(p, "querySelectorAll", 1, (t, a) -> Dom.staticList(queryAllFast(node(t), str(a[0]))));
		addUnscopables(p, ["prepend", "append", "replaceChildren"]);
	}

	static function addUnscopables(p:JsObject, names:Array<String>) {
		var u:JsObject = p.getOwn(Symbols.unscopables);
		if (u == null) {
			u = new JsObject(null);
			p.setOwn(Symbols.unscopables, u, Attr.HIDDEN | Attr.READONLY);
		}
		for (name in names) u.setOwn(name, true);
	}

	static function scope(n:Node):Null<Element>
		return n.nodeType == Node.ELEMENT_NODE ? cast n : null;

	static function childNode(p:JsObject) {
		op(p, "before", 0, (t, a) -> {
			Node.before(node(t), nodes(a));
			return undef();
		});
		op(p, "after", 0, (t, a) -> {
			Node.after(node(t), nodes(a));
			return undef();
		});
		op(p, "replaceWith", 0, (t, a) -> {
			Node.replaceWith(node(t), nodes(a));
			return undef();
		});
		op(p, "remove", 0, (t, _) -> {
			Node.removeSelf(node(t));
			return undef();
		});
		addUnscopables(p, ["before", "after", "replaceWith", "remove"]);
	}

	static function siblings(p:JsObject) {
		readAttr(p, "previousElementSibling", t -> wrapNode(Node.firstElement(node(t).previousSibling, false)));
		readAttr(p, "nextElementSibling", t -> wrapNode(Node.firstElement(node(t).nextSibling, true)));
	}
}
