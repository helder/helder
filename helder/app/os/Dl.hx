package helder.app.os;

#if macro
import haxe.macro.Context;
import haxe.macro.Expr;

// The build macro of a library loaded at run time (dlopen: the program
// starts without it; helder.app.os.audio.Alsa): each function declared without a
// body becomes a pointer slot (p_<name>), a C call through it
// (@:hxmc.indirect, in a safe region: such calls may block) and an inline
// wrapper of the declared name; load(path) opens the library and fills the
// slots (dlsym), returning null or what failed. win: Windows' (LoadLibraryW,
// GetProcAddress: helder.platform.windows.Library), a DLL the system may lack
// (Media Foundation: Windows' N editions, Server without the feature).
class Dl {
	public static function buildPlatform():Array<Field> {
		var t = Context.definedValue("hxmc.target");
		var os = Context.definedValue("helder.os");
		var win = t != null ? StringTools.startsWith(t, "windows-") : (os != null ? os == "windows" : Sys.systemName() == "Windows");
		return build(win);
	}

	public static function build(win = false):Array<Field> {
		var out:Array<Field> = [];
		var loads:Array<Expr> = [];
		var ptr = macro :hxmc.unsafe.Ptr;
		for (f in Context.getBuildFields())
			switch f.kind {
				case FFun(fn) if (fn.expr == null):
					var name = f.name, slot = "p_" + f.name, raw = "c_" + f.name;
					out.push({name: slot, access: [AStatic], kind: FVar(ptr, macro hxmc.unsafe.Ptr.nil()), pos: f.pos});
					out.push({
						name: raw,
						access: [AStatic, AExtern],
						meta: [{name: ":hxmc.indirect", pos: f.pos}],
						kind: FFun({args: [{name: "fn", type: ptr}].concat(fn.args), ret: fn.ret, expr: null}),
						pos: f.pos
					});
					var args = [macro $i{slot}].concat([for (a in fn.args) macro $i{a.name}]);
					out.push({
						name: name,
						access: [APublic, AStatic, AInline],
						kind: FFun({args: fn.args, ret: fn.ret, expr: macro return $i{raw}($a{args})}),
						pos: f.pos
					});
					var find = win ? macro helder.platform.windows.Library.GetProcAddress(lib, hxmc.unsafe.Mem.cstr($v{name})) : macro hxmc.unsafe.Posix.dlsym(lib,
						hxmc.unsafe.Mem.cstr($v{name}));
					loads.push(macro {
						$i{slot} = $find;
						if ($i{slot}.isNull()) return path + " has no " + $v{name};
					});
				case _:
					out.push(f);
			}
		loads.unshift(macro if (lib.isNull()) return "cannot load " + path);
		loads.unshift(win ? macro var lib = hxmc.unsafe.Arena.scopedValue(a -> helder.platform.windows.Library.LoadLibraryW(a.wstring(path))) : macro var lib = hxmc.unsafe.Arena.scopedValue(a -> hxmc.unsafe.Posix.dlopen(a.cstring(path),
			2))); // (RTLD_NOW)
		loads.push(macro return null);
		// (a static Linux executable, musl's, has no dlopen: none loads there, a
		// constant condition, so dlopen is not linked; its callers' fallbacks)
		var body = win ? macro $b{loads} : macro if (hxmc.Platform.os() == hxmc.Platform.LINUX && hxmc.Platform.target() < 2)
			return "cannot load " + path + " (a static executable: -D hxmc.libc=glibc loads shared libraries)" else $b{loads};
		out.push({
			name: "load",
			access: [APublic, AStatic],
			kind: FFun({args: [{name: "path", type: macro :String}], ret: macro :Null<String>, expr: body}),
			pos: Context.currentPos()
		});
		return out;
	}
}
#end
