package helder.engine.dom;

// HTML's input element (4.10.5): its value (the value attribute's until
// set, then its own: the dirty value flag), checked likewise, its type,
// and the selection of a text field's value (selectionStart, End,
// setSelectionRange, select). What shows it (helder.engine.ui's text control) is
// told of each change by shown.
@:allow(helder.engine.dom)
class HTMLInputElement extends Element {
	public var type(get, set):String;
	public var value(get, set):String;
	public var defaultValue(get, set):String;
	public var checked(get, set):Bool;
	public var defaultChecked(get, set):Bool;
	public var placeholder(get, set):String;
	public var disabled(get, set):Bool;
	public var readOnly(get, set):Bool;
	public var selectionStart(get, set):Int;
	public var selectionEnd(get, set):Int;
	public var selectionDirection(default, null) = "none";
	// (shown neither checked nor not: a script's alone)
	public var indeterminate(default, set) = false;

	// (what shows it: told when its value, checkedness, indeterminate or selection change)
	@:noCompletion public var shown:Null<Void->Void> = null;
	// (what tracks attribute changes: UA shadow controls reacting to type, min, max, step, value, style...)
	@:noCompletion public var onAttrChange:Null<(localName:String, old:Null<String>, value:Null<String>) -> Void> = null;

	var own:Null<String> = null;
	var ownChecked:Null<Bool> = null;
	var selStart = 0;
	var selEnd = 0;

	function new(doc:Document, prefix:Null<String>)
		super(doc, "input", Namespaces.HTML, prefix);

	function get_type():String {
		var t = (getAttribute("type") ?? "text").toLowerCase();
		return switch t {
			case "text" | "search" | "tel" | "url" | "email" | "password" | "number" | "checkbox" | "radio" | "button" | "submit" | "reset" | "hidden"
				| "range" | "color" | "date" | "time" | "file" | "image": t;
			case _: "text";
		}
	}

	function set_type(v:String):String {
		setAttribute("type", v);
		return v;
	}

	// whether its value is text edited in it (a text field's types)
	public function texty():Bool
		return switch type {
			case "text" | "search" | "tel" | "url" | "email" | "password" | "number": true;
			case _: false;
		}

	// its value mode (HTML 4.10.5.4): a value of its own once set (a dirty value), the value
	// attribute's (submit, reset, button, image, hidden; a checkbox's and a radio's "on" without one),
	// or a file's name (none here)
	function mode():Int
		return switch type {
			case "hidden" | "submit" | "image" | "reset" | "button": DEFAULT;
			case "checkbox" | "radio": DEFAULT_ON;
			case "file": FILENAME;
			case _: VALUE;
		}

	static inline var VALUE = 0;
	static inline var DEFAULT = 1;
	static inline var DEFAULT_ON = 2;
	static inline var FILENAME = 3;

	function get_value():String
		return switch mode() {
			case DEFAULT: getAttribute("value") ?? "";
			case DEFAULT_ON: getAttribute("value") ?? "on";
			case FILENAME: "";
			case _: own ?? (getAttribute("value") ?? "");
		}

	function set_value(v:String):String {
		v = v ?? "";
		switch mode() {
			case DEFAULT | DEFAULT_ON:
				setAttribute("value", v);
				return v;
			case FILENAME:
				if (v != "") throw new DOMException("This input element accepts a filename, which may only be programmatically set to the empty string.", "InvalidStateError");
				return v;
			case _:
		}
		// (one line: its line breaks stripped, HTML's value sanitization for text)
		if (texty()) v = StringTools.replace(StringTools.replace(v, "\r", ""), "\n", "");
		var was = get_value();
		own = v;
		if (v != was) selStart = selEnd = v.length;
		changed();
		return v;
	}

	function get_defaultValue():String
		return getAttribute("value") ?? "";

	function set_defaultValue(v:String):String {
		setAttribute("value", v);
		return v;
	}

	function get_checked():Bool
		return ownChecked ?? hasAttribute("checked");

	function set_indeterminate(v:Bool):Bool {
		if (indeterminate == v) return v;
		indeterminate = v;
		setState(ElementState.INDETERMINATE, v);
		changed();
		return v;
	}

	function set_checked(v:Bool):Bool {
		ownChecked = v;
		setState(ElementState.CHECKED_DIRTY, true);
		setState(ElementState.CHECKED, v);
		// (a radio checked: the others of its group in its form or tree unchecked)
		if (v && type == "radio") {
			var name = getAttribute("name");
			if (name != null && name != "") for (r in [for (e in ownerDocument.getElementsByTagName("input")) e])
				if (r != this && Std.isOfType(r, HTMLInputElement) && r.getAttribute("name") == name) {
					var o:HTMLInputElement = cast r;
					if (o.type == "radio" && o.checked) {
						o.ownChecked = false;
						o.setState(ElementState.CHECKED_DIRTY, true);
						o.setState(ElementState.CHECKED, false);
						o.changed();
					}
				}
		}
		changed();
		return v;
	}

	function get_defaultChecked():Bool
		return hasAttribute("checked");

	function set_defaultChecked(v:Bool):Bool {
		toggleAttribute("checked", v);
		return v;
	}

	function get_placeholder():String
		return getAttribute("placeholder") ?? "";

	function set_placeholder(v:String):String {
		setAttribute("placeholder", v);
		return v;
	}

	function get_disabled():Bool
		return hasAttribute("disabled");

	function set_disabled(v:Bool):Bool {
		toggleAttribute("disabled", v);
		return v;
	}

	function get_readOnly():Bool
		return hasAttribute("readonly");

	function set_readOnly(v:Bool):Bool {
		toggleAttribute("readonly", v);
		return v;
	}

	function get_selectionStart():Int
		return clamp(selStart);

	function set_selectionStart(v:Int):Int {
		setSelectionRange(v, Std.int(Math.max(v, selEnd)));
		return v;
	}

	function get_selectionEnd():Int
		return clamp(selEnd);

	function set_selectionEnd(v:Int):Int {
		setSelectionRange(Std.int(Math.min(selStart, v)), v);
		return v;
	}

	inline function clamp(i:Int):Int
		return Std.int(Math.max(0, Math.min(i, value.length)));

	public function setSelectionRange(start:Int, end:Int, ?direction:String) {
		var n = value.length;
		this.selEnd = Std.int(Math.max(0, Math.min(end, n)));
		this.selStart = Std.int(Math.max(0, Math.min(start, this.selEnd)));
		selectionDirection = direction ?? "none";
		changed();
	}

	public function select()
		setSelectionRange(0, value.length);

	// (its default value and checkedness back: a form's reset)
	public function reset() {
		own = null;
		ownChecked = null;
		setState(ElementState.CHECKED_DIRTY | ElementState.CHECKED, false);
		selStart = selEnd = 0;
		changed();
	}

	function changed()
		if (shown != null) shown();

	override function attributeChangeSteps(localName:String, old:Null<String>, v:Null<String>, namespace:Null<String>) {
		if (namespace != null) return;
		if (onAttrChange != null) onAttrChange(localName, old, v);
		if (localName == "value" && own == null || localName == "checked" && ownChecked == null || localName == "type" || localName == "min"
			|| localName == "max" || localName == "step" || localName == "placeholder" || localName == "disabled" || localName == "readonly"
			|| localName == "multiple") changed();
	}
}
