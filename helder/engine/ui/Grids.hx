package helder.engine.ui;

// Grid in helder.engine.ui: a style's grid terms and grid layout, linked where
// a program makes a grid (a style's display Grid or a grid field: Style.of
// and with's literals, a style built when the program runs, markup's
// attributes, a CSS module or theme), each calling use.
class Grids {
	public static function use()
		helder.engine.ui.flow.GridFlow.use();
}
