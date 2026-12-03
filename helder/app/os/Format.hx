package helder.app.os;

import helder.web.Navigator;
import helder.core.Now;

import helder.web.intl.*;

#if (target.name == "hxmc")
import hxmc.Platform;
#end

@:typescript
enum abstract Style(String) to String {
	var Short = "short";
	var Medium = "medium";
	var Long = "long";
	var Full = "full";
}

@:typescript
typedef NumberOptions = {
	var ?decimals:Int;
	var ?percent:Bool;
	var ?currency:String;
	var ?locale:String;
}

@:typescript
typedef DateOptions = {
	var ?date:Style;
	var ?time:Style;
	var ?locale:String;
}

@:typescript
class Format {
	public static function number(x:Float, ?options:NumberOptions):String {
		var tag = LocaleTag.normalize(options?.locale) ?? Navigator.language.peek();
		var given = options?.decimals, decimals = given == null ? -1 : given < 0 ? 0 : given > 20 ? 20 : given;
		var currency = options?.currency?.toUpperCase(), percent = currency == null && options?.percent == true;
		var result:Null<String> = null;
		#if (target.name == "hxmc")
		if (Platform.os() == Platform.WASI) {
			#if (!helder.os || helder.os == "web") result = helder.platform.web.Locale.number(x, tag, decimals, percent, currency); #end
		} else if (Platform.os() == Platform.WINDOWS) {
			#if (!helder.os || helder.os == "windows") result = helder.platform.windows.Locale.number(x, tag, decimals, percent, currency); #end
		} else if (Platform.os() == Platform.MACOS) {
			#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
			result = helder.platform.apple.Locale.number(x, tag, decimals, percent, currency);
			#end
		} else if (Platform.target() >= 9) {
			#if (!helder.os || helder.os == "android") result = helder.platform.android.AndroidLocale.number(x, tag, decimals, percent, currency); #end
		}
		#elseif js
		var opts:Dynamic = currency != null ? {style: "currency", currency: currency} : percent ? {style: "percent"} : {};
		if (decimals >= 0) opts.minimumFractionDigits = opts.maximumFractionDigits = decimals;
		result = try js.Syntax.code("new Intl.NumberFormat({0}, {1}).format({2})", tag, opts, x) catch (_:Dynamic) null;
		#end
		return result ?? LocaleFallback.number(x, decimals, percent, currency);
	}

	public static function date(@:typescript.type("Date") d:Date, ?options:DateOptions):String {
		var milliseconds = d.getTime();
		if (!Math.isFinite(milliseconds) || Math.abs(milliseconds) > 8640000000000000.0) return "";
		// (a screen's zone (a scenario's): the instant whose system local time is its local time)
		if (Now.zone != null) milliseconds += Now.offset(milliseconds) - Now.system(milliseconds);
		var tag = LocaleTag.normalize(options?.locale) ?? Navigator.language.peek();
		var date = options?.date ?? (options?.time == null ? Medium : null), time = options?.time;
		var result:Null<String> = null;
		#if (target.name == "hxmc")
		var ds = style(date), ts = style(time);
		if (Platform.os() == Platform.WASI) {
			#if (!helder.os || helder.os == "web") result = helder.platform.web.Locale.date(milliseconds, tag, ds, ts); #end
		} else if (Platform.os() == Platform.WINDOWS) {
			#if (!helder.os || helder.os == "windows") result = helder.platform.windows.Locale.date(milliseconds, tag, ds, ts); #end
		} else if (Platform.os() == Platform.MACOS) {
			#if (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
			result = helder.platform.apple.Locale.date(milliseconds, tag, ds, ts);
			#end
		} else if (Platform.target() >= 9) {
			#if (!helder.os || helder.os == "android") result = helder.platform.android.AndroidLocale.date(milliseconds, tag, ds, ts); #end
		}
		#elseif js
		var opts:Dynamic = {};
		if (date != null) opts.dateStyle = date;
		if (time != null) opts.timeStyle = time;
		result = try js.Syntax.code("new Intl.DateTimeFormat({0}, {1}).format({2})", tag, opts, milliseconds) catch (_:Dynamic) null;
		#end
		return result ?? LocaleFallback.date(d, style(date), style(time));
	}

	static function style(value:Null<Style>):Int
		return switch value {
			case Short: 1;
			case Medium: 2;
			case Long: 3;
			case Full: 4;
			case _: 0;
		};
}
