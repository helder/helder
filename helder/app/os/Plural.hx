package helder.app.os;

import helder.app.os.locale.Cardinals;
import helder.app.os.locale.LocaleTag;

@:typescript
enum abstract PluralCategory(String) to String {
	var Zero = "zero";
	var One = "one";
	var Two = "two";
	var Few = "few";
	var Many = "many";
	var Other = "other";
}

@:typescript
class Plural {
	public static function category(locale:String, n:Float):PluralCategory
		return cast Cardinals.select(n, LocaleTag.normalize(locale) ?? "");
}
