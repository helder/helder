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

// (the window's History: session history state and URL updates via pushState / replaceState)
class SessionHistory {
	public var length:Int = 1;
	public var scrollRestoration:String = "auto";
	public var state:Dynamic = null;

	public function new() {}
}

class StringList {
	public function new() {}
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
	static var placeTarget:Null<Place> = null;
	static var origins:Null<Dynamic> = null;
	static var hist:Null<Dynamic> = null;

	public static function setup() {
		Builtins.installProxy();
		var dsl = iface("DOMStringList", null);
		attr(dsl, "length", t -> {
			self(t, StringList);
			return 0.0;
		});
		op(dsl, "item", 1, (t, _) -> {
			self(t, StringList);
			return null;
		});
		op(dsl, "contains", 1, (t, _) -> {
			self(t, StringList);
			return false;
		});
		origins = new JsDom(dsl, new StringList());

		var l = iface("Location", null);
		function placeOf(t:Dynamic):Place
			return t == place && placeTarget != null ? placeTarget : self(t, Place);
		function url(t:Dynamic):Url
			return placeOf(t).url();
		attr(l, "href", t -> url(t).href(), (t, v) -> go(str(v), url(t)));
		attr(l, "origin", t -> url(t).origin());
		attr(l, "protocol", t -> url(t).scheme + ":", (t, v) -> part(placeOf(t), x -> x.set(str(v) + ":", SchemeStart)));
		attr(l, "host", t -> {
			var x = url(t);
			return x.host == null ? "" : x.host + (x.port != null ? ":" + x.port : "");
		}, (t, v) -> part(placeOf(t), x -> if (x.opaque == null) x.set(str(v), Host)));
		attr(l, "hostname", t -> url(t).host ?? "", (t, v) -> part(placeOf(t), x -> if (x.opaque == null) x.set(str(v), Hostname)));
		attr(l, "port", t -> {
			var p = url(t).port;
			return p == null ? "" : Std.string(p);
		}, (t, v) -> part(placeOf(t), x -> if (!x.cannotHaveCredentials()) {
			if (str(v) == "") x.port = null else x.set(str(v), Port);
		}));
		attr(l, "pathname", t -> url(t).pathname(), (t, v) -> part(placeOf(t), x -> if (x.opaque == null) {
			x.path = [];
			x.set(str(v), PathStart);
		}));
		attr(l, "search", t -> {
			var q = url(t).query;
			return q == null || q == "" ? "" : "?" + q;
		}, (t, v) -> part(placeOf(t), x -> {
			var s = str(v);
			if (StringTools.startsWith(s, "?")) s = s.substr(1);
			if (s == "") x.query = null else {
				x.query = "";
				x.set(s, Query);
			}
		}));
		attr(l, "hash", t -> {
			var f = url(t).fragment;
			return f == null || f == "" ? "" : "#" + f;
		}, (t, v) -> part(placeOf(t), x -> {
			var s = str(v);
			if (StringTools.startsWith(s, "#")) s = s.substr(1);
			// (none: an empty hash on a URL without a fragment navigates nowhere)
			x.fragment = s == "" && x.fragment == null ? null : "";
			if (s != "") x.set(s, Fragment);
		}));
		attr(l, "ancestorOrigins", t -> {
			placeOf(t);
			return origins;
		});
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
		})), Attr.LOCKED);
		// ([LegacyUnforgeable] own location accessor on every Document instance, deduplicated getter/setter)
		Dom.docLocation = new Accessor(Builtins.native("get location", 0, (t, _, _) -> guard(() -> self(t, Document) == Dom.document ? location() : null)),
			Builtins.native("set location", 1, (t, a, _) -> guard(() -> {
				if (self(t, Document) == Dom.document) go(str(arg(a, 0)), new Place().url());
				return undef();
			})));
		var docObj:JsObject = wrap(Dom.document);
		docObj.setOwn("location", Dom.docLocation, Attr.LOCKED);

		// (History interface, HTML 7.2.5)
		var h = iface("History", null);
		inline function sh(t:Dynamic):SessionHistory
			return self(t, SessionHistory);
		attr(h, "length", t -> int(sh(t).length));
		attr(h, "scrollRestoration", t -> sh(t).scrollRestoration, (t, v) -> {
			var s = str(v);
			if (s == "auto" || s == "manual") sh(t).scrollRestoration = s;
		});
		attr(h, "state", t -> sh(t).state);
		op(h, "go", 0, (t, _) -> {
			sh(t);
			return undef();
		});
		op(h, "back", 0, (t, _) -> {
			sh(t);
			return undef();
		});
		op(h, "forward", 0, (t, _) -> {
			sh(t);
			return undef();
		});
		op(h, "pushState", 2, (t, a) -> {
			var s = sh(t);
			updateHistoryUrl(arg(a, 2));
			s.state = a[0];
			s.length++;
			return undef();
		});
		op(h, "replaceState", 2, (t, a) -> {
			var s = sh(t);
			updateHistoryUrl(arg(a, 2));
			s.state = a[0];
			return undef();
		});
		hist = new JsDom(h, new SessionHistory());
		Builtins.globals.set("history", hist);
		Dom.global.setOwn("history", new Accessor(Builtins.native("get history", 0, (_, _, _) -> hist), null), 0);

		// (a node's base URL: its document's first <base href> against the document's URL, else that URL)
		attr(proto("Node"), "baseURI", t -> {
			var n = self(t, helder.engine.dom.Node), d = n.nodeType == helder.engine.dom.Node.DOCUMENT_NODE ? (cast n : Document) : n.ownerDocument;
			return d == null ? "about:blank" : base(d);
		});
	}

	static function updateHistoryUrl(u:Dynamic) {
		if (absent(u) || u == null) return;
		var text = str(u);
		var cur = Url.parse(Dom.document.url) ?? Url.parse("about:blank");
		var next = Url.parse(text, cur);
		if (next == null) throw new helder.engine.dom.DOMException("Failed to execute 'replaceState' on 'History': A history state object with URL '" + text + "' cannot be created.", "SecurityError");
		if (next.origin() != cur.origin() && !(next.scheme == "about" && cur.scheme == "about"))
			throw new helder.engine.dom.DOMException("Failed to execute 'replaceState' on 'History': A history state object with URL '" + text + "' cannot be created in a document with origin '" + cur.origin() + "'.", "SecurityError");
		Dom.document.url = next.href();
	}

	// (the window's one Location: its members its own, [LegacyUnforgeable], not configurable; its valueOf
	// Object's, its toPrimitive undefined; [[PreventExtensions]] false per HTML 7.2.4.3)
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
		var p = proto("Location");
		placeTarget = new Place();
		var o = new JsDom(p, placeTarget);
		for (k in ["href", "origin", "protocol", "host", "hostname", "port", "pathname", "search", "hash", "ancestorOrigins", "assign", "replace", "reload", "toString"]) {
			var v = p.getOwn(k);
			p.removeOwn(k);
			o.setOwn(k, v, Std.isOfType(v, Accessor) ? Attr.LOCKED : Attr.READONLY | Attr.LOCKED);
		}
		o.setOwn("valueOf", getNamed(Builtins.ObjectProto, "valueOf"), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		o.setOwn(Symbols.toPrimitive, undef(), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		var proxyCtor = Builtins.globals.get("Proxy");
		var handler = new JsObject(Builtins.ObjectProto);
		handler.setOwn("preventExtensions", Builtins.native("preventExtensions", 1, (_, _, _) -> false));
		handler.setOwn("setPrototypeOf", Builtins.native("setPrototypeOf", 2, (_, a, _) -> same(arg(a, 1), p)));
		return place = construct(proxyCtor, [o, handler], proxyCtor);
	}

	// (a part set: the URL with it, navigated to; a TypeError where it does not parse)
	static function part(pl:Place, set:Url->Void) {
		var x = pl.url().copy();
		set(x);
		navigate(x, pl.url());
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
				var e = new Events.HashChangeEvent("hashchange", {}, old, doc.url);
				@:privateAccess e.isTrusted = true;
				@:privateAccess Dom.window.dispatch(e);
			}
			return;
		}
		if (doc.host != null) doc.host.navigate(x.href());
	}
}
