package helder.engine.dom;

// A node as XML (DOM Parsing 3.2): XMLSerializer's text. Prefixes are the
// tree's where its declarations allow, made up (ns1, ns2) where they don't.
class XmlSerializer {
	static final VOID = [
		"area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link", "meta", "param", "source", "track",
		"wbr"
	];

	final out = new StringBuf();
	var made = 1;

	function new() {}

	public static function serialize(node:Node):String {
		var s = new XmlSerializer();
		s.add(node, null, [Namespaces.XML => ["xml"]]);
		return s.out.toString();
	}

	function add(node:Node, inherited:Null<String>, prefixes:Map<String, Array<String>>) {
		switch node.nodeType {
			case Node.ELEMENT_NODE: element(cast node, inherited, prefixes);
			case Node.DOCUMENT_NODE | Node.DOCUMENT_FRAGMENT_NODE: children(node, inherited, prefixes);
			case Node.TEXT_NODE: out.add(text((cast node : CharacterData).data));
			case Node.CDATA_SECTION_NODE: out.add('<![CDATA[${(cast node : CharacterData).data}]]>');
			case Node.COMMENT_NODE: out.add('<!--${(cast node : CharacterData).data}-->');
			case Node.PROCESSING_INSTRUCTION_NODE:
				var p:ProcessingInstruction = cast node;
				out.add('<?${p.target} ${p.data}?>');
			case Node.DOCUMENT_TYPE_NODE:
				var d:DocumentType = cast node;
				out.add('<!DOCTYPE ${d.name}');
				if (d.publicId != "") out.add(' PUBLIC "${d.publicId}"');
				if (d.publicId == "" && d.systemId != "") out.add(" SYSTEM");
				if (d.systemId != "") out.add(' "${d.systemId}"');
				out.add(">");
			case _:
		}
	}

	function children(node:Node, inherited:Null<String>, prefixes:Map<String, Array<String>>) {
		var c = node.firstChild;
		while (c != null) {
			add(c, inherited, prefixes);
			c = c.nextSibling;
		}
	}

	function element(el:Element, inherited:Null<String>, around:Map<String, Array<String>>) {
		var prefixes = [for (k => v in around) k => v.copy()];
		// (its own declarations: each prefix's namespace, and the default one)
		var local = new Map<String, String>(), fallback:Null<String> = null;
		for (a in el.attributes) if (a.namespaceURI == Namespaces.XMLNS) {
			if (a.prefix == null) fallback = a.value;
			else if (a.value != Namespaces.XML && !declared(prefixes, a.value, a.localName)) {
				declare(prefixes, a.value, a.localName);
				local.set(a.localName, a.value);
			}
		}
		var ns = el.namespaceURI, name = el.localName, skipDefault = false, declaration = "";
		if (ns == inherited) {
			skipDefault = fallback != null;
			if (ns == Namespaces.XML) name = 'xml:$name';
		} else {
			var prefix = el.prefix == "xmlns" ? "xmlns" : preferred(prefixes, ns, el.prefix);
			if (prefix != null) {
				name = '$prefix:$name';
				if (fallback != null && fallback != Namespaces.XML) inherited = none(fallback);
			} else if (el.prefix != null) {
				prefix = local.exists(el.prefix) ? make(prefixes, ns) : el.prefix;
				if (prefix == el.prefix) declare(prefixes, ns ?? "", prefix);
				name = '$prefix:$name';
				declaration = ' xmlns:$prefix="${attribute(ns ?? "")}"';
				if (fallback != null) inherited = none(fallback);
			} else {
				if (fallback == null || none(fallback) != ns) {
					skipDefault = true;
					declaration = ' xmlns="${attribute(ns ?? "")}"';
				}
				inherited = ns;
			}
		}
		out.add('<$name$declaration');
		for (a in el.attributes) writeAttribute(a, prefixes, local, skipDefault);
		var content:Node = ns == Namespaces.HTML && Std.isOfType(el, HTMLTemplateElement) ? (cast el : HTMLTemplateElement).content : el;
		if (content.firstChild == null && (ns != Namespaces.HTML || VOID.contains(el.localName))) {
			out.add(ns == Namespaces.HTML ? " />" : "/>");
			return;
		}
		out.add(">");
		children(content, inherited, prefixes);
		out.add('</$name>');
	}

	function writeAttribute(a:Attr, prefixes:Map<String, Array<String>>, local:Map<String, String>, skipDefault:Bool) {
		var ns = a.namespaceURI, prefix:Null<String> = null;
		if (ns == Namespaces.XMLNS) {
			if (a.value == Namespaces.XML || a.prefix == null && skipDefault) return;
			// (declared around it already)
			if (a.prefix != null && local.get(a.localName) != a.value && declared(prefixes, a.value, a.localName)) return;
			if (a.prefix == "xmlns") prefix = "xmlns";
		} else if (ns != null) {
			prefix = preferred(prefixes, ns, a.prefix);
			if (prefix == null) {
				if (a.prefix != null && (!local.exists(a.prefix) || local[a.prefix] == ns)) {
					prefix = a.prefix;
					declare(prefixes, ns, prefix);
				} else prefix = make(prefixes, ns);
				out.add(' xmlns:$prefix="${attribute(ns)}"');
			}
		}
		out.add(' ${prefix == null ? "" : prefix + ":"}${a.localName}="${attribute(a.value)}"');
	}

	function make(prefixes:Map<String, Array<String>>, ns:Null<String>):String {
		var p = 'ns${made++}';
		declare(prefixes, ns ?? "", p);
		return p;
	}

	static function declare(prefixes:Map<String, Array<String>>, ns:String, prefix:String)
		if (prefixes.exists(ns)) prefixes[ns].push(prefix) else prefixes.set(ns, [prefix]);

	static function declared(prefixes:Map<String, Array<String>>, ns:String, prefix:String):Bool
		return prefixes.exists(ns) && prefixes[ns].contains(prefix);

	// (the one asked for, else the last declared)
	static function preferred(prefixes:Map<String, Array<String>>, ns:Null<String>, prefix:Null<String>):Null<String> {
		var list = prefixes.get(ns ?? "");
		return list == null ? null : list.contains(prefix) ? prefix : list[list.length - 1];
	}

	static function none(ns:String):Null<String>
		return ns == "" ? null : ns;

	static function text(s:String):String
		return s.split("&").join("&amp;").split("<").join("&lt;").split(">").join("&gt;");

	static function attribute(s:String):String
		return text(s).split('"').join("&quot;").split("\t").join("&#9;").split("\n").join("&#xA;").split("\r").join("&#xD;");
}
