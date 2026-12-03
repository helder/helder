package helder.js.dom;

import helder.engine.dom.CustomHooks;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a custom element definition: its name, constructor, prototype, lifecycle callbacks, observed attributes, construction stack)
class Definition {
	public final name:String;
	public final ctor:Dynamic;
	public final proto:Dynamic;
	public final connected:Dynamic;
	public final disconnected:Dynamic;
	public final adopted:Dynamic;
	public final attributeChanged:Dynamic;
	public final observed:Array<String>;
	// (disabledFeatures' "shadow": attachShadow refused)
	public var disableShadow = false;
	// (the elements being upgraded: the last the one the constructor's HTMLElement() returns; null once it has)
	public final stack:Array<Null<Element>> = [];

	public function new(name, ctor, proto, connected, disconnected, adopted, attributeChanged, observed) {
		this.name = name;
		this.ctor = ctor;
		this.proto = proto;
		this.connected = connected;
		this.disconnected = disconnected;
		this.adopted = adopted;
		this.attributeChanged = attributeChanged;
		this.observed = observed;
	}
}

// (customElements: a window's registry)
class Registry {
	public function new() {}
}

// Custom elements as a script sees them (HTML 4.13): the window's
// CustomElementRegistry (define, get, getName, whenDefined, upgrade);
// autonomous custom elements constructed by createElement or `new`,
// HTMLElement's constructor theirs; elements parsed before their
// definition upgraded when it comes, or as they are connected; their
// connectedCallback, disconnectedCallback, adoptedCallback and
// attributeChangedCallback (of observedAttributes) queued as the DOM
// changes (helder.engine.dom.CustomHooks) and run as the operation that
// made them ends, CEReactions'. Customized built-in elements (is=) and
// shadow roots are not here yet.
@:access(helder.js.Builtins)
class CustomElements implements CustomHooks {
	static final byName = new Map<String, Definition>();
	static final byCtor = new haxe.ds.ObjectMap<Dynamic, Definition>();
	// (an element's custom element state: its definition once custom; FAILED a failed upgrade's)
	static final states = new haxe.ds.ObjectMap<Element, Definition>();
	static final failed = new haxe.ds.ObjectMap<Element, Bool>();
	static final waiting = new Map<String, Array<Dynamic>>();
	// (the reactions queued: each an element's, so a failed upgrade's own are dropped)
	static final queue:Array<{el:Element, f:() -> Void}> = [];
	static var running = false;
	static var registry:Dynamic;

	function new() {}

	public static function setup() {
		Element.custom = new CustomElements();
		Bind.reactions = run;
		Nodes.constructing = construct;
		Nodes.creating = create;
		var r = iface("CustomElementRegistry", null);
		op(r, "define", 2, (t, a) -> {
			define(str(a[0]), a[1], arg(a, 2));
			return undef();
		});
		op(r, "get", 1, (t, a) -> {
			var d = byName.get(str(a[0]));
			return d == null ? undef() : d.ctor;
		});
		op(r, "getName", 1, (t, a) -> {
			var d = byCtor.get(a[0]);
			return d == null ? null : d.name;
		});
		op(r, "whenDefined", 1, (t, a) -> whenDefined(str(a[0])));
		op(r, "upgrade", 1, (t, a) -> {
			var root = of(a[0], Node, "Node");
			var n:Null<Node> = root;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) tryUpgrade(cast n);
				n = @:privateAccess Node.following(n, root);
			}
			return undef();
		});
		registry = new JsDom(r, new Registry());
		Builtins.globals.set("customElements", registry);
		Dom.global.setOwn("customElements", registry, Attr.HIDDEN);
	}

	// (the reactions queued, each in turn; one's error reported, the rest run)
	static function run() {
		if (running) return;
		running = true;
		while (queue.length > 0) {
			var r = queue.shift();
			try r.f() catch (e:Dynamic) Dom.report(e);
		}
		running = false;
	}

	// a valid custom element name (HTML 4.13.2): a lowercase ASCII letter, a dash, no uppercase, not a reserved name
	public static inline function valid(name:String):Bool
		return Element.validCustomName(name);

	static function define(name:String, ctor:Dynamic, options:Dynamic) {
		if (!isConstructor(ctor)) error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': The provided value is not a constructor.");
		if (!valid(name)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': \"" + name + "\" is not a valid custom element name", "SyntaxError");
		if (byName.exists(name)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': the name \"" + name + "\" has already been used with this registry", "NotSupportedError");
		if (byCtor.exists(ctor)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': this constructor has already been used with this registry", "NotSupportedError");
		var ext = options != null && !absent(options) ? getNamed(options, "extends") : undef();
		if (!absent(ext)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': customized built-in elements are not supported", "NotSupportedError");
		var proto = getNamed(ctor, "prototype");
		if (!isObject(proto)) error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': The prototype is not an object.");
		inline function callback(name:String):Dynamic {
			var f = getNamed(proto, name);
			if (absent(f)) return null;
			if (!isCallable(f)) return error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': " + name + " is not a function.");
			return f;
		}
		var connected = callback("connectedCallback"), disconnected = callback("disconnectedCallback"), adopted = callback("adoptedCallback"),
			changed = callback("attributeChangedCallback");
		var observed:Array<String> = [];
		if (changed != null) {
			var list = getNamed(ctor, "observedAttributes");
			if (!absent(list)) observed = [for (x in Bind.sequence(list)) str(x)];
		}
		var disabled = getNamed(ctor, "disabledFeatures");
		var features = absent(disabled) ? [] : [for (x in Bind.sequence(disabled)) str(x)];
		var formAssociated = bool(getNamed(ctor, "formAssociated"));
		if (formAssociated) for (n in ["formAssociatedCallback", "formResetCallback", "formDisabledCallback", "formStateRestoreCallback"]) callback(n);
		var d = new Definition(name, ctor, proto, connected, disconnected, adopted, changed, observed);
		d.disableShadow = features.contains("shadow");
		byName.set(name, d);
		byCtor.set(ctor, d);
		// (the document's elements of this name, in shadow-including tree order: upgraded)
		@:privateAccess Node.eachShadowIncluding(Dom.document, e -> if (e.localName == name && e.namespaceURI == Namespaces.HTML) {
			final el = e;
			queue.push({el: el, f: () -> upgrade(el, d)});
		});
		var w = waiting.get(name);
		if (w != null) {
			waiting.remove(name);
			for (resolve in w) call1(resolve, undef(), ctor);
		}
	}

	static function whenDefined(name:String):Dynamic {
		var ctor = Builtins.globals.get("Promise");
		if (!valid(name)) return callNamed(ctor, "reject", [wrap(new DOMException("\"" + name + "\" is not a valid custom element name", "SyntaxError"))]);
		var d = byName.get(name);
		if (d != null) return callNamed(ctor, "resolve", [d.ctor]);
		var resolveFn:Dynamic = null;
		var p = construct_(ctor, [Builtins.native("", 2, (_, a, _) -> {
			resolveFn = a[0];
			return undef();
		})]);
		var list = waiting.get(name);
		if (list == null) waiting.set(name, list = []);
		list.push(resolveFn);
		return p;
	}

	static inline function construct_(c:Dynamic, args:Array<Dynamic>):Dynamic
		return helder.js.Lib.construct(c, args, c);

	// HTMLElement's constructor, a custom element's (new.target its definition's): a new element, or the one upgraded
	static function construct(nt:Dynamic):Dynamic {
		var d = byCtor.get(nt);
		if (d == null) return error("TypeError", "Illegal constructor");
		var proto:JsObject = getNamed(nt, "prototype");
		if (d.stack.length == 0) {
			var el = Dom.document.createElementNS(Namespaces.HTML, d.name);
			states.set(el, d);
			var o = new JsDom(proto, el);
			el.script = o;
			return o;
		}
		var el = d.stack[d.stack.length - 1];
		if (el == null) throw new DOMException("This instance is already constructed", "InvalidStateError");
		var o:JsObject = wrap(el);
		o.reproto(proto);
		d.stack[d.stack.length - 1] = null;
		return o;
	}

	// createElement of a defined name: its constructor's element, checked
	static function create(doc:Document, name:String):Null<Dynamic> {
		var local = @:privateAccess doc.isHTML ? helder.engine.dom.Names.lower(name) : name;
		var d = byName.get(local);
		if (d == null || doc != Dom.document) return null;
		try {
			var o = construct_(d.ctor, []);
			if (!Std.isOfType(o, JsDom) || !Std.isOfType((o : JsDom).target, Element))
				return error("TypeError", "The result of constructing a custom element must be an HTMLElement");
			var el:Element = (o : JsDom).target;
			if (el.hasAttributes() || el.firstChild != null || el.parentNode != null || el.localName != local || el.ownerDocument != doc)
				throw new DOMException("The result of constructing a custom element is not a new, empty element of its name", "NotSupportedError");
			return o;
		} catch (e:Dynamic) {
			// (a constructor that failed: reported, and an HTMLUnknownElement made in its place)
			Dom.report(Std.isOfType(e, DOMException) ? wrap(e) : e);
			var el = doc.createElement(local);
			failed.set(el, true);
			var o:JsDom = wrap(el);
			o.reproto(proto("HTMLUnknownElement"));
			return o;
		}
	}

	// (an element upgraded: its attributes' and its connection's callbacks queued, then its constructor run on it)
	static function upgrade(el:Element, d:Definition) {
		if (states.exists(el) || failed.exists(el)) return;
		failed.set(el, true);
		if (d.attributeChanged != null) for (a in el.getAttributeNames()) {
			var local = a;
			if (d.observed.contains(local)) {
				var v = el.getAttribute(a);
				queue.push({el: el, f: () -> call(d.attributeChanged, wrap(el), [local, null, v, null])});
			}
		}
		if (el.isConnected && d.connected != null) queue.push({el: el, f: () -> call(d.connected, wrap(el), [])});
		d.stack.push(el);
		var o:Dynamic;
		try {
			o = construct_(d.ctor, []);
		} catch (e:Dynamic) {
			// (a failed upgrade: its element's reactions dropped, the error reported)
			d.stack.pop();
			var kept = queue.filter(r -> r.el != el);
			queue.resize(0);
			for (r in kept) queue.push(r);
			throw e;
		}
		d.stack.pop();
		if (o != wrap(el)) error("TypeError", "Custom element constructors must call super() first and must not return a different object");
		failed.remove(el);
		states.set(el, d);
	}

	static function tryUpgrade(el:Element) {
		if (el.namespaceURI != Namespaces.HTML || states.exists(el)) return;
		var d = byName.get(el.localName);
		if (d != null) queue.push({el: el, f: () -> upgrade(el, d)});
	}

	public function connected(el:Element) {
		var d = states.get(el);
		if (d == null) {
			if (el.localName.indexOf("-") > 0) tryUpgrade(el);
			return;
		}
		if (d.connected != null) queue.push({el: el, f: () -> call(d.connected, wrap(el), [])});
	}

	public function disconnected(el:Element) {
		var d = states.get(el);
		if (d != null && d.disconnected != null) queue.push({el: el, f: () -> call(d.disconnected, wrap(el), [])});
	}

	public function adopted(el:Element, old:Document, now:Document) {
		var d = states.get(el);
		if (d != null && d.adopted != null) queue.push({el: el, f: () -> call(d.adopted, wrap(el), [wrap(old), wrap(now)])});
	}

	public function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {
		var d = states.get(el);
		if (d == null || d.attributeChanged == null || namespace == null && !d.observed.contains(name)) return;
		if (namespace != null && !d.observed.contains(name)) return;
		queue.push({el: el, f: () -> call(d.attributeChanged, wrap(el), [name, old, value, namespace])});
	}

	public function shadowDisabled(el:Element):Bool {
		var d = el.ownerDocument == Dom.document ? byName.get(el.localName) : null;
		return d != null && d.disableShadow;
	}
}
