package helder.engine.ui.flow;

import helder.engine.ui.box.BoxStyle;

// The formatting contexts a program lays out with, by inner display. Flex
// or a table it has not lays out as flow, noted as pending. Grid is
// installed by the code that makes a grid (GridFlow.use): a grid box with
// none is an error, not a block. A table's parts are its context's to lay
// out; its cells and captions are block containers (flow).
class Contexts {
	public final flow:FormattingContext;
	public var flex:Null<FormattingContext> = null;
	public var grid:Null<FormattingContext> = null;
	public var table:Null<FormattingContext> = null;
	public var frameset:Null<FormattingContext> = null;

	// (grid layout over a flow, set by GridFlow.use; tables', TableFlow.use; framesets', FramesetFlow.use)
	@:allow(helder.engine.ui.flow) static var grids:Null<BlockFlow->FormattingContext> = null;
	@:allow(helder.engine.ui.flow) static var tables:Null<BlockFlow->FormattingContext> = null;
	@:allow(helder.engine.ui.flow) static var framesets:Null<BlockFlow->FormattingContext> = null;

	public function new(flow:FormattingContext)
		this.flow = flow;

	public static function all():Contexts {
		var flow = new BlockFlow();
		var c = new Contexts(flow);
		c.table = new TableFlow(flow);
		c.flex = new FlexFlow(flow);
		c.grid = new GridFlow(flow);
		c.frameset = new FramesetFlow(flow);
		return c;
	}

	// Flow and flex, grid and tables where the program makes them (GridFlow.use, TableFlow.use)
	public static function used():Contexts {
		var flow = new BlockFlow();
		var c = new Contexts(flow);
		c.flex = new FlexFlow(flow);
		return c;
	}

	public function of(inner:Int, note:String->Void):FormattingContext {
		var c = switch inner {
			case BoxStyle.FLEX: flex;
			case BoxStyle.GRID: grid ?? (grid = gridOf());
			case BoxStyle.TABLE: table ?? (table = tables != null && Std.isOfType(flow, BlockFlow) ? tables(cast flow) : null);
			case _: return flow;
		}
		if (c != null) return c;
		note(inner == BoxStyle.FLEX ? "flex: not in the slice yet, laid out as flow" : "tables: not in the slice yet, laid out as flow");
		return flow;
	}

	public function framesetContext():Null<FormattingContext>
		return frameset ?? (frameset = framesets != null && Std.isOfType(flow, BlockFlow) ? framesets(cast flow) : null);

	function gridOf():FormattingContext {
		if (grids == null || !Std.isOfType(flow, BlockFlow)) throw "display: grid, but grid layout is not linked (GridFlow.use)";
		return grids(cast flow);
	}
}
