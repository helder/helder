package helder.engine.dom;

// HTML's textarea element (4.10.11): its value (its text content until set,
// then its own), and the selection in it as an input's. What shows it is
// told of each change by shown.
@:allow(helder.engine.dom)
class HTMLTextAreaElement extends Element {
	public var value(get, set):String;
	public var defaultValue(get, set):String;
	public var placeholder(get, set):String;
	public var disabled(get, set):Bool;
	public var readOnly(get, set):Bool;
	public var selectionStart(get, set):Int;
	public var selectionEnd(get, set):Int;
	public var selectionDirection(default, null) = "none";

	@:noCompletion public var shown:Null<Void->Void> = null;
	@:noCompletion public var onAttrChange:Null<(localName:String, old:Null<String>, value:Null<String>) -> Void> = null;

	var own:Null<String> = null;
	var dirtyValue = false;
	var userEdited = false;
	var selStart = 0;
	var selEnd = 0;

	function new(doc:Document, prefix:Null<String>)
		super(doc, "textarea", Namespaces.HTML, prefix, Tags.TEXTAREA);

	static function normalizeNewlines(s:String):String
		return StringTools.replace(StringTools.replace(s, "\r\n", "\n"), "\r", "\n");

	function get_value():String
		return normalizeNewlines(dirtyValue ? (own ?? "") : defaultValue);

	function set_value(v:String):String {
		v = v ?? "";
		var was = get_value();
		dirtyValue = true;
		userEdited = false;
		own = normalizeNewlines(v);
		if (own != was) {
			selStart = selEnd = own.length;
			selectionDirection = "none";
		}
		changed();
		return v;
	}

	public function setUserValue(v:String) {
		value = v;
		userEdited = true;
	}

	function get_defaultValue():String {
		var sb = new StringBuf();
		var c = firstChild;
		while (c != null) {
			if (c.nodeType == Node.TEXT_NODE) sb.add((cast c : CharacterData).data);
			c = c.nextSibling;
		}
		return sb.toString();
	}

	function set_defaultValue(v:String):String {
		textContent = v;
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
		if (newStart != oldStart || newEnd != oldEnd || newDir != oldDir) enqueueSelect();
		changed();
	}

	public function setRangeText(replacement:String, start:Int, end:Int, mode = "preserve") {
		if (start > end) throw new DOMException("The provided start value is larger than the end value.", "IndexSizeError");
		var v = value;
		var oldStart = clamp(selStart), oldEnd = clamp(selEnd), oldDir = selectionDirection;
		if (start > v.length) start = v.length;
		if (end > v.length) end = v.length;
		dirtyValue = true;
		userEdited = false;
		own = normalizeNewlines(v.substring(0, start) + replacement + v.substring(end));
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

	// (its default value back: a form's reset)
	public function reset() {
		own = null;
		dirtyValue = false;
		userEdited = false;
		selStart = selEnd = 0;
		selectionDirection = "none";
		changed();
	}

	function changed()
		if (shown != null) shown();

	override function cloningSteps(copy:Element, subtree:Bool) {
		var c:HTMLTextAreaElement = cast copy;
		c.own = own;
		c.dirtyValue = dirtyValue;
		c.userEdited = userEdited;
	}

	override function attributeChangeSteps(localName:String, old:Null<String>, v:Null<String>, namespace:Null<String>) {
		if (namespace != null) return;
		if (onAttrChange != null) onAttrChange(localName, old, v);
		if (localName == "placeholder" || localName == "disabled" || localName == "readonly") changed();
	}
}
