package helder.engine.ui;

enum abstract LineCap(String) {
	var Butt = "butt";
	var Round = "round";
	var Square = "square";

	@:noCompletion @:from static macro function ofString(e:haxe.macro.Expr.ExprOf<String>):haxe.macro.Expr
		return helder.app.os.Literal.of(e);
}
