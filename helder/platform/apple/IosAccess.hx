package helder.platform.apple;

import helder.platform.apple.objc.*;
import helder.engine.ui.access.AccessNode;
import helder.engine.ui.access.AccessTree;
import helder.engine.ui.access.Role;
import hxmc.unsafe.*;

// A UiWindow's accessibility tree on iOS (UIAccessibility), for VoiceOver,
// Switch Control and UI tests: the window's view (IosWindow's) is an
// accessibility container, not an element (methods added to its class at
// run time: isAccessibilityElement, accessibilityElements), whose elements
// are UIAccessibilityElements of a class made here (HxmcAccessibleElement:
// accessibilityActivate, accessibilityIncrement and accessibilityDecrement
// come back as Ui.accessAction), one per node VoiceOver stops at, in the
// tree's order: a control, or a node with no children in the tree (a
// label, an image, a cell); groups and rows only hold them, but for one
// with an identifier (Semantics.identifier), an element that is a
// container of those below it (XCUITest's element of that frame and
// identifier, as a scroll view: not one VoiceOver stops at). Each its
// label, value (a text's, a toggle's state, a range's text or percent,
// a tab's selection), hint (the description), traits (button, link,
// image, header, static text, adjustable, selected, not enabled; a text
// input UIKit's private text entry, editing while focused with the
// keyboard up), and frame on the screen (the view's points
// converted to the window's). Nothing is built until UIKit
// first asks the view for its elements; from then on updated after each
// frame from what changed (AccessTree.changes), UIKit told
// (UIAccessibilityLayoutChangedNotification, with the focused element: the
// cursor moves there); a live region's change is an announcement
// (UIAccessibilityAnnouncementNotification). All of it is the main
// thread's (helder.core.async.OsThread); a question or action that needs the
// program's tree waits for it (OsThread.hold).
@:hxmc.unsafe(gc)
class IosAccess {
	static var elementClass = Ptr.nil();
	static final all:Array<IosAccess> = [];
	static var rect:Ptr<CGRect> = Ptr.nil();
	static var traits:Map<String, Int64>;
	// (the traits this iOS has)
	static var present:Map<String, Bool>;

	final ui:helder.engine.ui.Page;
	final view:Ptr;
	final elements = new Map<Int, Ptr>();
	final ids = new Map<String, Int>();
	final containers = new Map<Int, Ptr>();
	// each element's traits (its node's), editing added while focused (traitsNow)
	final traitsBy = new Map<Int, Int64>();
	var tree:Null<AccessTree>;
	var active = false;
	// the container's elements (retained)
	var list = Ptr.nil();

	public function new(window:helder.app.os.Window, ui:helder.engine.ui.Page) {
		this.ui = ui;
		view = window.surface.handle;
		helder.core.async.OsThread.run(() -> {
			if (elementClass.isNull()) classes();
			all.push(this);
		});
	}

	// whether UIKit asked for the elements (their changes then sent)
	public function listening():Bool
		return active;

	static function classes() {
		rect = LibC.malloc(32);
		var e = ObjC.cls("HxmcAccessibleElement"), fresh = e.isNull();
		if (fresh) e = Runtime.objc_allocateClassPair(ObjC.cls("UIAccessibilityElement"), Mem.cstr("HxmcAccessibleElement"), 0);
		Runtime.class_replaceMethod(e, ObjC.sel("accessibilityActivate"), Callback.addr(activate), Mem.cstr("B@:"));
		Runtime.class_replaceMethod(e, ObjC.sel("accessibilityIncrement"), Callback.addr(increment), Mem.cstr("v@:"));
		Runtime.class_replaceMethod(e, ObjC.sel("accessibilityDecrement"), Callback.addr(decrement), Mem.cstr("v@:"));
		Runtime.class_replaceMethod(e, ObjC.sel("accessibilityTraits"), Callback.addr(traitsNow), Mem.cstr("Q@:"));
		if (fresh) Runtime.objc_registerClassPair(e);
		elementClass = e;
		// (the traits are UIKit's constants, read where they are: a trait iOS lacks is none)
		traits = new Map();
		present = new Map();
		for (t in ["Button", "Link", "Image", "Header", "StaticText", "Adjustable", "Selected", "NotEnabled", "SearchField", "UpdatesFrequently", "TabBar", "ToggleButton",
			"TextEntry", "IsEditing"]) {
			var p:Ptr<Int64> = Arena.scopedValue(a -> Posix.dlsym(Ptr.ofI64(-2), a.cstring("UIAccessibilityTrait" + t)));
			traits.set(t, p.isNull() ? 0 : p.value);
			present.set(t, !p.isNull());
		}
		// (private, UIAccessibility.framework's, not loaded before an assistive technology or a UI test: their values as
		// UIKit's text fields have them; a text entry is XCUITest's text field, editing its keyboard focus)
		if (!present.get("TextEntry")) traits.set("TextEntry", (1 : Int64) << 18);
		if (!present.get("IsEditing")) traits.set("IsEditing", (1 : Int64) << 21);
	}

	// the view a container (once: its class's methods)
	function container() {
		var cls = Runtime.object_getClass(view);
		Runtime.class_replaceMethod(cls, ObjC.sel("isAccessibilityElement"), Callback.addr(notElement), Mem.cstr("B@:"));
		Runtime.class_replaceMethod(cls, ObjC.sel("accessibilityElements"), Callback.addr(viewElements), Mem.cstr("@@:"));
	}

	var made = false;

	// (UiWindow: after each frame)
	public function update()
		helder.core.async.OsThread.run(updateNow);

	function updateNow() {
		if (!made) {
			made = true;
			container();
		}
		if (!active) return;
		var t = ui.accessTree(), old = tree;
		var c = t.changes(old);
		var focusChanged = old != null && old.focus != t.focus;
		var said = t.announcements(old);
		if (c.nodes.length == 0 && c.removed.length == 0 && !focusChanged && said.length == 0) {
			tree = t;
			return;
		}
		var pool = Runtime.objc_autoreleasePoolPush();
		for (id in c.removed) {
			var e = elements.get(id);
			if (e != null) {
				ids.remove(key(e));
				Runtime.objc_release(e);
				elements.remove(id);
				containers.remove(id);
				traitsBy.remove(id);
			}
		}
		tree = t;
		for (n in c.nodes)
			if (n.id != t.root && (stops(n) || holds(n))) set(element(n.id), n);
		// the elements in order, those of a container in it
		var order = collect(t, t.root, view, []);
		if (!list.isNull()) Runtime.objc_release(list);
		list = Msg.id(array(order), ObjC.sel("retain"));
		if (old != null) {
			var f = t.focus != 0 && elements.exists(t.focus) ? elements.get(t.focus) : Ptr.nil();
			UIKitAccess.UIAccessibilityPostNotification(notification("UIAccessibilityLayoutChangedNotification"), focusChanged ? f : Ptr.nil());
		}
		for (s in said)
			UIKitAccess.UIAccessibilityPostNotification(notification("UIAccessibilityAnnouncementNotification"), str(s.text));
		Runtime.objc_autoreleasePoolPop(pool);
	}

	// (a notification's number: UIKit's constant)
	static function notification(name:String):Int {
		var p:Ptr<Int32> = Arena.scopedValue(a -> Posix.dlsym(Ptr.ofI64(-2), a.cstring(name)));
		return p.isNull() ? 0 : p.value;
	}

	// the elements below a node, in tree order: those VoiceOver stops at (and
	// those below them), a container's (holds) in it, each told its container
	function collect(t:AccessTree, id:Int, parent:Ptr, out:Array<Ptr>):Array<Ptr> {
		for (k in t.nodes.get(id).children) {
			var n = t.nodes.get(k);
			if (holds(n)) {
				var e = element(k);
				contain(k, e, parent);
				Msg.vPtr(e, ObjC.sel("setAccessibilityElements:"), array(collect(t, k, e, [])));
				out.push(e);
				continue;
			}
			if (stops(n)) {
				var e = element(k);
				contain(k, e, parent);
				out.push(e);
			}
			collect(t, k, parent, out);
		}
		return out;
	}

	// (an element's container: the view or a container element, told when it changes)
	function contain(id:Int, e:Ptr, parent:Ptr) {
		if (containers.get(id) == parent) return;
		containers.set(id, parent);
		Msg.vPtr(e, ObjC.sel("setAccessibilityContainer:"), parent);
	}

	// whether a node is a container of elements, not one: a group UI tests
	// find (its identifier: XCUITest's element of that frame, its elements below it)
	static function holds(n:AccessNode):Bool
		return n.identifier != null && !stops(n);

	// whether VoiceOver stops at a node: a control, or one with nothing below it
	static function stops(n:AccessNode):Bool
		return n.children.length == 0 || n.pressable() || n.editable() || n.valueNow != null || n.checked != null || n.role == Image || n.role == Heading
			|| n.role == Link;

	public function dispose()
		helder.core.async.OsThread.run(disposeNow);

	function disposeNow() {
		for (e in elements)
			Runtime.objc_release(e);
		elements.clear();
		ids.clear();
		containers.clear();
		if (!list.isNull()) Runtime.objc_release(list);
		list = Ptr.nil();
		all.remove(this);
	}

	static inline function key(p:Ptr):String
		return Std.string(p.toI64());

	function element(id:Int):Ptr {
		var e = elements.get(id);
		if (e == null) {
			e = Msg.idPtr(Msg.id(elementClass, ObjC.sel("alloc")), ObjC.sel("initWithAccessibilityContainer:"), view);
			elements.set(id, e);
			ids.set(key(e), id);
		}
		return e;
	}

	static function array(items:Array<Ptr>):Ptr
		return Arena.scopedValue(a -> {
			var p:Ptr<Ptr> = a.alloc(8 * (items.length + 1));
			for (i in 0...items.length)
				p[i] = items[i];
			Msg.idPtrInt(ObjC.cls("NSArray"), ObjC.sel("arrayWithObjects:count:"), p, items.length);
		});

	static function str(s:String):Ptr
		return Msg.id(ObjC.str(s), ObjC.sel("autorelease"));

	// what VoiceOver says of its value
	static function valueOf(n:AccessNode):Null<String> {
		if (n.secret) return null;
		if (n.value != null) return n.value;
		if (n.checked != null) return n.mixed ? "mixed" : n.checked ? "1" : "0";
		if (n.valueText != null) return n.valueText;
		if (n.valueNow != null) {
			var lo = n.valueMin ?? 0.0, hi = n.valueMax ?? 1.0;
			return hi > lo ? Math.round((n.valueNow - lo) / (hi - lo) * 100) + "%" : Std.string(n.valueNow);
		}
		if (n.setSize > 0 && n.role != Tab) return '${n.posInSet} of ${n.setSize}';
		return null;
	}

	static function traitsOf(n:AccessNode):Int64 {
		var t:Int64 = 0;
		inline function on(name:String)
			t = t | traits.get(name);
		switch n.role {
			case Button | MenuItem | MenuItemCheckBox | MenuItemRadio | ComboBox | ListBoxOption | RadioButton | Tab | TreeItem: on("Button");
			case CheckBox | Switch: on(present.get("ToggleButton") ? "ToggleButton" : "Button");
			case Link: on("Link");
			case Image: on("Image");
			case Heading: on("Header");
			case Label | Cell | ColumnHeader: on("StaticText");
			case Slider | SpinButton: on("Adjustable");
			case ProgressIndicator: on("UpdatesFrequently");
			case TabList: on("TabBar");
			case _:
		}
		if (n.role == Button && n.checked != null && present.get("ToggleButton")) on("ToggleButton");
		if (n.selected == true || n.checked == true && n.role != CheckBox && n.role != Switch) on("Selected");
		if (n.disabled) on("NotEnabled");
		if (n.editable() && !n.readOnly) on("TextEntry");
		return t;
	}

	// an element's properties from its node
	function set(e:Ptr, n:AccessNode) {
		// (a container's elements are below it: not one itself)
		Msg.vBool(e, ObjC.sel("setIsAccessibilityElement:"), !holds(n));
		Msg.vPtr(e, ObjC.sel("setAccessibilityLabel:"), str(n.name));
		var v = valueOf(n);
		Msg.vPtr(e, ObjC.sel("setAccessibilityValue:"), v == null ? Ptr.nil() : str(v));
		var hint = n.description ?? (n.editable() ? (n.readOnly ? "read only" : "text field") : null);
		Msg.vPtr(e, ObjC.sel("setAccessibilityHint:"), hint == null ? Ptr.nil() : str(hint));
		var t = traitsOf(n);
		traitsBy.set(ids.get(key(e)), t);
		Msg.vInt(e, ObjC.sel("setAccessibilityTraits:"), t);
		// (what UI tests find it by: Semantics.identifier, else the node's)
		Msg.vPtr(e, ObjC.sel("setAccessibilityIdentifier:"), str(n.identifier ?? "helder-" + n.id));
		// the frame: UI pixels to the view's points
		var b = Msg.rect(view, ObjC.sel("bounds"));
		var k = ui.width > 0 ? b.size.width / ui.width : 1.0;
		rect.value.origin.x = n.x * k;
		rect.value.origin.y = n.y * k;
		rect.value.size.width = n.width * k;
		rect.value.size.height = n.height * k;
		// (in the window's points, which on iOS are the screen's: accessibilityFrame;
		// accessibilityFrameInContainerSpace alone read back as nothing on iOS 26)
		var w = Msg.rectRectPtr(view, ObjC.sel("convertRect:toView:"), rect.value, Ptr.nil());
		rect.value.origin.x = w.origin.x;
		rect.value.origin.y = w.origin.y;
		rect.value.size.width = w.size.width;
		rect.value.size.height = w.size.height;
		Msg.vRect(e, ObjC.sel("setAccessibilityFrame:"), rect.value);
	}

	// --- the classes' methods ---

	static function owner(e:Ptr):{a:Null<IosAccess>, id:Int} {
		var k = key(e);
		for (m in all)
			if (m.ids.exists(k)) return {a: m, id: m.ids.get(k)};
		return {a: null, id: 0};
	}

	static function act(e:Ptr, action:helder.engine.ui.access.AccessAction):Bool {
		var o = owner(e);
		return o.a != null && o.a.ui.accessAction(o.id, action);
	}

	@:hxmc.callback static function activate(self:Ptr, cmd:Ptr):Int
		return helder.core.async.OsThread.hold(() -> act(self, Click)) ? 1 : 0;

	@:hxmc.callback static function increment(self:Ptr, cmd:Ptr):Void
		helder.core.async.OsThread.holdVoid(() -> act(self, Increment));

	@:hxmc.callback static function decrement(self:Ptr, cmd:Ptr):Void
		helder.core.async.OsThread.holdVoid(() -> act(self, Decrement));

	@:hxmc.callback static function notElement(self:Ptr, cmd:Ptr):Int
		return 0;

	// its traits, a text entry's editing while focused with the keyboard's text (the view first responder)
	@:hxmc.callback static function traitsNow(self:Ptr, cmd:Ptr):Int64 {
		var o = owner(self), a = o.a;
		if (a == null) return 0;
		var t:Int64 = a.traitsBy.get(o.id) ?? 0, none:Int64 = 0;
		var entry:Int64 = traits.get("TextEntry") ?? 0, editing:Int64 = traits.get("IsEditing") ?? 0;
		if ((t & entry) != none && a.tree != null && a.tree.focus == o.id && Msg.b(a.view, ObjC.sel("isFirstResponder")))
			t = t | editing;
		return t;
	}

	// (the first question builds the tree)
	@:hxmc.callback static function viewElements(self:Ptr, cmd:Ptr):Ptr {
		for (m in all)
			if (m.view == self) {
				if (!m.active) {
					m.active = true;
					helder.core.async.OsThread.holdVoid(m.updateNow);
				}
				return m.list;
			}
		return Ptr.nil();
	}
}

@:hxmc.c @:hxmc.lib("/System/Library/Frameworks/UIKit.framework/UIKit") extern class UIKitAccess {
	static function UIAccessibilityPostNotification(notification:Int, argument:Ptr):Void;
}
