package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.Document;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (the window's Location: its document's URL)
class Place {
	public function new() {}

	public function url():Url
		return Url.parse(Dom.document.url) ?? Url.parse("about:blank");
}

// Location as a script sees it (HTML 7.2.4): window.location and
// document.location, one object, its parts read from the document's URL
// (WHATWG URL's, helder.core.url); href, assign and replace navigate
// through what shows the document (DocumentHost.navigate: a page's link
// followed), a part set is the URL with that part set; a fragment's
// change alone the document's URL, no navigation; hashchange at the window.
@:access(helder.js.Builtins)
class Locations {
	static var place:Null<Dynamic> = null;

	public static function setup() {
		var l = iface("Location", null);
		function url(t:Dynamic):Url
			return self(t, Place).url();
		attr(l, "href", t -> url(t).href(), (t, v) -> go(str(v), url(t)));
		attr(l, "origin", t -> url(t).origin());
		attr(l, "protocol", t -> url(t).scheme + ":", (t, v) -> part(t, x -> x.set(str(v) + ":", SchemeStart)));
		attr(l, "host", t -> {
			var x = url(t);
			return x.host == null ? "" : x.host + (x.port != null ? ":" + x.port : "");
		}, (t, v) -> part(t, x -> if (x.opaque == null) x.set(str(v), Host)));
		attr(l, "hostname", t -> url(t).host ?? "", (t, v) -> part(t, x -> if (x.opaque == null) x.set(str(v), Hostname)));
		attr(l, "port", t -> {
			var p = url(t).port;
			return p == null ? "" : Std.string(p);
		}, (t, v) -> part(t, x -> if (!x.cannotHaveCredentials()) {
			if (str(v) == "") x.port = null else x.set(str(v), Port);
		}));
		attr(l, "pathname", t -> url(t).pathname(), (t, v) -> part(t, x -> if (x.opaque == null) {
			x.path = [];
			x.set(str(v), PathStart);
		}));
		attr(l, "search", t -> {
			var q = url(t).query;
			return q == null || q == "" ? "" : "?" + q;
		}, (t, v) -> part(t, x -> {
			var s = str(v);
			if (StringTools.startsWith(s, "?")) s = s.substr(1);
			x.query = "";
			x.set(s, Query);
		}));
		attr(l, "hash", t -> {
			var f = url(t).fragment;
			return f == null || f == "" ? "" : "#" + f;
		}, (t, v) -> part(t, x -> {
			var s = str(v);
			if (StringTools.startsWith(s, "#")) s = s.substr(1);
			// (none: an empty hash on a URL without a fragment navigates nowhere)
			x.fragment = s == "" && x.fragment == null ? null : "";
			if (s != "") x.set(s, Fragment);
		}));
		op(l, "assign", 1, (t, a) -> {
			go(str(a[0]), url(t));
			return undef();
		});
		op(l, "replace", 1, (t, a) -> {
			go(str(a[0]), url(t));
			return undef();
		});
		op(l, "reload", 0, (t, _) -> {
			var host = Dom.document.host;
			if (host != null) host.navigate(url(t).href());
			return undef();
		});
		op(l, "toString", 0, (t, _) -> url(t).href());

		// (a bare location: the globals' (a script names it so), and the window's accessor)
		Builtins.globals.set("location", location());
		Dom.global.setOwn("location", new Accessor(Builtins.native("get location", 0, (_, _, _) -> location()), Builtins.native("set location", 1, (_, a, _) -> {
			go(str(arg(a, 0)), new Place().url());
			return undef();
		})), 0);
		attr(proto("Document"), "location", t -> self(t, Document) == Dom.document ? location() : null, (t, v) -> {
			if (self(t, Document) == Dom.document) go(str(v), new Place().url());
		});
		// (a node's base URL: its document's first <base href> against the document's URL, else that URL)
		attr(proto("Node"), "baseURI", t -> {
			var n = self(t, helder.engine.dom.Node), d = n.nodeType == helder.engine.dom.Node.DOCUMENT_NODE ? (cast n : Document) : n.ownerDocument;
			return d == null ? "about:blank" : base(d);
		});
		Events.handler(proto("Window"), "onhashchange", "hashchange");
		Events.handler(proto("Window"), "onpopstate", "popstate");
	}

	// (the window's one Location: its members its own, [LegacyUnforgeable], not configurable; its valueOf
	// Object's, its toPrimitive undefined)
	public static function base(d:Document):String {
		var u = Url.parse(d.url);
		var n:Null<helder.engine.dom.Node> = d.firstChild;
		while (n != null && u != null) {
			if (n.nodeType == helder.engine.dom.Node.ELEMENT_NODE) {
				var e:helder.engine.dom.Element = cast n;
				if (e.localName == "base" && e.namespaceURI == helder.engine.dom.Namespaces.HTML && e.hasAttribute("href")) {
					var r = Url.parse(e.getAttribute("href"), u);
					return r == null ? d.url : r.href();
				}
			}
			n = @:privateAccess helder.engine.dom.Node.following(n, d);
		}
		return d.url;
	}

	static function location():Dynamic {
		if (place != null) return place;
		var p = proto("Location"), o = new JsDom(p, new Place());
		for (k in ["href", "origin", "protocol", "host", "hostname", "port", "pathname", "search", "hash", "assign", "replace", "reload", "toString"]) {
			var v = p.getOwn(k);
			p.removeOwn(k);
			o.setOwn(k, v, Std.isOfType(v, Accessor) ? Attr.LOCKED : Attr.READONLY | Attr.LOCKED);
		}
		o.setOwn("valueOf", getNamed(Builtins.ObjectProto, "valueOf"), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		o.setOwn(Symbols.toPrimitive, undef(), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		return place = o;
	}

	// (a part set: the URL with it, navigated to; a TypeError where it does not parse)
	static function part(t:Dynamic, set:Url->Void) {
		var x = self(t, Place).url().copy();
		set(x);
		navigate(x, self(t, Place).url());
	}

	// (href set, assign, replace: url parsed against the document's base URL; a SyntaxError where it does not parse)
	static function go(text:String, base:Url) {
		var x = Url.parse(text, Url.parse(Locations.base(Dom.document)) ?? base);
		if (x == null) throw new helder.engine.dom.DOMException("Failed to set the 'href' property on 'Location': '" + text + "' is not a valid URL.", "SyntaxError");
		navigate(x, base);
	}

	// (a URL differing in its fragment alone: the document's URL, hashchange; else what shows it navigates)
	static function navigate(x:Url, from:Url) {
		var doc = Dom.document;
		if (x.fragment != null && x.href(true) == from.href(true)) {
			var old = from.href();
			doc.url = x.href();
			if (old != doc.url) {
				var e = new helder.engine.dom.Event("hashchange", {});
				@:privateAccess e.isTrusted = true;
				@:privateAccess Dom.window.dispatch(e);
			}
			return;
		}
		if (doc.host != null) doc.host.navigate(x.href());
	}
}
