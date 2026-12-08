package helder.engine.dom;

// A table's rows (HTML 4.9.1): its thead's, then its own and its tbody's in
// tree order, then its tfoot's
class TableRows extends HTMLCollection {
	public function new(table:Element)
		super(table, false, e -> e.isHTML(Tags.TR) && (e.parentNode == table || section(e.parentElement) && e.parentNode.parentNode == table));

	static function section(e:Null<Element>):Bool
		return e != null && (e.isHTML(Tags.TBODY) || e.isHTML(Tags.THEAD) || e.isHTML(Tags.TFOOT));

	public function indexOf(row:Element):Int
		return elements().indexOf(row);

	override function elements():Array<Element> {
		if (root.doc == owner && root.doc.version == version) return items;
		var all = super.elements();
		function of(tag:Int)
			return [for (e in all) if (e.parentElement.isHTML(tag)) e];
		return items = of(Tags.THEAD).concat([for (e in all) if (!e.parentElement.isHTML(Tags.THEAD) && !e.parentElement.isHTML(Tags.TFOOT)) e]).concat(of(Tags.TFOOT));
	}
}
