package helder.js.dom;

import helder.engine.dom.AbortController;
import helder.engine.dom.AbortSignal;
import helder.engine.dom.CustomEvent;
import helder.engine.dom.DOMException;
import helder.engine.dom.DOMImplementation;
import helder.engine.dom.DOMTokenList;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.dom.EventTarget;
import helder.engine.dom.FocusEvent;
import helder.engine.dom.HTMLCollection;
import helder.engine.dom.KeyboardEvent;
import helder.engine.dom.MouseEvent;
import helder.engine.dom.NamedNodeMap;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.engine.dom.NodeList;
import helder.engine.dom.PointerEvent;
import helder.engine.dom.UIEvent;
import helder.engine.dom.WheelEvent;
import helder.engine.dom.InputEvent;
import helder.engine.dom.Window;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (the error event a listener's exception is reported with)
class ScriptError extends Event {
	public final message:String;
	public final error:Dynamic;
	public final filename:String;
	public final lineno:Int;
	public final colno:Int;

	public function new(message:String, error:Dynamic, filename = "", lineno = 0, colno = 0) {
		super("error", {cancelable: true});
		this.message = message;
		this.error = error;
		this.filename = filename;
		this.lineno = lineno;
		this.colno = colno;
	}
}

@:structInit
class Handler {
	public var fn:Dynamic;
	public var key:Dynamic;
}

// The DOM for a script (helder.js's programs): the global object is
// the window, `document` its document, and every helder.engine.dom object a
// script reaches is seen through its interface (Events, Nodes).
// Installed when a program names the DOM's globals (lower.Features).
@:access(helder.engine.dom.Event)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.EventTarget)
@:access(helder.engine.dom.Document)
@:access(helder.js.Builtins)
class Dom {
	public static var global:JsObject;
	public static var window:Window;
	public static var document:Document;
	// (the event being handled: window.event)
	public static var current:Dynamic = null;
	// (optional override for unqualified EventTarget calls when running inside a Worker realm)
	public static var defaultTarget:Null<Void->Null<EventTarget>> = null;

	// (told of a window or a worker's scope whose program ends, a page's left or a frame's removed: its connections closed)
	public static final unloads:Array<EventTarget->Void> = [];
	// (told of a document shown in place of another: Iframes)
	public static var adopted:Null<Document->Void> = null;
	// (runs a function as a window's own code: FrameScripts, where scripts run in frames)
	public static var enter:Null<(EventTarget, () -> Void) -> Void> = null;

	// what runs now: a frame's window or a worker's scope, else the program's window
	public static function scope():Null<EventTarget>
		return (defaultTarget == null ? null : defaultTarget()) ?? window;

	// the window whose script runs now
	public static function view():Window {
		var s = scope();
		return Std.isOfType(s, Window) ? cast s : window;
	}

	// its document
	public static function here():Document
		return documentOf(scope());

	public static function documentOf(s:Null<EventTarget>):Document
		return Std.isOfType(s, FrameWindow) ? (cast s : FrameWindow).document : document;

	// f as code of scope's: what it throws reported there
	public static function within(scope:Null<EventTarget>, f:() -> Void):Void
		if (enter == null || scope == null) f() else enter(scope, f);

	public static function unload(scope:Null<EventTarget>):Void
		for (f in unloads) f(scope);

	// (the classic script running: document.currentScript, its runner's (helder.js.eval.Scripts))
	public static var currentScript:Null<Element> = null;
	// ([LegacyUnforgeable] own location accessor on every Document instance, set by Locations.setup)
	public static var docLocation:Null<Accessor> = null;
	// (hook invoked when ShadowRoot.prototype is available, set by CustomElements.setup)
	public static var onShadowProto:Null<JsObject->Void> = null;
	static var shadowMade = -1;
	static var shadowProto:Null<JsObject> = null;
	static var protoCacheMade = -1;
	static var textProto:Null<JsObject> = null;
	static var commentProto:Null<JsObject> = null;
	static var fragProto:Null<JsObject> = null;
	static var attrProto:Null<JsObject> = null;
	static var nodeListProto:Null<JsObject> = null;
	static var htmlCollProto:Null<JsObject> = null;
	static var svgProtos:Null<Map<String, JsObject>> = null;
	static var svgProtosTags:Null<Map<String, String>> = null;

	static inline function syncProtoCache() {
		if (protoCacheMade != Bind.made) {
			protoCacheMade = Bind.made;
			textProto = proto("Text");
			commentProto = proto("Comment");
			fragProto = proto("DocumentFragment");
			attrProto = proto("Attr");
			nodeListProto = proto("NodeList");
			htmlCollProto = proto("HTMLCollection");
			svgProtos = null;
		}
	}

	public static function setup() {
		global = Builtins.globals.get("globalThis");
		Bind.domActive = true;
		wrap = object;
		// (a click a script dispatches activates as a user's does: HTML's activation behaviours)
		helder.engine.dom.HtmlActivation.use();
		Builtins.installEvents();
		Nodes.setup();
		Reflections.setup();
		Tables.setup();
		Observers.setup();
		Ranges.setup();
		var w = iface("Window", "EventTarget");
		var ee = iface("ErrorEvent", "Event", 1, (a, nt) -> {
			var d = dict(arg(a, 1));
			var e = new ScriptError(absent(member(d, "message")) ? "" : str(member(d, "message")), member(d, "error"),
				absent(member(d, "filename")) ? "" : str(member(d, "filename")), absent(member(d, "lineno")) ? 0 : ulong(member(d, "lineno")),
				absent(member(d, "colno")) ? 0 : ulong(member(d, "colno")));
			e.type = str(a[0]);
			e.bubbles = memberBool(d, "bubbles");
			e.cancelable = memberBool(d, "cancelable");
			e.composed = memberBool(d, "composed");
			var o = Events.object(e, protoFor(nt, "ErrorEvent"));
			e.script = o;
			return o;
		});
		attr(ee, "message", t -> self(t, ScriptError).message);
		attr(ee, "error", t -> self(t, ScriptError).error);
		attr(ee, "filename", t -> self(t, ScriptError).filename);
		attr(ee, "lineno", t -> int(self(t, ScriptError).lineno));
		attr(ee, "colno", t -> int(self(t, ScriptError).colno));
		for (name in Events.GLOBAL_HANDLERS) Events.handler(w, name, name.substr(2));
		for (name in Events.WINDOW_FORWARDED) Events.handler(w, name, name.substr(2));
		for (name in Events.POINTER_HANDLERS) Events.handler(w, name, name.substr(2));
		var parser = iface("DOMParser", null, 0, (_, nt) -> new JsDom(protoFor(nt, "DOMParser"), new Parser()));
		op(parser, "parseFromString", 2, (t, a) -> {
			self(t, Parser);
			var text = str(a[0]), type = str(a[1]);
			var d = switch type {
				case "text/html": helder.engine.dom.Dom.parse(text, null, false);
				case "text/xml" | "application/xml" | "application/xhtml+xml" | "image/svg+xml": helder.engine.dom.Dom.parseXml(text);
				case _: return error("TypeError", "The provided value '" + type + "' is not a valid enum value of type DOMParserSupportedType.");
			}
			d.url = document.url;
			return wrap(d);
		});

		// (nothing to stop: a document here is loaded before its scripts run)
		Builtins.globals.set("stop", Builtins.native("stop", 0, (_, _, _) -> undef()));
		helder.engine.dom.Serializer.xml = n -> helder.engine.dom.XmlSerializer.serialize(n);
		var serializer = iface("XMLSerializer", null, 0, (_, nt) -> new JsDom(protoFor(nt, "XMLSerializer"), new Serializer()));
		op(serializer, "serializeToString", 1, (t, a) -> {
			self(t, Serializer);
			return helder.engine.dom.XmlSerializer.serialize(of(a[0], Node, "Node"));
		});

		Promises.report = report;
		Builtins.named = named;
		Interop.host = x -> {
			var w = object(x);
			return w == x ? null : w;
		};
		Interop.unhost = o -> Std.isOfType(o, JsDom) ? (o : JsDom).target : null;
		document = new DOMImplementation().createHTMLDocument();
		// (the first window shows it: Page takes it)
		Document.pending = document;
		window = new Window(document);
		window.script = global;
		global.reproto(w);
		Builtins.globals.set("window", global);
		Builtins.globals.set("self", global);
		Builtins.globals.set("document", wrap(document));
		Builtins.publish();
		global.setOwn("event", new Accessor(Builtins.native("get event", 0, (_, _, _) -> current == null ? undef() : current),
			Builtins.native("set event", 1, (t, a, _) -> {
				if (Std.isOfType(t, JsObject)) (cast t : JsObject).setOwn("event", arg(a, 0), 0);
				return undef();
			})), 0);

		var perfObj = Builtins.globals.get("performance");
		if (Std.isOfType(perfObj, JsObject)) {
			var po:JsObject = cast perfObj;
			var perfProto = iface("Performance", "EventTarget");
			po.reproto(perfProto);
			var rawNow = po.getOwn("now");
			if (isCallable(rawNow)) po.setOwn("now", Builtins.native("now", 0, (t, _, _) -> Math.ffloor(num(call0(rawNow, t)) * 200) / 200));
		}
		Indexed.length = count;
		Indexed.item = item;
		Indexed.named = byName;
		Indexed.names = names;
		Indexed.overrides = o -> Std.isOfType((cast o : JsDom).target, Node);
	}

	// a document of the program's as the window's (a page whose scripts run, helder.js.eval.Scripts)
	public static function adopt(doc:Document) {
		unload(window);
		// (window.onload and the rest: the last window's listeners)
		globalHandlers.clear();
		document = doc;
		Document.pending = doc;
		window = new Window(doc);
		window.script = global;
		var d = wrap(doc);
		Builtins.globals.set("document", d);
		global.setOwn("document", d, Attr.HIDDEN);
		#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi" && helder.eval)
		helder.js.Bridge.syncDomGlobals(global);
		#end
		if (adopted != null) adopted(doc);
		#if (hxmc.dev || helder.devtools)
		DomAgent.install();
		helder.js.eval.Inspector.newDocument(doc);
		#end
	}

	// (other interfaces' indexed properties: a CSSStyleDeclaration's; null where the object is not theirs)
	public static final indexed:Array<Dynamic->Null<{length:Int, item:Int->Dynamic}>> = [];

	static function count(o:JsObject):Int {
		var x = (cast o : JsDom).target;
		if (Std.isOfType(x, NodeList)) return (cast x : NodeList).length;
		if (Std.isOfType(x, HTMLCollection)) return (cast x : HTMLCollection).length;
		if (Std.isOfType(x, NamedNodeMap)) return (cast x : NamedNodeMap).length;
		if (Std.isOfType(x, DOMTokenList)) return (cast x : DOMTokenList).length;
		for (f in indexed) {
			final r = f(x);
			if (r != null) return r.length;
		}
		return 0;
	}

	static function item(o:JsObject, i:Int):Dynamic {
		var x = (cast o : JsDom).target;
		if (Std.isOfType(x, NodeList)) {
			var n = (cast x : NodeList).item(i);
			return n == null ? undef() : (n.script != null ? n.script : wrap(n));
		}
		if (Std.isOfType(x, HTMLCollection)) {
			var n = (cast x : HTMLCollection).item(i);
			return n == null ? undef() : (n.script != null ? n.script : wrap(n));
		}
		if (Std.isOfType(x, NamedNodeMap)) {
			var n = (cast x : NamedNodeMap).item(i);
			return n == null ? undef() : (n.script != null ? n.script : wrap(n));
		}
		if (Std.isOfType(x, DOMTokenList)) return (cast x : DOMTokenList).item(i);
		for (f in indexed) {
			final r = f(x);
			if (r != null) return r.item(i);
		}
		return undef();
	}

	// (other interfaces' named properties: a form's controls by name; null where none is)
	public static final namedBy:Array<(x:Dynamic, name:String) -> Dynamic> = [];
	public static final namesOf:Array<Dynamic->Null<Array<String>>> = [];

	static function byName(o:JsObject, name:String):Dynamic {
		if (name == "" || StringTools.fastCodeAt(name, 0) == 0) return null;
		var x = (cast o : JsDom).target, v:Dynamic = null;
		if (Std.isOfType(x, NodeList) || Std.isOfType(x, DOMTokenList)) return null;
		if (Std.isOfType(x, HTMLCollection)) v = wrap((cast x : HTMLCollection).namedItem(name));
		else if (Std.isOfType(x, NamedNodeMap)) v = names(o).indexOf(name) < 0 ? null : wrap((cast x : NamedNodeMap).getNamedItem(name));
		else for (f in namedBy) if ((v = f(x, name)) != null) break;
		return v == null || !Indexed.overrides(o) && has(o.proto, name) ? null : v;
	}

	// (their names, in order, each once: getOwnPropertyNames')
	static function names(o:JsObject):Array<String> {
		var x = (cast o : JsDom).target, out:Array<String> = [];
		function add(n:Null<String>)
			if (n != null && n != "" && out.indexOf(n) < 0) out.push(n);
		if (Std.isOfType(x, HTMLCollection)) return collectionNames(x);
		if (Std.isOfType(x, NamedNodeMap)) {
			// (an HTML element's attributes are asked for in lowercase)
			for (a in (cast x : NamedNodeMap)) {
				var el = a.ownerElement;
				if (el.namespaceURI != Namespaces.HTML || !el.ownerDocument.isHTML || helder.engine.dom.Names.lower(a.name) == a.name) add(a.name);
			}
			return out;
		}
		for (f in namesOf) {
			var list = f(x);
			if (list != null) return list;
		}
		return out;
	}

	public static function collectionNames(c:HTMLCollection):Array<String> {
		var out:Array<String> = [];
		for (e in c) for (n in [e.id, e.namespaceURI == Namespaces.HTML ? e.getAttributeNS(null, "name") : null])
			if (n != null && n != "" && out.indexOf(n) < 0) out.push(n);
		return out;
	}

	// the object a script sees for a helder.engine.dom value
	static function object(x:Dynamic):Dynamic {
		if (onShadowProto != null && shadowMade != Bind.made) {
			shadowMade = Bind.made;
			shadowProto = proto("ShadowRoot");
			if (shadowProto != null) onShadowProto(shadowProto);
		}
		if (x == null) return null;
		if (Std.isOfType(x, Node)) {
			var n:Node = x;
			if (n.script != null) return n.script;
			var isIndexed = n.nodeType == Node.ELEMENT_NODE && {
				var el:Element = cast n;
				el.ns == Element.HTML && (el.tag == helder.engine.dom.Tags.FORM || el.tag == helder.engine.dom.Tags.SELECT);
			};
			var o = new JsDom(nodeProto(n), n, isIndexed);
			if (n.nodeType == Node.DOCUMENT_NODE && docLocation != null) o.setOwn("location", docLocation, Attr.LOCKED);
			return n.script = o;
		}
		if (Std.isOfType(x, Event)) {
			var e:Event = x;
			return e.script ?? (e.script = Events.object(e, eventProto(e)));
		}
		if (Std.isOfType(x, Window)) return (x : Window).script ?? Bind.wrapRegistered(x) ?? global;
		if (Std.isOfType(x, EventTarget)) {
			var t:EventTarget = x;
			if (t.script != null) return t.script;
			// (a registered interface's target first: a MessagePort, a MediaQueryList)
			final reg = Bind.wrapRegistered(x);
			if (reg != null) return reg;
			return t.script = new JsDom(proto(Std.isOfType(x, AbortSignal) ? "AbortSignal" : "EventTarget"), t);
		}
		if (Std.isOfType(x, NodeList)) {
			var l:NodeList = x;
			if (l.script != null) return l.script;
			syncProtoCache();
			return l.script = new JsDom(nodeListProto, l, true);
		}
		if (Std.isOfType(x, HTMLCollection)) {
			var l:HTMLCollection = x;
			if (l.script != null) return l.script;
			syncProtoCache();
			return l.script = new JsDom(htmlCollProto, l, true);
		}
		if (Std.isOfType(x, NamedNodeMap)) {
			var l:NamedNodeMap = x;
			return l.script ?? (l.script = new JsDom(proto("NamedNodeMap"), l, true));
		}
		if (Std.isOfType(x, DOMTokenList)) {
			var l:DOMTokenList = x;
			return l.script ?? (l.script = new JsDom(proto("DOMTokenList"), l, true));
		}
		if (Std.isOfType(x, DOMImplementation)) {
			var i:DOMImplementation = x;
			return i.script ?? (i.script = new JsDom(proto("DOMImplementation"), i));
		}
		if (Std.isOfType(x, helder.engine.dom.Range.AbstractRange)) return Ranges.object(x);
		if (Std.isOfType(x, DOMException)) return new JsDom(proto("DOMException"), x);
		if (Std.isOfType(x, AbortController)) return new JsDom(proto("AbortController"), x);
		final reg = Bind.wrapRegistered(x);
		if (reg != null) return reg;
		return x;
	}

	public static function register(object:Dynamic->Null<Dynamic>)
		Bind.register(object);

	public static function staticList(items:Array<Node>):Dynamic {
		syncProtoCache();
		var l = @:privateAccess new NodeList(null, items);
		var o = new JsDom(nodeListProto, l, true);
		l.script = o;
		return o;
	}

	static function nodeProto(n:Node):JsObject {
		var nt = n.nodeType;
		if (nt == Node.ELEMENT_NODE) {
			var e:Element = cast n;
			if (e.ns == Element.HTML && e.tag != helder.engine.dom.Tags.OTHER)
				return Bind.tagged[e.tag] ?? (Bind.tagged[e.tag] = proto(elementInterface(e)));
			if (e.ns == Element.SVG) {
				syncProtoCache();
				if (svgProtos == null || svgProtosTags != svgTags) {
					svgProtos = new Map();
					svgProtosTags = svgTags;
				}
				var sp = svgProtos.get(e.localName);
				if (sp != null) return sp;
				var ifaceName = svgTags != null ? (svgTags.get(e.localName) ?? "SVGElement")
					: (e.localName == "svg" ? "SVGSVGElement" : e.localName == "a" ? "SVGAElement" : "SVGElement");
				sp = proto(ifaceName);
				svgProtos.set(e.localName, sp);
				return sp;
			}
			return proto(elementInterface(e));
		}
		syncProtoCache();
		if (nt == Node.TEXT_NODE) return textProto;
		if (nt == Node.COMMENT_NODE) return commentProto;
		if (nt == Node.DOCUMENT_FRAGMENT_NODE)
			return @:privateAccess (cast n : helder.engine.dom.DocumentFragment).isShadow ? proto("ShadowRoot") : fragProto;
		if (nt == Node.ATTRIBUTE_NODE) return attrProto;
		return proto(switch nt {
			case Node.CDATA_SECTION_NODE: "CDATASection";
			case Node.PROCESSING_INSTRUCTION_NODE: "ProcessingInstruction";
			case Node.DOCUMENT_NODE: (cast n : Document).isHTML ? "HTMLDocument" : "XMLDocument";
			case Node.DOCUMENT_TYPE_NODE: "DocumentType";
			case _: "Node";
		});
	}

	static inline function eventProto(e:Event):JsObject
		return Events.eventProto(e);

	public static function tagInterface(localName:String):Null<String> {
		var name = TAGS.get(localName);
		if (name != null) return name;
		return PLAIN.indexOf(localName) >= 0 ? "HTMLElement" : null;
	}

	// (SVG's elements' interfaces: Svgs')
	public static var svgTags:Null<Map<String, String>> = null;

	static function elementInterface(e:Element):String {
		if (e.namespaceURI == Namespaces.SVG) return svgTags != null ? svgTags.get(e.localName) ?? "SVGElement" : e.localName == "svg" ? "SVGSVGElement" : e.localName == "a" ? "SVGAElement" : "SVGElement";
		if (e.namespaceURI == Namespaces.MATHML) return "MathMLElement";
		if (e.namespaceURI != Namespaces.HTML) return "Element";
		var name = TAGS.get(e.localName);
		if (name != null) return name;
		return PLAIN.indexOf(e.localName) >= 0 || e.localName.indexOf("-") > 0 ? "HTMLElement" : "HTMLUnknownElement";
	}

	public static function createEvent(name:String):Dynamic {
		var low = helder.engine.dom.Names.lower(name);
		if (low == "messageevent") {
			var mc = Builtins.globals.get("MessageEvent");
			if (mc != null) {
				var o = construct(mc, [""], mc);
				Event.uninitialized(self(o, Event));
				return o;
			}
		}
		var e:Event = switch low {
			case "event" | "events" | "htmlevents" | "svgevents": new Event("");
			case "customevent": new CustomEvent("");
			case "uievent" | "uievents": new UIEvent("");
			case "mouseevent" | "mouseevents": new MouseEvent("");
			case "dragevent": new Events.DragEvent("");
			case "keyboardevent": new KeyboardEvent("");
			case "focusevent": new FocusEvent("");
			case "compositionevent": new helder.engine.dom.CompositionEvent("");
			case "textevent": new Events.TextEvent("");
			case "hashchangeevent": new Events.HashChangeEvent("");
			case "beforeunloadevent": new Events.BeforeUnloadEvent("");
			case "storageevent": new Events.StorageEvent("");
			case "devicemotionevent": new Events.DeviceMotionEvent("");
			case "deviceorientationevent": new Events.DeviceOrientationEvent("");
			case "messageevent": new Event("");
			case _: throw new DOMException("The provided event type ('" + name + "') is invalid.", "NotSupportedError");
		}
		return wrap(Event.uninitialized(e));
	}

	// HTMLElement's click(): a synthetic click, not trusted (none for a disabled form control)
	public static function click(el:Element) {
		if (clicking.indexOf(el) >= 0 || @:privateAccess el.disabledControl() && helder.engine.dom.Forms.listed(el)) return;
		clicking.push(el);
		var e = new PointerEvent("click", {bubbles: true, cancelable: true, composed: true, pointerId: -1, pointerType: ""});
		try el.dispatch(e) catch (x:Dynamic) {
			clicking.remove(el);
			throw x;
		}
		clicking.remove(el);
	}

	static var clicking:Array<Element> = [];

	// an exception a listener threw: the window's error event, else the console
	// the window's named properties (HTML 7.2.2.3): the document's elements of that id, or of that name an embed's, a form's,
	// an img's or an object's; one an element, several a collection (no child navigables' names here)
	static function named(name:String):Dynamic {
		var doc = here();
		if (doc == null || name == "") return null;
		var hit:Dynamic = doc.windowNamed(name);
		if (hit == null) return null;
		if (hit != Document.MULTI_NAMED) return wrap(hit);
		return wrap(@:privateAccess new helder.engine.dom.HTMLCollection(doc, false,
			e -> e.id == name || e.ns == Element.HTML && Document.isWindowNamedTag(e.tag) && e.getAttribute("name") == name));
	}

	static var reporting = false;

	// (how many exceptions listeners threw: an IndexedDB transaction aborts by one of its own)
	public static var reported(default, null) = 0;

	// told of each one, as a line: its message and where it was thrown (a host's log of a page's errors)
	public static var uncaught:Null<String->Void> = null;

	public static function report(e:Dynamic) {
		reported++;
		if (reporting) return;
		reporting = true;
		try {
			helder.js.Inspect.report(e, false);
			var message = try Seed.text(isObject(e) ? getNamed(e, "message") : e) catch (_:Dynamic) "an exception";
			if (uncaught != null) uncaught(described(e, message));
			var ev = new ScriptError("Uncaught " + message, e);
			ev.isTrusted = true;
			var window = view();
			if (window == null || window.dispatch(ev)) Sys.stderr().writeString("Uncaught " + (try Seed.text(e) catch (_:Dynamic) message) + "\n");
		} catch (nested:Dynamic) {
			reporting = false;
			throw nested;
		}
		reporting = false;
	}

	// (what it is, as its stack begins (its type: a TypeError's), and the stack's first frame of the page's own)
	static function described(e:Dynamic, message:String):String {
		var stack = try isObject(e) ? Seed.text(getNamed(e, "stack")) : "" catch (_:Dynamic) "";
		var lines = stack.split("\n");
		var what = lines.length > 1 && !StringTools.startsWith(StringTools.trim(lines[0]), "at ") ? lines[0] : message;
		for (line in lines) {
			var at = StringTools.trim(line);
			if (StringTools.startsWith(at, "at ") && at.indexOf("<helder>") < 0) return 'Uncaught $what ($at)';
		}
		return 'Uncaught $what';
	}

	static final globalHandlers = new Map<String, Handler>();

	public static function handlers(t:Dynamic):Map<String, Handler> {
		if (!Std.isOfType(t, JsDom)) return globalHandlers;
		var o:JsDom = t;
		return o.handlers ?? (o.handlers = new Map());
	}

	public static final HTML_INTERFACES = helder.core.Embed.words([
		"HTMLAnchorElement", "HTMLAreaElement", "HTMLMediaElement", "HTMLBaseElement", "HTMLQuoteElement", "HTMLBodyElement", "HTMLBRElement",
		"HTMLButtonElement", "HTMLCanvasElement", "HTMLTableCaptionElement", "HTMLTableColElement", "HTMLDataElement", "HTMLDataListElement",
		"HTMLModElement", "HTMLDetailsElement", "HTMLDialogElement", "HTMLDivElement", "HTMLDListElement", "HTMLEmbedElement", "HTMLFieldSetElement",
		"HTMLFormElement", "HTMLHeadingElement", "HTMLHeadElement", "HTMLHRElement", "HTMLHtmlElement", "HTMLIFrameElement", "HTMLImageElement",
		"HTMLInputElement", "HTMLLabelElement", "HTMLLegendElement", "HTMLLIElement", "HTMLLinkElement", "HTMLMapElement", "HTMLMenuElement",
		"HTMLMetaElement", "HTMLMeterElement", "HTMLObjectElement", "HTMLOListElement", "HTMLOptGroupElement", "HTMLOptionElement",
		"HTMLOutputElement", "HTMLParagraphElement", "HTMLPictureElement", "HTMLPreElement", "HTMLProgressElement", "HTMLScriptElement",
		"HTMLSelectElement", "HTMLSlotElement", "HTMLSourceElement", "HTMLSpanElement", "HTMLStyleElement", "HTMLTableElement",
		"HTMLTableSectionElement", "HTMLTableCellElement", "HTMLTemplateElement", "HTMLTextAreaElement", "HTMLTimeElement", "HTMLTitleElement",
		"HTMLTableRowElement", "HTMLTrackElement", "HTMLUListElement", "HTMLFrameSetElement", "HTMLFrameElement", "HTMLMarqueeElement",
		"HTMLFontElement", "HTMLDirectoryElement", "HTMLParamElement", "HTMLSelectedContentElement", "HTMLUnknownElement"
	]);

	static final TAGS:Map<String, String> = helder.core.Embed.map([
		"a" => "HTMLAnchorElement", "area" => "HTMLAreaElement", "audio" => "HTMLAudioElement", "base" => "HTMLBaseElement",
		"blockquote" => "HTMLQuoteElement", "q" => "HTMLQuoteElement", "body" => "HTMLBodyElement", "br" => "HTMLBRElement",
		"button" => "HTMLButtonElement", "canvas" => "HTMLCanvasElement", "caption" => "HTMLTableCaptionElement", "col" => "HTMLTableColElement",
		"colgroup" => "HTMLTableColElement", "data" => "HTMLDataElement", "datalist" => "HTMLDataListElement", "del" => "HTMLModElement",
		"ins" => "HTMLModElement", "details" => "HTMLDetailsElement", "dialog" => "HTMLDialogElement", "div" => "HTMLDivElement",
		"dl" => "HTMLDListElement", "embed" => "HTMLEmbedElement", "fieldset" => "HTMLFieldSetElement", "form" => "HTMLFormElement",
		"h1" => "HTMLHeadingElement", "h2" => "HTMLHeadingElement", "h3" => "HTMLHeadingElement", "h4" => "HTMLHeadingElement",
		"h5" => "HTMLHeadingElement", "h6" => "HTMLHeadingElement", "head" => "HTMLHeadElement", "hr" => "HTMLHRElement",
		"html" => "HTMLHtmlElement", "iframe" => "HTMLIFrameElement", "img" => "HTMLImageElement", "input" => "HTMLInputElement",
		"label" => "HTMLLabelElement", "legend" => "HTMLLegendElement", "li" => "HTMLLIElement", "link" => "HTMLLinkElement",
		"map" => "HTMLMapElement", "menu" => "HTMLMenuElement", "meta" => "HTMLMetaElement", "meter" => "HTMLMeterElement",
		"object" => "HTMLObjectElement", "ol" => "HTMLOListElement", "optgroup" => "HTMLOptGroupElement", "option" => "HTMLOptionElement",
		"output" => "HTMLOutputElement", "p" => "HTMLParagraphElement", "picture" => "HTMLPictureElement", "pre" => "HTMLPreElement",
		"listing" => "HTMLPreElement", "xmp" => "HTMLPreElement", "progress" => "HTMLProgressElement", "script" => "HTMLScriptElement",
		"select" => "HTMLSelectElement", "slot" => "HTMLSlotElement", "source" => "HTMLSourceElement", "span" => "HTMLSpanElement",
		"style" => "HTMLStyleElement", "table" => "HTMLTableElement", "tbody" => "HTMLTableSectionElement", "thead" => "HTMLTableSectionElement",
		"tfoot" => "HTMLTableSectionElement", "td" => "HTMLTableCellElement", "th" => "HTMLTableCellElement", "template" => "HTMLTemplateElement",
		"textarea" => "HTMLTextAreaElement", "time" => "HTMLTimeElement", "title" => "HTMLTitleElement", "tr" => "HTMLTableRowElement",
		"track" => "HTMLTrackElement", "ul" => "HTMLUListElement", "video" => "HTMLVideoElement", "frameset" => "HTMLFrameSetElement",
		"frame" => "HTMLFrameElement", "marquee" => "HTMLMarqueeElement", "font" => "HTMLFontElement", "dir" => "HTMLDirectoryElement",
		"param" => "HTMLParamElement", "selectedcontent" => "HTMLSelectedContentElement"
	]);

	// (HTML's elements of no interface of their own)
	static final PLAIN = helder.core.Embed.words([
		"abbr", "address", "article", "aside", "b", "bdi", "bdo", "cite", "code", "dd", "dfn", "dt", "em", "figcaption", "figure", "footer",
		"header", "hgroup", "i", "kbd", "main", "mark", "nav", "noscript", "rp", "rt", "ruby", "s", "samp", "search", "section", "small",
		"strong", "sub", "summary", "sup", "u", "var", "wbr", "acronym", "basefont", "big", "center", "nobr", "noembed", "noframes",
		"plaintext", "rb", "rtc", "strike", "tt"
	]);
}

// (DOMParser's object: no state)
class Parser {
	public function new() {}
}

// (XMLSerializer's)
class Serializer {
	public function new() {}
}
