// Whether a file with no .mjs/.cjs extension is a module: a line that starts
// with a static import or an export (not import() or import.meta).
class Sniff {
	static final re = ~/^[ \t]*(import[ \t]*([\w${*'"]|$)|export[ \t]+|export[ \t]*\{)/m;

	public static function isModule(src:String):Bool {
		return re.match(src);
	}
}
