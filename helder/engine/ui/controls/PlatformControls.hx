package helder.engine.ui.controls;

import helder.engine.css.CssStyles;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.dom.Node;

// Public entry point for attaching and synchronizing platform-native UA Shadow DOM
// form controls across a document or subtree.
// Zero overhead on documents containing no form controls.
class PlatformControls {
	// Attach UA Shadow DOM controls to `root` and its descendants (Document or Element).
	// Also updates a parent `<details>`'s manual slots when new children are inserted into it.
	// Returns true if any form control was found in the subtree.
	public static function attach(root:Node, ?platform:ControlPlatform, ?darkMode:Bool):Bool {
		var p = root.parentElement;
		if (p != null && p.localName == "details" && p.namespaceURI == "http://www.w3.org/1999/xhtml") {
			var detailsCtrl = ControlShadow.of(p);
			if (detailsCtrl != null) detailsCtrl.syncDetails();
		}
		return walkAttach(root, platform, darkMode);
	}

	public static function attachElement(el:Element, ?platform:ControlPlatform, ?darkMode:Bool):Null<ControlShadow>
		return ControlShadow.attach(el, platform, darkMode);

	// Set a document-level platform override and update all existing UA shadow controls in it.
	public static function setPlatform(doc:Document, platform:ControlPlatform, ?darkMode:Bool) {
		ControlPlatform.setForDocument(doc, platform);
		walkRefresh(doc, platform, darkMode);
	}

	// Synchronize a single control's UA shadow DOM with its current DOM state/attributes.
	public static function sync(el:Element, ?styles:CssStyles) {
		var c = ControlShadow.of(el);
		if (c == null) return;
		c.sync();
		if (styles != null) c.syncComputed(styles);
	}

	// Synchronize all attached controls in `root` (including computed `appearance` and
	// `accent-color` when `styles` is supplied).
	public static function syncSubtree(root:Node, ?styles:CssStyles)
		walkSync(root, styles);

	public static function syncDocument(doc:Document, ?styles:CssStyles)
		walkSync(doc, styles);

	// Collect all attached ControlShadow instances under `root`.
	public static function controlsOf(root:Node):Array<ControlShadow> {
		var out:Array<ControlShadow> = [];
		walkCollect(root, out);
		return out;
	}

	static function walkAttach(n:Node, platform:Null<ControlPlatform>, darkMode:Null<Bool>):Bool {
		if ((n.nodeFlags & Node.FLAG_CONTROL) == 0) return false;
		if (n.nodeType != Node.ELEMENT_NODE && n.nodeType != Node.DOCUMENT_NODE && n.nodeType != Node.DOCUMENT_FRAGMENT_NODE) return false;
		var any = false;
		if (n.nodeType == Node.ELEMENT_NODE) {
			var el:Element = cast n;
			if (ControlShadow.isControlElement(el)) {
				if (ControlShadow.attach(el, platform, darkMode) != null) any = true;
			}
		}
		var c = n.firstChild;
		while (c != null) {
			if ((c.nodeFlags & Node.FLAG_CONTROL) != 0 && walkAttach(c, platform, darkMode)) any = true;
			c = c.nextSibling;
		}
		return any;
	}

	static function walkRefresh(n:Node, platform:ControlPlatform, darkMode:Null<Bool>) {
		if ((n.nodeFlags & Node.FLAG_CONTROL) == 0) return;
		if (n.nodeType == Node.ELEMENT_NODE) {
			var ctrl = ControlShadow.of(cast n);
			if (ctrl != null) ctrl.setTheme(platform, darkMode);
		}
		var c = n.firstChild;
		while (c != null) {
			if ((c.nodeFlags & Node.FLAG_CONTROL) != 0) walkRefresh(c, platform, darkMode);
			c = c.nextSibling;
		}
	}

	static function walkSync(n:Node, styles:Null<CssStyles>) {
		if ((n.nodeFlags & Node.FLAG_CONTROL) == 0) return;
		if (n.nodeType == Node.ELEMENT_NODE) {
			var ctrl = ControlShadow.of(cast n);
			if (ctrl != null) {
				ctrl.sync();
				if (styles != null) ctrl.syncComputed(styles);
			}
		}
		var c = n.firstChild;
		while (c != null) {
			if ((c.nodeFlags & Node.FLAG_CONTROL) != 0) walkSync(c, styles);
			c = c.nextSibling;
		}
	}

	static function walkCollect(n:Node, out:Array<ControlShadow>) {
		if (n.nodeType == Node.ELEMENT_NODE) {
			var ctrl = ControlShadow.of(cast n);
			if (ctrl != null) out.push(ctrl);
		}
		var c = n.firstChild;
		while (c != null) {
			walkCollect(c, out);
			c = c.nextSibling;
		}
	}
}
