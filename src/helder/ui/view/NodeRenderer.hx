package helder.ui.view;

#if !macro
import helder.ui.*;
import helder.image.Image;
import helder.image.AnimatedImage;
import helder.ui.access.Role;
#end

// helder.view's renderer for helder.ui's nodes (helder.ui.Node names it:
// @:rendered; a <Surface>'s children, UiView): the tree that the
// drawn backend (helder.ui.draw) displays.
//
// Its elements (helder.view.Vocabulary): view (a Node), text (a TextNode
// of its children's text; elements in it are its spans: text again,
// strong, em, code), scroll (a Node with Overflow Scroll), image (an
// ImageNode: src, an Image, an AnimatedImage, played, or an Svg, drawn in
// the node's color; objectPosition ("left top", CSS's), its place;
// objectFit, "fill", "contain", "cover" or "none"; mirrored, flipped right
// to left), icon (an image, its Svg), field and textarea (a text field, one
// line or several: helder.ui.controls' TextField and TextArea; value,
// placeholder, type, rows, readOnly, maxLength, spellCheck, keyboard,
// enterKeyHint, autoCapitalize, autoCorrect, autoComplete; onSubmit, its
// Enter; onInput, its text changed by its user), glass, webview, video
// (helder.media's, element_video); and HTML's names, each a view or a text
// that is natively what it is (made: button a Button, focusable, pressed by
// Enter or Space; a a Link, h2 a Heading of level 2, li a ListItem, nav a
// landmark). Their attributes: Style properties (StyleAttrs, CSS's names
// in camel: flexDirection="row", padding={8}, background="#3b82f6";
// style={StyleProps} for several), the events (onPress (a click, or Enter
// or Space: Node.onPress), onPointerDown, onPointerUp, onPointerMove,
// onPointerEnter, onPointerLeave, onPointerCancel, onLostPointerCapture,
// onWheel, onKeyDown, onKeyUp, onTextInput, onComposition, onFocus, onBlur,
// onFocusIn, onFocusOut, the drag events, onResize (its laid-out size
// changed: Event.target's width and height): Event -> Void; the gestures,
// onTap, onLongPress, onPan (panAxis "x" or "y", panMinPointers), onPinch,
// onScale: a recogniser on the node (helder.ui.gesture), its handler given
// it, a Tap, a Pan, a Scale; declared by NodeEvents, which markup checks
// handlers against: @:events; a node's own handler, a field's editing,
// after the markup's unless it prevented the default), focusable,
// autoFocus, tabIndex, selectable, dragData, tag, hidden (not rendered),
// what the node is to assistive technology (role, href, ARIA's
// attributes: aria-label, aria-checked, aria-valuenow... Semantics), and
// its states as data-* sets them (data-state="checked", data-disabled),
// a group's (group: its states its descendants' style's group variants'),
// its theme's tokens (theme: a Theme). A text node holds text: its
// text children are its text, its elements its spans.
//
// Pay for what is used: markup's literal tags and attribute names are
// resolved at compile time (createElement inline, setProperty and setter
// macros, AttrMacro), so that a program links the nodes, attributes and
// value parsers its markup names; a name known only at run time
// (setAttribute: a spread, Dynamic) reaches them all.
#if !macro
@:build(helder.ui.view.AttrMacro.renderer())
#end
@:events(helder.ui.view.NodeEvents)
class NodeRenderer #if !macro implements helder.view.Renders<Node> #end {
	// the property name of n (a literal name: its own function, AttrMacro.setter;
	// else setAttribute)
	// (a name none of ui's elements has an error, AttrMacro.setter; one marked
	// @:lenient, an agnostic literal's element of another renderer's, MarkupMacro.forRenderer,
	// looked up at run time)
	public static macro function setProperty(n:haxe.macro.Expr, name:haxe.macro.Expr, v:haxe.macro.Expr):haxe.macro.Expr {
		var lenient = false;
		switch name.expr {
			case EMeta({name: ":lenient"}, inner):
				lenient = true;
				name = inner;
			case _:
		}
		return switch name.expr {
			// (a literal naming env(): bound to the safe area, SafeArea)
			case EConst(CString(s, _)) if (v.expr.match(EConst(CString(_.indexOf("env(") >= 0 => true, _)))):
				macro helder.ui.SafeArea.bind($n, ${helder.ui.view.AttrMacro.setter(s, name.pos, lenient)}, $name, $v);
			// (a display that is no grid: set as any other attribute, grid not linked)
			case EConst(CString("display", _)) if (!helder.ui.view.AttrMacro.gridValue(v)):
				switch v.expr {
					case EConst(CString(value, _)) if (!lenient): helder.ui.view.AttrMacro.checkValue("display", value, v.pos);
					case _:
				}
				macro helder.ui.view.StyleAttrs.set($n, $name, $v);
			case EConst(CString(s, _)):
				// (a literal value an enum attribute does not take: an error here, not when it is set)
				switch v.expr {
					case EConst(CString(value, _)) if (!lenient): helder.ui.view.AttrMacro.checkValue(s, value, v.pos);
					case _:
				}
				macro ${helder.ui.view.AttrMacro.setter(s, name.pos, lenient)}($n, $name, $v);
			case _: macro helder.ui.view.NodeRenderer.setAttribute($n, $name, $v);
		}
	}

	// the function setting the property name (a literal, @:lenient as
	// setProperty's), (n, name, v): markup binds a reactive value with it (helder.view.Renders)
	public static macro function setter(name:haxe.macro.Expr):haxe.macro.Expr
		return switch name.expr {
			case EMeta({name: ":lenient"}, {expr: EConst(CString(s, _))}): helder.ui.view.AttrMacro.setter(s, haxe.macro.Context.currentPos(), true);
			case EConst(CString(s, _)): helder.ui.view.AttrMacro.setter(s, haxe.macro.Context.currentPos());
			case _: haxe.macro.Context.error("NodeRenderer.setter: a literal name", name.pos);
		}

	// A style attribute's value where markup writes it: a Style as it is,
	// anything else read when the program runs (styleValue), so that only a
	// program that gives one an object links what objects can say (grid).
	public static macro function styleOf(v:haxe.macro.Expr):haxe.macro.Expr {
		var t = try haxe.macro.Context.typeof(v) catch (_:Dynamic) null;
		var style = haxe.macro.Context.getType("helder.ui.Style");
		return t != null && haxe.macro.Context.unify(t, style) ? v : macro helder.ui.view.NodeRenderer.styleValue($v);
	}

	// what setter resolves, each name's function (data-* and aria-* prefixes,
	// * the others'): what helder.typescript's manifest lists (Renders)
	public static macro function setterTable():haxe.macro.Expr
		return macro $v{helder.ui.view.AttrMacro.table()};

	#if !macro
	// the elements registered besides the intrinsic ones, and the nodes they make
	public static final elements:Map<String, Void->Node> = [];

	// (helder.typescript's markup: a literal value naming env(), bound to the
	// safe area with the name's setter, as setProperty's)
	@:noCompletion public static function bindEnv(n:Node, set:(n:Node, name:String, v:Dynamic) -> Void, name:String, value:String)
		helder.ui.SafeArea.bind(n, set, name, value);

	// (inline: a literal tag makes its own node alone)
	public static inline function createElement(tag:String):Node
		return switch tag {
			case "view": new Node("view");
			// (a text in a text is one of its spans; span the runtime's own, a run of text
			// and holes in a text: ViewRuntime's, never markup's)
			case "text": new TextNode("", "text");
			case "span": new TextNode("", "span");
			case "scroll":
				var n = new Node("scroll");
				n.style = Style.of({overflow: Scroll});
				n;
			case "image": new ImageNode();
			case "icon": new ImageNode(null, "icon");
			// (a text field, one line or several: native where the window's policy says, EditableText)
			case "field": new helder.ui.controls.TextField();
			case "textarea": new helder.ui.controls.TextArea();
			// (the system's web view where the window has one: helder.ui.platform.WebView)
			case "webview": new helder.ui.platform.WebView();
			// (Liquid Glass: the system's where it has one, else drawn)
			case "glass": new Glass();
			// (HTML's names, helder.view.Vocabulary's: a view or a text, what each is natively its own)
			case "button" | "nav" | "main" | "section" | "header" | "footer" | "article" | "aside" | "form" | "ul" | "ol" | "li" | "fieldset": made(new Node(tag));
			case "p" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "label" | "legend" | "a" | "strong" | "em" | "code": made(new TextNode("", tag));
			case _: registered(tag);
		}

	// an element of HTML's name made as it is natively (Vocabulary.TAGS): its role
	// (an explicit role wins, set after), a button focusable and pressed by
	// Enter and Space (Ui's), a heading's level; headings, strong, em and
	// code styled as the look's parts of their names (Look.part: Base's)
	static function made(n:Node):Node {
		var role:Null<helder.ui.access.Role> = switch n.tag {
			case "button": Role.Button;
			case "nav": Role.Navigation;
			case "main": Role.Main;
			case "section": Role.Region;
			case "header": Role.Banner;
			case "footer": Role.ContentInfo;
			case "article": Role.Article;
			case "aside": Role.Complementary;
			case "form": Role.Form;
			case "ul" | "ol": Role.List;
			case "li": Role.ListItem;
			case "fieldset": Role.Group;
			case "h1" | "h2" | "h3" | "h4" | "h5" | "h6": Role.Heading;
			case "label": Role.Label;
			case "a": Role.Link;
			case _: null;
		}
		if (role != null) semantics(n).role = role;
		switch n.tag {
			case "button": n.focusable = true;
			case "h1" | "h2" | "h3" | "h4" | "h5" | "h6":
				semantics(n).level = Std.parseInt(n.tag.substr(1));
				var of = ElementStyles.of;
				if (of != null) n.style = of(n.tag);
			case "strong" | "em" | "code":
				var of = ElementStyles.of;
				if (of != null) n.style = of(n.tag);
			case _:
		}
		return n;
	}

	// (another package's element, made by a function of the renderer's own
	// where markup names it (element_video); else its maker registered here)
	static function registered(tag:String):Node {
		var make = elements.get(tag);
		if (make == null) {
			var hint = helder.view.Vocabulary.tag(tag);
			throw hint != null ? hint : 'helder.ui: <$tag> is helder.media\'s (its package not in the program)';
		}
		return make();
	}
	#end

	// <video>: helder.media's VideoNode, linked only where markup names it,
	// disposed with the owner that made it
	public static macro function element_video():haxe.macro.Expr
		return macro {
			var v = new helder.media.ui.VideoNode();
			helder.view.graph.Graph.onCleanup(v.dispose);
			(v : helder.ui.Node);
		};

	#if !macro

	public static inline function createText(text:String):Node
		return new TextNode(text);

	// (a hidden node)
	public static function createMarker(name:String):Node {
		var n = new Node(name);
		n.style = Style.of({display: None});
		return n;
	}

	public static inline function setText(node:Node, text:String)
		(cast node : TextNode).text = text;

	public static inline function holdsText(el:Node):Bool
		return Std.isOfType(el, TextNode);

	public static function insert(parent:Node, node:Node, before:Null<Node>) {
		var i = before == null ? parent.children.length : parent.indexOf(before);
		parent.insert(node, i < 0 ? parent.children.length : i);
	}

	public static inline function remove(parent:Node, node:Node)
		parent.remove(node);

	// (a node just removed still leaving, drawn until its exit settles: helder.ui.motion's presence)
	public static function leaving(node:Node, done:Null<Void->Void>):Bool
		return helder.ui.motion.Motions.leaving(node, done);

	public static inline function parentOf(node:Node):Null<Node>
		return node.parent;

	// (in one pass when the rows are already the children just before before)
	public static function arrange(parent:Node, nodes:Array<Node>, before:Node) {
		var at = parent.indexOf(before);
		var inPlace = at >= nodes.length;
		if (inPlace)
			for (k in 0...nodes.length)
				if (nodes[k].parent != parent) {
					inPlace = false;
					break;
				}
		if (inPlace) {
			var set = new haxe.ds.ObjectMap<Node, Bool>();
			for (n in nodes)
				set.set(n, true);
			for (k in at - nodes.length...at)
				if (!set.exists(parent.children[k])) {
					inPlace = false;
					break;
				}
		}
		if (inPlace) parent.reorder(at - nodes.length, nodes) else
			for (n in nodes)
				parent.insert(n, parent.indexOf(before));
	}

	public static inline function isNode(v:Dynamic):Bool
		return Std.isOfType(v, Node);

	// (a Style: markup's value made one where it is written, styleOf)
	public static function setStyle(n:Node, v:Dynamic)
		if (v != null) n.style = Std.isOfType(v, Style) ? v : throw "helder.ui: style is a Style (Style.of), not " + Std.string(v);

	// (a Style, or an object of its fields as markup's attributes write them: a TypeScript program's)
	public static function styleValue(v:Dynamic):Null<Style>
		return v == null || Std.isOfType(v, Style) ? v : Style.intern(Attrs.props(v));

	// Its own attributes (AttrMacro: an @:attribute function, named as the
	// attribute, or as @:attribute("aria-label") gives it: helder.view.Vocabulary's
	// names, camel as React Native writes them), then Style's (StyleAttrs),
	// data-* (a theme's states: data-state="checked", data-disabled={true};
	// false or null removes it) and ARIA's (the node's Semantics, and a
	// theme's states as data-* are); setAttribute, the one taking any name,
	// is made from them

	@:attribute static function focusable(n:Node, name:String, v:Dynamic)
		n.focusable = v == true || v == "true";

	// the page's body, whose text the window's layers inherit (Node.body)
	@:attribute static function body(n:Node, name:String, v:Dynamic)
		n.body = v == true || v == "true" || v == "";

	// takes the focus once in a window (Node.autofocus)
	@:attribute static function autoFocus(n:Node, name:String, v:Dynamic)
		n.autofocus = v == true || v == "true";

	// what it is to the keymap (helder.ui.actions.KeyContext: "Editor mode=full")
	@:attribute static function keyContext(n:Node, name:String, v:Dynamic)
		n.keyContext = v == null || v == "" ? null : Std.isOfType(v, String) ? helder.ui.actions.KeyContext.parse(v) : v;

	// its action handlers (Actions.handle(ViewerAction, a -> ...), one or an array)
	@:attribute static function actions(n:Node, name:String, v:Dynamic)
		n.actionHandlers = v == null ? null : Std.isOfType(v, Array) ? [for (h in (v : Array<Dynamic>)) (h : helder.ui.actions.Actions.ActionHandler)] : [(v : helder.ui.actions.Actions.ActionHandler)];

	// a FocusHandle tied to it (made focusable)
	@:attribute static function trackFocus(n:Node, name:String, v:Dynamic)
		if (v != null) (v : FocusHandle).track(n);

	// a press on it moves the window, in an inset title bar (Ui.titleHit: what
	// takes presses inside it stays the content's)
	@:attribute static function dragRegion(n:Node, name:String, v:Dynamic)
		n.titleHit = v == null || v == false || v == "false" ? helder.os.TitleBar.TitleHit.Content : helder.os.TitleBar.TitleHit.Drag;

	// Tab's order (Node.tabIndex: as the DOM's tabindex)
	@:attribute static function tabIndex(n:Node, name:String, v:Dynamic) {
		n.tabIndex = v == null ? 0 : Std.isOfType(v, String) ? Std.parseInt(v) ?? 0 : v;
		if (n.tabIndex >= 0 || v != null) n.focusable = true;
	}

	@:attribute static function selectable(n:Node, name:String, v:Dynamic)
		n.selectable = v == true || v == "true";

	// its text's language (Node.lang: hyphens auto's patterns)
	@:attribute static function lang(n:Node, name:String, v:Dynamic)
		n.lang = v == null || v == "" ? null : Std.string(v);

	@:attribute static function dragData(n:Node, name:String, v:Dynamic)
		n.dragData = v;

	@:attribute static function style(n:Node, name:String, v:Dynamic)
		setStyle(n, styleValue(v));

	@:attribute static function text(n:Node, name:String, v:Dynamic)
		if (Std.isOfType(n, TextNode)) (cast n : TextNode).text = v == null ? "" : Std.string(v) else noAttribute(n, name);

	// (the neutral elements are its own: MarkupMacro compiles them as they are)
	public static inline var neutralNative = true;

	// (a part's own style, a function of its states: States.apply)
	@:attribute static function states(n:Node, name:String, v:Dynamic)
		if (v != null) States.apply(n, v);

	// a Pan's options (onPan's: made here when it is not yet): "x", "y" or
	// "both"; the pointers down before it begins
	@:attribute static function panAxis(n:Node, name:String, v:Dynamic)
		pan(n).axis = v == "x" || v == helder.ui.gesture.Axis.X ? helder.ui.gesture.Axis.X : v == "y"
			|| v == helder.ui.gesture.Axis.Y ? helder.ui.gesture.Axis.Y : helder.ui.gesture.Axis.Both;

	@:attribute static function panMinPointers(n:Node, name:String, v:Dynamic)
		pan(n).minPointers = Std.isOfType(v, String) ? Std.parseInt(v) : v;

	static function pan(n:Node):helder.ui.gesture.Pan
		return n.gesture(helder.ui.gesture.Pan) ?? n.addGesture(new helder.ui.gesture.Pan());

	// (onPinch's Scale from two pointers, onScale's from one)
	static function scale(n:Node, min:Int):helder.ui.gesture.Scale {
		var gs = n.gestures;
		if (gs != null)
			for (g in gs)
				if (Std.isOfType(g, helder.ui.gesture.Scale) && (cast g : helder.ui.gesture.Scale).minPointers == min) return cast g;
		return n.addGesture(new helder.ui.gesture.Scale(min));
	}

	// motion (helder.ui.motion): for it and its subtree, motion="snappy|default|calm" (the
	// palette's tokens), "0.3 0.15" (a spring's duration and bounce), "ease-out 0.2s" (a
	// tween), {duration, bounce} or a MotionSpec;
	// per property class over it, motionLayout, motionOpacity, motionColor,
	// motionTransform, motionRadius, motionPresence; lead and trail (the edge in the
	// direction of travel, the other); instant (its subtree's changes without motion);
	// matched="id" (flies from or to its counterpart); ride="trailing" (kept against its
	// parent's right and bottom edges: "x" or "y" one of them)
	@:attribute static function motion(n:Node, name:String, v:Dynamic) {
		if (v == null || v == false) {
			n.motion = null;
			return;
		}
		if (Std.isOfType(v, helder.ui.motion.MotionSpec) || !Std.isOfType(v, String) && !Std.isOfType(v, helder.ui.motion.Curve)
			&& !Std.isOfType(v, Float) && !Std.isOfType(v, Int) && v != true && !Reflect.hasField(v, "duration")) {
			n.motion = helder.ui.motion.MotionSpec.of(v);
			return;
		}
		// (a curve: the spec's, its own curves kept)
		var s = n.motion == null ? new helder.ui.motion.MotionSpec() : n.motion.copy();
		if (v != true) s.curve = helder.ui.motion.Curve.of(v);
		n.motion = s;
	}

	static function motionSpec(n:Node):helder.ui.motion.MotionSpec {
		var s = n.motion == null ? new helder.ui.motion.MotionSpec() : n.motion.copy();
		n.motion = s;
		return s;
	}

	@:attribute static function motionLayout(n:Node, name:String, v:Dynamic)
		motionSpec(n).layout = helder.ui.motion.Curve.of(v);

	@:attribute static function motionOpacity(n:Node, name:String, v:Dynamic)
		motionSpec(n).opacity = helder.ui.motion.Curve.of(v);

	@:attribute static function motionColor(n:Node, name:String, v:Dynamic)
		motionSpec(n).color = helder.ui.motion.Curve.of(v);

	@:attribute static function motionTransform(n:Node, name:String, v:Dynamic)
		motionSpec(n).transform = helder.ui.motion.Curve.of(v);

	@:attribute static function motionRadius(n:Node, name:String, v:Dynamic)
		motionSpec(n).radius = helder.ui.motion.Curve.of(v);

	@:attribute static function motionPresence(n:Node, name:String, v:Dynamic)
		motionSpec(n).presence = helder.ui.motion.Curve.of(v);

	@:attribute static function lead(n:Node, name:String, v:Dynamic)
		motionSpec(n).lead = helder.ui.motion.Curve.of(v);

	@:attribute static function trail(n:Node, name:String, v:Dynamic)
		motionSpec(n).trail = helder.ui.motion.Curve.of(v);

	@:attribute static function instant(n:Node, name:String, v:Dynamic)
		n.instant = v == true || v == "true" || v == "";

	@:attribute static function matched(n:Node, name:String, v:Dynamic)
		n.matched = v == null || v == "" ? null : Std.string(v);

	@:attribute static function ride(n:Node, name:String, v:Dynamic)
		n.ride = v == null || v == false || v == "leading" || v == "start" ? 0 : v == "x" ? 1 : v == "y" ? 2 : Std.isOfType(v, Int) ? v : 3;

	@:attribute static function tag(n:Node, name:String, v:Dynamic)
		if (v != null) n.tag = v;

	// (what UI tests find it by: Semantics.identifier, as a page's element's id;
	// Node.find takes tag)
	@:attribute static function id(n:Node, name:String, v:Dynamic)
		semantics(n).identifier = v == null || v == false ? null : Std.string(v);

	// (a label's for: a page's, none here; class a page's CSS's, data here as data-* is)
	@:attribute("for") static function htmlFor(n:Node, name:String, v:Dynamic) {}

	@:attribute("class") static function className(n:Node, name:String, v:Dynamic)
		n.setAttr("class", v == null || v == false || v == "" ? null : Std.string(v));

	// (what draws its widgets: Host's names, auto, native or drawn)
	@:attribute static function host(n:Node, name:String, v:Dynamic)
		n.host = Host.fromString(v == null ? null : Std.string(v));

	// (its states its descendants' group variants': Node.group)
	@:attribute static function group(n:Node, name:String, v:Dynamic)
		n.group = v != null && v != false && v != "false";

	// (a page's peer marker: data here)
	@:attribute static function peer(n:Node, name:String, v:Dynamic)
		setData(n, name, v);

	// its subtree's tokens (Node.theme: a Theme, null its parent's)
	@:attribute static function theme(n:Node, name:String, v:Dynamic)
		n.theme = v;

	public static function setData(n:Node, name:String, v:Dynamic)
		n.setAttr(name, v == null || v == false ? null : v == true ? "" : Std.string(v));

	// an ARIA attribute: the node's Semantics where it is one of them
	// (Vocabulary.ARIA), and a theme's state as data-* is ("aria-selected=true")
	public static function setAria(n:Node, name:String, v:Dynamic) {
		switch name {
			case "aria-label": semantics(n).label = v == null ? null : Std.string(v);
			case "aria-description": semantics(n).description = v == null ? null : Std.string(v);
			case "aria-checked" | "aria-pressed":
				semantics(n).checked = v == null ? null : v == true || v == "true";
				semantics(n).mixed = v == "mixed";
			case "aria-selected": semantics(n).selected = v == null ? null : v == true || v == "true";
			case "aria-expanded": semantics(n).expanded = v == null ? null : v == true || v == "true";
			case "aria-hidden": semantics(n).hidden = v == true || v == "true";
			case "aria-disabled": semantics(n).disabled = v == true || v == "true";
			case "aria-invalid": semantics(n).invalid = v == true || v == "true";
			case "aria-required": semantics(n).required = v == true || v == "true";
			case "aria-modal": semantics(n).modal = v == true || v == "true";
			case "aria-multiselectable": semantics(n).multiselectable = v == true || v == "true";
			case "aria-current": semantics(n).current = v != null && v != false && v != "false";
			case "aria-live": semantics(n).live = v == null || v == "off" ? Off : v == "assertive" ? Assertive : v == "polite" ? Polite : v;
			case "aria-level": semantics(n).level = v == null ? null : Std.int(number(v));
			case "aria-posinset": semantics(n).posInSet = v == null ? 0 : Std.int(number(v));
			case "aria-setsize": semantics(n).setSize = v == null ? 0 : Std.int(number(v));
			case "aria-valuenow": semantics(n).valueNow = number(v);
			case "aria-valuemin": semantics(n).valueMin = number(v);
			case "aria-valuemax": semantics(n).valueMax = number(v);
			case "aria-valuetext": semantics(n).valueText = v == null ? null : Std.string(v);
			case _:
		}
		setData(n, name, v == true ? "true" : v == false && name != "aria-hidden" ? "false" : v);
	}

	// a role as ARIA writes it, which wins over the element's own
	@:attribute static function role(n:Node, name:String, v:Dynamic)
		semantics(n).role = roleOf(v);

	@:attribute static function href(n:Node, name:String, v:Dynamic) {
		var sem = semantics(n);
		sem.href = v == null ? null : Std.string(v);
		if (sem.role == null && v != null) sem.role = Link;
	}

	// (HTML's disabled and required: the node's, as aria-disabled and aria-required)
	@:attribute static function disabled(n:Node, name:String, v:Dynamic)
		semantics(n).disabled = v == true || v == "true";

	@:attribute static function required(n:Node, name:String, v:Dynamic)
		semantics(n).required = v == true || v == "true";

	// not rendered, as HTML's hidden (display: none; its subtree left out of
	// assistive technology's tree too); false: shown, as a flex box
	@:attribute static function hidden(n:Node, name:String, v:Dynamic) {
		var on = v == true || v == "true" || v == "";
		if (on) n.style = n.style.with({display: None}) else if (n.used.none) n.style = n.style.with({display: Flex});
	}

	// (a view's: the glass inside it drawn together, nearer than this many
	// points merged: helder.ui.GlassGroup; null, none)
	@:attribute static function glassSpacing(n:Node, name:String, v:Dynamic)
		GlassGroup.of(n, v == null || v == false ? null : Std.isOfType(v, String) ? Std.parseFloat(v) : v);

	@:attribute static function src(n:Node, name:String, v:Dynamic) {
		// (a web view's: its URL, or a path of its content's origin)
		if (Std.isOfType(n, helder.ui.platform.WebView)) {
			(cast n : helder.ui.platform.WebView).src = v == null ? null : Std.string(v);
			return;
		}
		if (!Std.isOfType(n, ImageNode)) {
			if (!n.setOwn(name, v)) noAttribute(n, name);
			return;
		}
		// (an animation: its image, played)
		if (Std.isOfType(v, AnimatedImage)) {
			var anim:AnimatedImage = v;
			(cast n : ImageNode).image = anim.image;
			anim.play(Clock.add);
		} else if (Std.isOfType(v, Svg)) (cast n : ImageNode).svg = v else (cast n : ImageNode).image = v;
	}

	// (a web view's, <webview>: its page as HTML, its own origin's files
	// (a WebContent), the inspector, zoom, a transparent background, the
	// back gesture; the last four read when its native view is made)
	@:attribute static function html(n:Node, name:String, v:Dynamic)
		webView(n, name).html = v == null ? null : Std.string(v);

	@:attribute static function content(n:Node, name:String, v:Dynamic)
		webView(n, name).content = v;

	@:attribute static function inspectable(n:Node, name:String, v:Dynamic)
		webView(n, name).inspectable = v == null ? null : v == true || v == "true" || v == "";

	@:attribute static function zoom(n:Node, name:String, v:Dynamic)
		webView(n, name).zoom = v == true || v == "true" || v == "";

	@:attribute static function transparent(n:Node, name:String, v:Dynamic)
		webView(n, name).transparent = v == true || v == "true" || v == "";

	@:attribute static function backGesture(n:Node, name:String, v:Dynamic)
		webView(n, name).backGesture = !(v == false || v == "false");

	// (glass's, <glass>: "clear", the system's clear glass, else regular)
	@:attribute static function variant(n:Node, name:String, v:Dynamic) {
		if (!Std.isOfType(n, Glass)) noAttribute(n, name);
		(cast n : Glass).clear = v == "clear";
	}

	// (glass's, <glass>: the colour it leans to, whether it answers a press)
	@:attribute static function tint(n:Node, name:String, v:Dynamic) {
		if (!Std.isOfType(n, Glass)) noAttribute(n, name);
		(cast n : Glass).tint = v == null ? null : Std.isOfType(v, Int) ? (v : Int) : helder.gfx.Color.parse(Std.string(v));
	}

	@:attribute static function interactive(n:Node, name:String, v:Dynamic) {
		if (!Std.isOfType(n, Glass)) noAttribute(n, name);
		(cast n : Glass).interactive = v == true || v == "true" || v == "";
	}

	static function webView(n:Node, name:String):helder.ui.platform.WebView {
		if (!Std.isOfType(n, helder.ui.platform.WebView)) noAttribute(n, name);
		return cast n;
	}

	// (an icon's: lucide's of that name, helder.ui.controls.Icons)
	@:attribute static function name(n:Node, attr:String, v:Dynamic) {
		if (!Std.isOfType(n, ImageNode)) noAttribute(n, attr);
		(cast n : ImageNode).svg = v == null ? null : helder.ui.controls.Icons.svg(v);
	}

	// (an icon's or an image's: flipped right to left, ImageNode.mirrored)
	@:attribute static function mirrored(n:Node, name:String, v:Dynamic)
		if (Std.isOfType(n, ImageNode)) (cast n : ImageNode).mirrored = v == true || v == "true" else noAttribute(n, name);

	@:attribute static function objectPosition(n:Node, name:String, v:Dynamic)
		if (Std.isOfType(n, ImageNode)) (cast n : ImageNode).position(v) else noAttribute(n, name);

	// (an image's, a video's: CSS's object-fit)
	@:attribute static function objectFit(n:Node, name:String, v:Dynamic) {
		var fit:ImageFit = Std.isOfType(v, String) ? switch (v : String).toLowerCase() {
			case "fill": Fill;
			case "contain": Contain;
			case "cover": Cover;
			case "none": ImageFit.None;
			case _: throw 'helder.ui: objectFit="$v" is not fill, contain, cover or none';
		} : v;
		if (Std.isOfType(n, ImageNode)) (cast n : ImageNode).fit = fit else if (!n.setOwn(name, fit)) noAttribute(n, name);
	}

	// (a video's (<video>, helder.media's VideoNode: Node.setOwn), set by its node)
	@:attribute static function autoPlay(n:Node, name:String, v:Dynamic)
		byNode(n, name, v);

	@:attribute static function loop(n:Node, name:String, v:Dynamic)
		byNode(n, name, v);

	@:attribute static function muted(n:Node, name:String, v:Dynamic)
		byNode(n, name, v);

	@:attribute static function volume(n:Node, name:String, v:Dynamic)
		byNode(n, name, v);

	@:attribute static function playbackRate(n:Node, name:String, v:Dynamic)
		byNode(n, name, v);

	@:attribute static function layer(n:Node, name:String, v:Dynamic)
		byNode(n, name, v);

	static function byNode(n:Node, name:String, v:Dynamic)
		if (!n.setOwn(name, v)) noAttribute(n, name);

	// (a field's, <field> and <textarea>: its text (set from outside, as
	// an input's value: the caret at its end when it changes), placeholder,
	// type (password: shown as dots), rows, readOnly, maxLength; inputMode
	// a page's keyboard's, none here)
	@:attribute static function value(n:Node, name:String, v:Dynamic) {
		var f = field(n, name), s = v == null ? "" : Std.string(v);
		if (f.text == s) return;
		f.setText(s);
		f.select(s.length, s.length);
	}

	@:attribute static function placeholder(n:Node, name:String, v:Dynamic) {
		field(n, name).placeholder = v == null ? "" : Std.string(v);
		n.markDirty();
	}

	@:attribute static function type(n:Node, name:String, v:Dynamic)
		field(n, name).secret = v == "password";

	@:attribute static function rows(n:Node, name:String, v:Dynamic) {
		if (!Std.isOfType(n, helder.ui.controls.TextArea)) noAttribute(n, name);
		if (v != null) (cast n : helder.ui.controls.TextArea).rows = Std.int(number(v));
		n.markDirty();
	}

	@:attribute static function readOnly(n:Node, name:String, v:Dynamic)
		field(n, name).readOnly = v == true || v == "true";

	@:attribute static function maxLength(n:Node, name:String, v:Dynamic)
		field(n, name).maxLength = v == null ? -1 : Std.int(number(v));

	// (spellCheck: the platform's checker on the field's words, a text area's by default)
	@:attribute static function spellCheck(n:Node, name:String, v:Dynamic)
		field(n, name).spellcheck = v == true || v == "true" || v == "";

	@:attribute static function inputMode(n:Node, name:String, v:Dynamic)
		field(n, name);

	@:attribute static function autoComplete(n:Node, name:String, v:Dynamic)
		field(n, name).autocomplete = v == null ? "" : Std.string(v);

	// (the system's keyboard for it, helder.os.TextKind: keyboard="email",
	// enterKeyHint="next", autoCapitalize="none", autoCorrect={false})
	@:attribute static function keyboard(n:Node, name:String, v:Dynamic)
		field(n, name).keyboard = v == null ? Text : helder.os.TextKind.Keyboard.parse(v);

	@:attribute static function enterKeyHint(n:Node, name:String, v:Dynamic)
		field(n, name).enterkey = v == null ? Default : helder.os.TextKind.EnterKey.parse(v);

	@:attribute static function autoCapitalize(n:Node, name:String, v:Dynamic)
		field(n, name).autocapitalize = v == null ? null : helder.os.TextKind.Capitalize.parse(v);

	@:attribute static function autoCorrect(n:Node, name:String, v:Dynamic)
		field(n, name).autocorrect = v == null ? null : v == true || v == "true" || v == "on" || v == "";

	static function field(n:Node, name:String):helder.ui.controls.EditableText {
		if (!Std.isOfType(n, helder.ui.controls.EditableText)) noAttribute(n, name);
		return cast n;
	}

	static function noAttribute(n:Node, name:String):Dynamic
		throw new helder.view.MarkupError('helder.ui: <${n.tag}> has no attribute $name', #if ((hxmc.dev || helder.headless) && !macro) n.source #else null #end);

	static function semantics(n:Node):helder.ui.access.Semantics {
		if (n.semantics == null) n.semantics = {};
		return n.semantics;
	}

	static function number(v:Dynamic):Null<Float>
		return v == null ? null : Std.isOfType(v, String) ? Std.parseFloat(v) : (v : Float);

	// a role as ARIA writes it ("button", "checkbox", "progressbar"), or a Role
	static function roleOf(v:Dynamic):Null<helder.ui.access.Role> {
		if (v == null || !Std.isOfType(v, String)) return v;
		for (r in ROLES)
			if (r.aria() == v) return r;
		return switch (v : String) {
			case "textarea" | "multiline": MultilineTextInput;
			case "table": Table;
			case "cell": Cell;
			case "label": Label;
			case _: throw 'helder.ui: role="$v" is not one of helder.ui.access.Role\'s';
		}
	}

	// (every role, in order: the first with an ARIA name is its)
	static final ROLES:Array<helder.ui.access.Role> = Enums.values(helder.ui.access.Role);

	// (after the markup's handler, the node's own, unless it prevented the
	// default: a field's editing, as an input's default action)
	public static function listen(n:Node, name:String, v:Dynamic) {
		var h:Null<Event->Void> = v;
		switch name {
			case "onPress": n.onPress = h;
			case "onPointerDown": n.onPointerDown = own(h, n.onPointerDown);
			case "onPointerUp": n.onPointerUp = own(h, n.onPointerUp);
			case "onPointerMove": n.onPointerMove = own(h, n.onPointerMove);
			case "onPointerEnter": n.onPointerEnter = h;
			case "onPointerLeave": n.onPointerLeave = h;
			case "onPointerCancel": n.onPointerCancel = own(h, n.onPointerCancel);
			case "onLostPointerCapture": n.onLostPointerCapture = h;
			case "onWheel": n.onWheel = own(h, n.onWheel);
			case "onKeyDown": n.onKeyDown = own(h, n.onKeyDown);
			case "onKeyUp": n.onKeyUp = own(h, n.onKeyUp);
			case "onComposition": n.onComposition = own(h, n.onComposition);
			case "onTextInput": n.onTextInput = own(h, n.onTextInput);
			case "onInput": n.onInput = h;
			case "onSubmit":
				if (!Std.isOfType(n, helder.ui.controls.TextField)) throw 'helder.ui: <${n.tag}> has no event onSubmit (a <field>\'s)';
				(cast n : helder.ui.controls.TextField).onSubmit = h == null ? null : t -> {
					var e = Event.of(Submit, n, 0, 0);
					e.text = t;
					h(e);
				};
			case "onFocus": n.onFocus = own(h, n.onFocus);
			case "onBlur": n.onBlur = own(h, n.onBlur);
			case "onFocusIn": n.onFocusIn = h;
			case "onFocusOut": n.onFocusOut = h;
			case "onDragStart": n.onDragStart = h;
			case "onDragOver": n.onDragOver = h;
			case "onDragLeave": n.onDragLeave = h;
			case "onDrop": n.onDrop = h;
			case "onDragEnd": n.onDragEnd = h;
			case "onResize": n.onResize = h;
			// (the gestures: a recogniser on the node, its handler; helder.ui.gesture)
			case "onTap": (n.gesture(helder.ui.gesture.Tap) ?? n.addGesture(new helder.ui.gesture.Tap())).onGesture = v;
			case "onPan": pan(n).onGesture = v;
			case "onLongPress": (n.gesture(helder.ui.gesture.LongPress) ?? n.addGesture(new helder.ui.gesture.LongPress())).onGesture = v;
			case "onPinch": scale(n, 2).onGesture = v;
			case "onScale": scale(n, 1).onGesture = v;
			// (a web view's: helder.ui.platform.WebView)
			case "onMessage": webView(n, name).onMessage = v;
			case "onNavigate": webView(n, name).onNavigate = v;
			case "onUrlChange": webView(n, name).onUrlChange = v;
			case "onLoad": webView(n, name).onLoad = v;
			case "onTitle": webView(n, name).onTitle = v;
			case "onProgress": webView(n, name).onProgress = v;
			case "onLoadError": webView(n, name).onLoadError = v;
			case "onConsole": webView(n, name).onConsole = v;
			case "onCrash": webView(n, name).onCrash = v;
			// (another element's own: its node's, a video's onEnded)
			case _ if (n.listenOwn(name, v)):
			case _: throw helder.view.Vocabulary.event(n.tag, name) ?? 'helder.ui: <${n.tag}> has no event $name';
		}
	}

	static function own(h:Null<Event->Void>, mine:Null<Event->Void>):Null<Event->Void>
		return h == null || mine == null ? h ?? mine : e -> {
			h(e);
			if (!e.defaultPrevented) mine(e);
		};
	#end
}
