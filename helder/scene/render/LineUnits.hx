package helder.scene.render;

// a line's width: in pixels on the screen, or in the world's units
@:typescript
enum abstract LineUnits(String) {
	var Pixels = "pixels";
	var World = "world";

	@:noCompletion @:from static macro function ofString(e:haxe.macro.Expr.ExprOf<String>):haxe.macro.Expr
		return helder.app.os.Literal.of(e);
}
