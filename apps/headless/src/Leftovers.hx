import helder.engine.css.CssCascade;
import helder.engine.css.CssOm.CssOmSheet;
import helder.engine.css.CssSheet;
import helder.engine.dom.Document;
import helder.engine.dom.Element;
import helder.engine.ui.box.ReplacedContent;
import helder.engine.ui.controls.ControlPlatform;
import helder.engine.ui.controls.ControlShadow;
import helder.js.dom.Cookies;
import helder.js.dom.CustomElements;
import helder.js.dom.Files;
import helder.js.dom.Shadows;
import helder.js.dom.Styles;

// What the engine keeps of each document by its elements, for as long as the
// program runs: let go with the document, but for its <style> sheets, parsed
// once for every document that has the same.
@:access(helder.engine.css.CssCascade)
@:access(helder.engine.css.CssOmSheet)
@:access(helder.engine.ui.box.ReplacedContent)
@:access(helder.engine.ui.controls)
@:access(helder.js.dom)
class Leftovers {
	static inline var MAX = 64;

	static var sheets = new Map<String, CssSheet>();
	static var count = 0;

	static function key(base:String, text:String):String
		return base + "\n" + text;

	// a new document's sheets, those parsed before
	public static function give(styles:Array<Element>, base:String) {
		if (count > 0) for (el in styles) {
			var text = el.textContent, sheet = sheets.get(key(base, text));
			if (sheet != null) CssCascade.inlineStyleCache.set(el, {text: text, sheet: sheet});
		}
	}

	public static function clear(doc:Document, base:String) {
		for (el => e in CssCascade.inlineStyleCache) if (el.ownerDocument == doc) keep(key(base, e.text), e.sheet);
		CssCascade.inlineStyleCache.clear();
		CssOmSheet.styleSheets.clear();
		ReplacedContent.attached.clear();
		ControlShadow.registry.clear();
		ControlPlatform.docOverrides.clear();
		Cookies.jars.clear();
		CustomElements.states.clear();
		CustomElements.upgradingDefs.clear();
		CustomElements.failed.clear();
		CustomElements.isValues.clear();
		CustomElements.formOwners.clear();
		CustomElements.formDisabled.clear();
		CustomElements.nodeRegistry.clear();
		CustomElements.nullRegistry.clear();
		CustomElements.globalTracked.clear();
		CustomElements.attachedInternals.clear();
		CustomElements.perElement.clear();
		Files.inputFiles.clear();
		Files.dataTransferFiles.clear();
		Shadows.sheetWrappers.clear();
		Styles.extraInlineZoom.clear();
		Styles.rawToOmSheet.clear();
	}

	static function keep(key:String, sheet:CssSheet) {
		if (sheets.exists(key)) return;
		if (++count > MAX) {
			sheets = new Map();
			count = 1;
		}
		sheets.set(key, sheet);
	}
}
