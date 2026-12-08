package helder.tools.compiler;

// The packages Haxe's null safety checks in our lanes' builds (helder's
// compiler under HELDER_NULL_SAFETY, Compiler.nullSafety, which tests/Run.hx
// sets) and in its CLI's (helder/tools/cli/run.mjs reads this list): Strict where each one passed it, Loose where Strict
// asked too much (README: Null safety)
class NullSafety {
	public static final packages:Map<String, String> = [
		"helder.app.asset" => "Strict",
		"helder.app.dev" => "Strict",
		"helder.core.compiler" => "Strict",
		"helder.core.jobs" => "Strict",
		"helder.js.Script" => "Strict",
		"helder.scene.physics" => "Strict",
		"helder.scene.sprite" => "Strict",
		"helder.tools.compiler" => "Strict",
		"helder.tools.dev" => "Strict"
	];
}
