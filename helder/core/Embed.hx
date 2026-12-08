package helder.core;

#if macro
import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.Expr;
import sys.FileSystem;
import sys.io.File;
#end

// A file's bytes built into the code itself: no bundle, nothing to load
// (PackedModel.read(Embed.bytes("level.hxm3d"), device)). For small files,
// read when compiling and not reloaded; the path under a class path, else
// under the project (-D helder.root). Only haxe.crypto.Base64.decode is
// generated, so a program that embeds a font links nothing of
// helder.app.asset (tests/web/links.mjs).
@:hxmc.memo
class Embed {
	public static macro function bytes(path:ExprOf<String>):Expr {
		final p = switch path.expr {
			case EConst(CString(s, _)): s;
			case _: Context.error("Embed.bytes: a path literal", path.pos);
		}
		return of(find(p));
	}

	// A table of constants as one string: each element of a literal is
	// several instructions of its class's initializer, ~25 bytes to one or two
	public static macro function ints(values:ExprOf<Array<Int>>):ExprOf<Array<Int>> {
		final s = new StringBuf();
		switch values.expr {
			case EArrayDecl(items):
				for (e in items) switch e.expr {
					case EConst(CInt(v, _)) if (Std.parseInt(v) < 0xD800): s.addChar(Std.parseInt(v));
					case _: Context.error("Embed.ints: a constant from 0 to 0xD7FF", e.pos);
				}
			case _: Context.error("Embed.ints: an array literal", values.pos);
		}
		return macro {
			final s = $v{s.toString()};
			[for (i in 0...s.length) StringTools.fastCodeAt(s, i)];
		}
	}

	// A list of strings as one, as ints is of numbers
	public static macro function words(values:ExprOf<Array<String>>):ExprOf<Array<String>>
		return switch values.expr {
			case EArrayDecl(items): macro $v{[for (e in items) text(e)].join("\n")}.split("\n");
			case _: Context.error("Embed.words: an array literal", values.pos);
		}

	// A map of strings to strings as one
	public static macro function map(values:ExprOf<Map<String, String>>):ExprOf<Map<String, String>>
		return switch values.expr {
			case EArrayDecl(items):
				final s = [for (e in items) switch e.expr {
					case EBinop(OpArrow, k, v): text(k) + "\n" + text(v);
					case _: Context.error("Embed.map: a key => its value", e.pos);
				}].join("\n");
				macro {
					final s = $v{s}.split("\n");
					[for (i in 0...s.length >> 1) s[2 * i] => s[2 * i + 1]];
				}
			case _: Context.error("Embed.map: a map literal", values.pos);
		}

	#if macro
	static function text(e:Expr):String
		return switch e.expr {
			case EConst(CString(s, _)) if (s.indexOf("\n") < 0): s;
			case _: Context.error("Embed: a string literal of one line", e.pos);
		}

	// the expression of file's bytes (a file embedded twice read once; by
	// its time and size too, where a compilation server keeps the macros'
	// statics)
	public static function of(file:String):Expr {
		Context.registerModuleDependency(Context.getLocalModule(), file);
		final st = FileSystem.stat(file), k = file + "\x00" + st.mtime.getTime() + "\x00" + st.size;
		var s = embedded.get(k);
		if (s == null) embedded.set(k, s = base64(File.getBytes(file)));
		return macro haxe.crypto.Base64.decode($v{s});
	}

	static final embedded = new Map<String, String>();

	static function find(path:String):String {
		final cwd = Sys.getCwd();
		final root = Context.definedValue("helder.root");
		final roots = [for (cp in Context.getClassPath()) Path.isAbsolute(cp) ? cp : Path.join([cwd, cp])];
		roots.push(root != null && root != "" ? root : cwd);
		for (r in roots) {
			final f = Path.join([r, path]);
			if (FileSystem.exists(f) && !FileSystem.isDirectory(f))
				// (relative to the working directory where it is under it: a module
				// cache keeps a module whose dependency is named so, not by its full path)
				return StringTools.startsWith(f, cwd) ? f.substr(cwd.length) : f;
		}
		return Context.error('Embed.bytes("$path"): no such file under the class paths or the project', Context.currentPos());
	}

	// haxe.crypto.Base64.encode's string (padded), three bytes at a time,
	// each half's two characters from a table: BaseCode's bit by bit takes
	// ~0.6 ms a KB in the macros' interpreter
	static function base64(b:haxe.io.Bytes):String {
		var chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
		if (pairs == null) {
			pairs = new haxe.ds.Vector(4096);
			for (k in 0...4096)
				pairs[k] = chars.charCodeAt(k >> 6) | chars.charCodeAt(k & 63) << 8;
		}
		var p = pairs, n = b.length, out = haxe.io.Bytes.alloc(Std.int((n + 2) / 3) * 4), i = 0, o = 0;
		while (i + 2 < n) {
			var v = (b.get(i) << 16) | (b.get(i + 1) << 8) | b.get(i + 2);
			out.setInt32(o, p[v >> 12] | p[v & 4095] << 16);
			i += 3;
			o += 4;
		}
		if (i < n) {
			var v = b.get(i) << 16 | (i + 1 < n ? b.get(i + 1) << 8 : 0);
			out.set(o, chars.charCodeAt(v >> 18));
			out.set(o + 1, chars.charCodeAt((v >> 12) & 63));
			out.set(o + 2, i + 1 < n ? chars.charCodeAt((v >> 6) & 63) : "=".code);
			out.set(o + 3, "=".code);
		}
		return out.toString();
	}

	static var pairs:Null<haxe.ds.Vector<Int>> = null;
	#end
}
