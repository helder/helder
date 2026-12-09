package helder.js.dom;

import helder.core.url.Url;
import helder.engine.dom.Document;
import helder.js.Lib.*;
import helder.js.Proxies.JsProxy;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a browsing context's Location backing store: main document or iframe document)
class Place {
	static final BLANK_URL:Url = Url.parse("about:blank");

	public var doc:Null<Document>;
	public var iframe:Null<helder.engine.dom.Element>;
	public var discarded:Bool = false;
	public var origins:Null<Dynamic> = null;
	// (a frame's: where its document navigates to)
	public var go:Null<String->Void> = null;
	public var history(get, null):Null<SessionHistory> = null;

	var cachedUrlStr:Null<String> = null;
	var cachedUrl:Null<Url> = null;
	var cachedHref:Null<String> = null;
	var cachedPathname:Null<String> = null;
	var cachedOrigin:Null<String> = null;

	function get_history():SessionHistory
		return history ??= new SessionHistory(this);

	public function new(?doc:Document, ?iframe:helder.engine.dom.Element) {
		this.doc = doc;
		this.iframe = iframe;
	}

	public function hasContext():Bool {
		if (discarded) return false;
		if (iframe != null && !iframe.isConnected) {
			discarded = true;
			return false;
		}
		return true;
	}

	public function activeDoc():Document
		return doc != null ? doc : Dom.document;

	public function url():Url {
		if (!hasContext()) return BLANK_URL;
		var raw = activeDoc().url;
		if (cachedUrl != null && raw == cachedUrlStr) return cachedUrl;
		cachedUrlStr = raw;
		cachedHref = null;
		cachedPathname = null;
		cachedOrigin = null;
		return cachedUrl = Url.parse(raw) ?? BLANK_URL;
	}

	public function href():String {
		if (!hasContext()) return "about:blank";
		var u = url();
		return cachedHref ??= u.href();
	}

	public function pathname():String {
		if (!hasContext()) return "blank";
		var u = url();
		return cachedPathname ??= u.pathname();
	}

	public function origin():String {
		if (!hasContext()) return "null";
		var u = url();
		return cachedOrigin ??= u.origin();
	}
}

// (a window's History: its document's entries, by pushState, replaceState and its fragments; another document
// starts afresh, what it came from its host's)
class SessionHistory {
	public var scrollRestoration:String = "auto";
	public var length(get, never):Int;
	public var state(get, never):Dynamic;

	public final place:Place;

	var doc:Null<Document> = null;
	var entries:Array<{url:String, state:Dynamic}> = [];
	var at = 0;

	public function new(place:Place)
		this.place = place;

	function current() {
		var d = place.activeDoc();
		if (d == doc) return;
		doc = d;
		entries = [{url: d.url, state: null}];
		at = 0;
	}

	function get_length():Int {
		current();
		return entries.length;
	}

	function get_state():Dynamic {
		current();
		return entries[at].state;
	}

	// (the document's URL changed to url)
	public function set(url:String, state:Dynamic, push:Bool) {
		current();
		if (push) entries.resize(++at);
		entries[at] = {url: url, state: state};
		doc.url = url;
	}

	// the entry by away shown: where its document was
	public function traverse(by:Int) {
		current();
		var e = entries[at + by];
		if (e == null || by == 0) return;
		at += by;
		var old = doc.url;
		doc.url = e.url;
		moved(old);
	}

	// (popstate, then hashchange where the fragment alone changed)
	public function moved(old:String) {
		var w = doc.defaultView, now = doc.url;
		if (w == null) return;
		fire(w, new Events.PopStateEvent("popstate", {}, state));
		var a = Url.parse(old), b = Url.parse(now);
		if (a != null && b != null && a.fragment != b.fragment && a.href(true) == b.href(true)) fire(w, new Events.HashChangeEvent("hashchange", {}, old, now));
	}

	static function fire(w:helder.engine.dom.Window, e:helder.engine.dom.Event) {
		@:privateAccess e.isTrusted = true;
		Dom.within(w, () -> @:privateAccess w.dispatch(e));
	}
}

class StringList {
	public var items:Array<String>;

	public function new(?items:Array<String>) {
		this.items = items ?? [];
	}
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
	static var locMembers:Array<{k:String, v:Dynamic, flags:Int}> = [];
	static var origins:Null<Dynamic> = null;
	static var hist:Null<Dynamic> = null;

	public static function setup() {
		Builtins.installProxy();
		helder.engine.dom.HtmlActivation.followLink = el -> {
			var href = el.getAttribute("href");
			if (href == null) return;
			var doc = el.ownerDocument;
			if (doc == null) return;
			var fromFrame:Null<FrameWindow> = doc == Dom.document ? null : Iframes.windowOf(doc);
			if (doc != Dom.document && fromFrame == null) return;
			helder.engine.dom.HtmlActivation.followed = el;
			var cur = Url.parse(doc.url) ?? Url.parse("about:blank");
			var targetUrl = Url.parse(href, Url.parse(Locations.base(doc)) ?? cur, doc.characterSet);
			if (targetUrl == null) return;
			// (a javascript: link's script, run in its own window; a string it gives replaces no document)
			if (targetUrl.scheme == "javascript") {
				if (helder.engine.dom.Policies.navigation(doc, el, targetUrl.href(), "other")) return;
				var code = decoded(targetUrl.href().substr("javascript:".length));
				Builtins.navigated.push(code);
				if (fromFrame != null && fromFrame.script != null) call((fromFrame.script : JsObject).getOwn("setTimeout"), undef(), [code, 0.0]);
				else if (fromFrame == null) call(Builtins.globals.get("setTimeout"), undef(), [Builtins.native("", 0, (_, _, _) -> {
					var run = Builtins.globals.get("eval");
					if (doc == Dom.document && isCallable(run)) call(run, undef(), [code]);
					return undef();
				}), 0.0]);
				return;
			}
			if (el.hasAttribute("download")) {
				if (Dom.document.host != null) Dom.document.host.navigate(targetUrl.href(), el);
				return;
			}
			var target = el.getAttribute("target") ?? "";
			if (target == "") target = doc.baseTarget();
			var low = target.toLowerCase();
			if (low == "_blank") {
				if (Dom.document.host != null) Dom.document.host.navigate(targetUrl.href(), el);
				return;
			}
			if (low == "" || low == "_self") {
				if (fromFrame != null) Iframes.link(fromFrame, targetUrl, el)
				else if (placeTarget != null) navigatePlace(placeTarget, targetUrl, placeTarget.url(), false, el);
				return;
			}
			if (low == "_top") {
				if (placeTarget != null) navigatePlace(placeTarget, targetUrl, placeTarget.url(), false, el);
				return;
			}
			if (low == "_parent") {
				if (fromFrame != null && Std.isOfType(fromFrame.parent, FrameWindow)) {
					var pw:FrameWindow = cast fromFrame.parent;
					Iframes.link(pw, targetUrl, el);
				} else if (placeTarget != null) navigatePlace(placeTarget, targetUrl, placeTarget.url(), false, el);
				return;
			}
			var named = Iframes.findNamed(target, fromFrame);
			if (named != null) {
				Iframes.link(named, targetUrl, el);
				return;
			}
			var topName:Dynamic = Dom.global.getOwn("name");
			if (Std.isOfType(topName, String) && (topName : String) == target) {
				if (placeTarget != null) navigatePlace(placeTarget, targetUrl, placeTarget.url(), false, el);
			} else if (Dom.document.host != null) {
				Dom.document.host.navigate(targetUrl.href(), el);
			} else if (placeTarget != null) {
				navigatePlace(placeTarget, targetUrl, placeTarget.url(), false, el);
			}
		};
		var dsl = iface("DOMStringList", null);
		attr(dsl, "length", t -> int(self(t, StringList).items.length));
		op(dsl, "item", 1, (t, a) -> {
			var list = self(t, StringList).items;
			var n = num(a[0]);
			var i = Math.isNaN(n) || !Math.isFinite(n) ? 0 : (Std.int(n) >>> 0);
			return i >= 0 && i < list.length ? list[i] : null;
		});
		op(dsl, "contains", 1, (t, a) -> self(t, StringList).items.indexOf(str(a[0])) >= 0);
		dsl.setOwn(Symbols.iterator, Builtins.ArrayProto.getOwn(Symbols.iterator), Attr.HIDDEN);
		origins = new JsDom(dsl, new StringList());

		var l = iface("Location", null);
		function placeOf(t:Dynamic):Place {
			if (t == place && placeTarget != null) return placeTarget;
			return self(Std.isOfType(t, JsProxy) ? (t : JsProxy).parts.target : t, Place);
		}
		function url(t:Dynamic):Url
			return placeOf(t).url();
		fastAttr(l, "href", t -> placeOf(t).href(), (t, v) -> {
			var pl = placeOf(t);
			var s = str(v);
			if (!pl.hasContext()) return;
			goPlace(pl, s);
		});
		readAttr(l, "origin", t -> placeOf(t).origin());
		fastAttr(l, "protocol", t -> url(t).scheme + ":", (t, v) -> {
			var pl = placeOf(t);
			var s = str(v);
			if (!pl.hasContext()) return;
			var from = pl.url();
			var x = from.copy();
			if (!x.set(s + ":", SchemeStart))
				throw new helder.engine.dom.DOMException("Failed to set the 'protocol' property on 'Location': The scheme '" + s + "' is not valid.", "SyntaxError");
			if (x.scheme != "http" && x.scheme != "https") return;
			navigatePlace(pl, x, from);
		});
		fastAttr(l, "host", t -> {
			var x = url(t);
			return x.host == null ? "" : x.host + (x.port != null ? ":" + x.port : "");
		}, (t, v) -> part(placeOf(t), x -> if (x.opaque == null) x.set(str(v), Host)));
		fastAttr(l, "hostname", t -> url(t).host ?? "", (t, v) -> part(placeOf(t), x -> if (x.opaque == null) x.set(str(v), Hostname)));
		fastAttr(l, "port", t -> {
			var p = url(t).port;
			return p == null ? "" : Std.string(p);
		}, (t, v) -> part(placeOf(t), x -> if (!x.cannotHaveCredentials()) {
			var s = str(v);
			if (s == "") x.port = null else x.set(s, Port);
		}));
		fastAttr(l, "pathname", t -> placeOf(t).pathname(), (t, v) -> part(placeOf(t), x -> if (x.opaque == null) {
			x.path = [];
			x.set(str(v), PathStart);
		}));
		fastAttr(l, "search", t -> {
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
		fastAttr(l, "hash", t -> {
			var f = url(t).fragment;
			return f == null || f == "" ? "" : "#" + f;
		}, (t, v) -> part(placeOf(t), x -> {
			var s = str(v);
			if (StringTools.startsWith(s, "#")) s = s.substr(1);
			// (none: an empty hash on a URL without a fragment navigates nowhere)
			x.fragment = s == "" && x.fragment == null ? null : "";
			if (s != "") x.set(s, Fragment);
		}));
		readAttr(l, "ancestorOrigins", t -> {
			var pl = placeOf(t);
			if (!pl.hasContext()) {
				if (pl.origins == null) pl.origins = new JsDom(dsl, new StringList());
				return pl.origins;
			}
			return pl.origins != null ? pl.origins : origins;
		});
		op(l, "assign", 1, (t, a) -> {
			var pl = placeOf(t);
			var s = str(a[0]);
			if (pl.hasContext()) goPlace(pl, s);
			return undef();
		});
		op(l, "replace", 1, (t, a) -> {
			var pl = placeOf(t);
			var s = str(a[0]);
			if (pl.hasContext()) goPlace(pl, s, true);
			return undef();
		});
		op(l, "reload", 0, (t, _) -> {
			reload(placeOf(t));
			return undef();
		});
		plainOp(l, "toString", 0, (t, _) -> placeOf(t).href());

		// Move [LegacyUnforgeable] Location members off Location.prototype so every Location instance owns them
		locMembers = [];
		for (k in "href origin protocol host hostname port pathname search hash ancestorOrigins assign replace reload toString".split(" ")) {
			var v = l.getOwn(k);
			l.removeOwn(k);
			locMembers.push({k: k, v: v, flags: Std.isOfType(v, Accessor) ? Attr.LOCKED : Attr.READONLY | Attr.LOCKED});
		}

		// (a bare location: the globals' (a script names it so), and the window's accessor)
		Builtins.globals.set("location", location());
		Dom.global.setOwn("location", new Accessor(Builtins.native("get location", 0, (_, _, _) -> location()), Builtins.native("set location", 1, (_, a, _) -> {
			goPlace(placeOf(location()), str(arg(a, 0)));
			return undef();
		})), Attr.LOCKED);
		// ([LegacyUnforgeable] own location accessor on every Document instance, deduplicated getter/setter)
		Dom.docLocation = new Accessor(Builtins.native("get location", 0, (t, _, _) -> guard(() -> self(t, Document) == Dom.document ? location() : null)),
			Builtins.native("set location", 1, (t, a, _) -> guard(() -> {
				if (self(t, Document) == Dom.document) goPlace(placeOf(location()), str(arg(a, 0)));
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
		function traverse(t:Dynamic, by:Int):Dynamic {
			var s = sh(t);
			return call(Builtins.globals.get("setTimeout"), undef(), [Builtins.native("", 0, (_, _, _) -> {
				s.traverse(by);
				return undef();
			})]);
		}
		op(h, "go", 0, (t, a) -> {
			var s = sh(t), by = absent(arg(a, 0)) ? 0 : Std.int(toInt32(arg(a, 0)));
			if (by == 0) reload(s.place) else traverse(t, by);
			return undef();
		});
		op(h, "back", 0, (t, _) -> {
			traverse(t, -1);
			return undef();
		});
		op(h, "forward", 0, (t, _) -> {
			traverse(t, 1);
			return undef();
		});
		op(h, "pushState", 2, (t, a) -> {
			updateHistory(sh(t), a, true);
			return undef();
		});
		op(h, "replaceState", 2, (t, a) -> {
			updateHistory(sh(t), a, false);
			return undef();
		});
		hist = new JsDom(h, placeOf(location()).history);
		Builtins.globals.set("history", hist);
		Dom.global.setOwn("history", new Accessor(Builtins.native("get history", 0, (_, _, _) -> hist), null), 0);

		// (a node's base URL: its document's first <base href> against the document's URL, else that URL)
		attr(proto("Node"), "baseURI", t -> {
			var n = self(t, helder.engine.dom.Node), d = n.nodeType == helder.engine.dom.Node.DOCUMENT_NODE ? (cast n : Document) : n.ownerDocument;
			return d == null ? "about:blank" : base(d);
		});
	}

	static function reload(pl:Place) {
		if (!pl.hasContext()) return;
		var href = pl.url().href(), host = pl.activeDoc().host;
		if (pl.go != null) pl.go(href) else if (host != null) host.navigate(href);
	}

	// a frame's Location, for its window and its documents
	public static function ofFrame(pl:Place):Accessor {
		var loc = makeLocation(pl);
		return new Accessor(Builtins.native("get location", 0, (_, _, _) -> loc), Builtins.native("set location", 1, (_, a, _) -> guard(() -> {
			goPlace(pl, str(arg(a, 0)));
			return undef();
		})));
	}

	// a frame's History
	public static function historyOf(pl:Place):Dynamic
		return new JsDom(proto("History"), pl.history);

	static function updateHistory(s:SessionHistory, a:Array<Dynamic>, push:Bool) {
		var u:Dynamic = arg(a, 2), doc = s.place.activeDoc();
		if (absent(u) || u == null) return s.set(doc.url, a[0], push);
		var text = str(u);
		var cur = Url.parse(doc.url) ?? Url.parse("about:blank");
		var next = Url.parse(text, Url.parse(base(doc)) ?? cur);
		if (next == null) throw new helder.engine.dom.DOMException("Failed to execute 'replaceState' on 'History': A history state object with URL '" + text + "' cannot be created.", "SecurityError");
		if (next.origin() != cur.origin() && !(next.scheme == "about" && cur.scheme == "about"))
			throw new helder.engine.dom.DOMException("Failed to execute 'replaceState' on 'History': A history state object with URL '" + text + "' cannot be created in a document with origin '" + cur.origin() + "'.", "SecurityError");
		s.set(next.href(), a[0], push);
	}

	// (the window's one Location: its members its own, [LegacyUnforgeable], not configurable; its valueOf
	// Object's, its toPrimitive undefined; [[PreventExtensions]] false per HTML 7.2.4.3)
	public static function base(d:Document):String {
		var own = d.fallbackBaseUrl ?? d.url;
		if (!@:privateAccess Document.based) return own;
		var u = Url.parse(own);
		var n:Null<helder.engine.dom.Node> = d.firstChild;
		while (n != null && u != null) {
			if (n.nodeType == helder.engine.dom.Node.ELEMENT_NODE) {
				var e:helder.engine.dom.Element = cast n;
				if (e.localName == "base" && e.namespaceURI == helder.engine.dom.Namespaces.HTML && e.hasAttribute("href")) {
					var r = Url.parse(e.getAttribute("href"), u);
					// (base-uri: HTML's set the frozen base URL, blocked the fallback's)
					return r == null || d.csp != null && helder.engine.dom.Policies.base != null && helder.engine.dom.Policies.base(e, r.href()) ? own : r.href();
				}
			}
			n = @:privateAccess helder.engine.dom.Node.following(n, d);
		}
		return own;
	}

	static function makeLocation(pl:Place):Dynamic {
		var p = proto("Location");
		var o = new JsDom(p, pl);
		for (m in locMembers) o.setOwn(m.k, m.v, m.flags);
		o.setOwn("valueOf", getNamed(Builtins.ObjectProto, "valueOf"), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		o.setOwn(Symbols.toPrimitive, undef(), Attr.HIDDEN | Attr.READONLY | Attr.LOCKED);
		var proxyCtor = Builtins.globals.get("Proxy");
		var handler = new JsObject(Builtins.ObjectProto);
		handler.setOwn("preventExtensions", Builtins.native("preventExtensions", 1, (_, _, _) -> false));
		handler.setOwn("setPrototypeOf", Builtins.native("setPrototypeOf", 2, (_, a, _) -> same(arg(a, 1), p)));
		return construct(proxyCtor, [o, handler], proxyCtor);
	}

	static function location():Dynamic {
		if (place != null) return place;
		placeTarget = new Place();
		return place = makeLocation(placeTarget);
	}

	// (a part set: the URL with it, navigated to; no-op when browsing context is discarded)
	static function part(pl:Place, set:Url->Void) {
		if (!pl.hasContext()) return;
		var from = pl.url();
		var x = from.copy();
		set(x);
		navigatePlace(pl, x, from);
	}

	static function goPlace(pl:Place, text:String, replace = false) {
		if (!pl.hasContext()) return;
		var doc = pl.activeDoc();
		var baseUrl = Url.parse(Locations.base(doc)) ?? pl.url();
		var x = Url.parse(text, baseUrl);
		if (x == null) throw new helder.engine.dom.DOMException("Failed to set the 'href' property on 'Location': '" + text + "' is not a valid URL.", "SyntaxError");
		navigatePlace(pl, x, pl.url(), replace);
	}

	// a link followed in a frame
	public static function follow(pl:Place, href:String) {
		var x = Url.parse(href, Url.parse(base(pl.activeDoc())) ?? pl.url());
		if (x != null && pl.hasContext()) navigatePlace(pl, x, pl.url());
	}

	static function decoded(s:String):String
		return try StringTools.urlDecode(StringTools.replace(s, "+", "%2B")) catch (_:Dynamic) s;

	// (what a fragment names shown: an id, an <a name>, else the top for none and "top")
	static function reach(doc:Document, fragment:String) {
		if (doc.host == null) return;
		var name = decoded(fragment);
		var el = doc.getElementById(fragment) ?? doc.getElementById(name);
		if (el == null && name != "") {
			var named = doc.getElementsByName(name);
			for (i in 0...named.length) {
				var n:helder.engine.dom.Element = cast named.item(i);
				if (n.localName != "a") continue;
				el = n;
				break;
			}
		}
		if (el == null && (name == "" || name.toLowerCase() == "top")) el = doc.documentElement;
		if (el != null) doc.host.scrollIntoView(el, "start", "nearest", false);
	}

	// (a URL differing in its fragment alone: the document's URL, popstate, hashchange; else what shows it navigates)
	public static function navigatePlace(pl:Place, x:Url, from:Url, replace = false, ?source:helder.engine.dom.Element) {
		var doc = pl.activeDoc();
		if (x.fragment != null && x.href(true) == from.href(true)) {
			var old = from.href(), now = x.href();
			if (old != now) {
				pl.history.set(now, null, !replace);
				pl.history.moved(old);
			}
			if (old != now || source != null) reach(doc, x.fragment);
			return;
		}
		if (pl.go != null) pl.go(x.href()) else if (pl.iframe == null && doc.host != null) doc.host.navigate(x.href(), source);
	}
}
