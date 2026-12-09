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
	public static var report:(doc:Document, el:Null<Element>, v:Violation) -> Void = (_, _, _) -> {};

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
		doc.csp = of(from).clone();
	}

	// (a document the parser made, its elements not inserted one by one: its nonces hidden; its meta elements' policies
	// are its as the parser reaches them, so as a check reaches them: until)
	public static function parsed(doc:Document)
		if (of(doc).headerDelivered()) Node.eachShadowIncluding(doc, hide);

	static var installed = false;
	static var mounting:Null<Document> = null;

	// (a parsed document's content moved into doc, as if the parser had made it there: its meta elements and nonces left to parsed and until)
	public static function mount(doc:Document, f:() -> Void) {
		var was = mounting;
		mounting = doc;
		try f() catch (e:Dynamic) {
			mounting = was;
			throw e;
		}
		mounting = was;
	}

	// (meta elements and nonces as they are inserted)
	static function install() {
		if (installed) return;
		installed = true;
		Element.custom = new PolicyHooks(Element.custom);
	}

	// (the meta elements in its head, in tree order)
	public static function metas(doc:Document) {
		var head = doc.head;
		if (head == null) return;
		var c = head.firstChild;
		while (c != null) {
			if (Std.isOfType(c, Element)) meta(cast c);
			c = c.nextSibling;
		}
	}

	// (those before el in tree order: what the parser had inserted when it reached el)
	public static function until(el:Element) {
		var doc = el.ownerDocument, head = doc.head;
		if (head == null) return;
		if (!el.isConnected) return metas(doc);
		var c = head.firstChild;
		while (c != null && c != el) {
			var at = c.compareDocumentPosition(el);
			if ((at & Node.DOCUMENT_POSITION_CONTAINED_BY) != 0 || (at & Node.DOCUMENT_POSITION_FOLLOWING) == 0) return;
			if (Std.isOfType(c, Element)) meta(cast c);
			c = c.nextSibling;
		}
	}

	// (the policies a check of what el caused sees: el null, all its head's)
	static function at(doc:Document, el:Null<Element>):Null<Csp> {
		if (el == null) metas(doc) else until(el);
		var csp = doc.csp;
		return csp == null || csp.empty() ? null : csp;
	}

	// (HTML's http-equiv Content-Security-Policy state, run as a meta element is inserted)
	public static function meta(el:Element) {
		if (!el.isHTML(Tags.META) || !el.isConnected) return;
		if (MimeType.asciiLower(el.getAttribute("http-equiv") ?? "") != "content-security-policy") return;
		var parent = el.parentNode;
		if (parent == null || !Std.isOfType(parent, Element) || !(cast parent : Element).isHTML(Tags.HEAD)) return;
		var content = el.getAttribute("content");
		if (content == null || content == "" || el.rare?.policy == true) return;
		(el.rare ??= new EventTarget.TargetRare()).policy = true;
		of(el.ownerDocument).policies.push(Policy.parse(content, Meta, Enforce).meta());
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
		// (the parser's: as a check reaches them, Policies.until)
		if (el.localName == "meta" && @:privateAccess doc.parsing == 0) Policies.meta(el);
	}

	public function disconnected(el:Element)
		if (next != null) next.disconnected(el);

	public function adopted(el:Element, old:Document, now:Document)
		if (next != null) next.adopted(el, old, now);

	public function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>)
		if (next != null) next.attributeChanged(el, name, old, value, namespace);

	public function shadowDisabled(el:Element):Bool
		return next != null && next.shadowDisabled(el);
}
