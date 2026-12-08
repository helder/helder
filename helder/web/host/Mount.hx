package helder.web.host;

import helder.engine.dom.Document;
import helder.engine.ui.Page;

@:access(helder.engine.dom.Document)
@:access(helder.engine.ui.Page)
@:access(helder.engine.ui.box.DocumentView)
class Mount {
	// A page that stays while what it shows changes: doc's content in its
	// document, the last one's layout, styles, images and scroll offsets let go
	// first, its replacement not followed as a change of the old
	public static function swap(page:Page, doc:Document, url:String) {
		var d = page.document;
		d.mode = doc.mode;
		d.scripting = doc.scripting;
		d.url = url;
		page.view.navigated();
		#if helder.eval
		helder.js.dom.Nodes.suppressScripts++;
		helder.js.dom.Nodes.mounting = true;
		try {
			d.documentElement.replaceWith(d.adoptNode(doc.documentElement));
		} catch (e:Dynamic) {
			helder.js.dom.Nodes.suppressScripts--;
			helder.js.dom.Nodes.mounting = false;
			throw e;
		}
		helder.js.dom.Nodes.mounting = false;
		helder.js.dom.Nodes.suppressScripts--;
		#else
		d.documentElement.replaceWith(d.adoptNode(doc.documentElement));
		#end
		relayout(page);
		page.scrollTo(0, 0);
	}

	// laid out and drawn whole at its next update
	public static function relayout(page:Page) {
		page.laidWidth = page.laidHeight = Math.NaN;
		page.stale = true;
		page.pending = null;
	}

	// (fonts there that its styles named)
	public static function fonts(page:Page) {
		page.view.reloadFonts();
		relayout(page);
	}
}
