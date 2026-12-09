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
	public var valueAsNumber(get, set):Float;
	// (shown neither checked nor not: a script's alone unless defaultindeterminate is present)
	public var indeterminate(get, set):Bool;
	public var defaultIndeterminate(get, set):Bool;

	// (what shows it: told when its value, checkedness, indeterminate or selection change)
	@:noCompletion public var shown:Null<Void->Void> = null;
	// (what tracks attribute changes: UA shadow controls reacting to type, min, max, step, value, style...)
	@:noCompletion public var onAttrChange:Null<(localName:String, old:Null<String>, value:Null<String>) -> Void> = null;

	var own:Null<String> = null;
	var dirtyValue = false;
	var userEdited = false;
	var hasBadInput = false;
	var ownChecked:Null<Bool> = null;
	var ownIndeterminate:Null<Bool> = null;
	var countedRadio = false;
	var radioInserted = false;
	var selStart = 0;
	var selEnd = 0;

	function new(doc:Document, prefix:Null<String>)
		super(doc, "input", Namespaces.HTML, prefix, Tags.INPUT);

	static function normalizeType(raw:Null<String>):String {
		if (raw == null) return "text";
		var t = Names.lower(raw);
		return switch t {
			case "hidden" | "text" | "search" | "tel" | "url" | "email" | "password" | "date" | "month" | "week" | "time" | "datetime-local" | "number"
				| "range" | "color" | "checkbox" | "radio" | "file" | "submit" | "image" | "reset" | "button": t;
			case _: "text";
		}
	}

	function get_type():String
		return normalizeType(getAttribute("type"));

	function set_type(v:String):String {
		setAttribute("type", v);
		return v;
	}

	// whether its value is text edited in it (used by UI TextControl)
	public function texty():Bool
		return switch type {
			case "text" | "search" | "tel" | "url" | "email" | "password" | "number": true;
			case _: false;
		}

	// HTML 4.10.5.4: types supporting selectionStart/selectionEnd/setSelectionRange/setRangeText
	public function selectable():Bool
		return switch type {
			case "text" | "search" | "tel" | "url" | "password": true;
			case _: false;
		}

	// its value mode (HTML 4.10.5.4): a value of its own once set (a dirty value), the value
	// attribute's (submit, reset, button, image, hidden; a checkbox's and a radio's "on" without one),
	// or a file's name (none here)
	static function modeOf(t:String):Int
		return switch t {
			case "hidden" | "submit" | "image" | "reset" | "button": DEFAULT;
			case "checkbox" | "radio": DEFAULT_ON;
			case "file": FILENAME;
			case _: VALUE;
		}

	inline function mode():Int
		return modeOf(type);

	static inline var VALUE = 0;
	static inline var DEFAULT = 1;
	static inline var DEFAULT_ON = 2;
	static inline var FILENAME = 3;

	function get_value():String
		return switch mode() {
			case DEFAULT: getAttribute("value") ?? "";
			case DEFAULT_ON: getAttribute("value") ?? "on";
			case FILENAME: "";
			case _: dirtyValue ? (own ?? "") : ValidityState.sanitizeInputValue(this, getAttribute("value") ?? "");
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
		var was = get_value();
		dirtyValue = true;
		userEdited = false;
		hasBadInput = false;
		own = ValidityState.sanitizeInputValue(this, v);
		if (own != was) {
			selStart = selEnd = own.length;
			selectionDirection = "none";
		}
		changed();
		return v;
	}

	// Sets value as if edited by a user (marks dirtyValue & userEdited for tooLong/tooShort constraint checks)
	public function setUserValue(v:String) {
		value = v;
		userEdited = true;
	}

	function get_valueAsNumber():Float {
		var t = type;
		if (!ValidityState.supportsValueAsNumber(t)) return Math.NaN;
		return ValidityState.parseInputNumber(t, value);
	}

	function set_valueAsNumber(v:Float):Float {
		if (!Math.isFinite(v) && !Math.isNaN(v))
			throw new DOMException("Failed to set the 'valueAsNumber' property on 'HTMLInputElement': The provided double value is non-finite.", "TypeError");
		var t = type;
		if (!ValidityState.supportsValueAsNumber(t))
			throw new DOMException("This input element does not support Number values.", "InvalidStateError");
		if (Math.isNaN(v)) {
			value = "";
			return v;
		}
		value = ValidityState.formatInputNumber(t, v);
		return v;
	}

	public function getValueAsDateMs():Null<Float> {
		var t = type;
		if (!ValidityState.supportsValueAsDate(t)) return null;
		return ValidityState.parseInputDateMs(t, value);
	}

	public function setValueAsDateMs(ms:Null<Float>) {
		var t = type;
		if (!ValidityState.supportsValueAsDate(t))
			throw new DOMException("This input element does not support Date values.", "InvalidStateError");
		if (ms == null || !Math.isFinite(ms)) {
			value = "";
			return;
		}
		value = ValidityState.formatInputDateMs(t, ms);
	}

	public function stepUp(n = 1)
		ValidityState.stepControl(this, n);

	public function stepDown(n = 1)
		ValidityState.stepControl(this, -n);

	function get_defaultValue():String
		return getAttribute("value") ?? "";

	function set_defaultValue(v:String):String {
		setAttribute("value", v);
		return v;
	}

	function get_checked():Bool
		return ownChecked ?? hasAttribute("checked");

	function get_indeterminate():Bool
		return ownIndeterminate ?? hasAttribute("defaultindeterminate");

	function set_indeterminate(v:Bool):Bool {
		ownIndeterminate = v;
		setState(ElementState.INDETERMINATE, v);
		changed();
		return v;
	}

	function get_defaultIndeterminate():Bool
		return hasAttribute("defaultindeterminate");

	function set_defaultIndeterminate(v:Bool):Bool {
		toggleAttribute("defaultindeterminate", v);
		return v;
	}

	function set_checked(v:Bool):Bool {
		var was = get_checked();
		ownChecked = v;
		setState(ElementState.CHECKED_DIRTY, true);
		setState(ElementState.CHECKED, v);
		// (a radio checked: the others of its group in its form or tree unchecked)
		if (v && type == "radio") uncheckRadioSiblings();
		// (a framework sets it again at each render: drawn again where it changed alone)
		if (v != was) changed();
		return v;
	}

	function uncheckRadioSiblings() {
		for (o in Forms.radioGroup(this)) {
			if (o != this && o.checked) {
				o.ownChecked = false;
				o.setState(ElementState.CHECKED_DIRTY, true);
				o.setState(ElementState.CHECKED, false);
				o.changed();
			}
		}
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
		setSelectionRange(v, Std.int(Math.max(v, selEnd)), selectionDirection);
		return v;
	}

	function get_selectionEnd():Int
		return clamp(selEnd);

	function set_selectionEnd(v:Int):Int {
		setSelectionRange(Std.int(Math.min(selStart, v)), v, selectionDirection);
		return v;
	}

	inline function clamp(i:Int):Int
		return Std.int(Math.max(0, Math.min(i, value.length)));

	public function setSelectionRange(start:Int, end:Int, ?direction:String) {
		var n = value.length;
		var oldStart = clamp(selStart), oldEnd = clamp(selEnd), oldDir = selectionDirection;
		var newEnd = Std.int(Math.max(0, Math.min(end, n)));
		var newStart = Std.int(Math.max(0, Math.min(start, newEnd)));
		var newDir = direction ?? "none";
		this.selStart = newStart;
		this.selEnd = newEnd;
		selectionDirection = newDir;
		if (selectable() && (newStart != oldStart || newEnd != oldEnd || newDir != oldDir)) enqueueSelect();
		changed();
	}

	public function setRangeText(replacement:String, start:Int, end:Int, mode = "preserve") {
		if (!selectable()) throw new DOMException("The input element's type does not support selection.", "InvalidStateError");
		if (start > end) throw new DOMException("The provided start value is larger than the end value.", "IndexSizeError");
		var v = value;
		var oldStart = clamp(selStart), oldEnd = clamp(selEnd), oldDir = selectionDirection;
		if (start > v.length) start = v.length;
		if (end > v.length) end = v.length;
		dirtyValue = true;
		userEdited = false;
		hasBadInput = false;
		own = ValidityState.sanitizeInputValue(this, v.substring(0, start) + replacement + v.substring(end));
		var newEnd = start + replacement.length, delta = replacement.length - (end - start);
		var ns = oldStart, ne = oldEnd;
		switch mode {
			case "select":
				ns = start;
				ne = newEnd;
			case "start":
				ns = start;
				ne = start;
			case "end":
				ns = newEnd;
				ne = newEnd;
			case _:
				ns = oldStart > end ? oldStart + delta : oldStart > start ? start : oldStart;
				ne = oldEnd > end ? oldEnd + delta : oldEnd > start ? newEnd : oldEnd;
		}
		var len = own.length;
		ne = Std.int(Math.max(0, Math.min(ne, len)));
		ns = Std.int(Math.max(0, Math.min(ns, ne)));
		this.selStart = ns;
		this.selEnd = ne;
		selectionDirection = "none";
		if (ns != oldStart || ne != oldEnd || selectionDirection != oldDir) enqueueSelect();
		changed();
	}

	public function select()
		setSelectionRange(0, value.length);

	// (its default value and checkedness back: a form's reset)
	public function reset() {
		own = null;
		dirtyValue = false;
		userEdited = false;
		hasBadInput = false;
		ownChecked = null;
		ownIndeterminate = null;
		setState(ElementState.CHECKED_DIRTY | ElementState.CHECKED, false);
		setState(ElementState.INDETERMINATE, hasAttribute("defaultindeterminate"));
		if (type == "radio" && checked) uncheckRadioSiblings();
		var len = value.length;
		if (selEnd > len) selEnd = len;
		if (selStart > selEnd) selStart = selEnd;
		selectionDirection = "none";
		changed();
	}

	inline function ensureRadioTracked() {
		if (!countedRadio) {
			countedRadio = true;
			doc.selects++;
		}
	}

	override function insertionSteps() {
		radioInserted = true;
		if (type == "radio" && checked && (isConnected || Forms.owner(this) != null)) {
			for (o in Forms.radioGroup(this)) {
				if (o != this && o.checked && o.radioInserted) {
					o.ownChecked = false;
					o.setState(ElementState.CHECKED_DIRTY, true);
					o.setState(ElementState.CHECKED, false);
					o.changed();
				}
			}
		}
	}

	override function removingSteps() {
		radioInserted = false;
	}

	override function attributesSet() {
		if (ownIndeterminate == null && hasLowerAttribute("defaultindeterminate")) setState(ElementState.INDETERMINATE, true);
		// (the type read only where it can be a radio's: five units)
		var t = getAttribute("type");
		if (t != null && t.length == 5 && normalizeType(t) == "radio") {
			ensureRadioTracked();
			if (checked && (isConnected || Forms.owner(this) != null)) uncheckRadioSiblings();
		}
	}

	function changed()
		if (shown != null) shown();

	override function cloningSteps(copy:Element, subtree:Bool) {
		var c:HTMLInputElement = cast copy;
		c.own = own;
		c.dirtyValue = dirtyValue;
		c.userEdited = userEdited;
		c.ownChecked = ownChecked;
		c.ownIndeterminate = ownIndeterminate;
		if (ownChecked != null) {
			c.setState(ElementState.CHECKED_DIRTY, true);
			c.setState(ElementState.CHECKED, ownChecked);
		}
		if (ownIndeterminate != null) {
			c.setState(ElementState.INDETERMINATE, ownIndeterminate);
		} else if (c.hasAttribute("defaultindeterminate")) {
			c.setState(ElementState.INDETERMINATE, true);
		}
	}

	override function attributeChangeSteps(localName:String, old:Null<String>, v:Null<String>, namespace:Null<String>) {
		if (namespace != null) return;
		if (localName == "type") {
			var oldType = normalizeType(old);
			var newType = normalizeType(v);
			if (oldType != newType) {
				var oldMode = modeOf(oldType);
				var newMode = modeOf(newType);
				if (oldMode == VALUE && (newMode == DEFAULT || newMode == DEFAULT_ON)) {
					var prev = dirtyValue ? (own ?? "") : (oldType == "color" ? ValidityState.sanitizeColorForInput(this, getAttribute("value") ?? "") : oldType == "range" ? ValidityState.sanitizeRange(this, getAttribute("value") ?? "") : getAttribute("value") ?? "");
					own = null;
					dirtyValue = false;
					userEdited = false;
					if (prev != "") setAttribute("value", prev);
				} else if (oldMode == VALUE && newMode == VALUE) {
					if (dirtyValue) own = ValidityState.sanitizeInputValue(this, own ?? "");
				} else if (oldMode != VALUE && newMode == VALUE) {
					own = null;
					dirtyValue = false;
					userEdited = false;
				} else if (newMode == FILENAME) {
					own = null;
					dirtyValue = false;
					userEdited = false;
				}
				var oldSel = switch oldType { case "text" | "search" | "tel" | "url" | "password": true; case _: false; };
				if (!oldSel || !selectable()) {
					selStart = selEnd = 0;
					selectionDirection = "none";
				}
				if (newType == "radio") {
					ensureRadioTracked();
					if (checked && (isConnected || Forms.owner(this) != null)) uncheckRadioSiblings();
				}
			}
		} else if (localName == "multiple" && type == "email" && dirtyValue) {
			own = ValidityState.sanitizeInputValue(this, own ?? "");
		} else if ((localName == "min" || localName == "max" || localName == "step") && type == "range" && dirtyValue) {
			own = ValidityState.sanitizeInputValue(this, own ?? "");
		} else if ((localName == "alpha" || localName == "colorspace") && type == "color" && dirtyValue) {
			own = ValidityState.sanitizeInputValue(this, own ?? "");
		} else if (localName == "defaultindeterminate" && ownIndeterminate == null) {
			setState(ElementState.INDETERMINATE, v != null);
			changed();
		} else if (localName == "checked" && ownChecked == null && v != null && type == "radio") {
			if (isConnected || Forms.owner(this) != null) uncheckRadioSiblings();
		} else if ((localName == "name" || localName == "form") && type == "radio" && checked && (isConnected || Forms.owner(this) != null)) {
			uncheckRadioSiblings();
		}
		if (onAttrChange != null) onAttrChange(localName, old, v);
		if (localName == "value" && !dirtyValue || localName == "checked" && ownChecked == null || localName == "type" || localName == "min"
			|| localName == "max" || localName == "step" || localName == "placeholder" || localName == "disabled" || localName == "readonly"
			|| localName == "multiple") changed();
	}
}
