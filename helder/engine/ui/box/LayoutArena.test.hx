package helder.engine.ui.box;

import helder.engine.css.CssCascade;
import helder.engine.css.CssGroups;
import helder.engine.dom.Dom;
import helder.tools.test.Test;

// LayoutArena + SoA Fragments: per-document Box / CssBoxStyle / CssStyle pooling,
// clean reset with zero stale state, flat SoA fragment geometry/ink/flags, and
// bounded memory release when navigating from a 2,000+ node page to a small page.
function tests() {
	describe("LayoutArena", () -> {
		test("Box pooling: recycles instances with zero stale fields or references", () -> {
			var arena = new LayoutArena(16, 16, 16);
			var s1 = new BoxStyle();
			var src1 = {id: 1};
			var b1 = arena.allocBox(Block, s1, src1, "before");
			var child = arena.allocBox(Text, s1);
			b1.append(child);
			b1.text = "stale text";
			b1.offset = 42;
			b1.flags = Box.BODY | Box.NO_START | Box.COMPOSITED;
			b1.rank = 99;
			b1.lang = "fr";
			b1.colSpan = 3;
			b1.rowSpan = 2;
			b1.span = 4;
			b1.fill = ".";
			b1.firstLineColor = 0xFFFF0000;
			b1.cacheWidth = 320;
			b1.cacheHeight = 240;
			b1.cacheFragment = 7;
			b1.minContent = 50;
			b1.maxContent = 150;
			b1.marginLeft = 12;
			b1.marginRight = 8;
			b1.topPositive = 10;
			b1.through = true;

			equals(arena.liveBoxes, 2);
			equals(arena.pooledBoxes, 0);

			arena.releaseBoxes();
			equals(arena.liveBoxes, 0);
			equals(arena.pooledBoxes, 2);

			var s2 = new BoxStyle();
			var src2 = {id: 2};
			// LIFO pop returns child first, then b1
			var r1 = arena.allocBox(Inline, s2, src2);
			var r2 = arena.allocBox(InlineBlock, s2, src2);
			equals(arena.boxesReused, 2);
			assert(r2 == b1);
			assert(r1 == child);

			equals(r2.kind, InlineBlock);
			assert(r2.style == s2);
			assert(r2.source == src2);
			equals(r2.pseudo, null);
			equals(r2.parent, null);
			equals(r2.first, null);
			equals(r2.last, null);
			equals(r2.next, null);
			equals(r2.text, "");
			equals(r2.offset, 0);
			equals(r2.flags, 0);
			equals(r2.rank, -1);
			equals(r2.lang, null);
			equals(r2.colSpan, -1);
			equals(r2.rowSpan, -1);
			equals(r2.span, -1);
			equals(r2.fill, "");
			equals(r2.firstLineColor, 0);
			equals(r2.cacheFragment, -1);
			assert(Math.isNaN(r2.cacheWidth));
			assert(Math.isNaN(r2.cacheHeight));
			assert(Math.isNaN(r2.minContent));
			assert(Math.isNaN(r2.maxContent));
			equals(r2.marginLeft, 0.0);
			equals(r2.marginRight, 0.0);
			equals(r2.topPositive, 0.0);
			equals(r2.through, false);
		});

		test("CssBoxStyle and CssStyle pooling: zero stale cached values after reuse", () -> {
			var arena = new LayoutArena(16, 16, 16);
			var doc1 = Dom.parse('<!doctype html><style>#a { display: flex; flex-direction: column; margin-top: 20px; background-color: rgb(255, 0, 0); opacity: 0.5; }</style><div id="a"></div>');
			var doc2 = Dom.parse('<!doctype html><style>#b { display: block; margin-top: 4px; background-color: rgb(0, 0, 255); opacity: 1; }</style><div id="b"></div>');
			var cs1 = CssCascade.styles(doc1);
			var cs2 = CssCascade.styles(doc2);
			var c1 = cs1.computed(doc1.getElementById("a"));
			var c2 = cs2.computed(doc2.getElementById("b"));

			var bs1 = arena.allocBoxStyle(c1);
			equals(bs1.inner, BoxStyle.FLEX);
			equals(bs1.flexDirection, "column");
			equals(bs1.backgroundColor, 0xFFFF0000);
			equals(bs1.opacity, 0.5);
			bs1.model();
			equals(bs1.margin[0], Len.Px(20));

			arena.releaseStyles();
			equals(arena.liveStyles, 0);
			equals(arena.pooledStyles, 1);

			var bs2 = arena.allocBoxStyle(c2);
			equals(arena.stylesReused, 1);
			assert(bs2 == bs1);
			equals(bs2.inner, BoxStyle.FLOW);
			equals(bs2.flexDirection, "row");
			equals(bs2.backgroundColor, 0xFF0000FF);
			equals(bs2.opacity, 1.0);
			bs2.model();
			equals(bs2.margin[0], Len.Px(4));

			// Direct CssStyle arena pooling & reset verification
			var g1 = [for (k in 0...CssGroups.COUNT) @:privateAccess c1.group(k)];
			var g2 = [for (k in 0...CssGroups.COUNT) @:privateAccess c2.group(k)];
			var ps1 = arena.allocCssStyle(@:privateAccess c1.styles, g1, c1.customs);
			@:privateAccess ps1.id = 123;
			@:privateAccess ps1.read(["foo"]);
			equals(ps1.reads.length, 1);
			equals(arena.liveCssStyles, 1);

			arena.releaseStyles();
			equals(arena.liveCssStyles, 0);
			equals(arena.pooledCssStyles, 1);

			var ps2 = arena.allocCssStyle(@:privateAccess c2.styles, g2, c2.customs);
			equals(arena.cssStylesReused, 1);
			assert(ps2 == ps1);
			equals(@:privateAccess ps2.id, -1);
			equals(ps2.reads, null);
			equals(ps2.box.display, c2.box.display);

			arena.trim(0, 0, 0);
			equals(arena.pooledBoxes, 0);
			equals(arena.pooledStyles, 0);
			equals(arena.pooledCssStyles, 0);
		});

		test("Fragments flat SoA: geometry, ink bounds, and inline flags", () -> {
			var f = new Fragments();
			var parentBox = new Box(Block, new BoxStyle());
			var childBox = new Box(Block, new BoxStyle());

			var root = f.add(Fragments.BOX, parentBox, 100, 50);
			var c1 = f.add(Fragments.BOX, childBox, 40, 30);
			var c2 = f.add(Fragments.TEXT, childBox, 80, 20);
			f.adopt(root, c1, -10, -5);
			f.adopt(root, c2, 50, 60);
			f.setBaseline(c2, 14.5);
			f.setRange(c2, 2, 9);
			f.setRun(c2, 3);
			f.clipToBox(root);

			equals(f.kind(root), Fragments.BOX);
			equals(f.kind(c2), Fragments.TEXT);
			equals(f.clipsToBox(root), true);
			equals(f.clipsToBox(c1), false);
			equals(f.flags(root) & Fragments.FLAG_CLIP_TO_BOX, Fragments.FLAG_CLIP_TO_BOX);
			equals(f.x(c1), -10.0);
			equals(f.y(c1), -5.0);
			equals(f.width(c1), 40.0);
			equals(f.height(c1), 30.0);
			equals(f.baseline(c2), 14.5);
			equals(f.start(c2), 2);
			equals(f.end(c2), 9);
			equals(f.run(c2), 3);

			// Absolute coordinates walk parent links
			f.moveTo(root, 15, 25);
			var abs = f.absolute(c2);
			equals(abs.x, 65.0);
			equals(abs.y, 85.0);

			// Ink bounds include children extending past parent's border box:
			// x: min(0, -10, 50) = -10 .. max(100, 30, 130) = 130 -> w = 140
			// y: min(0, -5, 60) = -5 .. max(50, 25, 80) = 80 -> h = 85
			equals(f.inkX(root), -10.0);
			equals(f.inkY(root), -5.0);
			equals(f.inkW(root), 140.0);
			equals(f.inkH(root), 85.0);
			equals(f.inkTop(root), -5.0);
			equals(f.inkBottom(root), 80.0);

			// Clear and reuse slot 0: flags must be clean
			f.clear();
			var fresh = f.add(Fragments.BOX, parentBox, 20, 10);
			equals(fresh, 0);
			equals(f.clipsToBox(fresh), false);
			equals(f.stale(fresh), false);
			equals(f.inkX(fresh), 0.0);
			equals(f.inkY(fresh), 0.0);
			equals(f.inkW(fresh), 20.0);
			equals(f.inkH(fresh), 10.0);
		});

		test("DocumentView navigation: 2,000+ node page to small page reuses arena and bounds memory", () -> {
			var big = new StringBuf();
			big.add('<!doctype html><style>body { margin: 0 } .row { height: 10px; background: #eee } .tag { display: inline-block; width: 20px; height: 10px }</style>');
			for (i in 0...1100) big.add('<div class="row"><span class="tag"></span></div>');

			var doc = Dom.parse(big.toString());
			var v = DocumentView.html(doc);
			v.layout(800, 600);

			assert(v.arena.liveBoxes > 2000);
			assert(v.arena.liveStyles > 0);
			assert(v.fragments.count > 2000);
			var bigFragCap = @:privateAccess v.fragments.capacity;
			assert(bigFragCap >= 2048);

			// Navigate to a small 2-element document
			var body = doc.body;
			while (body.firstChild != null) body.removeChild(body.firstChild);
			var small = doc.createElement("div");
			small.setAttribute("id", "only");
			small.setAttribute("style", "width: 120px; height: 40px");
			body.appendChild(small);

			v.navigated();
			// Bounded high-water cap enforced immediately on navigation
			equals(v.arena.liveBoxes, 0);
			equals(v.arena.liveStyles, 0);
			assert(v.arena.pooledBoxes <= LayoutArena.NAV_MAX_BOXES);
			assert(v.arena.pooledStyles <= LayoutArena.NAV_MAX_STYLES);
			equals(@:privateAccess v.fragments.capacity, 0);

			v.layout(800, 600);
			// Small page reused pooled boxes and styles with zero stale geometry
			assert(v.arena.boxesReused > 0);
			assert(v.arena.stylesReused > 0);
			assert(v.arena.liveBoxes < 20);
			assert(v.arena.pooledBoxes <= LayoutArena.NAV_MAX_BOXES);
			assert(@:privateAccess v.fragments.capacity <= 64);

			var onlyBox = v.boxesOf(small)[0];
			var onlyFrag = v.fragmentOf(onlyBox);
			assert(onlyFrag >= 0);
			equals(v.fragments.width(onlyFrag), 120.0);
			equals(v.fragments.height(onlyFrag), 40.0);
		});
	});
}
