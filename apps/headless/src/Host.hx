import helder.engine.dom.Element;
import helder.engine.dom.Node;
import helder.engine.ui.Page;
import helder.engine.ui.PageHost;

// A page as its scripts measure it: no frames are drawn between their
// changes, so what changed is laid out when they ask.
class Host extends PageHost {
	public function new(page:Page)
		super(page);

	function sync()
		if (page.view.styles == null || page.mutated()) page.syncView();

	override public function rects(node:Node):Array<Array<Float>> {
		sync();
		return super.rects(node);
	}

	override public function elementsAt(x:Float, y:Float):Array<Element> {
		sync();
		return super.elementsAt(x, y);
	}
}
