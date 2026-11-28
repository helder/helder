package helder.ui;

import helder.ui.box.BoxStyle;
import helder.ui.box.Backgrounds;
import helder.ui.box.Borders;
import helder.ui.box.UiPainter;
import helder.css.CssTerm;

// A node's box painted by the CSS engine's painter (the switch's step 4,
// -D helder.boxpaint, measured against Ui.paintBody's own): its shadows,
// background and border from a box style its style's paint fields make,
// one for all nodes painted alike, through UiPainter onto the Ui's canvas.
@:access(helder.ui.box.BoxStyle)
class NodePaint {
	final painter = new UiPainter(null, 0, 0);
	static final made = new Map<String, BoxStyle>();

	public function new() {}

	// (false: a box it does not paint yet (a background image), Ui.paintBody's own)
	public function paint(canvas:Canvas, s:Style, x:Float, y:Float, w:Float, h:Float, scale:Float):Bool {
		if (s.backgroundImage != null) return false;
		var b = styleOf(s);
		if (b == null) return true;
		painter.begin(canvas, 0, 0, scale, -1e9, -1e9, 1e9, 1e9);
		Borders.shadows(painter, b, x, y, w, h, false);
		Backgrounds.paint(painter, b, x, y, w, h, _ -> null, null, false, false, false, false);
		Borders.shadows(painter, b, x, y, w, h, true);
		Borders.paint(painter, b, x, y, w, h, false, false, false, false);
		return true;
	}

	// (its paint fields as a box style's; null: nothing to paint)
	static function styleOf(s:Style):Null<BoxStyle> {
		var shadows = s.paintedShadows(), be = s.borderEdges, bc = s.borderColor;
		var bordered = be.top + be.right + be.bottom + be.left > 0 && bc.a > 0;
		if (s.background.a == 0 && !bordered && shadows == null) return null;
		var c = s.cornerRadii();
		var key = new StringBuf();
		key.add(s.background);
		key.add("|");
		key.add(c.topLeft + "," + c.topRight + "," + c.bottomRight + "," + c.bottomLeft + "|");
		key.add(be.top + "," + be.right + "," + be.bottom + "," + be.left + "|" + bc + "|" + (s.borderStyle ?? Solid));
		if (shadows != null) for (sh in shadows) key.add('|${sh.x},${sh.y},${sh.blur},${sh.spread},${sh.color},${sh.inset}');
		var k = key.toString();
		var b = made.get(k);
		if (b != null) return b;
		b = new BoxStyle();
		b.modelRead = true;
		for (v in [0.0, 0.0, 0.0, 0.0]) {
			b.margin.push(Px(v));
			b.padding.push(Px(v));
		}
		for (v in [be.top, be.right, be.bottom, be.left]) b.border.push(bordered ? v : 0);
		b.paintRead = true;
		b.bgColor = s.background;
		var radii = [c.topLeft, c.topRight, c.bottomRight, c.bottomLeft];
		if (radii[0] + radii[1] + radii[2] + radii[3] > 0) b.radiusTerms = [for (k in 0...8) (Dimension(radii[k >> 1], "px") : CssTerm)];
		var style = switch s.borderStyle {
			case Dashed: "dashed";
			case Dotted: "dotted";
			case _: "solid";
		}
		for (k in 0...4) {
			b.sideStyles.push(bordered && [be.top, be.right, be.bottom, be.left][k] > 0 ? style : "none");
			b.sideColors.push(bc);
		}
		// (CSS's first shadow on top, helder.ui's last: the list the other way round)
		if (shadows != null) b.shadowList = [for (i in 0...shadows.length) {
			var sh = shadows[shadows.length - 1 - i];
			var x = new helder.ui.box.BoxStyle.BoxShadow();
			x.color = sh.color;
			x.inset = sh.inset;
			for (v in [sh.x, sh.y, sh.blur, sh.spread]) x.lengths.push(v);
			x;
		}];
		made.set(k, b);
		return b;
	}
}
