package ui.fast;

import helder.test.Test;
import helder.ui.GridTerms;
import helder.ui.Display;
import helder.ui.Node;
import helder.ui.Style;
import helder.ui.Style.Props;
import helder.ui.Style.StyleProps;
import helder.ui.StyleModule;
import helder.ui.view.NodeRenderer;
import helder.view.*;
import helder.view.graph.Graph.*;

// Grid layout on helder.ui's nodes: CSS's grid values read as the cascade
// computes them, laid out by the engine's GridFlow.
function tests() {
	describe("grid", () -> {
		test("CSS's values read as the cascade computes them", () -> {
			equals(Std.string(GridTerms.tracks("1fr 200px 30%")), "[Dimension(1,fr),Dimension(200,px),Percentage(30)]");
			equals(Std.string(GridTerms.tracks("repeat(3, 1fr)")), "[Func(repeat,[Number(3,true),Delim(,),Dimension(1,fr)])]");
			equals(Std.string(GridTerms.tracks("[a] minmax(100px, 1fr) [b] auto")),
				"[Brackets([,[Ident(a)]),Func(minmax,[Dimension(100,px),Delim(,),Dimension(1,fr)]),Brackets([,[Ident(b)]),Keyword(auto)]");
			equals(Std.string(GridTerms.tracks("auto 1fr min-content fit-content(200px)")),
				"[Keyword(auto),Dimension(1,fr),Keyword(min-content),Func(fit-content,[Dimension(200,px)])]");
			equals(Std.string(GridTerms.flow("row dense")), "[Keyword(dense)]");
			equals(Std.string(GridTerms.lines("1 / 3")), "[[Number(1,true)],[Number(3,true)]]");
			equals(Std.string(GridTerms.lines("span 2")), "[[Keyword(span),Number(2,true)],[Keyword(auto)]]");
			equals(Std.string(GridTerms.lines("head")), "[[Ident(head)],[Ident(head)]]");
			equals(Std.string(GridTerms.areas("'head head' 'side main'")), "[Str(head head),Str(side main)]");
		});
		test("a grid: its tracks, areas and an item's lines", () -> {
			var ui = new helder.ui.Ui(null, 400, 300);
			// (the grid a style literal: what links grid layout)
			var grid = Style.of({display: Grid, width: 300, gridTemplateColumns: "100px 1fr", gridTemplateRows: "40px 60px",
				gridTemplateAreas: "'head head' 'side main'", columnGap: 10});
			Render.render(<view style={grid}>
				<view tag="head" gridArea="head"/>
				<view tag="side" gridArea="side"/>
				<view tag="main" gridArea="main"/>
				<view tag="wide" gridColumn="1 / 3" height={20}/>
			</view>, ui.root);
			flush();
			ui.update();
			var r = (tag:String) -> {
				var n = ui.root.find(tag);
				[n.x, n.y, n.width, n.height].join(",");
			}
			equals(r("head"), "0,0,300,40");
			equals(r("side"), "0,40,100,60");
			equals(r("main"), "110,40,190,60");
			// (an implicit row after the template's: its own content's height)
			equals(r("wide"), "0,100,300,20");
		});
		test("what makes a grid links grid layout", () -> {
			var ui = new helder.ui.Ui(null, 100, 100);
			var d:Display = Grid, word = "grid";
			var ways:Array<{name:String, make:() -> Void}> = [
				{name: "a literal", make: () -> Style.of({display: Grid})},
				{name: "a literal's value read", make: () -> Style.of({display: d})},
				{name: "with()", make: () -> Style.none.with({display: Grid})},
				{name: "an object", make: () -> Style.ofProps({display: d})},
				{name: "with() an object", make: () -> Style.none.with(({display: d} : StyleProps))},
				{name: "a style object, TypeScript's", make: () -> NodeRenderer.styleValue({display: "grid"})},
				{name: "a node's attribute", make: () -> new Node().styleAttr("display", "grid")},
				{name: "markup's attribute", make: () -> Render.render(<view display="grid"/>, ui.root)},
				{name: "markup's attribute read", make: () -> Render.render(<view display={word}/>, ui.root)},
				{name: "markup's style object", make: () -> Render.render(<view style={{display: "grid"}}/>, ui.root)},
				{name: "a CSS module", make: () -> StyleModule.load("ui/fast/grid.module.css")}
			];
			var was = linked();
			try {
				for (w in ways) {
					link(null);
					w.make();
					equals(w.name + ": " + (linked() != null), w.name + ": true");
				}
			} catch (e:Dynamic) {
				link(was);
				throw e;
			}
			link(was);
		});
		test("a grid box with grid layout not linked: an error, not a block", () -> {
			var was = linked();
			link(null);
			var p = new Props();
			p.display = Grid;
			var ui = new helder.ui.Ui(null, 100, 100), n = new Node();
			n.style = Style.intern(p);
			ui.root.append(n);
			var said = try {
				ui.update();
				"";
			} catch (e:Dynamic) Std.string(e);
			link(was);
			equals(said, "display: grid, but grid layout is not linked (GridFlow.use)");
		});
	});
}

// (grid layout as linked, Grids.use; null: as none is)
private function linked():Null<Array<Dynamic>>
	return @:privateAccess (helder.ui.flow.Contexts.grids == null || helder.ui.Resolve.grids == null) ? null : [@:privateAccess helder.ui.flow.Contexts.grids, @:privateAccess helder.ui.Resolve.grids];

private function link(to:Null<Array<Dynamic>>) {
	@:privateAccess helder.ui.flow.Contexts.grids = to == null ? null : to[0];
	@:privateAccess helder.ui.Resolve.grids = to == null ? null : to[1];
}
