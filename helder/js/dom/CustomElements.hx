package helder.js.dom;

import helder.engine.dom.CustomHooks;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot;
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
	public final registry:Registry;
	// (disabledFeatures' "shadow" / "internals")
	public var disableShadow = false;
	public var disableInternals = false;
	public var formAssociated = false;
	// (the elements being upgraded: the last the one the constructor's HTMLElement() returns; null once it has)
	public final stack:Array<Null<Element>> = [];

	public function new(name, ctor, proto, connected, disconnected, adopted, attributeChanged, observed, registry) {
		this.name = name;
		this.ctor = ctor;
		this.proto = proto;
		this.connected = connected;
		this.disconnected = disconnected;
		this.adopted = adopted;
		this.attributeChanged = attributeChanged;
		this.observed = observed;
		this.registry = registry;
	}
}

// (customElements: a global or scoped CustomElementRegistry)
class Registry {
	public final isScoped:Bool;
	public var jsObj:Dynamic = null;
	public final byName = new Map<String, Definition>();
	public final byCtor = new haxe.ds.ObjectMap<Dynamic, Definition>();
	public final waiting = new Map<String, Array<Dynamic>>();
	public final roots:Array<Node> = [];

	public function new(isScoped = false) {
		this.isScoped = isScoped;
	}
}

// (ElementInternals backing state for a custom element)
class Internals {
	public final host:Element;
	public final ariaStrings = new Map<String, Null<String>>();
	public var ariaActiveDescendant:Null<Element> = null;
	public final ariaElementLists = new Map<String, Dynamic>();
	public var formValue:Dynamic = null;
	public var validationMessage = "";

	public function new(host:Element) {
		this.host = host;
	}
}

// Custom elements as a script sees them (HTML 4.13): global and scoped
// CustomElementRegistry (define, get, getName, whenDefined, upgrade, initialize),
// ElementInternals + attachInternals(), autonomous custom elements constructed by
// createElement / createElementNS / `new`, upgrading, and CEReactions lifecycle callbacks.
@:access(helder.js.Builtins)
@:access(helder.engine.dom.Element)
class CustomElements implements CustomHooks {
	// (an element's custom element state: its definition once custom; FAILED a failed upgrade's)
	static final states = new haxe.ds.ObjectMap<Element, Definition>();
	static final failed = new haxe.ds.ObjectMap<Element, Bool>();
	// (per-node explicit registry overrides: nodeRegistry for non-null, nullRegistry for explicit null)
	static final nodeRegistry = new haxe.ds.ObjectMap<Node, Registry>();
	static final nullRegistry = new haxe.ds.ObjectMap<Node, Bool>();
	static final attachedInternals = new haxe.ds.ObjectMap<Element, Internals>();
	// (the reactions queued: each an element's, so a failed upgrade's own are dropped)
	static final queue:Array<{el:Element, f:() -> Void}> = [];
	static final constructingDefs:Array<Definition> = [];
	static var currentDoc:Null<Document> = null;
	static var running = false;
	static var globalRegistry:Registry;
	static var registry:Dynamic;

	static final ARIA_ELEMENT_LISTS = [
		"ariaControlsElements", "ariaDescribedByElements", "ariaDetailsElements",
		"ariaErrorMessageElements", "ariaFlowToElements", "ariaLabelledByElements",
		"ariaOwnsElements"
	];

	function new() {}

	public static function setup() {
		Element.custom = new CustomElements();
		Bind.reactions = run;
		Nodes.constructing = construct;
		Nodes.creating = create;
		Nodes.importing = importNode;
		var r = iface("CustomElementRegistry", null, 0, (_, nt) -> {
			var reg = new Registry(true);
			var o = new JsDom(protoFor(nt, "CustomElementRegistry"), reg);
			reg.jsObj = o;
			return o;
		});
		inline function regOf(t:Dynamic):Registry
			return self(t, Registry);
		op(r, "define", 2, (t, a) -> {
			define(regOf(t), str(a[0]), a[1], arg(a, 2));
			return undef();
		});
		op(r, "get", 1, (t, a) -> {
			var d = regOf(t).byName.get(str(a[0]));
			return d == null ? undef() : d.ctor;
		});
		op(r, "getName", 1, (t, a) -> {
			var d = regOf(t).byCtor.get(a[0]);
			return d == null ? null : d.name;
		});
		op(r, "whenDefined", 1, (t, a) -> whenDefined(regOf(t), str(a[0])));
		op(r, "upgrade", 1, (t, a) -> {
			var reg = regOf(t);
			var root = of(a[0], Node, "Node");
			upgradeTree(root, reg);
			return undef();
		});
		op(r, "initialize", 1, (t, a) -> {
			var reg = regOf(t);
			var root = of(a[0], Node, "Node");
			initialize(reg, root);
			return undef();
		});
		globalRegistry = new Registry(false);
		registry = new JsDom(r, globalRegistry);
		globalRegistry.jsObj = registry;
		Builtins.globals.set("customElements", registry);
		Dom.global.setOwn("customElements", registry, Attr.HIDDEN);

		// customElementRegistry getters on Document, Element, ShadowRoot
		attr(proto("Document"), "customElementRegistry", t -> {
			var reg = registryOf(self(t, Document));
			return reg == null ? null : reg.jsObj;
		});
		attr(proto("Element"), "customElementRegistry", t -> {
			var reg = registryOf(self(t, Element));
			return reg == null ? null : reg.jsObj;
		});
		var installShadow = (sp:JsObject) -> {
			attr(sp, "customElementRegistry", t -> {
				var reg = registryOf(self(t, ShadowRoot));
				return reg == null ? null : reg.jsObj;
			});
		};
		var sp = proto("ShadowRoot");
		if (sp != null) installShadow(sp) else Dom.onShadowProto = installShadow;

		// ElementInternals + HTMLElement.prototype.attachInternals()
		var ei = iface("ElementInternals", null);
		inline function intern(t:Dynamic):Internals
			return self(t, Internals);
		attr(ei, "shadowRoot", t -> {
			var s = intern(t).host.shadow();
			return s != null && !s.isUserAgent ? wrap(s) : null;
		});
		for (p in Nodes.ARIA_STRINGS) {
			attr(ei, p, t -> {
				var v = intern(t).ariaStrings.get(p);
				return v == null ? null : v;
			}, (t, v) -> {
				intern(t).ariaStrings.set(p, v == null || absent(v) ? null : str(v));
			});
		}
		attr(ei, "ariaActiveDescendantElement", t -> wrap(intern(t).ariaActiveDescendant), (t, v) -> {
			intern(t).ariaActiveDescendant = v == null || absent(v) ? null : of(v, Element, "Element");
		});
		for (p in ARIA_ELEMENT_LISTS) {
			attr(ei, p, t -> {
				var v = intern(t).ariaElementLists.get(p);
				return v == null ? null : v;
			}, (t, v) -> {
				if (v == null || absent(v)) {
					intern(t).ariaElementLists.set(p, null);
					return;
				}
				var items = [for (x in Bind.sequence(v)) wrap(of(x, Element, "Element"))];
				var arr = array(items);
				callNamed(Builtins.globals.get("Object"), "freeze", [arr]);
				intern(t).ariaElementLists.set(p, arr);
			});
		}
		inline function requireFormAssociated(i:Internals, opName:String) {
			var d = states.get(i.host);
			if (d == null) {
				var reg = registryOf(i.host);
				if (reg != null) d = reg.byName.get(i.host.localName);
			}
			if (d == null || !d.formAssociated)
				throw new DOMException("Failed to execute '" + opName + "' on 'ElementInternals': The target element is not a form-associated custom element.", "NotSupportedError");
		}
		attr(ei, "form", t -> {
			requireFormAssociated(intern(t), "form");
			return null;
		});
		attr(ei, "willValidate", t -> {
			requireFormAssociated(intern(t), "willValidate");
			return false;
		});
		attr(ei, "validationMessage", t -> {
			requireFormAssociated(intern(t), "validationMessage");
			return intern(t).validationMessage;
		});
		attr(ei, "labels", t -> {
			requireFormAssociated(intern(t), "labels");
			return Dom.staticList([]);
		});
		op(ei, "setFormValue", 1, (t, a) -> {
			var i = intern(t);
			requireFormAssociated(i, "setFormValue");
			i.formValue = a[0];
			return undef();
		});
		op(ei, "setValidity", 0, (t, a) -> {
			var i = intern(t);
			requireFormAssociated(i, "setValidity");
			i.validationMessage = absent(arg(a, 1)) ? "" : str(a[1]);
			return undef();
		});
		op(ei, "checkValidity", 0, (t, _) -> {
			requireFormAssociated(intern(t), "checkValidity");
			return true;
		});
		op(ei, "reportValidity", 0, (t, _) -> {
			requireFormAssociated(intern(t), "reportValidity");
			return true;
		});

		op(proto("HTMLElement"), "attachInternals", 0, (t, _) -> {
			var el = self(t, Element);
			if (el.namespaceURI != Namespaces.HTML || !valid(el.localName))
				throw new DOMException("Failed to execute 'attachInternals' on 'HTMLElement': Unable to attach ElementInternals to non-custom elements.", "NotSupportedError");
			if (attachedInternals.exists(el))
				throw new DOMException("Failed to execute 'attachInternals' on 'HTMLElement': ElementInternals for the specified element was already attached.", "NotSupportedError");
			var d = states.get(el);
			if (d == null) {
				var reg = registryOf(el);
				if (reg != null) d = reg.byName.get(el.localName);
			}
			if (d != null && d.disableInternals)
				throw new DOMException("Failed to execute 'attachInternals' on 'HTMLElement': ElementInternals is disabled for this custom element.", "NotSupportedError");
			var inst = new Internals(el);
			attachedInternals.set(el, inst);
			return new JsDom(ei, inst);
		});
	}

	static function registryOf(n:Node):Null<Registry> {
		if (n == null) return null;
		if (nullRegistry.exists(n)) return null;
		var r = nodeRegistry.get(n);
		if (r != null) return r;
		if (n.nodeType == Node.DOCUMENT_NODE)
			return n == Dom.document ? globalRegistry : null;
		if (n.nodeType == Node.DOCUMENT_FRAGMENT_NODE && @:privateAccess (cast n : helder.engine.dom.DocumentFragment).isShadow) {
			var sr:ShadowRoot = cast n;
			return registryOf(sr.ownerDocument);
		}
		if (n.nodeType == Node.ELEMENT_NODE) {
			var root = n.getRootNode();
			if (root != n && root.nodeType == Node.DOCUMENT_FRAGMENT_NODE && @:privateAccess (cast root : helder.engine.dom.DocumentFragment).isShadow) {
				if (nullRegistry.exists(root)) return null;
				var srReg = nodeRegistry.get(root);
				if (srReg != null) return srReg;
			}
			return registryOf(n.ownerDocument);
		}
		return null;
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

	// a valid custom element name (WHATWG HTML PR #7991):
	// starts with ASCII lowercase, contains '-', no ASCII uppercase or invalid localName chars, not a reserved name
	public static function valid(name:String):Bool {
		if (name.length == 0 || name.indexOf("-") < 0) return false;
		var c0 = name.charCodeAt(0);
		if (c0 < 'a'.code || c0 > 'z'.code) return false;
		for (i in 1...name.length) {
			var c = name.charCodeAt(i);
			if ((c >= 'A'.code && c <= 'Z'.code) || c == 0 || c == 9 || c == 10 || c == 12 || c == 13 || c == 32 || c == '/'.code || c == '>'.code)
				return false;
		}
		return switch name {
			case "annotation-xml" | "color-profile" | "font-face" | "font-face-src" | "font-face-uri" | "font-face-format" | "font-face-name" | "missing-glyph":
				false;
			case _: true;
		}
	}

	static function initialize(reg:Registry, root:Node) {
		if (!reg.isScoped && root.nodeType == Node.DOCUMENT_NODE)
			throw new DOMException("Failed to execute 'initialize' on 'CustomElementRegistry': Cannot initialize a Document with a global CustomElementRegistry.", "NotSupportedError");
		if (reg.isScoped && !reg.roots.contains(root)) reg.roots.push(root);
		var n:Null<Node> = root;
		while (n != null) {
			var nt = n.nodeType;
			if (nt == Node.DOCUMENT_NODE || nt == Node.ELEMENT_NODE
				|| (nt == Node.DOCUMENT_FRAGMENT_NODE && @:privateAccess (cast n : helder.engine.dom.DocumentFragment).isShadow)) {
				if (registryOf(n) == null) {
					nullRegistry.remove(n);
					nodeRegistry.set(n, reg);
					if (nt == Node.ELEMENT_NODE) tryUpgradeIn(cast n, reg);
				}
			}
			n = @:privateAccess Node.following(n, root);
		}
	}

	static function upgradeTree(root:Node, reg:Registry) {
		var seen = new haxe.ds.ObjectMap<Element, Bool>();
		inline function visit(e:Element) {
			if (!seen.exists(e)) {
				seen.set(e, true);
				if (registryOf(e) == reg) tryUpgradeIn(e, reg);
			}
		}
		if (root.nodeType == Node.ELEMENT_NODE) visit(cast root);
		@:privateAccess Node.eachShadowIncluding(root, e -> visit(e));
	}

	static function define(reg:Registry, name:String, ctor:Dynamic, options:Dynamic) {
		if (!isConstructor(ctor)) error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': The provided value is not a constructor.");
		if (!valid(name)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': \"" + name + "\" is not a valid custom element name", "SyntaxError");
		if (reg.byName.exists(name)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': the name \"" + name + "\" has already been used with this registry", "NotSupportedError");
		if (reg.byCtor.exists(ctor)) throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': this constructor has already been used with this registry", "NotSupportedError");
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
		var d = new Definition(name, ctor, proto, connected, disconnected, adopted, changed, observed, reg);
		d.disableShadow = features.contains("shadow");
		d.disableInternals = features.contains("internals");
		d.formAssociated = formAssociated;
		reg.byName.set(name, d);
		reg.byCtor.set(ctor, d);
		// (upgrade matching elements in shadow-including tree order)
		var seen = new haxe.ds.ObjectMap<Element, Bool>();
		function maybeUpgrade(e:Element) {
			if (!seen.exists(e) && e.localName == name && e.namespaceURI == Namespaces.HTML && registryOf(e) == reg) {
				seen.set(e, true);
				final el = e;
				queue.push({el: el, f: () -> upgrade(el, d)});
			}
		}
		@:privateAccess Node.eachShadowIncluding(Dom.document, maybeUpgrade);
		if (reg.isScoped) {
			for (root in reg.roots) {
				if (root.nodeType == Node.ELEMENT_NODE) maybeUpgrade(cast root);
				@:privateAccess Node.eachShadowIncluding(root, maybeUpgrade);
			}
		}
		var w = reg.waiting.get(name);
		if (w != null) {
			reg.waiting.remove(name);
			for (resolve in w) call1(resolve, undef(), ctor);
		}
	}

	static function whenDefined(reg:Registry, name:String):Dynamic {
		var ctor = Builtins.globals.get("Promise");
		if (!valid(name)) return callNamed(ctor, "reject", [wrap(new DOMException("\"" + name + "\" is not a valid custom element name", "SyntaxError"))]);
		var d = reg.byName.get(name);
		if (d != null) return callNamed(ctor, "resolve", [d.ctor]);
		var resolveFn:Dynamic = null;
		var p = construct_(ctor, [Builtins.native("", 2, (_, a, _) -> {
			resolveFn = a[0];
			return undef();
		})]);
		var list = reg.waiting.get(name);
		if (list == null) reg.waiting.set(name, list = []);
		list.push(resolveFn);
		return p;
	}

	static inline function construct_(c:Dynamic, args:Array<Dynamic>):Dynamic
		return helder.js.Lib.construct(c, args, c);

	// HTMLElement's constructor, a custom element's (new.target its definition's): a new element, or the one upgraded
	static function construct(nt:Dynamic):Dynamic {
		var d:Null<Definition> = null;
		if (constructingDefs.length > 0) {
			var top = constructingDefs[constructingDefs.length - 1];
			if (top.ctor == nt) d = top;
		}
		if (d == null) d = globalRegistry.byCtor.get(nt);
		if (d == null) return error("TypeError", "Illegal constructor");
		var p = getNamed(nt, "prototype");
		var elemProto:JsObject = isObject(p) ? cast p : proto("HTMLElement");
		if (d.stack.length == 0) {
			var targetDoc = currentDoc != null ? currentDoc : Dom.document;
			var el = targetDoc.createElementNS(Namespaces.HTML, d.name);
			nodeRegistry.set(el, d.registry);
			if (d.registry.isScoped && !d.registry.roots.contains(el)) d.registry.roots.push(el);
			states.set(el, d);
			var o = new JsDom(elemProto, el);
			el.script = o;
			return o;
		}
		var el = d.stack[d.stack.length - 1];
		if (el == null) throw new DOMException("This instance is already constructed", "InvalidStateError");
		var o:JsObject = wrap(el);
		o.reproto(elemProto);
		d.stack[d.stack.length - 1] = null;
		return o;
	}

	// createElement / createElementNS of a defined name or explicit customElementRegistry
	static function create(doc:Document, name:String, prefix:Null<String>, opts:Dynamic, isNS:Bool):Null<Dynamic> {
		if (!isNS && !helder.engine.dom.Names.validElementLocalName(name))
			throw new DOMException("invalid name", "InvalidCharacterError");
		var local = !isNS && @:privateAccess doc.isHTML ? helder.engine.dom.Names.lower(name) : name;
		var explicitReg = false;
		var reg:Null<Registry> = registryOf(doc);
		if (!absent(opts) && isObject(opts)) {
			var rOpt = getNamed(opts, "customElementRegistry");
			if (!absent(rOpt)) {
				explicitReg = true;
				reg = rOpt == null ? null : of(rOpt, Registry, "CustomElementRegistry");
			}
		}
		var d = reg != null ? reg.byName.get(local) : null;
		if (d == null) {
			if (!explicitReg && prefix == null) return null;
			var el = isNS ? Element.create(doc, local, Namespaces.HTML, prefix) : doc.createElement(name);
			if (explicitReg) {
				if (reg == null) {
					nullRegistry.set(el, true);
				} else {
					nodeRegistry.set(el, reg);
					if (reg.isScoped) reg.roots.push(el);
				}
			}
			return wrap(el);
		}
		var prevDoc = currentDoc;
		currentDoc = doc;
		constructingDefs.push(d);
		try {
			var o = construct_(d.ctor, []);
			constructingDefs.pop();
			currentDoc = prevDoc;
			if (!Std.isOfType(o, JsDom) || !Std.isOfType((o : JsDom).target, Element))
				return error("TypeError", "The result of constructing a custom element must be an HTMLElement");
			var el:Element = (o : JsDom).target;
			if (el.hasAttributes() || el.firstChild != null || el.parentNode != null || el.localName != local || el.ownerDocument != doc)
				throw new DOMException("The result of constructing a custom element is not a new, empty element of its name", "NotSupportedError");
			if (prefix != null) el.prefix = prefix;
			return o;
		} catch (e:Dynamic) {
			if (constructingDefs.length > 0 && constructingDefs[constructingDefs.length - 1] == d) constructingDefs.pop();
			currentDoc = prevDoc;
			// (a constructor that failed: reported, and an HTMLUnknownElement made in its place)
			Dom.report(Std.isOfType(e, DOMException) ? wrap(e) : e);
			var el = isNS ? Element.create(doc, local, Namespaces.HTML, prefix) : doc.createElement(local);
			failed.set(el, true);
			if (reg != null) nodeRegistry.set(el, reg);
			var o:JsDom = wrap(el);
			o.reproto(proto("HTMLUnknownElement"));
			return o;
		}
	}

	// importNode with ImportNodeOptions { selfOnly, customElementRegistry }
	static function importNode(doc:Document, src:Node, opts:Dynamic):Dynamic {
		var deep = false;
		var overrideReg:Null<Registry> = null;
		if (!absent(opts) && isObject(opts)) {
			deep = !memberBool(opts, "selfOnly");
			var rOpt = getNamed(opts, "customElementRegistry");
			if (!absent(rOpt)) overrideReg = of(rOpt, Registry, "CustomElementRegistry");
		} else {
			deep = bool(opts);
		}
		var fallbackReg = overrideReg != null ? overrideReg : registryOf(doc);
		var cloned = doc.importNode(src, deep);
		copyRegistries(src, cloned, fallbackReg);
		return wrap(cloned);
	}

	static function copyRegistries(orig:Node, copy:Node, fallbackReg:Null<Registry>) {
		inline function assignReg(o:Node, c:Node):Null<Registry> {
			var origReg = registryOf(o);
			var assigned:Null<Registry> = if (origReg != null && origReg.isScoped) origReg
				else if (origReg != null && !origReg.isScoped) (fallbackReg != null && !fallbackReg.isScoped ? fallbackReg : null)
				else fallbackReg;
			if (assigned == null) {
				nullRegistry.set(c, true);
				nodeRegistry.remove(c);
			} else {
				nullRegistry.remove(c);
				nodeRegistry.set(c, assigned);
				if (assigned.isScoped && !assigned.roots.contains(c)) assigned.roots.push(c);
			}
			return assigned;
		}
		if (orig.nodeType == Node.ELEMENT_NODE && copy.nodeType == Node.ELEMENT_NODE) {
			var origEl:Element = cast orig;
			var copyEl:Element = cast copy;
			var assigned = assignReg(origEl, copyEl);
			if (assigned != null) tryUpgradeIn(copyEl, assigned);
			var origShadow = origEl.shadow();
			var copyShadow = copyEl.shadow();
			if (origShadow != null && copyShadow != null) {
				var srReg = assignReg(origShadow, copyShadow);
				copyChildrenRegistries(origShadow, copyShadow, srReg);
			}
		}
		copyChildrenRegistries(orig, copy, fallbackReg);
	}

	static function copyChildrenRegistries(orig:Node, copy:Node, fallbackReg:Null<Registry>) {
		var oc = orig.firstChild;
		var cc = copy.firstChild;
		while (oc != null && cc != null) {
			copyRegistries(oc, cc, fallbackReg);
			oc = oc.nextSibling;
			cc = cc.nextSibling;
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
		constructingDefs.push(d);
		var o:Dynamic;
		try {
			o = construct_(d.ctor, []);
		} catch (e:Dynamic) {
			// (a failed upgrade: its element's reactions dropped, the error reported)
			if (constructingDefs.length > 0 && constructingDefs[constructingDefs.length - 1] == d) constructingDefs.pop();
			d.stack.pop();
			var kept = queue.filter(r -> r.el != el);
			queue.resize(0);
			for (r in kept) queue.push(r);
			throw e;
		}
		if (constructingDefs.length > 0 && constructingDefs[constructingDefs.length - 1] == d) constructingDefs.pop();
		d.stack.pop();
		if (o != wrap(el)) error("TypeError", "Custom element constructors must call super() first and must not return a different object");
		failed.remove(el);
		states.set(el, d);
	}

	static function tryUpgradeIn(el:Element, reg:Registry) {
		if (el.namespaceURI != Namespaces.HTML || states.exists(el) || failed.exists(el)) return;
		var d = reg.byName.get(el.localName);
		if (d != null) queue.push({el: el, f: () -> upgrade(el, d)});
	}

	static function tryUpgrade(el:Element) {
		if (el.namespaceURI != Namespaces.HTML || states.exists(el) || failed.exists(el)) return;
		var reg = registryOf(el);
		if (reg == null) return;
		var d = reg.byName.get(el.localName);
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
		var reg = registryOf(el);
		var d = reg != null ? reg.byName.get(el.localName) : null;
		return d != null && d.disableShadow;
	}
}
