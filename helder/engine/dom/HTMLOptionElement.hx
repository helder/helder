package helder.engine.dom;

// HTML's option element, for its selectedness: a select's selectedcontent
// shows the selected option's children (HTML 4.10.10).
@:allow(helder.engine.dom)
class HTMLOptionElement extends Element {
	// its selectedness (set: dirty, so the selected attribute no longer changes it)
	public var selected(get, set):Bool;
	// its selected attribute
	public var defaultSelected(get, set):Bool;
	// its text (its text content, white space collapsed), its label (the label attribute's, else its text),
	// its value (the value attribute's, else its text)
	public var text(get, never):String;
	public var label(get, never):String;
	public var value(get, never):String;

	function get_text():String {
		// HTML 4.10.10: descendant text excluding HTML/SVG script elements, ASCII whitespace stripped & collapsed
		var sb = new StringBuf();
		var n = firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n;
				if ((e.ns == Element.HTML || e.ns == Element.SVG) && e.localName == "script") {
					n = Node.skip(n, this);
					continue;
				}
			} else if (n.nodeType == Node.TEXT_NODE) {
				sb.add((cast n : CharacterData).data);
			}
			n = Node.following(n, this);
		}
		var t = sb.toString(), words = [], start = -1;
		for (i in 0...t.length + 1) {
			var c = i < t.length ? StringTools.fastCodeAt(t, i) : " ".code;
			var space = c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code || c == 0x0C;
			if (space && start >= 0) {
				words.push(t.substring(start, i));
				start = -1;
			} else if (!space && start < 0) start = i;
		}
		return words.join(" ");
	}

	function get_label():String
		return getAttributeNS(null, "label") ?? text;

	function get_value():String
		return getAttributeNS(null, "value") ?? text;

	var selectedness = false;
	var dirtiness = false;
	var cachedSelect:Null<HTMLSelectElement> = null;

	function new(doc:Document, prefix:Null<String>) {
		super(doc, "option", Namespaces.HTML, prefix, Tags.OPTION);
		doc.selects++;
	}

	inline function get_selected():Bool
		return selectedness;

	function set_selected(v:Bool):Bool {
		selectedness = v;
		dirtiness = true;
		doc.version++;
		var s = cachedSelect;
		if (s == null) return v;
		if (v) deselectOthers(s);
		s.resetSelectedness(true);
		if (s.shown != null) s.shown();
		return v;
	}

	function get_defaultSelected():Bool
		return valueByNamespace(null, "selected") != null;

	function set_defaultSelected(v:Bool):Bool {
		if (v) setAttribute("selected", "") else removeAttribute("selected");
		return v;
	}

	// (when created: selected if it has a selected attribute)
	override function attributesSet()
		if (valueByNamespace(null, "selected") != null) selectedness = true;

	// disabled: its own attribute, or its optgroup's
	function disabled():Bool {
		if (valueByNamespace(null, "disabled") != null) return true;
		var a = parentElement;
		while (a != null) {
			if (a.ns == Element.HTML) switch a.tag {
				case Tags.SELECT | Tags.HR | Tags.OPTION: return false;
				case Tags.OPTGROUP: return a.valueByNamespace(null, "disabled") != null;
				case _: if (a.localName == "datalist") return false;
			}
			a = a.parentElement;
		}
		return false;
	}

	// the nearest ancestor select
	function nearestSelect():Null<HTMLSelectElement> {
		var optgroup = false;
		var a = parentElement;
		while (a != null) {
			if (a.ns == Element.HTML) switch a.tag {
				case Tags.HR | Tags.OPTION: return null;
				case Tags.OPTGROUP:
					if (optgroup) return null;
					optgroup = true;
				case Tags.SELECT: return cast a;
				case _: if (a.localName == "datalist") return null;
			}
			a = a.parentElement;
		}
		return null;
	}

	// update an option's nearest ancestor select: the selects to update
	function updateSelect():Array<HTMLSelectElement> {
		var old = cachedSelect, now = nearestSelect();
		cachedSelect = now;
		if (old == now) return [];
		if (now != null && selectedness && !now.multiple()) {
			for (o in now.listOptions())
				if (o != this && o.cachedSelect == now) o.selectedness = false;
		}
		var out = [];
		for (s in [old, now])
			if (s != null && (s.selectednessSetting() || selectedness)) out.push(s);
		return out;
	}

	override function insertionSteps() {
		var selects = updateSelect();
		if (!get_isConnected()) return;
		for (s in selects)
			s.queueUpdate();
	}

	override function postConnection() {
		var s = cachedSelect;
		if (s != null && s.pending) s.updateSelectedContent();
	}

	override function removingSteps()
		for (s in updateSelect())
			s.queueUpdate();

	override function movingSteps()
		removingSteps();

	override function attributeChangeSteps(localName:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {
		if (namespace != null || localName != "selected" && localName != "disabled") return;
		if (old != null && value != null) return;
		var changed = false;
		if (localName == "selected" && !dirtiness) {
			if (old == null && !selectedness) {
				selectedness = true;
				changed = true;
				if (cachedSelect != null) deselectOthers(cachedSelect);
			}
			if (value == null && selectedness) {
				selectedness = false;
				changed = true;
			}
		}
		if (changed) doc.version++;
		if (cachedSelect != null) cachedSelect.resetSelectedness(changed);
	}

	// (a single select: an option selected, or added selected, leaves the others unselected)
	function deselectOthers(select:HTMLSelectElement)
		if (!select.multiple())
			for (o in select.listOptions())
				if (o != this) o.selectedness = false;

	override function childrenParsed() {
		var s = cachedSelect;
		if (s != null && selectedness) s.updateSelectedContent();
	}
}
