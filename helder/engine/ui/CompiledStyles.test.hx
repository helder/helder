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

		test("AOT dense slot IDs match string-class and cascade resolution 100%", () -> {
			final m = helder.engine.css.CssModule.load("helder/engine/ui/test-slots.module.css");
			CompiledStyles.part("div");
			CompiledStyles.part("span");
			CompiledStyles.part("button");
			CssUserAgentParts.base();
			CssUserAgentParts.everything();

			// Verify dense integer slot IDs 0..N-1 are assigned for module classes
			var cardTok = m.card.split(" ")[0];
			var baseTok = m.base;
			var cardSlot = CompiledStyles.slotOf(cardTok);
			var baseSlot = CompiledStyles.slotOf(baseTok);
			var activeSlot = CompiledStyles.slotOf(m.active);
			var urgentSlot = CompiledStyles.slotOf(m.urgent);
			var mutedSlot = CompiledStyles.slotOf(m.muted);
			var firstSlot = CompiledStyles.slotOf(m.first);
			var secondSlot = CompiledStyles.slotOf(m.second);
			var btnSlot = CompiledStyles.slotOf(m.btn);
			equals(cardSlot >= 0 && cardSlot < CompiledStyles.slotCount(), true);
			equals(baseSlot >= 0 && baseSlot != cardSlot, true);
			equals(activeSlot >= 0 && urgentSlot >= 0 && mutedSlot >= 0, true);
			equals(firstSlot >= 0 && secondSlot >= 0 && btnSlot >= 0, true);
			equals(CompiledStyles.slotOf("nonexistent_class_xyz"), -1);

			// Helper comparing: (1) string-class CompiledStyles, (2) direct slot-ID CompiledStyles, (3) CascadeStyles
			function checkParity(tag:String, cls:String, slots:Array<Int>, stateBits:Int, mediaW:Float, disabled = false) {
				var docA = new Page(Std.int(mediaW), 400, null, null, (_, _, _) -> new CompiledStyles()).document;
				var docB = new Page(Std.int(mediaW), 400, null, null, (_, _, _) -> new CompiledStyles()).document;
				var elStr = docA.createElement(tag);
				elStr.className = cls;
				if (disabled) elStr.setAttribute("disabled", "");
				if (stateBits != 0) elStr.setState(stateBits, true);
				docA.body.append(elStr);

				var elSlot = docB.createElement(tag);
				CompiledStyles.setElementSlots(elSlot, slots);
				if (disabled) elSlot.setAttribute("disabled", "");
				if (stateBits != 0) elSlot.setState(stateBits, true);
				docB.body.append(elSlot);

				var media:helder.engine.css.CssMedia.CssMediaContext = {type: "screen", width: mediaW, height: 400};
				var compStr:DocumentStyles = new CompiledStyles(media);
				var compSlot:DocumentStyles = new CompiledStyles(media);
				var casc:DocumentStyles = new CascadeStyles(CssCascade.themed(docA, [CssUserAgentParts.sheet], {media: media}));
				var lookStr = look(compStr.style(elStr));
				var lookSlot = look(compSlot.style(elSlot));
				var lookCasc = look(casc.style(elStr));
				equals(lookSlot, lookStr);
				equals(lookStr, lookCasc);
			}

			// 1. Single class & composed class (div vs span specificity)
			checkParity("div", m.card, [cardSlot, baseSlot], 0, 400);
			checkParity("span", m.card, [cardSlot, baseSlot], 0, 400);
			// 2. Compound multi-class (.card.active, .card.active.urgent) & :not(.muted)
			checkParity("div", m.card + " " + m.active, [cardSlot, baseSlot, activeSlot], 0, 400);
			checkParity("div", m.card + " " + m.active + " " + m.urgent, [cardSlot, baseSlot, activeSlot, urgentSlot], 0, 400);
			checkParity("div", m.card + " " + m.muted, [cardSlot, baseSlot, mutedSlot], 0, 400);
			// 3. Cascade order (.first .second vs .second .first — sheet order wins regardless of class order)
			checkParity("div", m.first + " " + m.second, [firstSlot, secondSlot], 0, 400);
			checkParity("div", m.second + " " + m.first, [secondSlot, firstSlot], 0, 400);
			// 4. Pseudo-states (:hover, :focus, :active, :hover:focus, :not(:hover), :disabled)
			checkParity("div", m.card, [cardSlot, baseSlot], ElementState.HOVER, 400);
			checkParity("div", m.card, [cardSlot, baseSlot], ElementState.FOCUS, 400);
			checkParity("div", m.card, [cardSlot, baseSlot], ElementState.ACTIVE, 400);
			checkParity("div", m.card, [cardSlot, baseSlot], ElementState.HOVER | ElementState.FOCUS, 400);
			checkParity("button", m.btn, [btnSlot], 0, 400, false);
			checkParity("button", m.btn, [btnSlot], 0, 400, true);
			// 5. Media query match at >= 500px vs < 500px
			checkParity("div", m.card, [cardSlot, baseSlot], 0, 600);

			// 6. Dynamic classList toggling & className mutation seamlessly invalidate slot cache
			var wide:helder.engine.css.CssMedia.CssMediaContext = {type: "screen", width: 600, height: 400};
			var narrow:helder.engine.css.CssMedia.CssMediaContext = {type: "screen", width: 400, height: 400};
			var page = new Page(600, 400, null, null, (_, _, _) -> new CompiledStyles(wide));
			var el = page.document.createElement("div");
			CompiledStyles.setElementSlots(el, [cardSlot, baseSlot]);
			page.document.body.append(el);
			equals(el.classList.contains(cardTok), true);
			var cs = new CompiledStyles(wide);
			equals(Std.string(cs.style(el).model().width), "Px(100)");
			equals(Std.string(cs.style(el).model().height), "Px(50)");

			// Toggle active class via classList -> slot cache invalidates and picks up .card.active (120px)
			el.classList.toggle(m.active);
			cs.forget([el]);
			equals(Std.string(cs.style(el).model().width), "Px(120)");

			// Toggle muted class -> :not(.muted) stops matching (margin-top drops from 6px to 0px)
			equals(Std.string(cs.style(el).model().margin[0]), "Px(6)");
			el.classList.add(m.muted);
			cs.forget([el]);
			equals(Std.string(cs.style(el).model().margin[0]), "Px(0)");

			// Resize below media query breakpoint (400px < 500px) -> height reverts to auto
			var dirty = cs.resize(narrow);
			equals(dirty != null && dirty.length > 0, true);
			equals(Std.string(cs.style(el).model().height), "Auto");

			// Remove active via classList -> width reverts to 100px
			el.classList.remove(m.active);
			cs.forget([el]);
			equals(Std.string(cs.style(el).model().width), "Px(100)");
		});

		test("pre-registered compile-time slots and >64 slot overflow", () -> {
			// Simulate compile-time registerSlots + bindClass emission with >64 dense slots
			var extraTokens = [for (i in 0...70) 'aot_slot_overflow_$i'];
			CompiledStyles.registerSlots(extraTokens);
			var s0 = CompiledStyles.slotOf("aot_slot_overflow_0");
			var s69 = CompiledStyles.slotOf("aot_slot_overflow_69");
			equals(s0 >= 0, true);
			equals(s69 >= 64, true);
			equals(s69 - s0, 69);

			// Bind a multi-class string directly to precomputed slots (zero string split path)
			var combined = "aot_slot_overflow_0 aot_slot_overflow_69";
			CompiledStyles.bindClass(combined, [s0, s69]);

			var page = new Page(200, 200, null, null, (_, _, _) -> new CompiledStyles());
			var el = page.document.createElement("div");
			el.className = combined;
			page.document.body.append(el);
			var cs = new CompiledStyles();
			cs.style(el);
			// Verify Element cached the exact dense slot IDs including >= 64 overflow
			equals(el.slotIds != null && el.slotIds.length == 2, true);
			equals(el.slotIds[0], s0);
			equals(el.slotIds[1], s69);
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
