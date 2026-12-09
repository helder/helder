package helder.engine.dom;

import helder.core.url.Url;
import helder.web.csp.Csp;
import helder.web.csp.Policy;
import helder.web.csp.Sources;
import helder.web.csp.Sources.Inline;
import helder.web.csp.Sources.Origin;
import helder.web.file.MimeType;

// A document's Content Security Policy as HTML integrates CSP: its list
// (the policy container's) delivered by its response's headers, by meta
// elements in its head, or inherited from the document that made it; each
// check's violations handed to report.
@:access(helder.engine.dom.Node)
@:access(helder.engine.dom.EventTarget)
class Policies {
	// (what a violation becomes: a console message, an event; el where an element caused it)
	// (doc null: a violation with no global, §4.2.5's, its console message alone)
	public static var report:(doc:Null<Document>, el:Null<Element>, v:Violation) -> Void = (_, _, _) -> {};

	// (its CSP list: empty, 'self' its URL's origin, until one is delivered)
	public static function of(doc:Document):Csp
		return doc.csp ?? (doc.csp = new Csp(null, origin(doc.url)));

	static function origin(url:String):Origin {
		var u = Url.parse(url);
		return u == null ? null : Sources.origin(u);
	}

	// (a response's headers' policies for doc at url)
	public static function deliver(doc:Document, url:String, headers:HeaderList) {
		install();
		var u = Url.parse(url);
		doc.csp = u == null ? new Csp() : Csp.fromHeaders(headers, u);
	}

	// (a local document, about:blank, srcdoc, blob: or data:, its creator's policies: a clone of its policy container)
	public static function inherit(doc:Document, from:Document) {
		install();
		doc.csp = (at(from, null) ?? of(from)).clone();
	}

	// (a document the parser made, its elements not inserted one by one: its nonces hidden, its sheets checked)
	public static function parsed(doc:Document) {
		if (at(doc, null) == null) return;
		var hiding = of(doc).headerDelivered();
		Node.eachShadowIncluding(doc, n -> {
			if (!Std.isOfType(n, Element)) return;
			var el:Element = cast n;
			if (hiding) hide(el);
			if (el.localName == "style" || el.localName == "link") checkSheet(el);
			style(el, el.getAttribute("style"));
		});
	}

	static var installed = false;
	static var mounting:Null<Document> = null;

	// (a parsed document's content moved into doc, as if the parser had made it there: its nonces left to parsed)
	public static function mount(doc:Document, f:() -> Void) {
		var was = mounting;
		mounting = doc;
		try f() catch (e:Dynamic) {
			mounting = was;
			throw e;
		}
		mounting = was;
	}

	// (the engine's own loads, by hooks so that a program never given a policy links none of this: an image's, a
	// sheet's; true where blocked)
	public static var fetching:Null<(doc:Document, el:Null<Element>, destination:String, url:String) -> Bool> = null;
	public static var sheet:Null<(el:Element, url:Null<String>) -> Bool> = null;
	public static var styleAttr:Null<(el:Element, value:String) -> Bool> = null;
	public static var base:Null<(el:Element, url:String) -> Bool> = null;
	public static var navigating:Null<(doc:Document, el:Null<Element>, url:String, type:String) -> Bool> = null;

	// (a style attribute's text as the cascade and CSSOM read it: null where CSP blocked it as it was set)
	public static function style(el:Element, value:Null<String>):Null<String>
		return value == null || value == "" || el.ownerDocument.csp == null || styleAttr == null || !styleAttr(el, value) ? value : null;

	// (a style attribute CSSOM wrote, a script's change: not markup's, so not style-src-attr's to check)
	public static function trust(el:Element, value:String) {
		if (el.ownerDocument.csp == null) return;
		var r = el.rare ??= new EventTarget.TargetRare();
		r.attrStyle = value;
		r.attrStyleBlocked = false;
	}

	// (meta elements and nonces as they are inserted)
	static function install() {
		if (installed) return;
		installed = true;
		Element.custom = new PolicyHooks(Element.custom);
		fetching = (doc, el, destination, url) -> request(doc, el, destination, url, el?.nonce);
		sheet = sheetBlocked;
		styleAttr = styleBlocked;
		base = baseBlocked;
		navigating = navigation;
	}

	// (the policies a check of what el caused has: the document's list, and its head's meta elements the parser had
	// inserted by the time it reached el, all of them where el is null or not in the document: helder runs a page's
	// scripts and loads after it is parsed, not as the parser goes)
	static function at(doc:Document, el:Null<Element>):Null<Csp> {
		var own = doc.csp, seen:Array<Policy> = [];
		var head = doc.head, c = head?.firstChild;
		var whole = el == null || !el.isConnected;
		while (c != null && c != el) {
			if (!whole) {
				var pos = c.compareDocumentPosition(el);
				if ((pos & Node.DOCUMENT_POSITION_CONTAINED_BY) != 0 || (pos & Node.DOCUMENT_POSITION_FOLLOWING) == 0) break;
			}
			if (Std.isOfType(c, Element)) {
				var m:Element = cast c;
				var p = read(m);
				if (p != null && !m.rare.policyKept) seen.push(p);
			}
			c = c.nextSibling;
		}
		if (seen.length == 0) return own == null || own.empty() ? null : own;
		var list = of(doc);
		return new Csp(list.policies.concat(seen), list.self);
	}

	// (HTML's http-equiv Content-Security-Policy state: a meta element in its head, its content's policy, read once)
	static function read(el:Element):Null<Policy> {
		if (el.rare?.policyRead == true) return el.rare.policy;
		if (!el.isHTML(Tags.META)) return null;
		if (MimeType.asciiLower(el.getAttribute("http-equiv") ?? "") != "content-security-policy") return null;
		var parent = el.parentNode;
		if (parent == null || !Std.isOfType(parent, Element) || !(cast parent : Element).isHTML(Tags.HEAD)) return null;
		var content = el.getAttribute("content");
		var r = el.rare ??= new EventTarget.TargetRare();
		r.policyRead = true;
		r.policy = content == null || content == "" ? null : Policy.parse(content, Meta, Enforce).meta();
		return r.policy;
	}

	// (a meta element's policy in its document's list for good: one a script inserted, or one the parser's that
	// leaves the head)
	public static function meta(el:Element)
		if (el.isConnected) keep(el);

	public static function keep(el:Element) {
		if (el.rare?.policyKept == true) return;
		var p = read(el);
		if (p == null) return;
		el.rare.policyKept = true;
		of(el.ownerDocument).policies.push(p);
	}

	// (HTML's update a style block and a stylesheet link's fetch: whether its sheet is blocked, checked once for what
	// it has, its text or its href)
	static function sheetBlocked(el:Element, url:Null<String>):Bool {
		var doc = el.ownerDocument;
		if (at(doc, el) == null) return false;
		var key = el.localName == "style" ? "style:" + (el.textContent ?? "") : "link:" + (el.getAttribute("href") ?? "");
		var r = el.rare;
		if (r != null && r.sheet == key) return r.sheetBlocked;
		var blocked = if (el.localName == "style") behavior(el, "style", el.textContent ?? "") else {
			var href = url ?? Url.parse(el.getAttribute("href") ?? "", Url.parse(doc.baseUrl()))?.href();
			href != null && request(doc, el, "style", href, el.nonce);
		}
		r = el.rare ??= new EventTarget.TargetRare();
		r.sheet = key;
		r.sheetBlocked = blocked;
		return blocked;
	}

	// (CSSOM's style attribute set: should element's inline behavior be blocked for "style attribute", once for each value)
	static function styleBlocked(el:Element, value:String):Bool {
		var r = el.rare;
		if (r != null && r.attrStyle == value) return r.attrStyleBlocked;
		var blocked = behavior(el, "style attribute", value);
		r = el.rare ??= new EventTarget.TargetRare();
		r.attrStyle = value;
		r.attrStyleBlocked = blocked;
		return blocked;
	}

	// (§6.3.1.1 is base allowed for document?, a base element's URL, once for each)
	static function baseBlocked(el:Element, url:String):Bool {
		var r = el.rare;
		if (r != null && r.baseChecked == url) return r.baseBlocked;
		var doc = el.ownerDocument, csp = at(doc, el), u = Url.parse(url);
		var blocked = csp != null && u != null && Policies.blocked(doc, el, csp.base(u));
		r = el.rare ??= new EventTarget.TargetRare();
		r.baseChecked = url;
		r.baseBlocked = blocked;
		return blocked;
	}

	static function checkSheet(el:Element) {
		if (el.localName == "link") {
			var rel = " " + MimeType.asciiLower(el.getAttribute("rel") ?? "") + " ";
			if (rel.indexOf(" stylesheet ") < 0 || (el.getAttribute("href") ?? "") == "") return;
		}
		sheetBlocked(el, null);
	}

	// (HTML's nonce hiding, as an element becomes connected: its nonce attribute emptied where a header delivered a policy)
	public static function hide(el:Element) {
		var csp = el.ownerDocument.csp;
		if (csp == null || !csp.headerDelivered()) return;
		var attr = el.getAttribute("nonce");
		if (attr == null || attr == "") return;
		var nonce = el.nonce;
		el.setAttribute("nonce", "");
		el.nonce = nonce;
	}

	// (§6.7.3.1 is element nonceable?; a duplicate attribute's parse error is not kept, so not asked)
	public static function nonceable(el:Element):Bool {
		if (!el.hasAttribute("nonce")) return false;
		if (el.localName == "script")
			for (name in el.getAttributeNames()) {
				var n = MimeType.asciiLower(name), v = MimeType.asciiLower(el.getAttribute(name) ?? "");
				for (tag in ["<link", "<script", "<style"]) if (n.indexOf(tag) >= 0 || v.indexOf(tag) >= 0) return false;
			}
		return true;
	}

	// (what an element offers an inline check)
	public static function element(el:Element, parserInserted:Bool):Inline
		return {nonce: el.nonce, nonceable: nonceable(el), parserInserted: parserInserted};

	// (§4.2.3 should element's inline type behavior be blocked?, reported)
	public static function behavior(el:Element, type:String, source:String, parserInserted = true):Bool {
		var csp = at(el.ownerDocument, el);
		return csp != null && blocked(el.ownerDocument, el, csp.behavior(element(el, parserInserted), type, source));
	}

	// (§4.1.2 should request be blocked?, for doc's request of url to destination, reported)
	public static function request(doc:Document, el:Null<Element>, destination:String, url:String, ?nonce:String, ?integrity:String, ?parserInserted:Bool,
			?initiator:String):Bool {
		var csp = at(doc, el), u = Url.parse(url);
		if (csp == null || u == null) return false;
		return blocked(doc, el, csp.request({
			destination: destination,
			url: u,
			current: u,
			redirects: 0,
			nonce: nonce,
			integrity: integrity,
			parserInserted: parserInserted,
			initiator: initiator
		}));
	}

	// (§4.2.4 should navigation request of type be blocked?, doc's the navigation's initiator: a form's action, a
	// javascript: URL's inline check; reported)
	public static function navigation(doc:Document, el:Null<Element>, url:String, type:String):Bool {
		var csp = at(doc, el), u = Url.parse(url);
		if (csp == null || u == null) return false;
		return blocked(doc, el, csp.navigation({destination: "document", url: u, current: u, redirects: 0}, type));
	}

	// (§4.2.5's frame-ancestors check of a frame's response, its document's policies at url; ancestors the origins
	// its container documents have, nearest first; violations have no global, so reported to the console alone)
	public static function ancestors(doc:Document, url:String, ancestors:Array<String>):Bool {
		var csp = doc.csp, u = Url.parse(url);
		if (csp == null || csp.empty() || u == null) return false;
		var check = csp.ancestors(u, [for (a in ancestors) Url.parse(a)]);
		for (v in check.violations) report(null, null, v);
		return check.blocked;
	}

	// (§4.4.1 EnsureCSPDoesNotBlockStringCompilation: whether doc's policies block compiling source, reported)
	public static function eval(doc:Document, source:String):Bool {
		var csp = at(doc, null);
		return csp != null && blocked(doc, null, csp.eval(source));
	}

	// (§4.5.1 EnsureCSPDoesNotBlockWasmByteCompilation: whether doc's policies block compiling WebAssembly, reported)
	public static function wasm(doc:Document):Bool {
		var csp = at(doc, null);
		return csp != null && blocked(doc, null, csp.wasm());
	}

	// (a speculative fetch: only what no policy objects to without the element's nonce, the rest left for the real request's check)
	public static function quiet(doc:Document, destination:String, url:String):Bool {
		var csp = at(doc, null), u = Url.parse(url);
		if (csp == null || u == null) return true;
		return csp.request({destination: destination, url: u, current: u, redirects: 0}).violations.length == 0;
	}

	// (each violation reported; whether it was blocked)
	public static function blocked(doc:Document, el:Null<Element>, check:Check):Bool {
		for (v in check.violations) report(doc, el, v);
		return check.blocked;
	}
}

private class PolicyHooks implements CustomHooks {
	final next:Null<CustomHooks>;

	public function new(next:Null<CustomHooks>)
		this.next = next;

	public function connected(el:Element) {
		if (next != null) next.connected(el);
		var doc = el.ownerDocument;
		if (@:privateAccess Policies.mounting == doc) return;
		Policies.hide(el);
		// (the parser's meta elements and sheets: as checks reach them, and once it is done, Policies.parsed)
		if (@:privateAccess doc.parsing > 0) return;
		if (el.localName == "meta") Policies.meta(el);
		else if (el.localName == "style" || el.localName == "link") @:privateAccess Policies.checkSheet(el);
	}

	public function disconnected(el:Element) {
		if (next != null) next.disconnected(el);
		if (el.rare?.policyRead == true) Policies.keep(el);
	}

	public function adopted(el:Element, old:Document, now:Document)
		if (next != null) next.adopted(el, old, now);

	public function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>)
		if (next != null) next.attributeChanged(el, name, old, value, namespace);

	public function shadowDisabled(el:Element):Bool
		return next != null && next.shadowDisabled(el);
}
