package helder.engine.css;

// The CSS-wide keywords (Cascade 5 §7), and default, which no name may be
class CssKeyword {
	public static function wide(lower:String):Bool
		return switch lower {
			case "initial" | "inherit" | "unset" | "revert" | "revert-layer" | "revert-rule": true;
			case _: false;
		}

	public static inline function reserved(lower:String):Bool
		return lower == "default" || wide(lower);
}
