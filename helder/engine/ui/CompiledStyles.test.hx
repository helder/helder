package helder.engine.ui;

import helder.engine.css.CssCascade;
import helder.engine.css.CssUserAgentParts;
import helder.engine.dom.Element;
import helder.engine.dom.ElementState;
import helder.tools.test.Test;
import helder.engine.ui.box.BoxStyle;
import helder.engine.ui.box.CascadeStyles;
import helder.engine.ui.box.DocumentStyles;

// A closed world's styles (CompiledStyles) against the cascade's
// (CascadeStyles) on the same sheets: HTML's user agent parts and a CSS
// module, each element's box style read alike, in its states (hover,
// focus, active), under classes in a child's and a descendant's context,
// its inherited values and those relative to its font and its parent's.
function tests() {
	describe("CompiledStyles", () -> {
		test("as the cascade styles them: states, contexts, inheritance", () -> {
			final m = helder.engine.css.CssModule.load("helder/engine/css/test-modules/props.module.css");
			CompiledStyles.part("div");
			CompiledStyles.part("span");
			CompiledStyles.part("p");
			CompiledStyles.part("ul");
			CompiledStyles.part("li");
			CompiledStyles.part("b");
			CssUserAgentParts.base();
			CssUserAgentParts.everything();
			var page = new Page(300, 300, null, null, (_, _, _) -> new CompiledStyles());
			var doc = page.document;
			function el(tag:String, cls:String, ?kids:Array<Element>):Element {
				var e = doc.createElement(tag);
				if (cls != "") e.className = cls;
				if (kids != null) for (k in kids) e.append(k);
				return e;
			}
			var item = el("span", m.item), deep = el("b", m.deep + " " + m.inherit);
			var box = el("div", m.box, [item, el("p", "", [deep, el("span", m.run)]), el("ul", "", [el("li", m.item)])]);
			var row = el("div", m.row, [el("div", m.item), el("span", m.float)]);
			doc.body.append(box, row);
			var all:Array<Element> = [];
			function walk(e:Element) {
				all.push(e);
				var c = e.firstElementChild;
				while (c != null) {
					walk(c);
					c = c.nextElementSibling;
				}
			}
			walk(doc.documentElement);
			for (state in [0, (ElementState.HOVER : Int), (ElementState.FOCUS : Int), (ElementState.ACTIVE : Int)]) {
				box.setState(ElementState.HOVER | ElementState.FOCUS | ElementState.ACTIVE, false);
				if (state != 0) box.setState(state, true);
				var compiled:DocumentStyles = new CompiledStyles(), cascade:DocumentStyles = new CascadeStyles(CssCascade.themed(doc, [CssUserAgentParts.sheet]));
				for (e in all) equals('$state ${e.localName}.${e.className} ${look(compiled.style(e))}', '$state ${e.localName}.${e.className} ${look(cascade.style(e))}');
			}
		});

		test("a named colour: its sRGB, not black", () -> {
			final m = helder.engine.css.CssModule.load("helder/engine/css/test-modules/named.module.css");
			CompiledStyles.part("div");
			var page = new Page(100, 100, null, null, (_, _, _) -> new CompiledStyles());
			var e = page.document.createElement("div");
			e.className = m.named;
			page.document.body.append(e);
			var s = new CompiledStyles().style(e);
			equals([StringTools.hex(s.backgroundColor, 8), StringTools.hex(s.borderColor(0), 8)], ["FFFF0000", "FF008000"]);
		});
	});
}

// (what layout and paint read of a box's style)
function look(s:BoxStyle):String {
	var t = s.text;
	return [
		'display ${s.none} ${s.outer} ${s.inner} ${s.part} ${s.listItem}',
		'margin ${s.margin.join(",")} padding ${s.padding.join(",")} border ${s.border.join(",")}',
		'size ${s.width} ${s.height} ${s.minWidth} ${s.maxWidth} ${s.borderBox}',
		'flex ${s.flexDirection} ${s.flexWrap} ${s.flexGrow} ${s.flexShrink} ${s.flexBasis} ${s.rowGap} ${s.columnGap}',
		'align ${s.justifyContent} ${s.alignItems} ${s.alignSelf}',
		'insets ${[for (k in 0...4) s.inset(k)].join(",")} float ${s.floatSide} position ${s.position}',
		'overflow ${s.overflowX} ${s.overflowY} opacity ${s.opacity} visible ${s.visible} z ${s.rare.zIndex}',
		'paint ${StringTools.hex(s.backgroundColor)} ${[for (k in 0...4) s.borderStyle(k) + StringTools.hex(s.borderColor(k))].join(",")} ${s.radii}',
		'outline ${s.outlineStyle} ${s.outlineWidth} ${s.outlineOffset} ${StringTools.hex(s.outlineColor)}',
		'text ${t.families.join(",")} ${t.size} ${t.height} ${t.weight} ${StringTools.hex(t.colour)} ${t.letters} ${t.align} ${t.wrap} ${t.collapse} ${t.decoration}',
		'grid ${s.rare.gridTemplateColumns}'
	].join("; ");
}
