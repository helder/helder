package helder.engine.ui;

enum abstract LineJoin(String) {
	var Miter = "miter";
	var Round = "round";
	var Bevel = "bevel";

	@:noCompletion @:from static macro function ofString(e:haxe.macro.Expr.ExprOf<String>):haxe.macro.Expr
		return helder.app.os.Literal.of(e);
}
