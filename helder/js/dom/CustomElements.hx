package helder.js.dom;

import helder.engine.dom.CustomHooks;
import helder.engine.dom.DOMException;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.engine.dom.Namespaces;
import helder.engine.dom.Node;
import helder.engine.dom.ShadowRoot;
import helder.js.Lib.*;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;

// (a custom element definition: its name, localName, constructor, prototype, lifecycle callbacks, observed attributes, construction stack)
class Definition {
	public final name:String;
	public final localName:String;
	public final ctor:Dynamic;
	public final proto:Dynamic;
	public final connected:Dynamic;
	public final disconnected:Dynamic;
	public final connectedMove:Dynamic;
	public final adopted:Dynamic;
	public final attributeChanged:Dynamic;
	public final observed:Array<String>;
	public final registry:Registry;
	// (disabledFeatures' "shadow" / "internals")
	public var disableShadow = false;
	public var disableInternals = false;
	public var formAssociated = false;
	public var formAssociatedCb:Dynamic = null;
	public var formResetCb:Dynamic = null;
	public var formDisabledCb:Dynamic = null;
	public var formStateRestoreCb:Dynamic = null;
	// (the elements being upgraded: the last the one the constructor's HTMLElement() returns; null once it has)
	public final stack:Array<Null<Element>> = [];

	public function new(name, localName, ctor, proto, connected, disconnected, connectedMove, adopted, attributeChanged, observed, registry) {
		this.name = name;
		this.localName = localName;
		this.ctor = ctor;
		this.proto = proto;
		this.connected = connected;
		this.disconnected = disconnected;
		this.connectedMove = connectedMove;
		this.adopted = adopted;
		this.attributeChanged = attributeChanged;
		this.observed = observed;
		this.registry = registry;
	}
}

// (what custom elements know of a node, kept by it: Node.customized)
class Custom {
	// (its definition once custom; while it is upgraded; a failed upgrade)
	public var definition:Null<Definition> = null;
	public var upgrading:Null<Definition> = null;
	public var failed = false;
	// (a customized built-in's: "", explicitly not one; null, as its `is` attribute says)
	public var builtin:Null<String> = null;
	public var formOwner:Null<Element> = null;
	public var disabled = false;
	// (its registry: a scoped one, none, or its document's whatever tree it is in)
	public var registry:Null<Registry> = null;
	public var unregistered = false;
	public var tracked = false;
	public var internals:Null<Internals> = null;
	public var reactions:Null<Array<() -> Void>> = null;

	public function new(tracked = false, ?builtin:String) {
		this.tracked = tracked;
		this.builtin = builtin;
	}
}

// (customElements: a global or scoped CustomElementRegistry)
class Registry {
	public final isScoped:Bool;
	// (a frame's global one: its window)
	public final frame:Null<FrameWindow>;
	public var jsObj:Dynamic = null;
	public final byName = new Map<String, Definition>();
	public final byCtor = new haxe.ds.ObjectMap<Dynamic, Definition>();
	public final waiting = new Map<String, Array<Dynamic>>();
	public final roots:Array<Node> = [];
	public var count = 0;
	public var builtinCount = 0;

	public function new(isScoped = false, ?frame:FrameWindow) {
		this.isScoped = isScoped;
		this.frame = frame;
	}

	public function document():Document
		return frame == null ? Dom.document : frame.document;
}

// (CustomStateSet backing storage for ElementInternals.states)
class StateSet {
	public final items:Array<String> = [];
	public final host:Element;

	public function new(host)
		this.host = host;
}

// (ElementInternals backing state for a custom element)
class Internals {
	public final host:Element;
	public final ariaStrings = new Map<String, Null<String>>();
	public var ariaActiveDescendant:Null<Element> = null;
	public final ariaElementLists = new Map<String, Dynamic>();
	public final stateSet:StateSet;
	public var statesObj:Dynamic = null;
	public var formValue:Dynamic = null;
	public var validationMessage = "";
	public var validityAnchor:Null<Element> = null;
	public var valueMissing = false;
	public var typeMismatch = false;
	public var patternMismatch = false;
	public var tooLong = false;
	public var tooShort = false;
	public var rangeUnderflow = false;
	public var rangeOverflow = false;
	public var stepMismatch = false;
	public var badInput = false;
	public var customError = false;
	public var validityObj:Dynamic = null;

	public function new(host:Element) {
		this.host = host;
		stateSet = new StateSet(host);
	}

	public function isValid():Bool {
		return !(valueMissing || typeMismatch || patternMismatch || tooLong || tooShort
			|| rangeUnderflow || rangeOverflow || stepMismatch || badInput || customError);
	}
}

// Custom elements as a script sees them (HTML 4.13): global and scoped
// CustomElementRegistry (define, get, getName, whenDefined, upgrade, initialize),
// ElementInternals + CustomStateSet + attachInternals(), autonomous and customized
// built-in elements constructed by createElement / createElementNS / `new`, upgrading,
// and per-element CEReactions lifecycle callback queues.
@:access(helder.js.Builtins)
@:access(helder.engine.dom.Element)
@:access(helder.engine.dom.Node)
class CustomElements implements CustomHooks {
	// (CEReactions stack of element queues)
	static final elementStack:Array<Array<Element>> = [[]];
	static final constructingDefs:Array<Definition> = [];
	static var currentDoc:Null<Document> = null;
	static var globalRegistry:Registry;
	static var registry:Dynamic;

	function new() {}

	// (a document let go: its definitions too)
	public static function reset() {
		if (globalRegistry == null) return;
		globalRegistry.byName.clear();
		globalRegistry.byCtor.clear();
		globalRegistry.waiting.clear();
		globalRegistry.count = 0;
		globalRegistry.builtinCount = 0;
	}

	public static function setup() {
		var hooks = Element.custom;
		if (Std.isOfType(hooks, Iframes.FrameHooks)) (cast hooks : Iframes.FrameHooks).next = new CustomElements() else Element.custom = new CustomElements();
		Node.onMove = moved;
		Bind.reactions = run;
		Nodes.constructing = construct;
		Nodes.creating = create;
		Nodes.importing = importNode;
		Nodes.cloning = cloneNode;
		var r = iface("CustomElementRegistry", null, 0, (_, nt) -> {
			Node.scopedCustomRegistries = true;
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
			var reg = regOf(t);
			if (!isCallable(a[0]) && !isConstructor(a[0])) return error("TypeError", "Failed to execute 'getName' on 'CustomElementRegistry': parameter 1 is not a function.");
			var d = reg.byCtor.get(a[0]);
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
		globalRegistry = global();
		registry = globalRegistry.jsObj;
		Iframes.elements = w -> registryOfFrame(w).jsObj;
		Builtins.globals.set("customElements", registry);
		Dom.global.setOwn("customElements", registry, Attr.HIDDEN);

		// customElementRegistry getters on Document, Element, ShadowRoot + template shadowRootCustomElementRegistry
		attr(proto("Document"), "customElementRegistry", t -> {
			var reg = registryOf(self(t, Document));
			return reg == null ? null : reg.jsObj;
		});
		attr(proto("Element"), "customElementRegistry", t -> {
			var reg = registryOf(self(t, Element));
			return reg == null ? null : reg.jsObj;
		});
		var tp = proto("HTMLTemplateElement");
		if (tp != null) attr(tp, "shadowRootCustomElementRegistry", t -> self(t, Element).getAttribute("shadowrootcustomelementregistry") ?? "",
			(t, v) -> self(t, Element).setAttribute("shadowrootcustomelementregistry", str(v)));
		var savedRegDesc:Dynamic = null;
		var origAttach:Dynamic = null;
		var wrappedAttach:Dynamic = null;
		var installShadow = (sp:JsObject) -> {
			if (sp.getOwn("customElementRegistry") != null) return;
			if (savedRegDesc == null) {
				attr(sp, "customElementRegistry", t -> {
					var reg = registryOf(self(t, ShadowRoot));
					return reg == null ? null : reg.jsObj;
				});
				savedRegDesc = sp.getOwn("customElementRegistry");
			} else {
				sp.setOwn("customElementRegistry", savedRegDesc, 0);
			}
			var elProto = proto("Element");
			if (elProto != null) {
				if (wrappedAttach == null) {
					origAttach = elProto.getOwn("attachShadow");
					if (isCallable(origAttach)) {
						op(elProto, "attachShadow", 1, (t, a) -> {
							var host = self(t, Element);
							var opts = a[0];
							var explicitReg = false;
							var reg:Null<Registry> = null;
							if (!absent(opts) && isObject(opts)) {
								var rOpt = getNamed(opts, "customElementRegistry");
								if (!absent(rOpt)) {
									explicitReg = true;
									reg = rOpt == null ? null : of(rOpt, Registry, "CustomElementRegistry");
									if (reg != null && !reg.isScoped && reg != registryOf(host.ownerDocument))
										throw new DOMException("Failed to execute 'attachShadow' on 'Element': Cannot use global CustomElementRegistry with an element from another document.", "NotSupportedError");
								}
							}
							var srJs = call(origAttach, t, a);
							var sr = self(srJs, ShadowRoot);
							if (explicitReg) {
								stampReg(sr, reg);
							} else {
								var hostReg = registryOf(host);
								stampReg(sr, hostReg);
							}
							return srJs;
						});
						wrappedAttach = elProto.getOwn("attachShadow");
					}
				} else if (elProto.getOwn("attachShadow") == origAttach) {
					elProto.setOwn("attachShadow", wrappedAttach, 0);
				}
			}
		};
		Dom.onShadowProto = installShadow;
		var sp = proto("ShadowRoot");
		if (sp != null) installShadow(sp);

		// CustomStateSet
		var css = iface("CustomStateSet", null);
		inline function ss(t:Dynamic):StateSet
			return self(t, StateSet);
		attr(css, "size", t -> int(ss(t).items.length));
		op(css, "has", 1, (t, a) -> ss(t).items.contains(str(a[0])));
		op(css, "add", 1, (t, a) -> {
			var s = str(a[0]), list = ss(t).items;
			if (!list.contains(s)) list.push(s);
			restate(ss(t));
			return t;
		});
		op(css, "delete", 1, (t, a) -> {
			var had = ss(t).items.remove(str(a[0]));
			restate(ss(t));
			had;
		});
		op(css, "clear", 0, (t, _) -> {
			ss(t).items.resize(0);
			restate(ss(t));
			return undef();
		});
		op(css, "forEach", 1, (t, a) -> {
			var cb = a[0];
			if (!isCallable(cb)) return error("TypeError", "Failed to execute 'forEach' on 'CustomStateSet': parameter 1 is not a function.");
			var thisArg = arg(a, 1);
			var list = ss(t).items;
			var i = 0;
			while (i < list.length) {
				var v = list[i];
				call(cb, thisArg, [v, v, t]);
				i++;
			}
			return undef();
		});
		op(css, "values", 0, (t, _) -> {
			var arr = array([for (v in ss(t).items) (v : Dynamic)]);
			return callNamed(arr, "values", []);
		});
		op(css, "keys", 0, (t, _) -> {
			var arr = array([for (v in ss(t).items) (v : Dynamic)]);
			return callNamed(arr, "values", []);
		});
		op(css, "entries", 0, (t, _) -> {
			var arr = array([for (v in ss(t).items) (array([(v : Dynamic), (v : Dynamic)]) : Dynamic)]);
			return callNamed(arr, "values", []);
		});
		css.setOwn(Symbols.iterator, css.getOwn("values"), Attr.HIDDEN);

		// ElementInternals + HTMLElement.prototype.attachInternals()
		var ei = iface("ElementInternals", null);
		inline function intern(t:Dynamic):Internals
			return self(t, Internals);
		attr(ei, "shadowRoot", t -> {
			var s = intern(t).host.shadow();
			return s != null && !s.isUserAgent ? wrap(s) : null;
		});
		attr(ei, "states", t -> {
			var i = intern(t);
			return i.statesObj ?? (i.statesObj = new JsDom(css, i.stateSet));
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
		for (pair in Nodes.ARIA_ELEMENT_LISTS) {
			final p = pair[0];
			attr(ei, p, t -> {
				var v = intern(t).ariaElementLists.get(p);
				return v == null ? null : v;
			}, (t, v) -> {
				if (v == null || absent(v)) {
					intern(t).ariaElementLists.set(p, null);
					return;
				}
				intern(t).ariaElementLists.set(p, ElementReflection.frozen([for (x in Bind.sequence(v)) wrap(of(x, Element, "Element"))]));
			});
		}
		inline function requireFormAssociated(i:Internals, opName:String) {
			var d = definitionOf(i.host);
			if (d == null || !d.formAssociated)
				throw new DOMException("Failed to execute '" + opName + "' on 'ElementInternals': The target element is not a form-associated custom element.", "NotSupportedError");
		}
		function hostWillValidate(el:Element):Bool {
			if (el.disabledControl() || el.hasAttribute("readonly")) return false;
			var p = el.parentElement;
			while (p != null) {
				if (p.namespaceURI == Namespaces.HTML && p.localName == "datalist") return false;
				p = p.parentElement;
			}
			return true;
		}
		function makeInternalsValidity(i:Internals):Dynamic {
			if (i.validityObj != null) return i.validityObj;
			var vsProto = protos.exists("ValidityState") ? proto("ValidityState") : Builtins.ObjectProto;
			var o = new JsObject(vsProto);
			o.setOwn("valueMissing", new Accessor(Builtins.native("get valueMissing", 0, (_, _, _) -> i.valueMissing), null), 0);
			o.setOwn("typeMismatch", new Accessor(Builtins.native("get typeMismatch", 0, (_, _, _) -> i.typeMismatch), null), 0);
			o.setOwn("patternMismatch", new Accessor(Builtins.native("get patternMismatch", 0, (_, _, _) -> i.patternMismatch), null), 0);
			o.setOwn("tooLong", new Accessor(Builtins.native("get tooLong", 0, (_, _, _) -> i.tooLong), null), 0);
			o.setOwn("tooShort", new Accessor(Builtins.native("get tooShort", 0, (_, _, _) -> i.tooShort), null), 0);
			o.setOwn("rangeUnderflow", new Accessor(Builtins.native("get rangeUnderflow", 0, (_, _, _) -> i.rangeUnderflow), null), 0);
			o.setOwn("rangeOverflow", new Accessor(Builtins.native("get rangeOverflow", 0, (_, _, _) -> i.rangeOverflow), null), 0);
			o.setOwn("stepMismatch", new Accessor(Builtins.native("get stepMismatch", 0, (_, _, _) -> i.stepMismatch), null), 0);
			o.setOwn("badInput", new Accessor(Builtins.native("get badInput", 0, (_, _, _) -> i.badInput), null), 0);
			o.setOwn("customError", new Accessor(Builtins.native("get customError", 0, (_, _, _) -> i.customError), null), 0);
			o.setOwn("valid", new Accessor(Builtins.native("get valid", 0, (_, _, _) -> i.isValid()), null), 0);
			return i.validityObj = o;
		}
		helder.engine.css.CssMatcher.customValidity = el -> {
			var d = definitionOf(el);
			if (d == null || !d.formAssociated) return 0;
			if (!hostWillValidate(el)) return 0;
			var st = peek(el);
			var inst = st == null ? null : st.internals;
			if (inst == null) return 1;
			return inst.isValid() ? 1 : -1;
		};
		attr(ei, "form", t -> {
			var i = intern(t);
			requireFormAssociated(i, "form");
			return wrap(formOwnerOf(i.host));
		});
		attr(ei, "willValidate", t -> {
			var i = intern(t);
			requireFormAssociated(i, "willValidate");
			return hostWillValidate(i.host);
		});
		attr(ei, "validity", t -> {
			var i = intern(t);
			requireFormAssociated(i, "validity");
			return makeInternalsValidity(i);
		});
		attr(ei, "validationMessage", t -> {
			requireFormAssociated(intern(t), "validationMessage");
			return intern(t).validationMessage;
		});
		attr(ei, "labels", t -> {
			var i = intern(t);
			requireFormAssociated(i, "labels");
			var out:Array<Node> = [];
			var root = i.host.getRootNode();
			var id = i.host.getAttribute("id");
			var n = root.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var le:Element = cast n;
					if (le.namespaceURI == Namespaces.HTML && le.localName == "label") {
						var forAttr = le.getAttribute("for");
						if (forAttr != null) {
							if (id != null && forAttr == id) out.push(le);
						} else if (le.contains(i.host)) {
							out.push(le);
						}
					}
				}
				n = Node.following(n, root);
			}
			return Dom.staticList(out);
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
			var flagsArg:Dynamic = arg(a, 0);
			var vm = false, tm = false, pm = false, tl = false, ts = false, ru = false, ro = false, sm = false, bi = false, ce = false;
			if (!absent(flagsArg) && flagsArg != null) {
				if (!isObject(flagsArg)) return error("TypeError", "Failed to execute 'setValidity' on 'ElementInternals': parameter 1 is not an object.");
				vm = bool(getNamed(flagsArg, "valueMissing"));
				tm = bool(getNamed(flagsArg, "typeMismatch"));
				pm = bool(getNamed(flagsArg, "patternMismatch"));
				tl = bool(getNamed(flagsArg, "tooLong"));
				ts = bool(getNamed(flagsArg, "tooShort"));
				ru = bool(getNamed(flagsArg, "rangeUnderflow"));
				ro = bool(getNamed(flagsArg, "rangeOverflow"));
				sm = bool(getNamed(flagsArg, "stepMismatch"));
				bi = bool(getNamed(flagsArg, "badInput"));
				ce = bool(getNamed(flagsArg, "customError"));
			}
			var anyInvalid = vm || tm || pm || tl || ts || ru || ro || sm || bi || ce;
			var msgArg:Dynamic = arg(a, 1);
			var msg = absent(msgArg) ? "" : str(msgArg);
			if (anyInvalid && msg == "") {
				return error("TypeError", "Failed to execute 'setValidity' on 'ElementInternals': The second argument should not be empty if one or more flags in the first argument are true.");
			}
			var anchorArg:Dynamic = arg(a, 2);
			var anchorEl:Null<Element> = null;
			if (!absent(anchorArg) && anchorArg != null) {
				anchorEl = of(anchorArg, Element, "HTMLElement");
				if (!Node.shadowIncludingAncestor(i.host, anchorEl)) {
					throw new DOMException("Failed to execute 'setValidity' on 'ElementInternals': The anchor element must be a shadow-including descendant of the target element.", "NotFoundError");
				}
			}
			i.valueMissing = vm;
			i.typeMismatch = tm;
			i.patternMismatch = pm;
			i.tooLong = tl;
			i.tooShort = ts;
			i.rangeUnderflow = ru;
			i.rangeOverflow = ro;
			i.stepMismatch = sm;
			i.badInput = bi;
			i.customError = ce;
			i.validationMessage = anyInvalid ? msg : "";
			i.validityAnchor = anyInvalid ? anchorEl : null;
			return undef();
		});
		op(ei, "checkValidity", 0, (t, _) -> {
			var i = intern(t);
			requireFormAssociated(i, "checkValidity");
			if (!hostWillValidate(i.host) || i.isValid()) return true;
			var ev = new helder.engine.dom.Event("invalid", {bubbles: false, cancelable: true});
			@:privateAccess ev.isTrusted = true;
			@:privateAccess i.host.dispatch(ev);
			return false;
		});
		op(ei, "reportValidity", 0, (t, _) -> {
			var i = intern(t);
			requireFormAssociated(i, "reportValidity");
			if (!hostWillValidate(i.host) || i.isValid()) return true;
			var ev = new helder.engine.dom.Event("invalid", {bubbles: false, cancelable: true});
			@:privateAccess ev.isTrusted = true;
			@:privateAccess i.host.dispatch(ev);
			return false;
		});

		Element.stated = (el, name) -> peek(el).internals?.stateSet.items.contains(name) == true;
		Element.semantics = (el, name) -> {
			var i = peek(el).internals;
			i == null ? null : switch name {
				case "role": i.ariaStrings.get(name);
				case "aria-label": i.ariaStrings.get("ariaLabel");
				case _: i.ariaElementLists.get("ariaLabelledByElements") == null ? null : "";
			}
		}
		final labelledBy = Element.labelledBy;
		Element.labelledBy = el -> {
			var own:Dynamic = el.hasAttribute("aria-labelledby") ? null : peek(el).internals?.ariaElementLists.get("ariaLabelledByElements");
			own == null ? labelledBy(el) : [for (x in Bind.sequence(own)) self(x, Element)];
		}
		op(proto("HTMLElement"), "attachInternals", 0, (t, _) -> {
			var el = self(t, Element);
			if (el.namespaceURI != Namespaces.HTML || isValueOf(el) != null || !valid(el.localName))
				throw new DOMException("Failed to execute 'attachInternals' on 'HTMLElement': Unable to attach ElementInternals to non-custom elements.", "NotSupportedError");
			if (peek(el).internals != null)
				throw new DOMException("Failed to execute 'attachInternals' on 'HTMLElement': ElementInternals for the specified element was already attached.", "NotSupportedError");
			var d = definitionOf(el);
			if (d == null) {
				var reg = registryOf(el);
				if (reg != null) d = reg.byName.get(el.localName);
			}
			if (d != null && d.disableInternals)
				throw new DOMException("Failed to execute 'attachInternals' on 'HTMLElement': ElementInternals is disabled for this custom element.", "NotSupportedError");
			var inst = new Internals(el);
			own(el).internals = inst;
			return new JsDom(ei, inst);
		});
	}

	// (shared by the nodes there is no more to know of: a script's createElement's, most of them)
	static final NONE = new Custom();
	static final TRACKED = new Custom(true);
	static final PLAIN = new Custom(true, "");

	static inline function peek(n:Node):Custom
		return n.customized ?? NONE;

	static function own(n:Node):Custom {
		var c:Null<Custom> = n.customized;
		if (c != null && c != TRACKED && c != PLAIN) return c;
		return n.customized = c == null ? new Custom() : new Custom(true, c.builtin);
	}

	static function clear(n:Node, f:Custom->Void)
		if (n.customized != null) f(own(n));

	static function track(n:Node) {
		var c = peek(n);
		if (c == NONE) n.customized = TRACKED else if (!c.tracked || c.unregistered || c.registry != null) {
			c = own(n);
			c.unregistered = false;
			c.registry = null;
			c.tracked = true;
		}
	}

	static function named(el:Element, name:String)
		if (name == "" && peek(el) == TRACKED) el.customized = PLAIN else if (peek(el).builtin != name) own(el).builtin = name;

	// (a window's customElements)
	static function global(?frame:FrameWindow):Registry {
		var r = new Registry(false, frame);
		r.jsObj = new JsDom(proto("CustomElementRegistry"), r);
		return r;
	}

	static function registryOfFrame(w:FrameWindow):Registry
		return w.registry ??= global(w);

	static inline function definitionOf(el:Element):Null<Definition>
		return peek(el).definition ?? peek(el).upgrading;

	static inline function isValueOf(el:Element):Null<String> {
		var v = peek(el).builtin;
		if (v != null) return v == "" ? null : v;
		return el.getAttribute("is");
	}

	static function lookupDef(reg:Registry, el:Element):Null<Definition> {
		if (reg.count == 0 || el.ns != Element.HTML) return null;
		var ln = el.localName;
		if (ln.indexOf("-") >= 0) {
			var auto = reg.byName.get(ln);
			if (auto != null && auto.localName == auto.name) return auto;
		}
		if (reg.builtinCount > 0) {
			var isVal = isValueOf(el);
			if (isVal != null) {
				var d = reg.byName.get(isVal);
				if (d != null && d.localName == ln && d.localName != d.name) return d;
			}
		}
		return null;
	}

	static function registryOf(n:Node):Null<Registry> {
		if (n == null) return null;
		if (peek(n).unregistered) return null;
		var r = peek(n).registry;
		if (r != null) return r;
		if (n.nodeType == Node.DOCUMENT_NODE) {
			if (n == Dom.document) return globalRegistry;
			var w = (cast n : Document).defaultView;
			return Std.isOfType(w, FrameWindow) ? registryOfFrame(cast w) : null;
		}
		if (peek(n).tracked) {
			var dr = registryOf(n.ownerDocument);
			return dr != null && !dr.isScoped ? dr : null;
		}
		if (n.nodeType == Node.DOCUMENT_FRAGMENT_NODE && @:privateAccess (cast n : helder.engine.dom.DocumentFragment).isShadow) {
			var sr:ShadowRoot = cast n;
			var dr = registryOf(sr.ownerDocument);
			return dr != null && !dr.isScoped ? dr : null;
		}
		if (n.nodeType == Node.ELEMENT_NODE) {
			var root = n.getRootNode();
			if (root != n && root.nodeType == Node.DOCUMENT_FRAGMENT_NODE && @:privateAccess (cast root : helder.engine.dom.DocumentFragment).isShadow) {
				if (peek(root).unregistered) {
					own(n).unregistered = true;
					return null;
				}
				var srReg = peek(root).registry;
				if (srReg != null) {
					own(n).registry = srReg;
					if (!srReg.roots.contains(n)) srReg.roots.push(n);
					return srReg;
				}
			}
			return registryOf(n.ownerDocument);
		}
		return null;
	}

	static function enqueue(el:Element, f:() -> Void) {
		var list = peek(el).reactions;
		if (list == null) own(el).reactions = list = [];
		list.push(f);
		if (peek(el).upgrading == null) {
			elementStack[elementStack.length - 1].push(el);
			Bind.hasReactions = true;
		}
	}

	// (per-element CEReactions queue drainage with nested frame support)
	static function run() {
		var top = elementStack[elementStack.length - 1];
		if (top.length == 0) {
			if (elementStack.length == 1) Bind.hasReactions = false;
			return;
		}
		elementStack[elementStack.length - 1] = [];
		elementStack.push([]);
		try {
			for (el in top) {
				var list = peek(el).reactions;
				if (list == null) continue;
				while (list.length > 0) {
					var f = list.shift();
					try f() catch (e:Dynamic) Dom.report(Std.isOfType(e, DOMException) ? wrap(e) : e);
					list = peek(el).reactions;
					if (list == null) break;
				}
			}
		} catch (e:Dynamic) {
			elementStack.pop();
			throw e;
		}
		var leftover = elementStack.pop();
		if (leftover != null && leftover.length > 0) {
			var cur = elementStack[elementStack.length - 1];
			for (el in leftover) cur.push(el);
			run();
		} else if (elementStack.length == 1 && elementStack[0].length == 0) {
			Bind.hasReactions = false;
		}
	}

	static function formOwnerOf(el:Element):Null<Element> {
		var formId = el.getAttribute("form");
		if (formId != null) {
			if (!el.isConnected || formId == "") return null;
			var root = el.getRootNode();
			var n:Null<Node> = root;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var e:Element = cast n;
					if (e.id == formId) return e.namespaceURI == Namespaces.HTML && e.localName == "form" ? e : null;
				}
				n = @:privateAccess Node.following(n, root);
			}
			return null;
		}
		var p = el.parentElement;
		while (p != null) {
			if (p.namespaceURI == Namespaces.HTML && p.localName == "form") return p;
			p = p.parentElement;
		}
		return null;
	}

	static function syncFormState(el:Element, d:Definition, onUpgrade = false) {
		if (!d.formAssociated) return;
		var newForm = formOwnerOf(el);
		var oldForm = peek(el).formOwner;
		if (newForm != oldForm) {
			if (newForm == null) clear(el, r -> r.formOwner = null) else own(el).formOwner = newForm;
			if (d.formAssociatedCb != null) enqueue(el, () -> call(d.formAssociatedCb, wrap(el), [wrap(newForm)]));
		}
		var dis = el.disabledControl();
		var wasDis = peek(el).disabled;
		if (onUpgrade) {
			if (dis) {
				own(el).disabled = true;
				if (d.formDisabledCb != null) enqueue(el, () -> call(d.formDisabledCb, wrap(el), [true]));
			}
		} else if (dis != wasDis) {
			own(el).disabled = dis;
			if (d.formDisabledCb != null) enqueue(el, () -> call(d.formDisabledCb, wrap(el), [dis]));
		}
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
		if (!reg.isScoped && (root.nodeType == Node.DOCUMENT_NODE || root.ownerDocument != reg.document()))
			throw new DOMException("Failed to execute 'initialize' on 'CustomElementRegistry': Cannot initialize a Document or foreign node with a global CustomElementRegistry.", "NotSupportedError");
		if (reg.isScoped && !reg.roots.contains(root)) reg.roots.push(root);
		var n:Null<Node> = root;
		while (n != null) {
			var nt = n.nodeType;
			if (nt == Node.DOCUMENT_NODE || nt == Node.ELEMENT_NODE
				|| (nt == Node.DOCUMENT_FRAGMENT_NODE && @:privateAccess (cast n : helder.engine.dom.DocumentFragment).isShadow)) {
				if (registryOf(n) == null) {
					clear(n, r -> r.unregistered = false);
					if (reg.isScoped) {
						clear(n, r -> r.tracked = false);
						own(n).registry = reg;
					} else {
						clear(n, r -> r.registry = null);
						own(n).tracked = true;
					}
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
		var localName = name;
		if (!absent(options) && options != null) {
			if (!isObject(options)) error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': parameter 3 is not an object.");
			var ext = getNamed(options, "extends");
			if (!absent(ext)) {
				var extStr = str(ext);
				if (reg.isScoped)
					throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': customized built-in elements are not supported in scoped registries", "NotSupportedError");
				if (valid(extStr) || Dom.tagInterface(extStr) == null)
					throw new DOMException("Failed to execute 'define' on 'CustomElementRegistry': \"" + extStr + "\" is not a valid built-in element name to extend", "NotSupportedError");
				localName = extStr;
			}
		}
		var proto = getNamed(ctor, "prototype");
		if (!isObject(proto)) error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': The prototype is not an object.");
		inline function callback(name:String):Dynamic {
			var f = getNamed(proto, name);
			if (absent(f)) return null;
			if (!isCallable(f)) return error("TypeError", "Failed to execute 'define' on 'CustomElementRegistry': " + name + " is not a function.");
			return f;
		}
		var connected = callback("connectedCallback"), disconnected = callback("disconnectedCallback"), connectedMove = callback("connectedMoveCallback"),
			adopted = callback("adoptedCallback"), changed = callback("attributeChangedCallback");
		var observed:Array<String> = [];
		if (changed != null) {
			var list = getNamed(ctor, "observedAttributes");
			if (!absent(list)) observed = [for (x in Bind.sequence(list)) str(x)];
		}
		var disabled = getNamed(ctor, "disabledFeatures");
		var features = absent(disabled) ? [] : [for (x in Bind.sequence(disabled)) str(x)];
		var formAssociated = bool(getNamed(ctor, "formAssociated"));
		var formAssocCb:Dynamic = null, formResetCb:Dynamic = null, formDisCb:Dynamic = null, formStateCb:Dynamic = null;
		if (formAssociated) {
			formAssocCb = callback("formAssociatedCallback");
			formResetCb = callback("formResetCallback");
			formDisCb = callback("formDisabledCallback");
			formStateCb = callback("formStateRestoreCallback");
		}
		var d = new Definition(name, localName, ctor, proto, connected, disconnected, connectedMove, adopted, changed, observed, reg);
		d.disableShadow = features.contains("shadow");
		d.disableInternals = features.contains("internals");
		d.formAssociated = formAssociated;
		d.formAssociatedCb = formAssocCb;
		d.formResetCb = formResetCb;
		d.formDisabledCb = formDisCb;
		d.formStateRestoreCb = formStateCb;
		reg.byName.set(name, d);
		reg.byCtor.set(ctor, d);
		reg.count++;
		if (d.localName != d.name) reg.builtinCount++;
		// (upgrade matching elements in shadow-including tree order)
		var seen = new haxe.ds.ObjectMap<Element, Bool>();
		function maybeUpgrade(e:Element) {
			if (!seen.exists(e) && e.namespaceURI == Namespaces.HTML && e.localName == d.localName
				&& (d.localName == d.name || isValueOf(e) == d.name) && registryOf(e) == reg) {
				seen.set(e, true);
				final el = e;
				enqueue(el, () -> upgrade(el, d));
			}
		}
		@:privateAccess Node.eachShadowIncluding(reg.isScoped ? Dom.here() : reg.document(), maybeUpgrade);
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

	static function defined(el:Element, d:Definition)
		el.setState(ElementState.DEFINED | (d.formAssociated ? ElementState.ASSOCIATED : 0), true);

	// (its states changed: a count, for the styles of :state(), and their hash, for what may share its styles)
	static function restate(s:StateSet) {
		var hash = 0;
		for (name in s.items) for (i in 0...name.length) hash = hash * 31 + name.charCodeAt(i);
		s.host.changeState(0x7FFFE000, (s.host.state + 0x2000) & ElementState.STATES | (hash & 0x7FFF) << 16);
	}

	// HTMLElement / built-in interface constructor for a custom element (new.target its definition's)
	static function construct(nt:Dynamic, expectedIface:String):Dynamic {
		var d:Null<Definition> = null;
		if (constructingDefs.length > 0) {
			var top = constructingDefs[constructingDefs.length - 1];
			if (top.ctor == nt) d = top;
		}
		if (d == null) d = registryOf(Dom.here())?.byCtor.get(nt) ?? globalRegistry.byCtor.get(nt);
		if (d == null) return error("TypeError", "Illegal constructor");
		var dIface = d.localName == d.name ? "HTMLElement" : Dom.tagInterface(d.localName);
		if (dIface != expectedIface) return error("TypeError", "Illegal constructor");
		var p = getNamed(nt, "prototype");
		var elemProto:JsObject = isObject(p) ? cast p : proto(expectedIface);
		if (d.stack.length == 0) {
			var targetDoc = currentDoc != null ? currentDoc : d.registry.isScoped ? Dom.here() : d.registry.document();
			var el = targetDoc.createElementNS(Namespaces.HTML, d.localName);
			if (d.registry.isScoped) {
				own(el).registry = d.registry;
				if (!d.registry.roots.contains(el)) d.registry.roots.push(el);
			} else {
				own(el).tracked = true;
			}
			own(el).builtin = d.localName != d.name ? d.name : "";
			own(el).definition = d;
			el.markFlags(Node.FLAG_HOOKED);
			defined(el, d);
			var o = new JsDom(elemProto, el);
			el.script = o;
			return o;
		}
		var el = d.stack[d.stack.length - 1];
		if (el == null) return error("TypeError", "This instance is already constructed");
		var o:JsObject = wrap(el);
		o.reproto(elemProto);
		d.stack[d.stack.length - 1] = null;
		return o;
	}

	static inline function stampReg(el:Node, reg:Null<Registry>) {
		if (reg == null) {
			Node.scopedCustomRegistries = true;
			own(el).unregistered = true;
			clear(el, r -> r.registry = null);
			clear(el, r -> r.tracked = false);
		} else if (reg.isScoped) {
			Node.scopedCustomRegistries = true;
			clear(el, r -> r.unregistered = false);
			clear(el, r -> r.tracked = false);
			own(el).registry = reg;
			if (!reg.roots.contains(el)) reg.roots.push(el);
		} else {
			track(el);
		}
	}

	// createElement / createElementNS with custom elements, {is}, and {customElementRegistry}
	static function create(doc:Document, name:String, prefix:Null<String>, opts:Dynamic, isNS:Bool, namespace:Null<String>):Null<Dynamic> {
		// Fast path: known lowercase HTML tag with no options and no scoped custom registries
		if (!isNS && @:privateAccess doc.isHTML && (absent(opts) || !isObject(opts)) && !Node.scopedCustomRegistries) {
			var tid = helder.engine.dom.Tags.id(name);
			if (tid != 0 && tid <= helder.engine.dom.Tags.XMP) {
				var el = Element.create(doc, name, Namespaces.HTML, prefix, tid);
				el.customized = PLAIN;
				return wrap(el);
			}
		}
		if (!isNS && !helder.engine.dom.Names.validElementLocalName(name))
			throw new DOMException("invalid name", "InvalidCharacterError");
		var local = !isNS && @:privateAccess doc.isHTML ? helder.engine.dom.Names.lower(name) : name;
		// Fast path: standard non-custom element with no options object and no scoped document registry
		if ((absent(opts) || !isObject(opts)) && !Node.scopedCustomRegistries) {
			var targetNs = isNS ? namespace : (@:privateAccess doc.isHTML ? Namespaces.HTML : null);
			if (targetNs != Namespaces.HTML || local.indexOf("-") < 0) {
				var el = Element.create(doc, local, targetNs, prefix);
				el.customized = PLAIN;
				return wrap(el);
			}
		}
		var explicitReg = false;
		var reg:Null<Registry> = registryOf(doc);
		var isVal:Null<String> = null;
		if (!absent(opts) && isObject(opts)) {
			var rOpt = getNamed(opts, "customElementRegistry");
			if (!absent(rOpt)) {
				explicitReg = true;
				reg = rOpt == null ? null : of(rOpt, Registry, "CustomElementRegistry");
				if (reg != null && !reg.isScoped && reg != registryOf(doc))
					throw new DOMException("Failed to execute 'createElement' on 'Document': Cannot use global CustomElementRegistry with another document.", "NotSupportedError");
			}
			var isOpt = getNamed(opts, "is");
			if (!absent(isOpt)) isVal = str(isOpt);
		}
		inline function stampCreated(el:Element) {
			if (explicitReg) stampReg(el, reg)
			else if (reg != null && reg.isScoped) stampReg(el, reg)
			else {
				track(el);
			}
		}
		if (namespace != Namespaces.HTML) {
			var el = Element.create(doc, local, namespace, prefix);
			stampCreated(el);
			named(el, isVal ?? "");
			if (isVal != null) el.setAttribute("is", isVal);
			return wrap(el);
		}
		var d:Null<Definition> = null;
		if (reg != null) {
			var auto = reg.byName.get(local);
			if (auto != null && auto.localName == auto.name) {
				d = auto;
			} else if (isVal != null) {
				var cand = reg.byName.get(isVal);
				if (cand != null && cand.localName == local && cand.localName != cand.name) d = cand;
			}
		}
		if (d == null) {
			var el = isNS ? Element.create(doc, local, Namespaces.HTML, prefix) : doc.createElement(name);
			stampCreated(el);
			named(el, isVal ?? "");
			if (isVal != null) el.setAttribute("is", isVal);
			return wrap(el);
		}
		if (d.localName != d.name) {
			// Customized built-in element: create built-in, upgrade synchronously, set `is` attribute
			var el = isNS ? Element.create(doc, local, Namespaces.HTML, prefix) : doc.createElement(name);
			stampCreated(el);
			own(el).builtin = isVal;
			try {
				upgrade(el, d);
			} catch (e:Dynamic) {
				Dom.report(Std.isOfType(e, DOMException) ? wrap(e) : e);
			}
			if (isVal != null) el.setAttribute("is", isVal);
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
			if (isVal != null) el.setAttribute("is", isVal);
			return o;
		} catch (e:Dynamic) {
			if (constructingDefs.length > 0 && constructingDefs[constructingDefs.length - 1] == d) constructingDefs.pop();
			currentDoc = prevDoc;
			// (a constructor that failed: reported, and an HTMLUnknownElement made in its place)
			Dom.report(Std.isOfType(e, DOMException) ? wrap(e) : e);
			var el = isNS ? Element.create(doc, local, Namespaces.HTML, prefix) : doc.createElement(local);
			own(el).failed = true;
			stampCreated(el);
			named(el, isVal ?? "");
			if (isVal != null) el.setAttribute("is", isVal);
			var o:JsDom = wrap(el);
			o.reproto(proto("HTMLUnknownElement"));
			return o;
		}
	}

	static function cloneNode(src:Node, deep:Bool):Dynamic {
		var cloned = src.cloneNode(deep);
		var doc:Null<Document> = src.nodeType == Node.DOCUMENT_NODE ? cast src : src.ownerDocument;
		copyRegistries(src, cloned, doc == null ? null : registryOf(doc), false, false);
		return wrap(cloned);
	}

	// importNode with ImportNodeOptions { selfOnly, customElementRegistry }
	static function importNode(doc:Document, src:Node, opts:Dynamic):Dynamic {
		var deep = false;
		var hasOverride = false;
		var overrideReg:Null<Registry> = null;
		if (!absent(opts) && isObject(opts)) {
			deep = !memberBool(opts, "selfOnly");
			var rOpt = getNamed(opts, "customElementRegistry");
			if (!absent(rOpt)) {
				hasOverride = true;
				overrideReg = rOpt == null ? null : of(rOpt, Registry, "CustomElementRegistry");
				if (overrideReg != null && !overrideReg.isScoped && overrideReg != registryOf(doc))
					throw new DOMException("Failed to execute 'importNode' on 'Document': Cannot use global CustomElementRegistry with another document.", "NotSupportedError");
			}
		} else {
			deep = bool(opts);
		}
		var fallbackReg = hasOverride ? overrideReg : registryOf(doc);
		var cloned = doc.importNode(src, deep);
		copyRegistries(src, cloned, fallbackReg, hasOverride, true);
		return wrap(cloned);
	}

	static function copyRegistries(orig:Node, copy:Node, fallbackReg:Null<Registry>, hasOverride:Bool, importing:Bool) {
		inline function assignReg(o:Node, c:Node):Null<Registry> {
			if (hasOverride) {
				stampReg(c, fallbackReg);
				return fallbackReg;
			}
			var origScoped = peek(o).registry;
			if (origScoped != null) {
				stampReg(c, origScoped);
				return origScoped;
			}
			var origNull = peek(o).unregistered || (!peek(o).tracked && registryOf(o) == null);
			// (none: the importing document's, a template's contents; a clone's none too)
			if (origNull && (!importing || fallbackReg == null)) {
				stampReg(c, null);
				return null;
			}
			// orig had global/document-tracked registry
			if (fallbackReg != null && fallbackReg.isScoped) {
				stampReg(c, fallbackReg);
				return fallbackReg;
			}
			// Track target document's global registry (even if currently null)
			track(c);
			return fallbackReg;
		}
		if (orig.nodeType == Node.ELEMENT_NODE && copy.nodeType == Node.ELEMENT_NODE) {
			var origEl:Element = cast orig;
			var copyEl:Element = cast copy;
			if (!Node.scopedCustomRegistries && !hasOverride && fallbackReg != null && fallbackReg.count == 0 && origEl.customized == PLAIN) {
				copyEl.customized = PLAIN;
			} else {
				var isVal = isValueOf(origEl);
				named(copyEl, isVal ?? "");
				var assigned = assignReg(origEl, copyEl);
				if (assigned != null) tryUpgradeIn(copyEl, assigned);
			}
			var origShadow = origEl.shadow();
			var copyShadow = copyEl.shadow();
			if (origShadow != null && copyShadow != null) {
				var srReg = assignReg(origShadow, copyShadow);
				copyChildrenRegistries(origShadow, copyShadow, srReg, hasOverride, importing);
			}
		}
		copyChildrenRegistries(orig, copy, fallbackReg, hasOverride, importing);
	}

	static function copyChildrenRegistries(orig:Node, copy:Node, fallbackReg:Null<Registry>, hasOverride:Bool, importing:Bool) {
		var oc = orig.firstChild;
		var cc = copy.firstChild;
		while (oc != null && cc != null) {
			copyRegistries(oc, cc, fallbackReg, hasOverride, importing);
			oc = oc.nextSibling;
			cc = cc.nextSibling;
		}
	}

	// (an element upgraded: its attributes', connection's, and form callbacks queued, then its constructor run on it)
	static function upgrade(el:Element, d:Definition) {
		if (peek(el).definition != null || peek(el).failed) return;
		own(el).failed = true;
		if (d.disableShadow && el.shadow() != null) {
			clear(el, r -> r.reactions = null);
			throw new DOMException("Failed to upgrade custom element: shadow root is disabled for this custom element.", "NotSupportedError");
		}
		own(el).upgrading = d;
		if (d.attributeChanged != null) {
			var attrs = el.attributes;
			for (i in 0...attrs.length) {
				var a = attrs.item(i);
				if (a != null && d.observed.contains(a.localName)) {
					final local = a.localName, val = a.value, ns = a.namespaceURI;
					enqueue(el, () -> call(d.attributeChanged, wrap(el), [local, null, val, ns]));
				}
			}
		}
		if (el.isConnected && d.connected != null) enqueue(el, () -> call(d.connected, wrap(el), []));
		if (d.formAssociated) syncFormState(el, d, true);
		d.stack.push(el);
		constructingDefs.push(d);
		var o:Dynamic;
		try {
			o = construct_(d.ctor, []);
		} catch (e:Dynamic) {
			// (a failed upgrade: its element's reactions dropped, the error reported)
			if (constructingDefs.length > 0 && constructingDefs[constructingDefs.length - 1] == d) constructingDefs.pop();
			d.stack.pop();
			clear(el, r -> r.upgrading = null);
			clear(el, r -> r.reactions = null);
			throw e;
		}
		if (constructingDefs.length > 0 && constructingDefs[constructingDefs.length - 1] == d) constructingDefs.pop();
		d.stack.pop();
		clear(el, r -> r.upgrading = null);
		if (o != wrap(el)) {
			clear(el, r -> r.reactions = null);
			error("TypeError", "Custom element constructors must call super() first and must not return a different object");
		}
		clear(el, r -> r.failed = false);
		own(el).definition = d;
		el.markFlags(Node.FLAG_HOOKED);
		defined(el, d);
		var pending = peek(el).reactions;
		if (pending != null && pending.length > 0) {
			elementStack[elementStack.length - 1].push(el);
			Bind.hasReactions = true;
		}
	}

	static function tryUpgradeIn(el:Element, reg:Registry) {
		if (el.namespaceURI != Namespaces.HTML || peek(el).definition != null || peek(el).failed) return;
		var d = lookupDef(reg, el);
		if (d != null) enqueue(el, () -> upgrade(el, d));
	}

	static function tryUpgrade(el:Element) {
		if (el.namespaceURI != Namespaces.HTML || peek(el).definition != null || peek(el).failed) return;
		var reg = registryOf(el);
		if (reg == null) return;
		var d = lookupDef(reg, el);
		if (d != null) enqueue(el, () -> upgrade(el, d));
	}

	public function connected(el:Element) {
		if (peek(el).registry == null && !peek(el).unregistered && !peek(el).tracked) registryOf(el);
		var d = peek(el).definition;
		if (d == null) {
			if (el.localName.indexOf("-") > 0 || isValueOf(el) != null) tryUpgrade(el);
			return;
		}
		if (d.connected != null) enqueue(el, () -> call(d.connected, wrap(el), []));
		if (d.formAssociated) syncFormState(el, d);
	}

	public function disconnected(el:Element) {
		var d = peek(el).definition;
		if (d == null) return;
		if (d.disconnected != null) enqueue(el, () -> call(d.disconnected, wrap(el), []));
		if (d.formAssociated) syncFormState(el, d);
	}

	static function moved(el:Element) {
		var d = peek(el).definition;
		if (d == null) return;
		if (d.connectedMove != null) {
			enqueue(el, () -> call(d.connectedMove, wrap(el), []));
		} else {
			if (d.disconnected != null) enqueue(el, () -> call(d.disconnected, wrap(el), []));
			if (d.connected != null) enqueue(el, () -> call(d.connected, wrap(el), []));
		}
		if (d.formAssociated) syncFormState(el, d);
	}

	public function adopted(el:Element, old:Document, now:Document) {
		var d = peek(el).definition;
		if (d != null && d.adopted != null) enqueue(el, () -> call(d.adopted, wrap(el), [wrap(old), wrap(now)]));
	}

	public function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {
		if (namespace == null && name == "disabled" && el.namespaceURI == Namespaces.HTML && el.localName == "fieldset") {
			var n:Null<Node> = el.firstChild;
			while (n != null) {
				if (n.nodeType == Node.ELEMENT_NODE) {
					var sub:Element = cast n;
					var sd = peek(sub).definition;
					if (sd != null && sd.formAssociated) syncFormState(sub, sd);
				}
				n = @:privateAccess Node.following(n, el);
			}
		}
		var d = peek(el).definition;
		if (d == null) return;
		if (d.attributeChanged != null && d.observed.contains(name))
			enqueue(el, () -> call(d.attributeChanged, wrap(el), [name, old, value, namespace]));
		if (d.formAssociated && namespace == null && (name == "disabled" || name == "form"))
			syncFormState(el, d);
	}

	public function shadowDisabled(el:Element):Bool {
		var d = definitionOf(el);
		if (d == null) {
			var reg = registryOf(el);
			if (reg != null) d = lookupDef(reg, el);
		}
		return d != null && d.disableShadow;
	}
}
