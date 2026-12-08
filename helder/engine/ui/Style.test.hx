package helder.engine.ui;

import helder.core.Color;
import helder.tools.test.Test;
import helder.engine.ui.box.Len;

// A node's style: interned, resolved (Node.used) in its states, its
// group's, its theme's tokens, under what it inherits, once for each of
// those; markup's attributes over it.
function tests() {
	describe("Style", () -> {
		test("a style is interned, with() too", () -> {
			var a = Style.of({padding: 4, background: 0xFFFF0000});
			equals(Style.of({padding: 4, background: 0xFFFF0000}) == a, true);
			equals(a.with({padding: 8}) == Style.of({padding: 8, background: 0xFFFF0000}), true);
			equals(a == Style.of({padding: 5}), false);
			// (every field kept by with(): the text's too)
			var t = Style.of({cursor: Pointer, textDecoration: 2, textOverflow: Ellipsis, lineClamp: 2}).with({padding: 1}).props;
			equals(t.cursor, Pointer);
			equals(t.textDecoration, 2);
			equals(t.textOverflow, Ellipsis);
			equals(t.lineClamp, 2);
			// (none, an empty list, a value of its own: it stops a state's and a parent's)
			equals(Style.of({shadows: []}) == Style.none, false);
			equals(Style.of({textShadow: []}).props.textShadow.length, 0);
			equals(Style.of({width: "calc(50% - 2px)"}) == Style.of({width: "calc(50% + 2px)"}), false);
		});
		test("a literal's values read the caller's names, p and g too", () -> {
			var p = {height: 200.0}, g = {opacity: 0.5};
			equals(Style.of({overflow: Scroll}).with({height: p.height}) == Style.of({overflow: Scroll, height: 200}), true);
			equals(Style.of({group: {hover: {opacity: g.opacity}}}).props.group.hover.opacity, 0.5);
		});
		test("with(): a variant merged, nested ones too", () -> {
			var s = Style.of({hover: {background: 0xFF000001}, selected: {hover: {color: 0xFF000002}}});
			var w = s.with({hover: {opacity: 0.5}, selected: {padding: 2}});
			equals(w.props.hover.background, s.props.hover.background);
			equals(w.props.hover.opacity, 0.5);
			equals(w.props.selected.padding, Style.of({padding: 2}).props.padding);
			equals(w.props.selected.hover.color, s.props.selected.hover.color);
		});
		test("an object as markup writes it (TypeScript's style): parsed, its states too", () -> {
			var p = Attrs.props({flexDirection: "row", padding: "0 4", outline: {width: 1, color: "var(--focus)"}, hover: {background: "#ff0000"},
				group: {checked: {opacity: 0.5}}});
			equals(Style.intern(p) == Style.of({flexDirection: Row, padding: [0, 4], outline: {width: 1, color: new Token<Color>("focus")},
				hover: {background: 0xFFFF0000}, group: {checked: {opacity: 0.5}}}), true);
			equals(try {
				Attrs.props({focusWithin: {}});
				"";
			} catch (e:String) e, "helder.engine.ui: a style has no field focusWithin");
		});
	});
}

