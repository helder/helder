package helder.js.dom;

using StringTools;

enum GTokKind {
	TIdent;
	TInt;
	TUint;
	TFloat;
	TSym;
	TEof;
}

@:structInit
class GTok {
	public final kind:GTokKind;
	public final text:String;
}

@:structInit
private class MacroDef {
	public final params:Null<Array<String>>; // null: no parentheses
	public final body:String;
}

@:structInit
private class CondFrame {
	public final parentActive:Bool;
	public var active:Bool;
	public var anyTaken:Bool;
	public var closed:Bool = false;
}

// GLSL ES's preprocessor and its tokens. Lines stay where they are.
class GlslPre {
	public final es3:Bool;
	// the extensions the source turned on
	public final enabled = new Map<String, Bool>();
	public var text(default, null) = "";

	public var invariantAll(default, null) = false;

	final offered:Array<String>;
	final macros = new Map<String, MacroDef>();

	public function new(source:String, offered:Array<String>) {
		es3 = isEs3(source);
		this.offered = offered;
		define("__VERSION__", es3 ? "300" : "100");
		define("__FILE__", "0");
		define("GL_ES", "1");
		define("GL_FRAGMENT_PRECISION_HIGH", "1");
		for (e in offered) define(e, "1");
		text = run(strip(source).split("\n"));
	}

	public static function isEs3(source:String):Bool
		return ~/^\s*#\s*version\s+300\s+es/.match(source);

	inline function define(name:String, body:String)
		macros.set(name, {params: null, body: body});

	function run(lines:Array<String>):String {
		var stack:Array<CondFrame> = [], out = new StringBuf(), li = 0, first = true, code = false;
		inline function active():Bool
			return stack.length == 0 || stack[stack.length - 1].active;
		function top(dir:String):CondFrame {
			if (stack.length == 0) throw '#$dir without #if';
			var t = stack[stack.length - 1];
			if (t.closed && dir != "endif") throw '#$dir after #else';
			return t;
		}
		function open(test:() -> Bool) {
			var par = active(), cond = par && test();
			stack.push({parentActive: par, active: cond, anyTaken: cond});
		}
		while (li < lines.length) {
			var line = lines[li++], trimmed = line.trim();
			define("__LINE__", "" + li);
			if (trimmed.startsWith("#")) {
				var rest = trimmed.substr(1).ltrim(), sp = 0;
				while (sp < rest.length && isIdentPart(rest.fastCodeAt(sp))) sp++;
				var dir = rest.substr(0, sp), arg = rest.substr(sp).trim(), was = first;
				first = false;
				switch dir {
					case "ifdef" | "ifndef":
						open(() -> {
							var name = firstIdent(arg);
							if (name == "") throw '#$dir needs a name';
							return macros.exists(name) == (dir == "ifdef");
						});
					case "if":
						open(() -> evalPpExpr(arg));
					case "elif":
						var t = top(dir);
						t.active = t.parentActive && !t.anyTaken && evalPpExpr(arg);
						if (t.active) t.anyTaken = true;
					case "else":
						var t = top(dir);
						t.active = t.parentActive && !t.anyTaken;
						t.closed = true;
					case "endif":
						top(dir);
						stack.pop();
					case _ if (!active()):
					case "define":
						parseDefine(arg);
					case "undef":
						var name = firstIdent(arg);
						if (name == "" || own(name)) throw '#undef takes no "$arg"';
						macros.remove(name);
					case "version":
						if (!was || arg != "100" && !(es3 && ~/^300\s+es$/.match(arg))) throw '#version $arg is not supported here';
					case "extension":
						if (es3 && code) throw "#extension comes before the code";
						extension(arg);
					case "error":
						throw '#error $arg';
					case "line":
						var v = expandMacros(arg, []).trim();
						if (!~/^[0-9(][0-9()+\-*\/ ]*$/.match(v)) throw '#line takes no "$arg"';
					case "pragma":
						if (~/^STDGL\s+invariant\s*\(\s*all\s*\)$/.match(arg)) invariantAll = true;
					case "" if (rest == ""):
					case _:
						throw 'no directive "#$rest"';
				}
				out.add("\n");
				continue;
			}
			if (trimmed != "") first = false;
			if (!active()) {
				out.add("\n");
				continue;
			}
			// (not what WebGlContext declares)
			if (trimmed != "" && trimmed.indexOf("helder_") < 0) code = true;
			// (a call's arguments may go on over the next lines)
			var open = parens(line), joined = 0;
			while (open > 0 && li < lines.length && !lines[li].ltrim().startsWith("#")) {
				open += parens(lines[li]);
				line += " " + lines[li++];
				joined++;
			}
			out.add(expandMacros(line, []));
			for (_ in 0...joined + 1) out.add("\n");
		}
		if (stack.length > 0) throw "#if without #endif";
		return out.toString();
	}

	function extension(arg:String) {
		var form = ~/^(\w+)\s*:\s*(\w+)$/;
		if (!form.match(arg)) throw '#extension takes no "$arg"';
		var name = form.matched(1), how = form.matched(2), on = how == "enable" || how == "require";
		if (!on && how != "warn" && how != "disable") throw '#extension does not "$how"';
		if (name == "all") {
			if (on) throw '"all" can not be $how' + "d";
			if (how == "disable") enabled.clear();
			return;
		}
		if (!offered.contains(name)) {
			if (how == "require") throw 'the extension $name is not supported';
			return;
		}
		if (how == "disable") enabled.remove(name) else enabled.set(name, true);
	}

	static function parens(s:String):Int {
		var n = 0;
		for (i in 0...s.length) {
			var c = s.fastCodeAt(i);
			if (c == "(".code) n++ else if (c == ")".code) n--;
		}
		return n;
	}

	// the comments left out, the continued lines joined (the lines they took kept)
	static function strip(src:String):String {
		src = src.replace("\r\n", "\n").replace("\r", "\n");
		var sb = new StringBuf(), i = 0, n = src.length, owed = 0;
		while (i < n) {
			var c = src.fastCodeAt(i), next = i + 1 < n ? src.fastCodeAt(i + 1) : 0;
			if (c == "\\".code && next == "\n".code) {
				i += 2;
				owed++;
			} else if (c == "/".code && next == "/".code) {
				while (i < n && src.fastCodeAt(i) != "\n".code) {
					if (src.fastCodeAt(i) == "\\".code && i + 1 < n && src.fastCodeAt(i + 1) == "\n".code) {
						owed++;
						i++;
					}
					i++;
				}
			} else if (c == "/".code && next == "*".code) {
				var end = src.indexOf("*/", i + 2);
				if (end < 0) throw "a comment has no end";
				for (k in i...end) if (src.fastCodeAt(k) == "\n".code) owed++;
				sb.addChar(" ".code);
				i = end + 2;
			} else {
				sb.addChar(c);
				if (c == "\n".code) {
					for (_ in 0...owed) sb.addChar(c);
					owed = 0;
				}
				i++;
			}
		}
		return sb.toString();
	}

	static function firstIdent(s:String):String {
		var i = 0;
		if (s.length > 0 && !isIdentStart(s.fastCodeAt(0))) return "";
		while (i < s.length && isIdentPart(s.fastCodeAt(i))) i++;
		return s.substr(0, i);
	}

	static function own(name:String):Bool
		return name.startsWith("GL_") || name == "defined" || name == "__LINE__" || name == "__FILE__" || name == "__VERSION__";

	function parseDefine(arg:String) {
		var name = firstIdent(arg), i = name.length;
		if (name == "" || own(name)) throw '#define takes no "$arg"';
		if (name.length > limit()) throw "a name is too long";
		var params:Null<Array<String>> = null;
		if (i < arg.length && arg.fastCodeAt(i) == "(".code) {
			var end = arg.indexOf(")", i);
			if (end < 0) throw '#define $name( has no end';
			var list = arg.substring(i + 1, end).trim();
			params = list == "" ? [] : [for (p in list.split(",")) p.trim()];
			for (k => p in params) if (p == "" || firstIdent(p) != p || params.indexOf(p) != k) throw '#define $name has no parameter "$p"';
			i = end + 1;
		} else if (i < arg.length && !arg.isSpace(i) && isIdentPart(arg.fastCodeAt(i)))
			throw '#define takes no "$arg"';
		var def:MacroDef = {params: params, body: arg.substr(i).trim()}, old = macros.get(name);
		var long = 0;
		for (k in 0...def.body.length) {
			var c = def.body.fastCodeAt(k);
			if (!allowed(c)) throw 'the character "${def.body.charAt(k)}" is not GLSL\'s';
			long = isIdentPart(c) ? long + 1 : 0;
			if (long > limit()) throw "a name is too long";
		}
		if (old != null && (old.body != def.body || Std.string(old.params) != Std.string(def.params))) throw '"$name" is defined twice';
		macros.set(name, def);
	}

	inline function limit():Int
		return es3 ? 1024 : 256;

	// (hidden: the macros being written out, which do not start again)
	function expandMacros(line:String, hidden:Array<String>):String {
		var sb = new StringBuf(), i = 0;
		while (i < line.length) {
			var c = line.fastCodeAt(i);
			// (a number and its suffix are one token)
			if (c >= 48 && c <= 57) {
				var s = i++;
				while (i < line.length && isIdentPart(line.fastCodeAt(i))) i++;
				sb.add(line.substring(s, i));
				continue;
			}
			if (!isIdentStart(c)) {
				sb.addChar(c);
				i++;
				continue;
			}
			var start = i++;
			while (i < line.length && isIdentPart(line.fastCodeAt(i))) i++;
			var name = line.substring(start, i), def = hidden.contains(name) ? null : macros.get(name);
			if (def == null) {
				sb.add(name);
				continue;
			}
			if (def.params == null) {
				var text = expandMacros(def.body, hidden.concat([name])), last = ~/([A-Za-z_]\w*)\s*$/;
				// (a name of one with parentheses, its arguments after it)
				if (last.match(text) && line.substr(i).ltrim().startsWith("(") && macros.get(last.matched(1))?.params != null && !hidden.contains(last.matched(1))) {
					sb.add(last.matchedLeft());
					line = last.matched(1) + line.substr(i);
					i = 0;
				} else
					sb.add(apart(text));
				continue;
			}
			var j = i;
			while (j < line.length && line.isSpace(j)) j++;
			if (j >= line.length || line.fastCodeAt(j) != "(".code) {
				sb.add(name);
				continue;
			}
			var args:Array<String> = [], from = ++j, deep = 0;
			while (true) {
				if (j >= line.length) {
					if (hidden.length == 0) throw '$name( has no end';
					break;
				}
				var ch = line.fastCodeAt(j);
				if (ch == "(".code) deep++;
				else if ((ch == ")".code || ch == ",".code) && deep == 0) {
					args.push(line.substring(from, j).trim());
					from = j + 1;
					if (ch == ")".code) break;
				} else if (ch == ")".code) deep--;
				j++;
			}
			if (j >= line.length) {
				sb.add(name);
				continue;
			}
			if (def.params.length == 0 && args.length == 1 && args[0] == "") args = [];
			if (args.length != def.params.length) throw '"$name" takes ${def.params.length} arguments';
			args = [for (a in args) expandMacros(a, hidden)];
			sb.add(apart(expandMacros(substitute(def.body, def.params, args), hidden.concat([name]))));
			i = j + 1;
		}
		return sb.toString();
	}

	// (its ends make no symbol with what is beside it)
	static function apart(text:String):String
		return " " + text + " ";

	static function substitute(body:String, params:Array<String>, args:Array<String>):String {
		var sb = new StringBuf(), i = 0;
		while (i < body.length) {
			var c = body.fastCodeAt(i);
			if (!isIdentPart(c)) {
				sb.addChar(c);
				i++;
				continue;
			}
			var s = i++;
			while (i < body.length && isIdentPart(body.fastCodeAt(i))) i++;
			var id = body.substring(s, i), k = params.indexOf(id);
			sb.add(k < 0 ? id : args[k]);
		}
		return sb.toString();
	}

	function evalPpExpr(expr:String):Bool {
		// defined(X) and defined X, before the macros
		var asked = ~/\bdefined\s*(\(\s*([A-Za-z_]\w*)\s*\)|([A-Za-z_]\w*))/g;
		expr = asked.map(expr, r -> macros.exists(r.matched(2) ?? r.matched(3)) ? " 1 " : " 0 ");
		return new PpExpr(lex(expandMacros(expr, []), es3)).eval() != 0;
	}

	// ---- tokens

	static final SYMBOLS = [
		for (s in "<<= >>= == != <= >= && || ^^ += -= *= /= %= ++ -- << >> &= |= ^=".split(" ")) s => true
	];

	static function allowed(c:Int):Bool
		return isIdentPart(c) || c == 32 || c >= 9 && c <= 13 || c < 127 && c > 32 && c != "$".code && c != "@".code && c != "`".code && c != "\"".code && c != "'".code && c != "\\".code;

	public static function lex(src:String, es3:Bool):Array<GTok> {
		var out:Array<GTok> = [], i = 0, n = src.length;
		inline function at(k:Int):Int
			return k < n ? src.fastCodeAt(k) : 0;
		inline function digit(k:Int):Bool
			return at(k) >= 48 && at(k) <= 57;
		while (i < n) {
			var c = at(i);
			if (c == 32 || c >= 9 && c <= 13) {
				i++;
				continue;
			}
			var s = i;
			if (isIdentStart(c)) {
				while (isIdentPart(at(i))) i++;
				if (i - s > (es3 ? 1024 : 256)) throw "a name is too long";
				out.push({kind: TIdent, text: src.substring(s, i)});
				continue;
			}
			if (digit(i) || c == ".".code && digit(i + 1)) {
				var float = false;
				if (c == "0".code && (at(i + 1) | 32) == "x".code) {
					i += 2;
					while (isHex(at(i))) i++;
					if (i == s + 2) throw "a number has no digits";
				} else {
					while (digit(i)) i++;
					if (at(i) == ".".code) {
						float = true;
						i++;
						while (digit(i)) i++;
					}
					if ((at(i) | 32) == "e".code) {
						float = true;
						i++;
						if (at(i) == "+".code || at(i) == "-".code) i++;
						if (!digit(i)) throw "a number has no exponent";
						while (digit(i)) i++;
					}
					if (!float && c == "0".code) for (k in s...i) if (at(k) > "7".code) throw "an octal number has a digit above 7";
				}
				var end = i, uint = false;
				if (es3 && float && (at(i) | 32) == "f".code) i++;
				else if (es3 && !float && (at(i) | 32) == "u".code) {
					uint = true;
					i++;
				}
				if (isIdentPart(at(i))) throw 'a number goes on as "${src.charAt(i)}"';
				out.push({kind: float ? TFloat : uint ? TUint : TInt, text: src.substring(s, end)});
				continue;
			}
			if (!allowed(c) || c == "#".code) throw 'the character "${src.charAt(i)}" is not GLSL\'s';
			var size = SYMBOLS.exists(src.substr(i, 3)) ? 3 : SYMBOLS.exists(src.substr(i, 2)) ? 2 : 1;
			out.push({kind: TSym, text: src.substr(i, size)});
			i += size;
		}
		out.push({kind: TEof, text: ""});
		return out;
	}

	static inline function isIdentStart(c:Int):Bool
		return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;

	static inline function isIdentPart(c:Int):Bool
		return isIdentStart(c) || (c >= 48 && c <= 57);

	static inline function isHex(c:Int):Bool
		return (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);
}

private class PpExpr {
	static final LEVELS = ["||", "&&", "|", "^", "&", "== !=", "< > <= >=", "<< >>", "+ -", "* / %"].map(l -> l.split(" "));

	final toks:Array<GTok>;
	var idx = 0;
	// (what && and || pass over may be undefined)
	var skipped = 0;

	public function new(toks:Array<GTok>)
		this.toks = toks;

	inline function cur():String
		return toks[idx].text;

	public function eval():Int {
		var v = level(0);
		if (toks[idx].kind != TEof) throw '#if stops at "${cur()}"';
		return v;
	}

	function level(k:Int):Int {
		if (k == LEVELS.length) return unary();
		var v = level(k + 1);
		while (toks[idx].kind == TSym && LEVELS[k].contains(cur())) {
			var op = toks[idx++].text, skip = op == "||" && v != 0 || op == "&&" && v == 0;
			if (skip) skipped++;
			var r = level(k + 1);
			if (skip) skipped--;
			if ((op == "/" || op == "%") && r == 0) {
				if (skipped == 0) throw "#if divides by 0";
				r = 1;
			}
			v = switch op {
				case "||": v != 0 || r != 0 ? 1 : 0;
				case "&&": v != 0 && r != 0 ? 1 : 0;
				case "|": v | r;
				case "^": v ^ r;
				case "&": v & r;
				case "==": v == r ? 1 : 0;
				case "!=": v != r ? 1 : 0;
				case "<": v < r ? 1 : 0;
				case ">": v > r ? 1 : 0;
				case "<=": v <= r ? 1 : 0;
				case ">=": v >= r ? 1 : 0;
				case "<<": v << r;
				case ">>": v >> r;
				case "+": v + r;
				case "-": v - r;
				case "*": v * r;
				case "/": Std.int(v / r);
				case _: v % r;
			}
		}
		return v;
	}

	function unary():Int {
		var t = toks[idx];
		if (t.kind != TEof) idx++;
		return switch t.kind {
			case TInt | TUint: Std.parseInt(t.text) ?? 0;
			case TIdent if (skipped > 0): 0;
			case TSym if (t.text == "!"): unary() == 0 ? 1 : 0;
			case TSym if (t.text == "-"): -unary();
			case TSym if (t.text == "+"): unary();
			case TSym if (t.text == "~"): ~unary();
			case TSym if (t.text == "("):
				var v = level(0);
				if (cur() != ")") throw "#if misses a )";
				idx++;
				v;
			case _: throw t.kind == TIdent ? '#if: "${t.text}" is not defined' : "#if needs a value";
		}
	}
}
