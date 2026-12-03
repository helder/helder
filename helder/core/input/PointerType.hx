package helder.core.input;

// What a pointer is (Pointer.type): the mouse (or a trackpad's cursor), a
// finger on a touch screen, a pen or stylus. Kept apart so that gestures can
// differ (hover only for the mouse and a pen, a finger's larger slop).
@:typescript
enum abstract PointerType(String) {
	var Mouse = "mouse";
	var Touch = "touch";
	var Pen = "pen";

	@:noCompletion @:from static macro function ofString(e:haxe.macro.Expr.ExprOf<String>):haxe.macro.Expr
		return helder.core.Literal.of(e);
}
