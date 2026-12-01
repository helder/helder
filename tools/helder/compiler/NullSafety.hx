package helder.compiler;

// The packages Haxe's null safety checks in our lanes' builds (helder's
// compiler under HELDER_NULL_SAFETY, Compiler.nullSafety, which tests/Run.hx
// sets) and in its CLI's (tools/helder/cli/run.mjs reads this list): Strict where each one passed it, Loose where Strict
// asked too much (README: Null safety)
class NullSafety {
	public static final packages:Map<String, String> = [
		"helder.asset" => "Strict",
		"helder.compiler" => "Strict",
		"helder.dev" => "Strict",
		"helder.jobs" => "Strict",
		"helder.native" => "Strict",
		"helder.physics" => "Strict",
		"helder.sprite" => "Strict",
		"helder.web" => "Strict"
	];
}
