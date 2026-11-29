package helder.view;

import helder.view.Syntax;

// The markup compiler's middle (typescript's README): one literal's code, decided
// here for every language, written by a Target in its own (the Haxe macro's
// expressions; helder's compiler, TypeScript's lowering): its holes ({expr}
// children and attribute values, spreads, components' factories) declared
// in source order where the literal is, and its mount: each element made
// by tag and put in its parent, its attributes set (static ones and values
// of a type never reactive straight to the renderer, the others through
// its runtime, which binds the reactive ones), its children after it
// (static text joined, runs of text and holes through the runtime),
// components called through factories (() -> Name({props}), their children
// a literal of their own). Plain Haxe: no macro API.
class Plan<E> {
	// (every literal planned, in order: its id names its holes and locals)
	public static var count = 0;
	// the root (helder.view.Root: RootView), as a literal's renderer: components only, no code to mount
	public static inline final ROOT = "helder.view.Root";

	final target:Target<E>;
	// the renderer it is compiled for; null: agnostic, for every renderer the program reaches (after typing)
	final renderer:Null<String>;
	final id = count++;
	final holes:Array<E> = [];
	final holeNames:Array<{name:String, factory:Bool}> = [];
	var vars = 0;
	// (a literal of components and holes only: its components' factories are
	// holes, shared by mount and parts)
	var shared = false;
	// (where it starts in its root literal: a component's children's, the component's tag)
	final at:Int;

	public function new(target:Target<E>, renderer:Null<String>, at = 0) {
		this.target = target;
		this.renderer = renderer;
		this.at = at;
	}

	public function compile(root:PNode):E {
		shared = valueOnly(root);
		if (renderer == ROOT && !shared) {
			var n = firstNode(root);
			target.error("markup: " + (n == null ? "text" : "<" + n.name + ">") + " needs a renderer's parent: a root (RootView: UiWindow.run's, Render.open's) holds components only (<Surface>...)",
				n == null ? null : {at: n.at, length: n.name.length});
		}
		var body = mountBody(root);
		var parts:Null<Array<E>> = null;
		if (shared) {
			parts = [];
			collect(root, parts);
		}
		return target.view({
			renderer: renderer,
			holes: holes,
			holeNames: holeNames,
			body: body,
			parts: parts,
			at: at
		});
	}

	function mountBody(root:PNode):Array<E> {
		return switch root.kind {
			case PElement(name, attrs, children, at) if (isComponent(name)):
				[component(name, attrs, children, at, target.ident("__p"), target.ident("__b"), target.ident("__o"))];
			case PElement(name, attrs, children, at): element(name, attrs, children, at, target.ident("__p"), true);
			case PFragment(children): this.children(children, target.ident("__p"), target.ident("__b"), target.ident("__o"), target.bool(false));
			case _: [];
		}
	}

	// the literal's hole for e: a local, evaluated in source order (factory: a component's, Void->Any)
	function hole(e:E, factory = false):E {
		var name = '__h${id}_${holes.length}';
		holes.push(target.holeDecl(name, e, factory));
		holeNames.push({name: name, factory: factory});
		return target.holeRef(name, e);
	}

	function fresh(prefix:String):String
		return '__$prefix${id}_${vars++}';

	// (the first element or text of a literal not of components only: null, a text)
	static function firstNode(n:PNode):Null<{name:String, at:Int}>
		return switch n.kind {
			case PElement(name, _, children, at): isComponent(name) ? null : {name: name, at: at};
			case PFragment(children):
				for (c in clean(children)) {
					if (c.kind.match(PText(_))) return null;
					var f = firstNode(c);
					if (f != null || !valueOnly(c)) return f;
				}
				null;
			case _: null;
		}

	// the renderer of the markup in its holes (a root's: none, agnostic)
	inline function inner():Null<String>
		return renderer == ROOT ? null : renderer;

	// content of components, holes and fragments only (no element, no text)
	static function valueOnly(n:PNode):Bool
		return switch n.kind {
			case PElement(name, _, _, _): isComponent(name);
			case PFragment(children): Lambda.foreach(clean(children), valueOnly);
			case PExpr(_, _): true;
			case PText(_): false;
		}

	// a shared literal's parts: its components called, its holes
	function collect(n:PNode, out:Array<E>)
		switch n.kind {
			case PFragment(children):
				for (c in clean(children))
					collect(c, out);
			case PElement(_, _, _, _):
				var f = factories.shift();
				out.push(target.callValue(f));
			case PExpr(_, _):
				out.push(valueHoles.shift());
			case PText(_):
		}

	// (a shared literal's factories and holes, in source order, for collect)
	final factories:Array<E> = [];
	final valueHoles:Array<E> = [];

	static function clean(cs:Array<PNode>):Array<PNode>
		return [for (c in cs) if (exprNotEmpty(c)) c];

	// the neutral elements: ui's own (helder.view.Vocabulary), a page's
	// renderer realising them as its elements. In ui's literals and
	// single-source ones (@:neutral) helder's elements and HTML's of the
	// table (button, p, h2...); in another's helder's own alone, the rest
	// the renderer's own (a page's button; natively ui's button still,
	// NodeRenderer making HTML's names as it does)
	function isNeutral(name:String):Bool
		return renderer == UI || renderer == null && target.singleSource() ? Vocabulary.isElement(name) : Vocabulary.anywhere(name);

	// a component's tag: dotted, or capitalized
	public static function isComponent(name:String):Bool {
		var last = name.split(".").pop();
		return name.indexOf(".") >= 0 || (last.length > 0 && last.charAt(0) == last.charAt(0).toUpperCase() && last.charAt(0) != last.charAt(0).toLowerCase());
	}

	public static function exprNotEmpty(c:PNode):Bool
		return switch c.kind {
			case PExpr(code, _): StringTools.trim(stripComments(code)) != "";
			case _: true;
		}

	public static function stripComments(s:String):String
		return ~/\/\*[\s\S]*?\*\//g.replace(~/\/\/[^\n]*/g.replace(s, ""), "");

	// an element: made, put in parent (top: before __b, pushed to __o), its
	// attributes, its children; one its renderer does not list (@:elements) an error
	function element(name:String, attrs:Array<PAttr>, children:Array<PNode>, at:Int, parent:E, top:Bool):Array<E> {
		twice(name, attrs);
		// (<svg>: ui's an image of the drawing, its shapes fixed when
		// compiled; another renderer's (a page's DOM) SVG's elements; an
		// agnostic literal's both, each renderer its own: target.choose)
		if (name == "svg" && renderer == UI) return svg(attrs, children, at, parent, top);
		if (name == "svg" && renderer == null && fixed(attrs.filter(a -> DRAWING.indexOf(a.name) >= 0), children))
			return target.choose(UI, svg(attrs, children, at, parent, top), made(name, attrs, children, at, parent, top));
		return made(name, attrs, children, at, parent, top);
	}

	function made(name:String, attrs:Array<PAttr>, children:Array<PNode>, at:Int, parent:E, top:Bool):Array<E> {
		// (a tag none of ui's elements is: in ui's literals an error, the one
		// meant named; a prefix (view:button) in any)
		if (target.checked()) {
			var bad = Vocabulary.tag(name, renderer != UI);
			if (bad != null) target.error(bad, {at: at, length: name.length});
		}
		if (renderer != null) {
			var els = target.elements(renderer);
			if (els != null && els.indexOf(name) < 0)
				target.error("markup: <" + name + "> is no element of " + renderer + " (" + els.join(", ") + ")", {at: at, length: name.length});
			// (its props, when its renderer declares them: another name an error at it)
			var props = target.props(renderer, name);
			if (props != null)
				for (a in attrs) {
					var n = a.name;
					if (a.value.match(ASpread(_, _)) || n == "key" || n == "ref" || n == "style" || (StringTools.startsWith(n, "on") && n.length > 2)) continue;
					if (props.indexOf(n) < 0) target.error("markup: <" + name + "> has no prop " + n + " (" + props.join(", ") + ")", {at: a.at, length: n.length});
				}
		}
		var v = fresh("e");
		imageVar = v;
		var e = target.ident(v);
		var neutral = isNeutral(name);
		if (neutral && target.checked()) words(name, attrs);
		var create = neutral ? target.call(Neutral, "element", [target.string(name)], null) : target.call(Host, "createElement", [target.string(name)], null);
		// (its fixed attributes set once, on a template its mounts clone: where the renderer clones, not live)
		var made:Null<E> = null;
		if (renderer != null && !target.liveOn() && target.clones(renderer)) {
			var fixed = [for (a in attrs) if (fixedAttr(a)) a];
			if (fixed.length > 0) {
				var tv = v + "_t", make = [target.declare(tv, create, null)];
				for (a in fixed) {
					var s = attr(target.ident(tv), a, neutral ? name : null, name);
					if (s != null) make.push(s);
				}
				made = target.template(v, at, make, tv);
				if (made != null) attrs = [for (a in attrs) if (fixed.indexOf(a) < 0) a];
			}
		}
		var out = [
			made ?? target.declare(v, create, null),
			top ? target.call(Runtime, "put", [parent, e, target.ident("__b"), target.ident("__o")], null) : target.call(Host, "insert", [parent, e, target.nil()], null)
		];
		var located = target.located(e, at);
		if (located != null) out.push(located);
		for (a in attrs) {
			var s = attr(e, a, neutral ? name : null, name);
			if (s != null) out.push(s);
		}
		var kids = clean(children);
		if (kids.length == 0) return out;
		if (Lambda.foreach(kids, k -> k.kind.match(PText(_) | PExpr(_, _)))) {
			// (text only: the element's own text when it holds text)
			var parts = [for (k in kids) part(k)];
			if (Lambda.foreach(kids, fixedText)) out.push(target.call(Runtime, "textOf", [e, join(kids)], null));
			else out.push(target.call(Runtime, "flat", [e, target.string(name), target.anyArray(parts)], null));
			return out;
		}
		var t = fresh("t");
		out.push(target.declare(t, target.call(Host, "holdsText", [e], null), null));
		return out.concat(this.children(kids, e, target.nil(), target.nil(), target.ident(t), true));
	}

	// (an attribute the same on every mount: a string, a flag, a literal number or string; no event, key, ref or style)
	function fixedAttr(a:PAttr):Bool {
		var n = a.name;
		if (n == "key" || n == "ref" || n == "style" || StringTools.startsWith(n, "on") && n.length > 2) return false;
		return switch a.value {
			case AStatic(_) | AFlag: !envValue(a.value);
			case AExpr(code, at): target.isLiteral(target.code(code, at, inner(), true));
			case ASpread(_, _): false;
		}
	}

	// ui's renderer
	public static inline final UI = "helder.ui.view.NodeRenderer";

	// an <svg>'s own attributes that are the drawing's (the rest the image's:
	// its size, color for currentColor, layout, label, opacity, transform)
	static final DRAWING = ["xmlns", "version", "viewBox", "preserveAspectRatio", "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width",
		"stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity", "clip-rule"];

	// <svg> as an image (ui's <image src>): its shapes and their attributes
	// fixed, read as SVG when compiled (target.drawing), its own
	// attributes the image's but the drawing's (DRAWING; width and height
	// both's, its size as drawn when it has no viewBox)
	function svg(attrs:Array<PAttr>, children:Array<PNode>, at:Int, parent:E, top:Bool):Array<E> {
		var node = [], drawing = [];
		for (a in attrs) {
			if (DRAWING.indexOf(a.name) >= 0) drawing.push(a) else node.push(a);
			if ((a.name == "width" || a.name == "height") && a.value.match(AStatic(_))) drawing.push(a);
		}
		var text = "<svg" + (Lambda.exists(drawing, a -> a.name == "xmlns") ? "" : ' xmlns="http://www.w3.org/2000/svg"');
		text += svgAttrs("svg", drawing) + ">";
		for (c in children)
			text += svgText(c);
		var out = element("image", node, [], at, parent, top);
		var e = target.ident(imageVar);
		out.push(target.call(Neutral, "property", [e, target.string("image"), target.string("src"), hole(target.drawing(text + "</svg>", {at: at, length: 3}))],
			{at: at, length: 3}));
		return out;
	}

	// (an agnostic <svg> whose drawing is fixed: its own drawing attributes and every shape's
	// strings, no {...}; another, drawn when it runs, stays SVG's elements, ui's none)
	static function fixed(attrs:Array<PAttr>, children:Array<PNode>):Bool {
		for (a in attrs)
			if (!a.value.match(AStatic(_) | AFlag)) return false;
		for (c in children)
			switch c.kind {
				case PElement(_, as, cs, _):
					if (!fixed(as, cs)) return false;
				case PFragment(cs):
					if (!fixed([], cs)) return false;
				case PExpr(_, _):
					return false;
				case PText(_):
			}
		return true;
	}

	// (the last element made's local)
	var imageVar = "";

	function svgAttrs(tag:String, attrs:Array<PAttr>):String {
		var s = "";
		for (a in attrs) {
			var v = switch a.value {
				case AStatic(v): StringTools.htmlEscape(v, true);
				case AFlag: "";
				case _: target.error("markup: <" + tag + ">'s " + a.name + " is fixed when compiled, a drawing's: a string (a drawing made when the program runs: Svg.read)",
						{at: a.at, length: a.name.length});
			}
			s += " " + a.name + '="' + v + '"';
		}
		return s;
	}

	function svgText(n:PNode):String
		return switch n.kind {
			case PElement(name, attrs, children, at):
				var s = "<" + name + svgAttrs(name, attrs);
				var inner = [for (c in children) svgText(c)].join("");
				s + (inner == "" ? "/>" : ">" + inner + "</" + name + ">");
			case PFragment(children): [for (c in children) svgText(c)].join("");
			case PText(t): StringTools.trim(t) == "" ? "" : StringTools.htmlEscape(t);
			case PExpr(_, at): target.error("markup: an <svg>'s shapes are fixed when compiled: no {...} in them (a drawing made when the program runs: Svg.read)", {at: at, length: 1});
		}

	// children into parent before before (pushed to out), runs of text and
	// holes joined (span: in an element that holds text, as spans; end: the
	// parent's last children, a run ending them told so)
	function children(cs:Array<PNode>, parent:E, before:E, out:E, span:E, end = false):Array<E> {
		var s:Array<E> = [];
		var run:Array<PNode> = [], parts:Array<E> = [];
		var top = !target.isNull(before);
		function flush(last = false) {
			if (run.length == 0) return;
			var tail = last ? [target.bool(true)] : [];
			if (Lambda.foreach(run, fixedText)) s.push(target.call(Runtime, "text", [parent, before, out, join(run), span], null));
			else if (run.length == 1) s.push(target.call(Runtime, "hole", [parent, before, out, parts[0], span].concat(tail), null));
			else s.push(target.call(Runtime, "run", [parent, before, out, target.anyArray(parts), span].concat(tail), null));
			run = [];
			parts = [];
		}
		var cs = clean(cs);
		for (k in 0...cs.length)
			switch cs[k].kind {
				case PText(_) | PExpr(_, _):
					run.push(cs[k]);
					parts.push(part(cs[k]));
				case PElement(name, attrs, children, at) if (isComponent(name)):
					flush();
					s.push(component(name, attrs, children, at, parent, before, out));
				case PElement(name, attrs, children, at):
					flush();
					s = s.concat(element(name, attrs, children, at, parent, top));
				case PFragment(children):
					flush();
					s = s.concat(this.children(children, parent, before, out, target.bool(false), end && k == cs.length - 1));
			}
		flush(end);
		return s;
	}

	// a child of a run: its text, or its hole
	function part(c:PNode):E
		return switch c.kind {
			case PText(t) if (!fixedText(c)): hole(target.thunk(target.live(target.string(t), LText(c.at, c.end))));
			case PText(t): target.string(t);
			case PExpr(code, at):
				var h = hole(reactive(target.code(code, at, inner(), false)));
				if (shared) valueHoles.push(h);
				h;
			case _: throw "unreachable";
		}

	// (a value that may read (3.3: a call, a field read through a getter): a
	// function of it, which the runtime binds)
	function reactive(x:Null<E>):Null<E>
		return x != null && target.mayRead(x) ? target.thunk(x) : x;

	// --- live literals (dev builds: helder.view.Live, helder.dev.Literals)

	// a text set as it is: not a live literal (a release build, a text of no place)
	function fixedText(k:PNode):Bool
		return switch k.kind {
			case PText(t): !target.liveOn() || k.at == null || StringTools.trim(t) == "";
			case _: false;
		}

	// a literal attribute's value as its slot's read, a hole bound as one that reads; null: not live
	function liveAttr(name:String, value:E, at:LiveAt):Null<E> {
		if (!target.liveOn() || Live.fixed(name)) return null;
		var x = target.live(value, at);
		return x == null ? null : hole(target.thunk(x));
	}

	// (a style attribute's value: the renderer's own where it is known, Renders' styleOf, bound as what it is
	// made of; in an agnostic literal as it is, a call marked true where it may be an object, objectStyle, which
	// a renderer typing its styles reads apart)
	function style(x:E):E {
		if (inner() == null) return reactive(x);
		var of = target.styleOf(inner(), x);
		return target.mayRead(x) ? target.thunk(of) : of;
	}

	// a component's literal prop as its slot's read (bound when the prop reads), else as given
	function liveProp(name:String, value:E, at:LiveAt, reads:Bool):E {
		if (!target.liveOn() || Live.fixed(name)) return value;
		var x = target.live(value, at);
		return x == null ? value : reads ? target.thunk(x) : x;
	}

	function join(run:Array<PNode>):E
		return target.string([for (k in run) switch k.kind {
			case PText(t): t;
			case _: "";
		}].join(""));

	// an attribute's statement (null: none, as key)
	function attr(e:E, a:PAttr, ?tag:String, ?element:String):Null<E> {
		var name = a.name;
		var event = StringTools.startsWith(name, "on") && name.length > 2;
		var ap = {at: a.at, length: name.length};
		if (tag != null) return neutralAttr(e, a, tag, event, ap);
		// (a prop of its own typed setter: Renders' @:setters)
		if (!event && renderer != null && element != null && name != "ref" && name != "key" && name != "style" && !a.value.match(ASpread(_, _))
			&& target.typedProp(renderer, element, name))
			return typedAttr(e, a, element, ap);
		return switch a.value {
			case AStatic(_) | AFlag:
				var v = switch a.value {
					case AStatic(s): target.string(s);
					case _: target.bool(true);
				}
				var live = event || envValue(a.value) ? null : liveAttr(name, v, LAttr(a.at, name));
				if (live != null) return target.call(Runtime, "prop", [e, target.string(name, ap), live], ap);
				if (event) target.call(Host, "listen", [e, target.string(name, ap), v], ap);
				else switch name {
					case "key": null;
					case "style": target.call(Host, "setStyle", inner() == null ? [e, v, target.bool(true)] : [e, target.styleOf(inner(), v)], ap);
					case "ref": target.call(Runtime, "attr", [e, target.string(name, ap), v], ap);
					case _: target.call(Host, "setProperty", [e, target.string(name, ap), v], ap);
				}
			case AExpr(code, at):
				var x = target.code(code, at, inner(), true);
				// (a literal number or string: set as a static value is, never bound; a dev build's: its slot's, bound)
				if (!event && name != "ref" && name != "key" && name != "style" && target.isLiteral(x)) {
					var live = liveAttr(name, x, LExpr);
					if (live != null) return target.call(Runtime, "prop", [e, target.string(name, ap), live], ap);
					return target.call(Host, "setProperty", [e, target.string(name, ap), x], ap);
				}
				if (!event && target.liveOn() && !Live.fixed(name)) x = target.liveIn(x);
				// (states: a function of a part's states, its own style: set once, not bound, as a neutral element's)
				if (name == "states") return target.call(Host, "setProperty", [e, target.string(name, ap), hole(x)], ap);
				var object = name == "style" && inner() == null && target.objectStyle(x);
				if (name == "style") x = style(x) else if (!event && name != "ref" && name != "key") x = reactive(x);
				if (event) x = target.handler(x, name, renderer, null, ap);
				var plain = !event && name != "ref" && name != "key" && name != "style" && target.isPlain(x);
				var h = hole(x);
				if (event) target.call(Host, "listen", [e, target.string(name, ap), h], ap);
				else switch name {
					case "key": null;
					case "ref": target.call(Runtime, "ref", [e, h], ap);
					case "style": target.call(Runtime, "style", object ? [e, h, target.bool(true)] : [e, h], ap);
					// (a value never reactive: its hole set as a literal is)
					case _ if (plain): target.call(Host, "setProperty", [e, target.string(name, ap), h], ap);
					case _: target.call(Runtime, "prop", [e, target.string(name, ap), h], ap);
				}
			case ASpread(code, at):
				var h = hole(target.code(code, at, inner(), true));
				target.call(Runtime, "spread", [e, h], ap);
		}
	}

	// a prop of an element whose renderer has its typed setter (Renders'
	// @:setters): its value typed as the prop's type where the literal is,
	// set once, or bound when it may read (a live literal's slot too), by
	// the setter's own function, never by name
	function typedAttr(e:E, a:PAttr, element:String, ap:Where):E {
		var name = a.name, value:E, reads = false;
		switch a.value {
			case AStatic(_) | AFlag:
				value = switch a.value {
					case AStatic(s): target.string(s, ap);
					case _: target.bool(true, ap);
				}
				var live = envValue(a.value) ? null : liveAttr0(value, LAttr(a.at, name), name);
				if (live != null) {
					value = live;
					reads = true;
				}
			case AExpr(code, at):
				value = target.code(code, at, inner(), true);
				if (target.isLiteral(value)) {
					var live = liveAttr0(value, LExpr, name);
					if (live != null) {
						value = live;
						reads = true;
					}
				} else {
					if (target.liveOn() && !Live.fixed(name)) value = target.liveIn(value);
					reads = target.mayRead(value);
				}
			case ASpread(_, _):
				throw "unreachable";
		}
		reads = target.typedReads(renderer, element, name, value, reads);
		var h = hole(target.typedValue(renderer, element, name, value, reads, ap));
		return target.typedSet(renderer, element, name, e, h, reads, ap);
	}

	// (a static value naming env(): never live, Live.env)
	static function envValue(v:PValue):Bool
		return switch v {
			case AStatic(s): Live.env(s);
			case _: false;
		}

	// (a literal's read of its slot, not yet a hole: null when not live)
	function liveAttr0(value:E, at:LiveAt, name:String):Null<E>
		return !target.liveOn() || Live.fixed(name) ? null : target.live(value, at);

	// a neutral element's attributes and events against markup's words
	// (Vocabulary): a name it does not take an error, the one meant named;
	// React's (htmlFor, className) a warning, set as HTML's
	function words(tag:String, attrs:Array<PAttr>)
		for (a in attrs) {
			var n = a.name, where = {at: a.at, length: n.length};
			if (a.value.match(ASpread(_, _)) || n == "key" || n == "ref" || n == "style") continue;
			var bad = isEvent(n) ? Vocabulary.event(tag, n) : Vocabulary.attribute(tag, n);
			if (bad == null) bad = switch a.value {
				case AStatic(v): Vocabulary.value(n, v);
				case _: null;
			}
			if (bad != null) target.error(bad, where);
			var react = Vocabulary.react(n);
			if (react != null) target.warning(react, where);
		}

	// an attribute given twice an error: the renderer would keep one of them
	// silently (htmlFor and for, tab-index and tabIndex one name)
	function twice(tag:String, attrs:Array<PAttr>) {
		var seen = new Map<String, Bool>();
		for (a in attrs) {
			if (a.value.match(ASpread(_, _))) continue;
			var n = Vocabulary.camel(Vocabulary.canonical(a.name));
			if (!seen.exists(n)) {
				seen[n] = true;
				continue;
			}
			var one = isEvent(n) ? "one handler: " + n + "={e -> {a(); b();}}" : "one value";
			target.error("markup: " + n + " is given twice on <" + tag + ">; " + one, {at: a.at, length: a.name.length});
		}
	}

	// (onPress, not one's own word that starts so: "once", "only")
	static function isEvent(n:String):Bool
		return StringTools.startsWith(n, "on") && n.length > 2 && n.charAt(2) != n.charAt(2).toLowerCase();

	// a neutral element's attribute: through the renderer's neutral functions where it has them
	function neutralAttr(e:E, a:PAttr, tag:String, event:Bool, ap:Where):Null<E> {
		var name = Vocabulary.canonical(a.name);
		if (name == "key") return null;
		return switch a.value {
			case AStatic(_) | AFlag:
				var v = switch a.value {
					case AStatic(s): target.string(s);
					case _: target.bool(true);
				}
				var live = event || envValue(a.value) ? null : liveAttr(name, v, LAttr(a.at, name));
				if (live != null) return target.call(Neutral, "prop", [e, target.string(tag), target.string(name, ap), live], ap);
				// (a style written as text: an object's, Renders' styleOf)
				event ? target.call(Neutral, "listen", [e, target.string(tag), target.string(name, ap), v],
					ap) : target.call(Neutral, "property", [e, target.string(tag), target.string(name, ap), v].concat(name == "style" ? [target.bool(true)] : []), ap);
			case AExpr(code, at):
				var x = target.code(code, at, inner(), true);
				// (a literal, or tag and id, one renderer's only (ui's Node.find, a page's id): in each pass,
				// dropped where its renderer has no use for it)
				if (!event && name != "ref" && target.isLiteral(x)) {
					var live = liveAttr(name, x, LExpr);
					if (live != null) return target.call(Neutral, "prop", [e, target.string(tag), target.string(name, ap), live], ap);
					return target.call(Neutral, "property", [e, target.string(tag), target.string(name, ap), x].concat(name == "style" ? [target.bool(true)] : []), ap);
				}
				if (!event && target.liveOn() && !Live.fixed(name)) x = target.liveIn(x);
				// (an agnostic literal's code has no scope: a hole)
				if (!event && name != "ref" && (name == "tag" || name == "id"))
					return target.call(Neutral, "property", [e, target.string(tag), target.string(name, ap), renderer == null ? hole(x) : x], ap);
				// (states: a function of a part's states, its own style: set once, not bound)
				if (name == "states") return target.call(Neutral, "property", [e, target.string(tag), target.string(name, ap), hole(x)], ap);
				var object = name == "style" && inner() == null && target.objectStyle(x);
				if (name == "style") x = style(x) else if (!event && name != "ref") x = reactive(x);
				if (event) x = target.handler(x, name, renderer, tag, ap);
				// (a ref typed by the node it gets: ui's element's, else a Part, any renderer's)
				if (name == "ref") x = target.ref(x, renderer == UI ? Vocabulary.node(tag) : Vocabulary.PART);
				var plain = !event && name != "ref" && target.isPlain(x);
				var h = hole(x);
				if (event) target.call(Neutral, "listen", [e, target.string(tag), target.string(name, ap), h], ap);
				// (a part made only for a ref given)
				else if (name == "ref") target.partRef(e, h, ap);
				// (a value never reactive: its hole set as a literal is)
				else if (plain) target.call(Neutral, "property", [e, target.string(tag), target.string(name, ap), h].concat(object ? [target.bool(true)] : []), ap);
				else target.call(Neutral, "prop", [e, target.string(tag), target.string(name, ap), h].concat(object ? [target.bool(true)] : []), ap);
			case ASpread(_, at):
				target.error("markup: a neutral element's attributes are named (no spread: each one realised when compiled)", {at: at, length: 3});
		}
	}

	// a component mounted: the runtime's component with its factory; with the
	// target's dev keys (hxmc.dev), componentIn, in Hot.scope of its name
	// (name[key] with a key attribute: fast refresh's keys, helder.view.Refresh)
	function component(name:String, attrs:Array<PAttr>, children:Array<PNode>, at:Int, parent:E, before:E, out:E):E {
		if (!target.devKeys()) return target.call(Runtime, "component", [parent, before, out, factory(name, attrs, children, at)], null);
		var key:Null<E> = null;
		for (a in attrs)
			if (a.name == "key")
				key = switch a.value {
					case AStatic(s): target.string(s);
					case AExpr(code, at): hole(target.code(code, at, inner(), true));
					case _: null;
				}
		var scope = key == null ? target.string(name) : target.keyScope(name, key);
		return target.call(Runtime, "componentIn", [scope, parent, before, out, factory(name, attrs, children, at)], null);
	}

	// a component's factory: () -> Name({props}), its content the children
	// prop (a literal of its own, evaluated when it is called: the
	// component's children's renderer, else this one's; a function, alone,
	// itself: For's row); its key attribute is no prop. A prop of a type that
	// reads (Read<T>, Component.reads) whose value may read (3.3) is given as
	// a function of it, as Solid's compiler makes it a getter: the component
	// reads it when it uses it. In a literal for one renderer the function
	// for it (Pick), a component pinned to another an error; in an agnostic
	// one chosen when mounted (Pick.call), the factory a hole
	function factory(name:String, attrs:Array<PAttr>, children:Array<PNode>, at:Int):E {
		twice(name, attrs);
		var c = target.component(name, at, renderer);
		var props:Array<{name:String, value:E, at:Int}> = [];
		for (a in attrs) {
			if (a.name == "key") continue;
			var ap = {at: a.at, length: a.name.length};
			var reads = c.reads != null && c.reads.indexOf(a.name) >= 0;
			var v = switch a.value {
				case AStatic(s): liveProp(a.name, target.string(s, ap), LAttr(a.at, a.name), reads);
				case AFlag: liveProp(a.name, target.bool(true, ap), LAttr(a.at, a.name), reads);
				case AExpr(code, at):
					var x = target.code(code, at, inner(), true);
					if (x != null && target.isLiteral(x)) liveProp(a.name, x, LExpr, reads) else {
						if (x != null && target.liveOn() && !Live.fixed(a.name)) x = target.liveIn(x);
						reads ? reactive(x) : x;
					}
				case ASpread(_, at): target.error("markup: a component's props cannot be spread", {at: at, length: 3});
			}
			props.push({name: a.name, value: v, at: a.at});
		}
		var kids = clean(children);
		var content:Null<E> = null;
		// (a function alone, for a component whose children are one: the children
		// prop itself; Show's, content or a function of one, when it takes one)
		if (kids.length == 1 && (c.childFunction == true || c.childAccessor == true)) switch kids[0].kind {
			case PExpr(code, at):
				var x = target.code(code, at, c.children != null ? c.children : inner(), false);
				if (x != null && target.isFunction(x) && (c.childFunction == true || target.arity(x) == 1)) content = x;
			case _:
		}
		if (content == null && kids.length > 0) content = new Plan(target, c.children != null ? c.children : renderer, at).compile({kind: PFragment(kids)});
		var f = target.factory(c, props, content, at, renderer == null);
		if (!shared && renderer != null) return f;
		var h = hole(f, true);
		if (shared) factories.push(h);
		return h;
	}
}

// What a literal's code is written in: the Haxe macro's expressions, helder's
// compiler's, TypeScript's lowering. Its facts need types (a value's, a
// component's), the rest builds code.
interface Target<E> {
	// a fact or a check failed: an error at where (null: the literal), in
	// offsets of the root literal; it throws
	function error(message:String, where:Null<Where>):Dynamic;
	// a warning at where, the literal still compiled
	function warning(message:String, where:Where):Void;
	// whether the literal is a single-source component's (Haxe's @:neutral):
	// HTML's names its neutral elements, every renderer realising them
	function singleSource():Bool;
	// whether the planner checks a neutral element's names (Vocabulary) when
	// compiled (the Interpreter's: NodeRenderer's when it runs, each error
	// marked where it is)
	function checked():Bool;

	// the elements a renderer lists (null: any name)
	function elements(renderer:String):Null<Array<String>>;
	// the props an element of a renderer takes, when it declares them
	// (@:props: null, any name; on*, key, ref and style always taken)
	function props(renderer:String, element:String):Null<Array<String>>;
	// an embedded expression ({...}), at an offset of the root literal, its own
	// literals for renderer; null: empty (an error if required)
	function code(code:String, at:Int, renderer:Null<String>, required:Bool):Null<E>;
	// a style attribute's value as renderer takes it, where it is written (Renders' styleOf)
	function styleOf(renderer:String, value:E):E;
	// whether a style attribute's value, of an agnostic literal, may be an object (not an instance of a class)
	function objectStyle(value:E):Bool;
	// a number or a double-quoted string, as written
	function isLiteral(e:E):Bool;
	// a value of a type never reactive (set once, not bound)
	function isPlain(e:E):Bool;
	// whether evaluating e may read a signal (3.3): a call, a field read
	// through a getter; not in a function or a literal of its own
	function mayRead(e:E):Bool;
	// () -> e
	function thunk(e:E):E;
	// whether a prop of an element of renderer has its own typed setter
	// (Renders' @:setters, its type the @:props structure's): its value typed
	// and set by typedValue and typedSet, not by name
	function typedProp(renderer:String, element:String, name:String):Bool;
	// whether a typed prop's value is bound (it may read, or it is a reader
	// of the prop's type: a Signal, a function of none)
	function typedReads(renderer:String, element:String, name:String, value:E, reads:Bool):Bool;
	// a typed prop's hole: its value checked against the prop's type (an
	// error at where), as it is held (reads: a function of it)
	function typedValue(renderer:String, element:String, name:String, value:E, reads:Bool, where:Where):E;
	// the statement setting a typed prop of el from its hole: once, or bound
	function typedSet(renderer:String, element:String, name:String, el:E, held:E, reads:Bool, where:Where):E;
	// whether e is a function literal; its parameters' count (-1: not one)
	function isFunction(e:E):Bool;
	function arity(e:E):Int;
	// a ref's function typed by the node it gets (a type's path: a neutral
	// element's node where ui renders it, else helder.ui.Part)
	function ref(e:E, node:String):E;
	// a listener named name, of an element of renderer (null: agnostic;
	// tag: a neutral element's, whose events are ui's and its own), checked against
	// the events its renderer declares (@:events: a function of its event or
	// of none, an untyped parameter typed as it; another an error at where);
	// one that takes no event (onPress={() -> ...}) given one
	// it ignores, where the language needs that
	function handler(e:E, name:String, renderer:Null<String>, tag:Null<String>, where:Where):E;
	// whether components are mounted with fast refresh's keys (hxmc.dev)
	function devKeys():Bool;
	// the source map of dev builds and headless runs (helder.view.Source):
	// the statement telling element, made by the tag at at, where it is
	// written; null in a build that keeps none (a component's call and
	// definition: its factory's, the target's own)
	function located(element:E, at:Int):Null<E>;
	// live literals (dev builds: helder.view.Live): whether they are on;
	// a literal's read of its slot, its value as the planner has it (a
	// string, a flag's true, the literal's expression), at where it is
	// (null: not live there); e with the literals of its branches (a
	// ternary's, ??'s, a Color's channels) read from their slots
	function liveOn():Bool;
	function live(value:E, at:LiveAt):Null<E>;
	function liveIn(e:E):E;
	// a component's tag at an offset, for a literal of renderer: its callee
	// (Pick's choice for that renderer), the renderer its children are for
	// (null: the literal's); its checks failing an error
	function component(name:String, at:Int, renderer:Null<String>):Component<E>;

	function ident(name:String):E;
	function string(s:String, ?where:Where):E;
	function bool(b:Bool, ?where:Where):E;
	function nil():E;
	function isNull(e:E):Bool;
	// ([...] : Array<Any>)
	function anyArray(items:Array<E>):E;
	// var name = e
	function declare(name:String, e:E, where:Null<Where>):E;
	// the renderer's (Host), its runtime's (Runtime) or its neutral elements' (Neutral) function called
	function call(of:Callee, name:String, args:Array<E>, where:Null<Where>):E;
	// a hole's declaration: var name:Any = e (a factory's: Void->Any)
	function holeDecl(name:String, e:E, factory:Bool):E;
	// a hole's local, where its expression e is
	function holeRef(name:String, e:E):E;
	// f(), a shared literal's component called
	function callValue(f:E):E;
	// a neutral element's ref: its part made and given only when the ref is not null
	function partRef(element:E, ref:E, where:Where):E;
	// name + "[" + Std.string(key) + "]", fast refresh's scope
	function keyScope(name:String, key:E):E;
	// () -> callee({props, children: content}) (agnostic: through Pick.call)
	function factory(c:Component<E>, props:Array<{name:String, value:E, at:Int}>, content:Null<E>, at:Int, agnostic:Bool):E;
	// the literal's value: its holes, then the View of its mount (or its parts)
	function view(v:Planned<E>):E;
	// a drawing (helder.canvas.Svg) of an <svg>'s text, fixed: read when
	// compiled where the target can (Haxe's: Svg.parse), else when it runs
	function drawing(text:String, where:Where):E;
	// whether a renderer clones a node (its optional cloneNode): an element's fixed attributes then set once, on
	// a template its mounts clone
	function clones(renderer:String):Bool;
	// var name = a clone of the template of the element at at, made the first time by make (whose last
	// declaration is built, the template); null: the target makes none
	function template(name:String, at:Int, make:Array<E>, built:String):Null<E>;
	// an agnostic literal's statements for renderer (then) and for every
	// other (otherwise), each renderer running its own (Haxe's: decided
	// when the literal is made for it, the other not linked)
	function choose(renderer:String, then:Array<E>, otherwise:Array<E>):Array<E>;
}

enum Callee {
	Host;
	Runtime;
	Neutral;
}

typedef Where = {at:Int, length:Int};

// where a live literal is: an attribute's value (static, or a flag: after
// its name at at), its own expression's place, a text's raw run
enum LiveAt {
	LAttr(at:Int, name:String);
	LExpr;
	LText(at:Int, end:Null<Int>);
}

// (reads: the props of a type that reads, Read<T>: bound when their value may read)
// (childFunction: its children prop is a function, For's row; childAccessor:
// content or a function of one, Show's)
typedef Component<E> = {callee:E, children:Null<String>, ?reads:Array<String>, ?childFunction:Bool, ?childAccessor:Bool};

typedef Planned<E> = {
	renderer:Null<String>,
	holes:Array<E>,
	holeNames:Array<{name:String, factory:Bool}>,
	body:Array<E>,
	parts:Null<Array<E>>,
	at:Int
};
