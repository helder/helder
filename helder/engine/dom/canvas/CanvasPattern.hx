package helder.engine.dom.canvas;

// The browser's CanvasPattern: an image repeated (createPattern), placed by setTransform
@:typescript
class CanvasPattern {
	// (its script object, once made: a script sees one object for it)
	@:noCompletion public var script:Dynamic = null;
	@:noCompletion public final pattern:helder.engine.canvas.Pattern;

	@:noCompletion public function new(pattern:helder.engine.canvas.Pattern) {
		this.pattern = pattern;
	}

	public function setTransform(?transform:DOMMatrix) {
		if (transform == null) pattern.matrix.identity() else transform.into(pattern.matrix);
	}
}
