package helder.web.host;

#if macro
import haxe.macro.Context;
#else
import helder.js.Builtins;
import helder.js.Lib;
import helder.js.Values;
import helder.js.eval.Eval;
#end

// window.js run in a booted realm (Realm.boot's ready): what a browser's
// window has that helder.js has none of yet. A program that shows any page
// opens its windows with `open`.
class WindowScript {
	macro static function source():haxe.macro.Expr.ExprOf<String> {
		var file = Context.resolvePath("helder/web/host/window.js");
		Context.registerModuleDependency("helder.web.host.WindowScript", file);
		return macro $v{sys.io.File.getContent(file)};
	}

	#if !macro
	public static function install(open:String->Void) {
		var host = new JsObject(Builtins.ObjectProto);
		host.setOwn("open", Builtins.nativeFunction("open", 1, (_, a, _) -> {
			open(helder.js.Seed.text(Lib.arg(a, 0)));
			return Lib.undef();
		}));
		host.setOwn("cores", (helder.core.jobs.Pool.Cores.count() : Float));
		host.setOwn("platform", switch hxmc.Platform.os() {
			case 2: "Win32";
			case 1: "MacIntel";
			case _: "Linux x86_64";
		});
		Lib.call(Eval.script(source(), "helder:window"), Lib.undef(), [host]);
	}
	#end
}
