package helder.engine.dom;

using StringTools;

// HTML's select element, for its options' selectedness and its
// selectedcontent (HTML 4.10.7).
@:allow(helder.engine.dom)
class HTMLSelectElement extends Element {
	var pending = false;

	function new(doc:Document, prefix:Null<String>) {
		super(doc, "select", Namespaces.HTML, prefix, Tags.SELECT);
		doc.selects++;
	}

	// its options, in tree order (HTML's list of options)
	public var options(get, never):Array<HTMLOptionElement>;
	// the first selected option's index (-1: none), its value
	public var selectedIndex(get, set):Int;
	public var value(get, set):String;
	// (what shows it: told when the selection changes)
	@:noCompletion public var shown:Null<Void->Void> = null;
	@:noCompletion public var onAttrChange:Null<(localName:String, old:Null<String>, value:Null<String>) -> Void> = null;

	inline function get_options():Array<HTMLOptionElement>
		return listOptions();

	function get_selectedIndex():Int {
		var all = listOptions();
		for (i in 0...all.length) if (all[i].selected) return i;
		return -1;
	}

	function set_selectedIndex(i:Int):Int {
		var all = listOptions();
		for (k in 0...all.length) {
			all[k].selectedness = false;
		}
		if (i >= 0 && i < all.length) {
			all[i].selectedness = true;
			all[i].dirtiness = true;
		}
		doc.version++;
		updateSelectedContent();
		if (shown != null) shown();
		return i;
	}

	function get_value():String {
		var i = get_selectedIndex();
		return i < 0 ? "" : listOptions()[i].value;
	}

	function set_value(v:String):String {
		var all = listOptions(), at = -1;
		for (i in 0...all.length) if (at < 0 && all[i].value == v) at = i;
		set_selectedIndex(at);
		return v;
	}

	// (each option's selectedness its selected attribute's again: a form's reset)
	public function reset() {
		for (o in listOptions()) {
			o.selectedness = o.hasAttribute("selected");
			o.dirtiness = false;
		}
		doc.version++;
		resetSelectedness(true);
		if (shown != null) shown();
	}

	inline function multiple():Bool
		return valueByNamespace(null, "multiple") != null;

	function displaySize():Int {
		var size = getAttributeNS(null, "size");
		if (size != null) {
			// (leading ASCII whitespace, an optional +, then digits)
			var i = 0;
			while (i < size.length && " \t\n\x0C\r".indexOf(size.charAt(i)) >= 0) i++;
			if (i < size.length && size.charAt(i) == "+") i++;
			var j = i;
			while (j < size.length && size.charCodeAt(j) >= "0".code && size.charCodeAt(j) <= "9".code) j++;
			if (j > i) return Std.parseInt(size.substring(i, j));
		}
		return multiple() ? 4 : 1;
	}

	// the list of options
	function listOptions():Array<HTMLOptionElement> {
		var out:Array<HTMLOptionElement> = [];
		var n = firstChild;
		while (n != null) {
			var skip = false;
			if (n.nodeType == Node.ELEMENT_NODE) {
				var e:Element = cast n;
				if (e.isHTML(Tags.OPTION)) out.push(cast e);
				if (e.ns == Element.HTML) switch e.tag {
					case Tags.SELECT | Tags.HR | Tags.OPTION: skip = true;
					case Tags.OPTGROUP:
						var p = e.parentElement;
						while (p != null && p != this) {
							if (p.isHTML(Tags.OPTGROUP)) skip = true;
							p = p.parentElement;
						}
					case _: if (e.localName == "datalist") skip = true;
				}
			}
			n = skip ? Node.skip(n, this) : Node.following(n, this);
		}
		return out;
	}

	// the selectedness setting algorithm: true when an option's selectedness changed
	function selectednessSetting():Bool {
		if (multiple()) return false;
		var changed = false;
		var firstEnabled:Null<HTMLOptionElement> = null, lastSelected:Null<HTMLOptionElement> = null;
		for (o in listOptions()) {
			if (o.selectedness) {
				if (lastSelected != null) {
					lastSelected.selectedness = false;
					changed = true;
				}
				lastSelected = o;
			}
			if (firstEnabled == null && !o.disabled()) firstEnabled = o;
		}
		if (lastSelected == null && firstEnabled != null && displaySize() == 1) {
			firstEnabled.selectedness = true;
			changed = true;
		}
		if (changed) doc.version++;
		return changed;
	}

	function resetSelectedness(changed:Bool) {
		if (selectednessSetting()) changed = true;
		if (changed) updateSelectedContent();
	}

	function selectedContents():Array<HTMLSelectedContentElement> {
		var out:Array<HTMLSelectedContentElement> = [];
		var n = firstChild;
		while (n != null) {
			if (n.nodeType == Node.ELEMENT_NODE && Std.isOfType(n, HTMLSelectedContentElement)) out.push(cast n);
			n = Node.following(n, this);
		}
		return out;
	}

	// queue an update of the descendant selectedcontent elements (the microtask: Document.checkpoint)
	function queueUpdate() {
		if (pending || selectedContents().length == 0) return;
		pending = true;
		doc.microtasks.push(this);
	}

	// update a select's descendant selectedcontent elements
	function updateSelectedContent() {
		pending = false;
		if (multiple()) return;
		var selected:Null<HTMLOptionElement> = null;
		for (o in listOptions())
			if (o.selectedness) {
				selected = o;
				break;
			}
		for (c in selectedContents())
			if (!c.disabled) c.show(selected);
	}

	override function attributeChangeSteps(localName:String, old:Null<String>, value:Null<String>, namespace:Null<String>) {
		if (namespace != null) return;
		if (onAttrChange != null) onAttrChange(localName, old, value);
		if (localName == "size") resetSelectedness(false);
		if (localName != "multiple" || old != null && value != null) return;
		if (value == null) {
			var first = true;
			for (o in listOptions())
				if (o.selectedness) {
					if (!first) o.selectedness = false;
					first = false;
				}
		}
		resetSelectedness(true);
	}
}
