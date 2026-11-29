package helder.ui.view;

// Markup's style attributes (NodeRenderer): an attribute named as a Style
// field (CSS's name in camel: alignItems) sets that field over the node's
// style (Node.styleAttr), its value as markup gives it: a number, a Bool,
// the field's own type, or a string as CSS writes it ("8 12", "#3b82f6",
// "space-between", "50%"), Attrs' to convert. display's own function links
// grid where its value is one; a literal that is not (AttrMacro) sets it as
// any other.
@:access(helder.ui.Node)
class StyleAttrs {
	public static function set(n:helder.ui.Node, name:String, v:Dynamic)
		if (!n.setStyleAttr(name, v)) throw 'helder.ui: no style attribute $name';

	public static function display(n:helder.ui.Node, name:String, v:Dynamic) {
		helder.ui.Attrs.grids(name, v);
		set(n, name, v);
	}
}
