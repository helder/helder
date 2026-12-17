/*
 * JavaScript source to bytecode in one pass, after QuickJS's parser
 * (quickjs.c: js_parse_postfix_expr, js_parse_unary, js_parse_assign_expr2,
 * js_parse_statement_or_decl, js_parse_function_decl2, js_parse_program and
 * what they call): the same order, the same early errors, the same code.
 * What differs: operands are whole words, a name is a constant, a variable
 * is assigned by its name (no reference object: strict code only, no `with`).
 *
 * QuickJS Javascript Engine
 *
 * Copyright (c) 2017-2025 Fabrice Bellard
 * Copyright (c) 2017-2025 Charlie Gordon
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */
package helder.js.eval;

import helder.js.eval.Def;
import helder.js.eval.Emitter;
import helder.js.eval.Lexer;

class Parser extends Emitter {
	static inline var PF_IN_ACCEPTED = 1;
	static inline var PF_POSTFIX_CALL = 2;
	static inline var PF_POW_ALLOWED = 8;
	static inline var PF_POW_FORBIDDEN = 16;

	static inline var DECL_MASK_FUNC = 1;
	static inline var DECL_MASK_FUNC_WITH_LABEL = 2;
	static inline var DECL_MASK_OTHER = 4;
	static inline var DECL_MASK_ALL = 7;

	static inline var SKIP_HAS_SEMI = 1;
	static inline var SKIP_HAS_ELLIPSIS = 2;
	static inline var SKIP_HAS_ASSIGNMENT = 4;

	static inline var PROP_IDENT = 0;
	static inline var PROP_VAR = 1;
	static inline var PROP_GET = 2;
	static inline var PROP_SET = 3;
	static inline var PROP_STAR = 4;
	static inline var PROP_ASYNC = 5;
	static inline var PROP_ASYNC_STAR = 6;
	static inline var PROP_PRIVATE = 16;

	static inline var CALL_NORMAL = 0;
	static inline var CALL_NEW = 1;
	static inline var CALL_SUPER_CTOR = 2;
	static inline var CALL_TEMPLATE = 3;

	// (TOK_OF: `of` where the parser asks for it; TOK_AWAIT: `await` for ambiguous `/` bailout)
	static inline var TOK_OF = -2;
	static inline var TOK_AWAIT = -3;
	static inline var TOK_LF = 10;

	public static inline var SCRIPT = 0;
	public static inline var EVAL = 1;
	public static inline var STRICT_EVAL = 2;
	public static inline var MODULE = 3;

	// (from this many characters on, a script's inner function bodies are
	// skipped until called, their early errors thrown then: a smaller source
	// is parsed whole, its errors all found before it runs)
	public static var lazyFrom = 16384;

	var allowLazy = false;
	var lazyInModule = false;
	var classDepth = 0;
	var skipSeen:Map<String, Int> = null;
	var skipGen = 0;

	override function htmlComments():Bool return fd == null || !inModule();

	override function inModule():Bool return lazyInModule || super.inModule();

	// global code (a script, an indirect eval) or a direct eval's (`scope`:
	// its caller's variables there): its last statement's value is its result
	public static function program(src:String, kind:Int, ?scope:EvalScope):FunctionDef {
		var p = new Parser(src);
		return p.parseProgram(kind, scope);
	}

	// Lazily parse a previously skipped inner function body from its original source.
	public static function parseLazy(c:Code):FunctionDef {
		var p = new Parser(c.text.src);
		return p.parseLazyBody(c);
	}

	function new(src:String) super(src);

	function parseLazyBody(c:Code):FunctionDef {
		allowLazy = true;
		var lz = c.lazy;
		lazyInModule = lz.inModule;
		var f = fd = new FunctionDef(null, false, lz.isFuncExpr);
		f.funcName = c.name;
		f.funcKind = c.funcKind;
		f.funcType = lz.funcType;
		f.strict = c.strict;
		f.hasUseStrict = lz.hasUseStrict;
		f.hasPrototype = c.hasPrototype;
		f.hasHomeObject = c.needHomeObject;
		f.hasArgumentsBinding = lz.hasArgumentsBinding;
		f.hasThisBinding = lz.hasThisBinding;
		f.isDerivedClassConstructor = c.isDerivedClassConstructor;
		f.newTargetAllowed = lz.newTargetAllowed;
		f.superCallAllowed = lz.superCallAllowed;
		f.superAllowed = lz.superAllowed;
		f.argumentsAllowed = lz.argumentsAllowed;
		f.url = c.url;
		f.sourceStart = c.sourceStart;
		f.sourceEnd = c.sourceEnd;
		for (an in lz.argNames) addArg(an);
		f.definedArgCount = lz.argNames.length;
		var cvs = c.closureVars;
		f.evalClosureCount = cvs.length;
		if (cvs.length > 0) {
			var map:Map<String, Int> = cvs.length >= 16 ? new Map() : null;
			for (i in 0...cvs.length) {
				var cv = cvs[i];
				f.closureVars.push(cv);
				if (map != null) map.set(cv.name, i);
			}
			f.moduleClosureMap = map;
		}
		if (f.funcKind == FuncKind.GENERATOR || f.funcKind == FuncKind.ASYNC_GENERATOR) emitOp(Op.initial_yield);
		f.inFunctionBody = true;
		pushScope();
		f.bodyScope = f.scopeLevel;
		seekPos(lz.bodyPos, lz.bodyPos, false);
		while (tok != 125) sourceElement();
		if (isLiveCode()) emitReturn(false);
		return f;
	}

	function parseProgram(kind:Int, scope:EvalScope):FunctionDef {
		allowLazy = (kind == SCRIPT || kind == MODULE) && src.length >= lazyFrom;
		var f = fd = new FunctionDef(null, true, false);
		f.funcName = kind == MODULE ? "<module>" : "<eval>";
		f.strict = kind == STRICT_EVAL || kind == MODULE || scope != null && scope.strict;
		if (kind == MODULE) {
			f.module = new ModuleDef();
			f.inFunctionBody = true;
		}
		f.hasThisBinding = scope == null;
		f.argumentsAllowed = true;
		if (scope != null) {
			// (what the caller allows: QuickJS's __JS_EvalInternal)
			f.newTargetAllowed = scope.newTargetAllowed;
			f.superCallAllowed = scope.superCallAllowed;
			f.superAllowed = scope.superAllowed;
			f.argumentsAllowed = scope.argumentsAllowed;
			if (scope.inWith) f.inWith = 1;
			f.evalScope = scope;
			f.evalClosureCount = scope.names.length;
			for (i in 0...scope.names.length)
				f.closureVars.push(new ClosureVar(false, false, i, scope.names[i], scope.isConst[i], scope.isLexical[i], scope.kinds[i]));
		}
		if (kind != MODULE) f.evalRetIdx = Emitter.addVar(f, Emitter.RET);
		nextToken();
		if (kind != MODULE) directives();
		// (global code's vars are the global object's, or the caller's; a script's lexical names too)
		f.isScript = kind == SCRIPT;
		f.isGlobalVar = kind == SCRIPT || kind == MODULE || !f.strict;
		pushScope();
		f.bodyScope = f.scopeLevel;
		while (tok != Tok.EOF) sourceElement();
		f.sourceEnd = end;
		if (kind == MODULE) {
			emitReturn(false);
			moduleClosure(f);
			return f;
		}
		emitOp(Op.get_loc);
		emitInt(f.evalRetIdx);
		emitOp(Op.return_);
		return f;
	}

	// a module's imports, declarations and import.meta as its closure
	// variables, in that order (Modules gives their cells)
	function moduleClosure(f:FunctionDef) {
		// (early errors: an export name once, a local export declared; QuickJS's add_module_variables)
		var seenExports = new Map<String, Bool>();
		for (e in f.module.exports) {
			if (seenExports.exists(e.name)) fail("duplicate exported name '" + e.name + "'");
			seenExports.set(e.name, true);
		}
		for (e in f.module.indirect) {
			if (seenExports.exists(e.name)) fail("duplicate exported name '" + e.name + "'");
			seenExports.set(e.name, true);
		}
		var map = new Map<String, Int>();
		for (i in f.module.imports) {
			var idx = f.closureVars.length;
			f.closureVars.push(new ClosureVar(false, false, idx, i.local, true, true, VarKind.NORMAL));
			map.set(i.local, idx);
		}
		for (g in f.globalVars) {
			var idx = f.closureVars.length;
			f.closureVars.push(new ClosureVar(false, false, idx, g.name, g.isConst, g.isLexical, VarKind.NORMAL));
			if (!map.exists(g.name)) map.set(g.name, idx);
		}
		for (e in f.module.exports)
			if (!map.exists(e.local))
				fail("exported variable '" + e.local + "' does not exist");
		var metaIdx = f.closureVars.length;
		f.closureVars.push(new ClosureVar(false, false, metaIdx, IMPORT_META, true, false, VarKind.NORMAL));
		map.set(IMPORT_META, metaIdx);
		f.moduleClosureMap = map;
		f.evalClosureCount = f.closureVars.length;
	}

	public static inline var IMPORT_META = "<import.meta>";

	// ---- modules (QuickJS's js_parse_import, js_parse_export)

	function exportName():String {
		if (tok == Tok.STRING) {
			var s = str;
			// (a name of a lone surrogate: no export name)
			for (i in 0...s.length) {
				var c = StringTools.fastCodeAt(s, i);
				if (c >= 0xd800 && c < 0xdc00 && !(i + 1 < s.length && StringTools.fastCodeAt(s, i + 1) >= 0xdc00 && StringTools.fastCodeAt(s, i + 1) < 0xe000)
					|| c >= 0xdc00 && c < 0xe000 && !(i > 0 && StringTools.fastCodeAt(s, i - 1) >= 0xd800 && StringTools.fastCodeAt(s, i - 1) < 0xdc00))
					fail("contains unpaired surrogate");
			}
			nextToken();
			return s;
		}
		if (!tokenIsIdent(tok)) fail("identifier or string expected");
		var s = str;
		nextToken();
		return s;
	}

	// from "specifier", with { type: "json" } ignored
	function fromClause():Int {
		if (!isPseudo("from")) fail("from clause expected");
		nextToken();
		if (tok != Tok.STRING) fail("string expected");
		var idx = fd.module.request(str);
		nextToken();
		attributes();
		return idx;
	}

	function attributes() {
		if (tok != Tok.WITH) return;
		nextToken();
		expect(123);
		var keys = [];
		while (tok != 125) {
			if (tok != Tok.STRING && !tokenIsIdent(tok)) fail("identifier or string expected");
			if (keys.indexOf(str) >= 0) fail("duplicate import attribute");
			keys.push(str);
			nextToken();
			expect(58);
			if (tok != Tok.STRING) fail("string expected");
			nextToken();
			if (tok != 44) break;
			nextToken();
		}
		expect(125);
	}

	function addImport(local:String, name:String) {
		if (local == "arguments" || local == "eval") fail("invalid import binding");
		var m = fd.module;
		if (importSet == null) importSet = new Map();
		if (importSet.exists(local)) fail("duplicate import binding");
		if (findGlobalVar(local) != null) fail("invalid redefinition of lexical identifier");
		importSet.set(local, true);
		m.imports.push({local: local, name: name, request: -1});
	}

	function parseImport() {
		nextToken();
		var m = fd.module, first = m.imports.length;
		if (tok == Tok.STRING) {
			m.request(str);
			nextToken();
			attributes();
			return expectSemi();
		}
		var clause = true;
		if (tok == Tok.IDENT) {
			if (reservedIdent) reservedIdentifier();
			addImport(str, "default");
			nextToken();
			if (tok != 44) clause = false;
			else nextToken();
		}
		if (clause) {
			if (tok == 42) {
				nextToken();
				if (!isPseudo("as")) fail("expecting 'as'");
				nextToken();
				if (!(tok == Tok.IDENT && !reservedIdent)) fail("identifier expected");
				addImport(str, "*");
				nextToken();
			} else if (tok == 123) {
				nextToken();
				while (tok != 125) {
					var isString = tok == Tok.STRING;
					var name = exportName(), local = name;
					if (isPseudo("as")) {
						nextToken();
						if (!(tok == Tok.IDENT && !reservedIdent)) fail("identifier expected");
						local = str;
						nextToken();
					} else if (isString || Lexer.keywordOf(name)) fail("expecting 'as'");
					addImport(local, name);
					if (tok != 44) break;
					nextToken();
				}
				expect(125);
			}
		}
		var idx = fromClause();
		for (i in first...m.imports.length) m.imports[i].request = idx;
		expectSemi();
	}

	function parseExport() {
		nextToken();
		var m = fd.module;
		if (tok == Tok.CLASS) {
			exportAs = "";
			classDecl(false);
			exportAs = null;
			return;
		}
		if (tok == Tok.FUNCTION || isPseudo("async") && peekToken(true) == Tok.FUNCTION) {
			exportAs = "";
			functionDecl(FuncType.STATEMENT, FuncKind.NORMAL, null, tokPos);
			exportAs = null;
			return;
		}
		var t = tok;
		switch t {
			case 123:
				nextToken();
				var first = m.exports.length, strings = false, names:Array<{local:String, name:String}> = [];
				while (tok != 125) {
					if (tok == Tok.STRING) strings = true;
					var local = exportName(), name = local;
					if (isPseudo("as")) {
						nextToken();
						name = exportName();
					}
					names.push({local: local, name: name});
					if (tok != 44) break;
					nextToken();
				}
				expect(125);
				if (isPseudo("from")) {
					var idx = fromClause();
					for (n in names) m.indirect.push({name: n.name, imported: n.local, request: idx});
				} else {
					if (strings) fail("string export name only allowed with 'from' clause");
					for (n in names) {
						if (Lexer.keywordOf(n.local)) fail("invalid export name");
						m.exports.push(n);
					}
				}
			case 42:
				nextToken();
				if (isPseudo("as")) {
					nextToken();
					var name = exportName();
					m.indirect.push({name: name, imported: "*", request: fromClause()});
				} else m.stars.push(fromClause());
			case Tok.DEFAULT:
				nextToken();
				if (tok == Tok.CLASS && peekToken(false) != Tok.IDENT) {
					// (an anonymous class: named default)
					classDecl(true);
					setObjectName("default");
					defaultExport();
					return;
				}
				if (tok == Tok.CLASS) {
					exportAs = "default";
					classDecl(false);
					exportAs = null;
					return;
				}
				if (tok == Tok.FUNCTION || isPseudo("async") && peekToken(true) == Tok.FUNCTION) {
					exportAs = "default";
					defaultFunction = true;
					functionDecl(FuncType.STATEMENT, FuncKind.NORMAL, null, tokPos);
					defaultFunction = false;
					exportAs = null;
					return;
				}
				assignExpr();
				setObjectName("default");
				defaultExport();
			case Tok.VAR | Tok.LET | Tok.CONST:
				nextToken();
				exportAs = "";
				varDecl(PF_IN_ACCEPTED, t);
				exportAs = null;
			case _:
				if (isPseudo("let")) {
					nextToken();
					exportAs = "";
					varDecl(PF_IN_ACCEPTED, Tok.LET);
					exportAs = null;
				} else fail("invalid export syntax");
		}
		expectSemi();
	}

	// (export default's value, in its binding)
	function defaultExport() {
		exportAs = "default";
		defineVar(DEFAULT, Emitter.DEF_LET);
		exportAs = null;
		emitScope(Op.scope_put_var_init, DEFAULT, 0);
	}

	static inline var DEFAULT = "*default*";
	// (export default function () {}: its binding *default*, its name default)
	var defaultFunction = false;

	// ---- tokens

	function expect(t:Int) {
		if (tok != t) unexpected(t);
		nextToken();
	}

	function tokenText(t:Int):String {
		if (t == Tok.EOF) return "end of input";
		if (t < 256) return "'" + String.fromCharCode(t) + "'";
		if (t >= Tok.FIRST_KEYWORD && t <= Tok.LAST_ANY_KEYWORD) return "'" + Tok.KEYWORDS[t - Tok.FIRST_KEYWORD] + "'";
		return switch t {
			case Tok.NUMBER: "number";
			case Tok.STRING: "string";
			case Tok.TEMPLATE: "template";
			case Tok.IDENT: "identifier";
			case Tok.REGEXP: "regexp";
			case Tok.PRIVATE_NAME: "private name";
			case Tok.ARROW: "'=>'";
			case _: "token '" + src.substring(tokPos, pos) + "'";
		}
	}

	function unexpected(wanted = -1):Dynamic {
		var got = tok == Tok.IDENT ? "identifier '" + str + "'" : tokenText(tok);
		return fail(wanted < 0 ? "unexpected " + got : "expecting " + tokenText(wanted) + ", got " + got);
	}

	function expectSemi() {
		if (tok != 59) {
			// (a semicolon where the line ends, the block does, or the source)
			if (tok == Tok.EOF || tok == 125 || gotLf) return;
			fail("expecting ';'");
		}
		nextToken();
	}

	inline function isIdent():Bool return tok == Tok.IDENT && !reservedIdent;

	// an identifier that reads as a keyword in some places (of, get, async, ...)
	inline function isPseudo(name:String):Bool return tok == Tok.IDENT && str == name && !hasEscape;

	static inline function tokenIsIdent(t:Int):Bool return t == Tok.IDENT || t >= Tok.FIRST_KEYWORD && t <= Tok.LAST_ANY_KEYWORD;

	function reservedIdentifier():Dynamic return fail("'" + str + "' is a reserved identifier");

	// the token after this one; with `noLineTerminator`, a line break as one
	function peekToken(noLineTerminator:Bool):Int {
		var t = peek();
		return noLineTerminator && peekLf ? TOK_LF : t;
	}

	static function regexpAllowed(t:Int):Bool return switch t {
		case Tok.NUMBER | Tok.STRING | Tok.REGEXP | Tok.DEC | Tok.INC | Tok.NULL | Tok.FALSE | Tok.TRUE | Tok.THIS | 41 | 93 | 125 | Tok.IDENT: false;
		case _: true;
	}

	// what follows the brackets this token opens, without parsing them
	// (js_parse_skip_parens_token); `skipBits` says what they hold
	var skipBits = 0;
	var skipState:Array<Int> = [];
	var lastSkipPos = -1;
	var lastSkipNoLf = false;
	var lastSkipOut = 0;
	var lastSkipBits = 0;
	function skipParens(noLineTerminator:Bool, onlyArrow:Bool = false):Int {
		if (!onlyArrow && tokPos == lastSkipPos && noLineTerminator == lastSkipNoLf) {
			skipBits = lastSkipBits;
			return lastSkipOut;
		}
		var state = skipState;
		state.resize(0);
		state.push(0);
		var tp = tokPos, lp = lastPos, lf = gotLf, last = 0, out = Tok.EOF, bits = 0;
		var prevSkip = skipMode, prevSkipIdents = skipIdents;
		skipMode = true;
		skipIdents = true;
		var firstInside = onlyArrow;
		try {
			while (true) {
				var template = false;
				switch tok {
					case 40 | 91 | 123:
						state.push(tok);
					case 41:
						if (state.pop() != 40) break;
					case 93:
						if (state.pop() != 91) break;
					case 125:
						var c = state.pop();
						if (c == 96) {
							gotLf = false;
							templatePart();
							template = true;
						} else if (c != 123) break;
					case Tok.TEMPLATE:
						template = true;
					case Tok.EOF:
						break;
					case 59:
						if (state.length == 2) bits |= SKIP_HAS_SEMI;
					case Tok.ELLIPSIS:
						if (state.length == 2) bits |= SKIP_HAS_ELLIPSIS;
					case 61:
						bits |= SKIP_HAS_ASSIGNMENT;
					case Tok.DIV_ASSIGN | 47:
						if (regexpAllowed(last)) regexp();
					case _:
				}
				// (${ in a template: its } goes on with the template)
				if (template && sep != 96) state.push(96);
				last = tok == Tok.IDENT && (isPseudo("of") || isPseudo("yield")) ? TOK_OF : tok;
				var line = lastPos;
				nextToken();
				if (firstInside) {
					firstInside = false;
					// Arrow parameter list `(...)` can only start with `)`, IDENT, `...`, `{`, or `[`.
					if (tok != 41 && tok != Tok.IDENT && tok != Tok.ELLIPSIS && tok != 123 && tok != 91) {
						out = Tok.EOF;
						break;
					}
				}
				if (state.length <= 1) {
					out = isPseudo("of") ? TOK_OF : tok;
					if (noLineTerminator && gotLf) out = TOK_LF;
					break;
				}
			}
		} catch (e:Dynamic) {}
		skipMode = prevSkip;
		skipIdents = prevSkipIdents;
		skipBits = bits;
		if (!onlyArrow) {
			lastSkipPos = tp;
			lastSkipNoLf = noLineTerminator;
			lastSkipOut = out;
			lastSkipBits = bits;
		}
		seekPos(tp, lp, lf);
		return out;
	}

	// Fast-skip a block-body inner function while collecting free identifier names
	// for closure capture analysis. Bails out (returns false) on any ambiguous or
	// special construct (eval, with, super, #private, import, malformed tokens).
	function skipFunctionBody(f:FunctionDef, outer:FunctionDef):Bool {
		var bodyPos = tokPos, bodyLp = lastPos, bodyLf = gotLf;
		var state = skipState;
		state.resize(0);
		state.push(123);
		if (skipSeen == null) skipSeen = new Map();
		var gen = ++skipGen;
		for (a in f.args) if (a.name != null) skipSeen.set(a.name, gen);
		if (f.isFuncExpr && f.funcName != "") skipSeen.set(f.funcName, gen);
		if (f.hasArgumentsBinding) skipSeen.set("arguments", gen);
		var idents:Array<String> = null;
		inline function addIdent(name:String) {
			if (skipSeen.get(name) != gen) {
				skipSeen.set(name, gen);
				if (idents == null) idents = [];
				idents.push(name);
			}
		}
		var last = 123;
		skipMode = true;
		try {
			while (true) {
				var template = false;
				var overrideLast = -1;
				switch tok {
					case 123:
						state.push(123);
					case 40:
						state.push(last == Tok.IF || last == Tok.WHILE || last == Tok.FOR || last == Tok.WITH ? -40 : 40);
					case 91:
						state.push(91);
					case 41:
						var c = state.pop();
						if (c != 40 && c != -40) {
							skipMode = false;
							seekPos(bodyPos, bodyLp, bodyLf);
							return false;
						}
						if (c == -40) overrideLast = 0;
					case 93:
						if (state.pop() != 91) {
							skipMode = false;
							seekPos(bodyPos, bodyLp, bodyLf);
							return false;
						}
					case 125:
						var c = state.pop();
						if (c == 96) {
							gotLf = false;
							templatePart();
							template = true;
						} else if (c != 123) {
							skipMode = false;
							seekPos(bodyPos, bodyLp, bodyLf);
							return false;
						} else if (state.length == 0) {
							skipMode = false;
							f.sourceEnd = pos;
							f.lazyBodyPos = bodyPos;
							f.lazyIdents = idents;
							fd = outer;
							nextToken();
							fd = f;
							return true;
						}
					case Tok.TEMPLATE:
						template = true;
					case Tok.EOF | Tok.WITH:
						skipMode = false;
						seekPos(bodyPos, bodyLp, bodyLf);
						return false;
					case Tok.PRIVATE_NAME:
						if (classDepth > 0) {
							skipMode = false;
							seekPos(bodyPos, bodyLp, bodyLf);
							return false;
						}
					case Tok.SUPER:
						if (!f.hasThisBinding) {
							skipMode = false;
							seekPos(bodyPos, bodyLp, bodyLf);
							return false;
						}
					case Tok.THIS:
						if (last != 46 && last != Tok.QUESTION_MARK_DOT && !f.hasThisBinding) addIdent("this");
					case 46:
						if (last == Tok.NEW && !f.hasThisBinding) addIdent("new.target");
						else if (last == Tok.IMPORT) addIdent(IMPORT_META);
					case Tok.IDENT:
						if (last != 46 && last != Tok.QUESTION_MARK_DOT) {
							if (str == "eval") {
								skipMode = false;
								seekPos(bodyPos, bodyLp, bodyLf);
								return false;
							}
							addIdent(str);
						}
					case Tok.DIV_ASSIGN | 47:
						if (last == 125 || last == TOK_OF || last == TOK_AWAIT) {
							skipMode = false;
							seekPos(bodyPos, bodyLp, bodyLf);
							return false;
						}
						if (regexpAllowed(last)) regexp();
					case _:
				}
				if (template && sep != 96) state.push(96);
				if (last == 46 || last == Tok.QUESTION_MARK_DOT) last = Tok.IDENT;
				else if (overrideLast >= 0) last = overrideLast;
				else if (tok == Tok.IDENT) {
					if (isPseudo("of") || isPseudo("yield")) last = TOK_OF;
					else if (isPseudo("await")) last = TOK_AWAIT;
					else last = Tok.IDENT;
				} else last = tok;
				skipIdents = (last == 46 || last == Tok.QUESTION_MARK_DOT);
				nextToken();
				skipIdents = false;
			}
		} catch (_:Dynamic) {
			skipMode = false;
			skipIdents = false;
			seekPos(bodyPos, bodyLp, bodyLf);
			return false;
		}
	}

	// ---- expressions

	function template(call:Bool):Int {
		var depth = 0;
		var cooked:Array<Dynamic> = null, raws:Array<Dynamic> = null;
		if (call) {
			cooked = [];
			raws = [];
			// (the template object, one per place in the source, made when its parts are known)
			emitOp(Op.push_const);
			emitInt(0);
		}
		var objectAt = fd.code.length - 1;
		while (true) {
			if (call) {
				cooked.push(str == null ? #if helder_jit3 null #else Lib.undef() #end : str);
				raws.push(raw);
			} else {
				if (str == null) fail("invalid escape sequence in template");
				if (str.length != 0 || depth == 0) {
					pushString(str);
					if (depth == 0) {
						if (sep == 96) {
							nextToken();
							return 0;
						}
					} else emitOp(Op.add);
					depth++;
				}
			}
			if (sep == 96) break;
			nextToken();
			expr();
			// (a string as soon as it is evaluated, before the next one is)
			if (!call) {
				emitOp(Op.to_string);
				emitOp(Op.add);
			}
			depth++;
			if (tok != 125) fail("expected '}' after template expression");
			gotLf = false;
			templatePart();
		}
		if (call) fd.code[objectAt] = cpoolAdd(#if helder_jit3 {cooked: cooked, raw: raws} #else Globals.templateObject(cooked, raws) #end);
		nextToken();
		return depth + 1;
	}

	// a property's name: its kind, the name in `propName` (null: computed, its value on the stack)
	var propName:String = null;
	function propertyName(allowMethod:Bool, allowVar:Bool, allowPrivate:Bool):Int {
		var type = PROP_IDENT, isPrivate = 0, name:String = null, plain = false, found = false;
		if (allowMethod) {
			if ((isPseudo("get") || isPseudo("set")) && (!allowPrivate || peekToken(true) != TOK_LF)) {
				name = str;
				nextToken();
				if (tok == 58 || tok == 44 || tok == 125 || tok == 40 || tok == 61 || tok == 59) {
					plain = true;
					found = true;
				} else type = name == "set" ? PROP_SET : PROP_GET;
			} else if (tok == 42) {
				nextToken();
				type = PROP_STAR;
			} else if (isPseudo("async") && peekToken(true) != TOK_LF) {
				name = str;
				nextToken();
				if (tok == 58 || tok == 44 || tok == 125 || tok == 40 || tok == 61 || tok == 59) {
					plain = true;
					found = true;
				} else if (tok == 42) {
					nextToken();
					type = PROP_ASYNC_STAR;
				} else type = PROP_ASYNC;
			}
		}
		if (!found) {
			if (tokenIsIdent(tok)) {
				// (only an identifier that is no reserved word can be a variable)
				plain = tok == Tok.IDENT && !reservedIdent;
				name = str;
				nextToken();
				found = true;
			} else if (tok == Tok.STRING) {
				name = str;
				nextToken();
			} else if (tok == Tok.NUMBER) {
				name = big == null ? #if helder_jit3 helder.js.Numbers.text(num) #else Seed.numberText(num) #end : #if helder_jit3 big #else BigInts.parse(big).toString() #end;
				nextToken();
			} else if (tok == 91) {
				nextToken();
				assignExpr();
				expect(93);
				name = null;
			} else if (tok == Tok.PRIVATE_NAME && allowPrivate) {
				name = str;
				nextToken();
				isPrivate = PROP_PRIVATE;
			} else fail("invalid property name");
		}
		if (found && plain && type == PROP_IDENT && allowVar && !(tok == 58 || tok == 40 && allowMethod)) type = PROP_VAR;
		if (type != PROP_IDENT && type != PROP_VAR && tok != 40) fail("invalid property name");
		propName = name;
		return type | isPrivate;
	}

	function objectLiteral() {
		nextToken();
		emitOp(Op.object);
		var hasProto = false;
		while (tok != 125) {
			var start = tokPos;
			if (tok == Tok.ELLIPSIS) {
				nextToken();
				assignExpr();
				// (no names left out)
				emitOp(Op.null_);
				emitOp(Op.copy_data_properties);
				emitInt(2 | 1 << 2);
				emitOp(Op.drop);
				emitOp(Op.drop);
			} else {
				var type = propertyName(true, true, false), name = propName;
				if (type == PROP_VAR) {
					if (name == "arguments" && !fd.argumentsAllowed) fail("'arguments' identifier is not allowed in class field initializer");
					emitScope(Op.scope_get_var, name, fd.scopeLevel);
					emitAtom(Op.define_field, name);
				} else if (tok == 40) {
					var getset = type == PROP_GET || type == PROP_SET;
					var funcType = getset ? (type == PROP_GET ? FuncType.GETTER : FuncType.SETTER) : FuncType.METHOD;
					var kind = type == PROP_STAR ? FuncKind.GENERATOR : type == PROP_ASYNC ? FuncKind.ASYNC : type == PROP_ASYNC_STAR ? FuncKind.ASYNC_GENERATOR
						: FuncKind.NORMAL;
					functionDecl(funcType, kind, null, start);
					if (name == null) emitOp(Op.define_method_computed);
					else emitAtom(Op.define_method, name);
					// (0 a method, 1 a getter, 2 a setter; 4: enumerable)
					emitInt((type == PROP_GET ? 1 : type == PROP_SET ? 2 : 0) | 4);
				} else {
					// (a computed key is a key before its value is evaluated)
					if (name == null) emitOp(Op.to_propkey);
					expect(58);
					assignExpr();
					if (name == null) {
						setObjectNameComputed();
						emitOp(Op.define_array_el);
						emitOp(Op.drop);
					} else if (name == "__proto__") {
						if (hasProto) fail("duplicate __proto__ property name");
						emitOp(Op.set_proto);
						hasProto = true;
					} else {
						setObjectName(name);
						emitAtom(Op.define_field, name);
					}
				}
			}
			if (tok != 44) break;
			nextToken();
		}
		expect(125);
	}

	function arrayLiteral() {
		nextToken();
		// (a short array of plain elements: its values on the stack)
		var idx = 0;
		while (tok != 93 && idx < 32) {
			if (tok == 44 || tok == Tok.ELLIPSIS) break;
			assignExpr();
			idx++;
			if (tok == 44) nextToken();
			else if (tok != 93) return expect(93);
		}
		emitOp(Op.array_from);
		emitInt(idx);
		// (longer ones and holes: by index)
		var needLength = false;
		while (tok != 93) {
			if (tok == Tok.ELLIPSIS) break;
			needLength = true;
			if (tok != 44) {
				assignExpr();
				emitAtom(Op.define_field, Std.string(idx));
				needLength = false;
			}
			idx++;
			if (tok == 44) nextToken();
			else if (tok != 93) return expect(93);
		}
		if (tok == 93) {
			if (needLength) {
				emitOp(Op.dup);
				pushNumber(idx);
				emitAtom(Op.put_field, "length");
			}
			return expect(93);
		}
		// (spread: the index is a value)
		pushNumber(idx);
		while (tok != 93) {
			if (tok == Tok.ELLIPSIS) {
				nextToken();
				assignExpr();
				emitOp(Op.append);
			} else {
				needLength = true;
				if (tok != 44) {
					assignExpr();
					emitOp(Op.define_array_el);
					needLength = false;
				}
				emitOp(Op.inc);
			}
			if (tok != 44) break;
			nextToken();
		}
		if (needLength) {
			emitOp(Op.dup1);
			emitAtom(Op.put_field, "length");
		} else emitOp(Op.drop);
		expect(93);
	}

	function exprParen() {
		expect(40);
		expr();
		expect(41);
	}

	// (a value that may be undefined or null before `?.`: the chain ends there with undefined)
	function optionalChainTest(label:Int, dropCount:Int):Int {
		if (label < 0) label = newLabel();
		emitOp(Op.dup);
		emitOp(Op.is_undefined_or_null);
		var next = emitGoto(Op.if_false, -1);
		for (_ in 0...dropCount) emitOp(Op.drop);
		emitOp(Op.undefined);
		emitGoto(Op.goto_, label);
		emitLabel(next);
		return label;
	}

	function postfixExpr(flags:Int) {
		var callType = CALL_NORMAL, acceptLparen = flags & PF_POSTFIX_CALL != 0, chainLabel = -1;
		// (where a call is, as V8 says it: its callee's start, a method's name)
		var calleeAt = tokPos, exprAt = tokPos;
		switch tok {
			case Tok.NUMBER:
				if (big == null) pushNumber(num);
				else {
					emitOp(Op.push_const);
					#if helder_jit3
					// (the engine's: Ir makes the value)
					emitInt(fd.consts.push(helder.js.BigNum.parse(big)) - 1);
					#else
					emitInt(fd.consts.push(BigInts.parse(big)) - 1);
					#end
				}
				nextToken();
			case Tok.TEMPLATE:
				template(false);
			case Tok.STRING:
				pushString(str);
				nextToken();
			case Tok.DIV_ASSIGN | 47:
				regexp();
				// (an early error: the pattern compiled now, a new object each time it runs)
				#if helder_jit3
				try helder.js.RegexParser.parse(str, raw) catch (e:Dynamic) fail("invalid regular expression: " + Std.string(e));
				#else
				try Seed.libRegExp(str, raw) catch (e:Dynamic) fail("invalid regular expression: " + Seed.text(Lib.get(e, "message")));
				#end
				pushString(str);
				pushString(raw);
				emitOp(Op.regexp);
				nextToken();
			case 40:
				exprParen();
			case Tok.FUNCTION:
				functionDecl(FuncType.EXPR, FuncKind.NORMAL, null, tokPos);
			case Tok.CLASS:
				classDecl(true);
			case Tok.NULL:
				nextToken();
				emitOp(Op.null_);
			case Tok.THIS:
				nextToken();
				emitScope(Op.scope_get_var, Emitter.THIS, 0);
			case Tok.FALSE:
				nextToken();
				emitOp(Op.push_false);
			case Tok.TRUE:
				nextToken();
				emitOp(Op.push_true);
			case Tok.IDENT:
				if (reservedIdent) reservedIdentifier();
				if (isPseudo("async") && peekToken(true) == Tok.FUNCTION) {
					functionDecl(FuncType.EXPR, FuncKind.NORMAL, null, tokPos);
				} else {
					var name = str;
					if (name == "arguments" && !fd.argumentsAllowed) fail("'arguments' identifier is not allowed in class field initializer");
					nextToken();
					emitScope(Op.scope_get_var, name, fd.scopeLevel);
				}
			case 123 | 91:
				if (patternAllowed && skipParens(false) == 61) destructuringElement(0, false, false, skipBits & SKIP_HAS_ELLIPSIS, true);
				else if (tok == 123) objectLiteral();
				else arrayLiteral();
			case Tok.NEW:
				nextToken();
				if (tok == 46) {
					nextToken();
					if (!isPseudo("target")) fail("expecting target");
					if (!fd.newTargetAllowed) fail("new.target only allowed within functions");
					nextToken();
					emitScope(Op.scope_get_var, Emitter.NEW_TARGET, 0);
				} else {
					if (tok == Tok.IMPORT) fail("invalid use of 'import'");
					postfixExpr(0);
					acceptLparen = true;
					if (tok != 40) {
						// (new without arguments)
						emitOp(Op.dup);
						emitOp(Op.call_constructor);
						emitInt(0);
					} else callType = CALL_NEW;
				}
			case Tok.SUPER:
				nextToken();
				if (tok == 40) {
					if (!fd.superCallAllowed) fail("super() is only valid in a derived class constructor");
					callType = CALL_SUPER_CTOR;
				} else if (tok == 46 || tok == 91) {
					if (!fd.superAllowed) fail("'super' is only valid in a method");
					emitScope(Op.scope_get_var, Emitter.THIS, 0);
					emitScope(Op.scope_get_var, Emitter.HOME_OBJECT, 0);
					emitOp(Op.get_super);
				} else fail("invalid use of 'super'");
			case Tok.IMPORT:
				nextToken();
				if (tok == 46) {
					nextToken();
					if (!isPseudo("meta")) fail("expecting meta");
					if (!inModule()) fail("import.meta only valid in module code");
					nextToken();
					emitScope(Op.scope_get_var, IMPORT_META, fd.scopeLevel);
				} else {
					// import(specifier, options): a promise of its namespace
					expect(40);
					if (tok == 41) fail("import() requires a specifier");
					assignExpr();
					if (tok == 44) {
						nextToken();
						if (tok != 41) {
							assignExpr();
							emitOp(Op.drop);
							if (tok == 44) nextToken();
						}
					}
					expect(41);
					emitOp(Op.import_);
				}
			case _:
				unexpected();
		}
		while (true) {
			var optional = false, toCall = false, toIndex = false, toProp = false;
			if (tok == Tok.QUESTION_MARK_DOT) {
				nextToken();
				optional = true;
				if (tok == 40 && acceptLparen) toCall = true;
				else if (tok == 91) toIndex = true;
				else toProp = true;
			} else if (tok == Tok.TEMPLATE && callType == CALL_NORMAL) {
				if (chainLabel >= 0) fail("template literal cannot appear in an optional chain");
				callType = CALL_TEMPLATE;
				toCall = true;
			} else if (tok == 40 && acceptLparen) toCall = true;
			else if (tok == 46) {
				nextToken();
				toProp = true;
			} else if (tok == 91) toIndex = true;
			else break;

			if (toCall) {
				var callAt = calleeAt, parenAt = tokPos;
				if (callType != CALL_TEMPLATE) nextToken();
				var opcode = Op.invalid, dropCount = 1;
				if (callType == CALL_NORMAL || callType == CALL_TEMPLATE) {
					var p = fd.lastOpcodePos;
					switch (opcode = prevOpcode()) {
						case Op.get_field:
							// (the object stays: the call's this)
							fd.code[p] = Op.get_field2;
							dropCount = 2;
						case Op.scope_get_private_field:
							fd.code[p] = Op.scope_get_private_field2;
							dropCount = 2;
						case Op.get_array_el:
							fd.code[p] = Op.get_array_el2;
							dropCount = 2;
						case Op.scope_get_var:
							if (atomName(fd.code[p + 1]) == "eval" && callType == CALL_NORMAL && !optional) {
								opcode = Op.eval;
								fd.hasEvalCall = true;
							} else if (fd.inWith > 0) {
								// (a with's object is the this of a function found on it)
								fd.code[p] = Op.scope_get_ref;
								opcode = Op.scope_get_ref;
								dropCount = 2;
							} else dropCount = 1;
						case Op.get_super_value:
							// (on the stack: this, the function)
							fd.code[p] = Op.get_array_el;
							opcode = Op.get_array_el;
							dropCount = 2;
						case _:
							opcode = Op.invalid;
					}
					if (optional) chainLabel = optionalChainTest(chainLabel, dropCount);
				}
				var argCount = 0, spread = false;
				if (callType == CALL_TEMPLATE) argCount = template(true);
				else {
					if (callType == CALL_SUPER_CTOR) {
						emitScope(Op.scope_get_var, Emitter.THIS_ACTIVE_FUNC, 0);
						emitOp(Op.get_super);
						emitScope(Op.scope_get_var, Emitter.NEW_TARGET, 0);
					} else if (callType == CALL_NEW) emitOp(Op.dup);
					while (tok != 41) {
						if (tok == Tok.ELLIPSIS) break;
						assignExpr();
						argCount++;
						if (tok == 41) break;
						expect(44);
					}
					if (tok == Tok.ELLIPSIS) {
						spread = true;
						emitOp(Op.array_from);
						emitInt(argCount);
						pushNumber(argCount);
						while (tok != 41) {
							if (tok == Tok.ELLIPSIS) {
								nextToken();
								assignExpr();
								emitOp(Op.append);
							} else {
								assignExpr();
								emitOp(Op.define_array_el);
								emitOp(Op.inc);
							}
							if (tok == 41) break;
							expect(44);
						}
						nextToken();
						// (the index)
						emitOp(Op.drop);
					} else nextToken();
				}
				emitPos(callAt);
				calleeSpan(exprAt, parenAt);
				if (spread) switch opcode {
					case Op.get_field | Op.scope_get_private_field | Op.get_array_el | Op.scope_get_ref:
						// obj func array -> func obj array
						emitOp(Op.perm3);
						emitOp(Op.apply);
						emitInt(0);
					case Op.eval:
						emitOp(Op.apply_eval);
						emitInt(fd.scopeLevel);
					case _:
						if (callType == CALL_SUPER_CTOR) {
							emitOp(Op.apply);
							emitInt(2);
							superCallDone();
						} else if (callType == CALL_NEW) {
							emitOp(Op.perm3);
							emitOp(Op.apply);
							emitInt(1);
						} else {
							// func array -> func undefined array
							emitOp(Op.undefined);
							emitOp(Op.swap);
							emitOp(Op.apply);
							emitInt(0);
						}
				} else switch opcode {
					case Op.get_field | Op.scope_get_private_field | Op.get_array_el | Op.scope_get_ref:
						emitOp(Op.call_method);
						emitInt(argCount);
					case Op.eval:
						emitOp(Op.eval);
						emitInt(argCount);
						emitInt(fd.scopeLevel);
					case _:
						if (callType == CALL_SUPER_CTOR) {
							emitOp(Op.call_constructor);
							emitInt(argCount);
							superCallDone();
						} else if (callType == CALL_NEW) {
							emitOp(Op.call_constructor);
							emitInt(argCount);
						} else {
							emitOp(Op.call);
							emitInt(argCount);
						}
				}
				callType = CALL_NORMAL;
			} else if (toProp) {
				calleeAt = tokPos;
				if (tok == Tok.PRIVATE_NAME) {
					if (prevOpcode() == Op.get_super) fail("private class field forbidden after super");
					if (optional) chainLabel = optionalChainTest(chainLabel, 1);
					emitScope(Op.scope_get_private_field, str, fd.scopeLevel);
				} else {
					if (!tokenIsIdent(tok)) fail("expecting field name");
					if (prevOpcode() == Op.get_super) {
						pushString(str);
						emitOp(Op.get_super_value);
					} else {
						if (optional) chainLabel = optionalChainTest(chainLabel, 1);
						emitAtom(Op.get_field, str);
					}
				}
				nextToken();
			} else {
				var prev = prevOpcode();
				if (optional) chainLabel = optionalChainTest(chainLabel, 1);
				nextToken();
				expr();
				expect(93);
				emitOp(prev == Op.get_super ? Op.get_super_value : Op.get_array_el);
			}
		}
		// (the chain's end: what follows is no part of it, (a?.b)() calls without this)
		if (chainLabel >= 0) emitLabel(chainLabel);
	}

	// (after super(...): its result is this, then this class's fields)
	function superCallDone() {
		emitOp(Op.dup);
		emitScope(Op.scope_put_var_init, Emitter.THIS, 0);
		emitClassFieldInit();
	}

	function deleteExpr() {
		nextToken();
		unary(PF_POW_FORBIDDEN);
		var p = fd.lastOpcodePos;
		switch prevOpcode() {
			case Op.get_field:
				var name = fd.code[p + 1];
				removeLast();
				emitOp(Op.push_const);
				emitInt(name);
				emitOp(Op.delete_);
			case Op.get_array_el:
				removeLast();
				emitOp(Op.delete_);
			case Op.scope_get_var:
				var name = atomName(fd.code[p + 1]);
				if (name == Emitter.THIS || name == Emitter.NEW_TARGET) {
					emitOp(Op.drop);
					emitOp(Op.push_true);
				} else if (fd.strict) fail("cannot delete a direct reference in strict mode");
				else fd.code[p] = Op.scope_delete_var;
			case Op.scope_get_private_field:
				fail("cannot delete a private class field");
			case Op.get_super_value:
				removeLast();
				emitOp(Op.throw_error);
				emitInt(atom(""));
				emitInt(3);
			case _:
				emitOp(Op.drop);
				emitOp(Op.push_true);
		}
	}

	function unary(flags:Int) {
		switch tok {
			case 43 | 45 | 33 | 126 | Tok.VOID:
				var op = tok;
				nextToken();
				unary(PF_POW_FORBIDDEN);
				switch op {
					case 45: emitOp(Op.neg);
					case 43: emitOp(Op.plus);
					case 33: emitOp(Op.lnot);
					case 126: emitOp(Op.not);
					case _:
						emitOp(Op.drop);
						emitOp(Op.undefined);
				}
				flags = 0;
			case Tok.DEC | Tok.INC:
				var op = tok;
				nextToken();
				unary(0);
				var lv = getLValue(true, op);
				emitOp(op == Tok.DEC ? Op.dec : Op.inc);
				putLValue(lv, Emitter.PUT_KEEP_TOP);
			case Tok.TYPEOF:
				nextToken();
				unary(PF_POW_FORBIDDEN);
				// (a name that is not there is "undefined", not an error)
				if (prevOpcode() == Op.scope_get_var) fd.code[fd.lastOpcodePos] = Op.scope_get_var_undef;
				emitOp(Op.typeof_);
				flags = 0;
			case Tok.DELETE:
				deleteExpr();
				flags = 0;
			case Tok.AWAIT:
				// (a module's top level: it becomes asynchronous)
				if (fd.module != null) fd.funcKind |= FuncKind.ASYNC;
				if (fd.funcKind & FuncKind.ASYNC == 0) fail("unexpected 'await' keyword");
				if (!fd.inFunctionBody) fail("await in default expression");
				nextToken();
				unary(PF_POW_FORBIDDEN);
				emitOp(Op.await_);
				flags = 0;
			case _:
				postfixExpr(PF_POSTFIX_CALL);
				if (!gotLf && (tok == Tok.DEC || tok == Tok.INC)) {
					var op = tok;
					var lv = getLValue(true, op);
					emitOp(op == Tok.DEC ? Op.post_dec : Op.post_inc);
					putLValue(lv, Emitter.PUT_KEEP_SECOND);
					nextToken();
				}
		}
		if (flags & (PF_POW_ALLOWED | PF_POW_FORBIDDEN) != 0 && tok == Tok.POW) {
			// (-2 ** 2 is no expression: the unary operator's operand or the power's base?)
			if (flags & PF_POW_FORBIDDEN != 0) fail("unparenthesized unary expression can't appear on the left-hand side of '**'");
			nextToken();
			unary(PF_POW_ALLOWED);
			emitOp(Op.pow);
		}
	}

	function binary(level:Int, flags:Int) {
		if (level == 0) return unary(PF_POW_ALLOWED);
		if (tok == Tok.PRIVATE_NAME && level == 4 && flags & PF_IN_ACCEPTED != 0 && peekToken(false) == Tok.IN) {
			// #x in obj
			var name = str;
			nextToken();
			nextToken();
			var saved = patternAllowed;
			patternAllowed = false;
			binary(level - 1, flags);
			patternAllowed = saved;
			emitScope(Op.scope_in_private_field, name, fd.scopeLevel);
		} else binary(level - 1, flags);
		while (true) {
			var op = tok, opcode:Int;
			switch level {
				case 1:
					opcode = switch op {
						case 42: Op.mul;
						case 47: Op.div;
						case 37: Op.mod;
						case _: return;
					}
				case 2:
					opcode = switch op {
						case 43: Op.add;
						case 45: Op.sub;
						case _: return;
					}
				case 3:
					opcode = switch op {
						case Tok.SHL: Op.shl;
						case Tok.SAR: Op.sar;
						case Tok.SHR: Op.shr;
						case _: return;
					}
				case 4:
					opcode = switch op {
						case Tok.LT: Op.lt;
						case Tok.GT: Op.gt;
						case Tok.LTE: Op.lte;
						case Tok.GTE: Op.gte;
						case Tok.INSTANCEOF: Op.instanceof_;
						case Tok.IN:
							if (flags & PF_IN_ACCEPTED == 0) return;
							Op.in_;
						case _: return;
					}
				case 5:
					opcode = switch op {
						case Tok.EQ: Op.eq;
						case Tok.NEQ: Op.neq;
						case Tok.STRICT_EQ: Op.strict_eq;
						case Tok.STRICT_NEQ: Op.strict_neq;
						case _: return;
					}
				case 6:
					if (op != 38) return;
					opcode = Op.and;
				case 7:
					if (op != 94) return;
					opcode = Op.xor;
				case _:
					if (op != 124) return;
					opcode = Op.or;
			}
			nextToken();
			var saved = patternAllowed;
			patternAllowed = false;
			binary(level - 1, flags);
			patternAllowed = saved;
			emitOp(opcode);
		}
	}

	function logicalAndOr(op:Int, flags:Int) {
		inline function operand() if (op == Tok.LAND) binary(8, flags) else logicalAndOr(Tok.LAND, flags);
		operand();
		if (tok != op) return;
		var label = newLabel();
		while (true) {
			nextToken();
			emitOp(Op.dup);
			emitGoto(op == Tok.LAND ? Op.if_false : Op.if_true, label);
			emitOp(Op.drop);
			operand();
			if (tok != op) {
				if (tok == Tok.DOUBLE_QUESTION_MARK) fail("cannot mix ?? with && or ||");
				break;
			}
		}
		emitLabel(label);
	}

	function coalesce(flags:Int) {
		logicalAndOr(Tok.LOR, flags);
		if (tok != Tok.DOUBLE_QUESTION_MARK) return;
		var label = newLabel();
		while (true) {
			nextToken();
			emitOp(Op.dup);
			emitOp(Op.is_undefined_or_null);
			emitGoto(Op.if_false, label);
			emitOp(Op.drop);
			binary(8, flags);
			if (tok != Tok.DOUBLE_QUESTION_MARK) break;
		}
		emitLabel(label);
	}

	function conditional(flags:Int) {
		coalesce(flags);
		if (tok != 63) return;
		nextToken();
		var label1 = emitGoto(Op.if_false, -1);
		assignExpr();
		expect(58);
		var label2 = emitGoto(Op.goto_, -1);
		emitLabel(label1);
		assignExpr2(flags & PF_IN_ACCEPTED);
		emitLabel(label2);
	}

	inline function assignExpr() assignExpr2(PF_IN_ACCEPTED);

	// (a pattern = value only where an assignment can start: not an operator's operand, `a + {} = 1`)
	var patternAllowed = true;

	function assignExpr2(flags:Int) {
		var saved = patternAllowed;
		patternAllowed = true;
		assignExpr3(flags);
		patternAllowed = saved;
	}

	function assignExpr3(flags:Int) {
		if (tok == Tok.YIELD) return yieldExpr(flags);
		if (tok == 40 && skipParens(true, true) == Tok.ARROW) return functionDecl(FuncType.ARROW, FuncKind.NORMAL, null, tokPos);
		// (async function ...: a primary expression, postfixExpr's, so a call or member after it is its)
		if (isPseudo("async") && peekToken(true) != Tok.FUNCTION) {
			var tp = tokPos, lp = lastPos, lf = gotLf;
			var start = tokPos;
			nextToken();
			var arrow = false;
			if (!gotLf) {
				if (tok == 40) arrow = skipParens(true, true) == Tok.ARROW;
				else if (tok == Tok.IDENT && !gotLf) {
					if (reservedIdent) reservedIdentifier();
					arrow = peekToken(true) == Tok.ARROW;
				}
			}
			if (arrow) return functionDecl(FuncType.ARROW, FuncKind.ASYNC, null, start);
			// (`async` the identifier)
			seekPos(tp, lp, lf);
		} else if (tok == Tok.IDENT && peekToken(true) == Tok.ARROW) {
			return functionDecl(FuncType.ARROW, FuncKind.NORMAL, null, tokPos);
		} else if ((tok == 123 || tok == 91) && skipParens(false) == 61) {
			destructuringElement(0, false, false, skipBits & SKIP_HAS_ELLIPSIS, true);
			return;
		}
		// (a name given to an anonymous function assigned to it)
		var name0:String = tok == Tok.IDENT ? str : null;
		conditional(flags);
		var op = tok;
		if (op == 61 || op >= Tok.MUL_ASSIGN && op <= Tok.POW_ASSIGN) {
			nextToken();
			var lv = getLValue(op != 61, op);
			assignExpr2(flags);
			if (op == 61) {
				if (lv.opcode == Op.scope_get_var && atomName(lv.name) == name0) setObjectName(name0);
			} else emitOp(switch op {
				case Tok.MUL_ASSIGN: Op.mul;
				case Tok.DIV_ASSIGN: Op.div;
				case Tok.MOD_ASSIGN: Op.mod;
				case Tok.PLUS_ASSIGN: Op.add;
				case Tok.MINUS_ASSIGN: Op.sub;
				case Tok.SHL_ASSIGN: Op.shl;
				case Tok.SAR_ASSIGN: Op.sar;
				case Tok.SHR_ASSIGN: Op.shr;
				case Tok.AND_ASSIGN: Op.and;
				case Tok.XOR_ASSIGN: Op.xor;
				case Tok.OR_ASSIGN: Op.or;
				case _: Op.pow;
			});
			putLValue(lv, Emitter.PUT_KEEP_TOP);
		} else if (op >= Tok.LAND_ASSIGN && op <= Tok.DOUBLE_QUESTION_MARK_ASSIGN) {
			nextToken();
			var lv = getLValue(true, op);
			emitOp(Op.dup);
			if (op == Tok.DOUBLE_QUESTION_MARK_ASSIGN) emitOp(Op.is_undefined_or_null);
			var label1 = emitGoto(op == Tok.LOR_ASSIGN ? Op.if_true : Op.if_false, -1);
			emitOp(Op.drop);
			assignExpr2(flags);
			if (lv.opcode == Op.scope_get_var && atomName(lv.name) == name0) setObjectName(name0);
			emitOp(switch lv.depth {
				case 0: Op.dup;
				case 1: Op.insert2;
				case 2: Op.insert3;
				case _: Op.insert4;
			});
			putLValue(lv, Emitter.PUT_NOKEEP_DEPTH);
			var label2 = emitGoto(Op.goto_, -1);
			emitLabel(label1);
			// (the place's operands under the value)
			for (_ in 0...lv.depth) emitOp(Op.nip);
			emitLabel(label2);
		}
	}

	function expr2(flags:Int) {
		var comma = false;
		while (true) {
			assignExpr2(flags);
			// (a, b is no place to assign to)
			if (comma) fd.lastOpcodePos = -1;
			if (tok != 44) break;
			comma = true;
			nextToken();
			emitOp(Op.drop);
		}
	}

	inline function expr() expr2(PF_IN_ACCEPTED);

	// ---- statements

	function block() {
		expect(123);
		if (tok != 125) {
			pushScope();
			while (tok != 125) statementOrDecl(DECL_MASK_ALL);
			popScope();
		}
		nextToken();
	}

	function varDecl(flags:Int, kind:Int) {
		while (true) {
			if (tok == Tok.IDENT) {
				if (reservedIdent) reservedIdentifier();
				var name = str;
				if (name == "let" && (kind == Tok.LET || kind == Tok.CONST)) fail("'let' is not a valid lexical identifier");
				nextToken();
				defineName(name, kind);
				if (tok == 61) {
					nextToken();
					assignExpr2(flags);
					setObjectName(name);
					emitScope(kind == Tok.VAR ? Op.scope_put_var : Op.scope_put_var_init, name, fd.scopeLevel);
				} else {
					if (kind == Tok.CONST) fail("missing initializer for const variable");
					if (kind == Tok.LET) {
						// (a let without a value is undefined from here)
						emitOp(Op.undefined);
						emitScope(Op.scope_put_var_init, name, fd.scopeLevel);
					}
				}
			} else if ((tok == 91 || tok == 123) && skipParens(false) == 61) {
				emitOp(Op.undefined);
				destructuringElement(kind, false, true, skipBits & SKIP_HAS_ELLIPSIS, true);
			} else fail("variable name expected");
			if (tok != 44) break;
			nextToken();
		}
	}

	function isLabel():Bool return tok == Tok.IDENT && !reservedIdent && peekToken(false) == 58;

	// whether `let` here starts a declaration (sloppy code: in strict code it is a keyword)
	function isLet(declMask:Int):Bool {
		if (!isPseudo("let")) return false;
		var tp = tokPos, lp = lastPos, lf = gotLf, res = false;
		nextToken();
		if (tok == 91) res = true;
		else if (tok == 123 || tok == Tok.IDENT && !reservedIdent || tok == Tok.LET || tok == Tok.YIELD || tok == Tok.AWAIT)
			res = !gotLf || declMask & DECL_MASK_OTHER != 0;
		seekPos(tp, lp, lf);
		return res;
	}

	function forInOf(labelName:String, isAsync:Bool) {
		var blockScope = fd.scopeLevel;
		var labelCont = newLabel(), labelBody = newLabel(), labelBreak = newLabel(), labelNext = newLabel();
		// (the variables the loop's head declares)
		pushScope();
		var be = pushBreakEntry(labelName, labelBreak, labelCont, 1);
		be.scopeLevel = blockScope;
		var labelExpr = emitGoto(Op.goto_, -1);
		emitLabel(labelBody);
		var kind = isLet(DECL_MASK_OTHER) ? Tok.LET : tok;
		var varName:String = null, hasDestructuring = false;
		if (kind == Tok.VAR || kind == Tok.LET || kind == Tok.CONST) {
			nextToken();
			if (!(tok == Tok.IDENT && !reservedIdent)) {
				if (tok == 91 || tok == 123) {
					destructuringElement(kind, false, true, -1, false);
					hasDestructuring = true;
				} else fail("variable name expected");
			} else {
				varName = str;
				nextToken();
				defineName(varName, kind);
				emitScope(kind == Tok.VAR ? Op.scope_put_var : Op.scope_put_var_init, varName, fd.scopeLevel);
			}
		} else if (!isAsync && isPseudo("async") && peekToken(false) == Tok.IDENT && {
			var tp = tokPos, lp = lastPos, lf = gotLf;
			nextToken();
			var of = isPseudo("of");
			seekPos(tp, lp, lf);
			of;
		}) fail("'for of' expression cannot start with 'async'");
		else {
			var after = tok == 91 || tok == 123 ? skipParens(false) : 0;
			if (after == Tok.IN || after == TOK_OF) destructuringElement(0, false, true, skipBits & SKIP_HAS_ELLIPSIS, true);
			else {
				postfixExpr(PF_POSTFIX_CALL);
				var lv = getLValue(false, Tok.FOR);
				putLValue(lv, Emitter.PUT_NOKEEP_BOTTOM);
			}
		}
		emitGoto(Op.goto_, labelNext);
		emitLabel(labelExpr);
		var hasInitializer = false;
		if (tok == 61) {
			// (for (var x = 1 in o): sloppy code's alone)
			hasInitializer = true;
			nextToken();
			assignExpr2(0);
			if (varName != null) emitScope(Op.scope_put_var, varName, fd.scopeLevel);
		}
		var isForOf = false;
		if (isPseudo("of")) {
			be.hasIterator = isForOf = true;
			be.isAsyncIterator = isAsync;
			be.dropCount += 2;
			if (hasInitializer) fail("a declaration in the head of a for-of loop can't have an initializer");
		} else if (tok == Tok.IN) {
			if (isAsync) fail("'for await' loop should be used with 'of'");
			if (hasInitializer && (kind != Tok.VAR || fd.strict || hasDestructuring)) fail("a declaration in the head of a for-in loop can't have an initializer");
		} else fail("expected 'of' or 'in' in for control expression");
		nextToken();
		if (isForOf) assignExpr();
		else expr();
		// (the head's variables are closed once the expression is evaluated: closures made in it hold them uninitialized)
		closeScopes(fd.scopeLevel, blockScope);
		emitOp(isForOf ? (isAsync ? Op.for_await_of_start : Op.for_of_start) : Op.for_in_start);
		emitGoto(Op.goto_, labelCont);
		expect(41);
		emitLabel(labelNext);
		statement();
		closeScopes(fd.scopeLevel, blockScope);
		emitLabel(labelCont);
		if (isForOf) {
			if (isAsync) {
				// iter next catch_offset -> iter next catch_offset result
				emitOp(Op.for_await_of_next);
				emitOp(Op.await_);
				emitOp(Op.iterator_get_value_done);
			} else {
				emitOp(Op.for_of_next);
				emitInt(0);
			}
		} else emitOp(Op.for_in_next);
		// on the stack: the enumeration, the value, whether it is over
		emitGoto(Op.if_false, labelBody);
		emitOp(Op.drop);
		emitLabel(labelBreak);
		// (left by break: closed; over: its iterator is undefined by now, nothing to close)
		if (isForOf) emitIteratorClose(isAsync, false);
		else emitOp(Op.drop);
		popBreakEntry();
		popScope();
	}

	function statement() statementOrDecl(0);

	function statementOrDecl(declMask:Int) {
		var labelName:String = null;
		if (isLabel()) {
			labelName = str;
			var be = fd.topBreak;
			while (be != null) {
				if (be.labelName == labelName) fail("duplicate label name");
				be = be.prev;
			}
			nextToken();
			expect(58);
			if (tok != Tok.FOR && tok != Tok.DO && tok != Tok.WHILE) {
				// (a labelled statement that is no loop)
				var labelBreak = newLabel();
				var be = pushBreakEntry(labelName, labelBreak, -1, 0);
				be.isRegularStmt = true;
				statementOrDecl(!fd.strict && declMask & DECL_MASK_FUNC_WITH_LABEL != 0 ? DECL_MASK_FUNC | DECL_MASK_FUNC_WITH_LABEL : 0);
				emitLabel(labelBreak);
				popBreakEntry();
				return;
			}
		}
		var t = tok;
		emitPos(tokPos);
		if (t == Tok.IDENT) {
			if (reservedIdent) reservedIdentifier();
			if (isLet(declMask)) t = Tok.LET;
			else if (isPseudo("async") && peekToken(true) == Tok.FUNCTION) {
				if (declMask & DECL_MASK_OTHER == 0) fail("function declarations can't appear in single-statement context");
				functionDecl(FuncType.VAR, FuncKind.NORMAL, null, tokPos);
				return;
			}
		}
		switch t {
			case 123:
				block();
			case Tok.RETURN:
				if (fd.isEval) fail("return not in a function");
				if (fd.funcType == FuncType.CLASS_STATIC_INIT) fail("return in a static initializer block");
				nextToken();
				if (tok != 59 && tok != 125 && tok != Tok.EOF && !gotLf) {
					expr();
					emitReturn(true);
				} else emitReturn(false);
				expectSemi();
			case Tok.THROW:
				nextToken();
				if (gotLf) fail("line terminator not allowed after throw");
				expr();
				emitOp(Op.throw_);
				expectSemi();
			case Tok.LET | Tok.CONST | Tok.VAR:
				if (t != Tok.VAR && declMask & DECL_MASK_OTHER == 0) fail("lexical declarations can't appear in single-statement context");
				nextToken();
				varDecl(PF_IN_ACCEPTED, t);
				expectSemi();
			case Tok.IF:
				nextToken();
				// (a scope of its own: let f; if (1) function f() {})
				pushScope();
				setEvalRetUndefined();
				exprParen();
				var label1 = emitGoto(Op.if_false, -1);
				var mask = fd.strict ? 0 : DECL_MASK_FUNC;
				statementOrDecl(mask);
				if (tok == Tok.ELSE) {
					var label2 = emitGoto(Op.goto_, -1);
					nextToken();
					emitLabel(label1);
					statementOrDecl(mask);
					label1 = label2;
				}
				emitLabel(label1);
				popScope();
			case Tok.WHILE:
				var labelCont = newLabel(), labelBreak = newLabel();
				pushBreakEntry(labelName, labelBreak, labelCont, 0);
				nextToken();
				setEvalRetUndefined();
				emitLabel(labelCont);
				exprParen();
				emitGoto(Op.if_false, labelBreak);
				statement();
				emitGoto(Op.goto_, labelCont);
				emitLabel(labelBreak);
				popBreakEntry();
			case Tok.DO:
				var labelCont = newLabel(), labelBreak = newLabel(), label1 = newLabel();
				pushBreakEntry(labelName, labelBreak, labelCont, 0);
				nextToken();
				emitLabel(label1);
				setEvalRetUndefined();
				statement();
				emitLabel(labelCont);
				expect(Tok.WHILE);
				exprParen();
				// (the semicolon after do-while may be left out anywhere)
				if (tok == 59) nextToken();
				emitGoto(Op.if_true, label1);
				emitLabel(labelBreak);
				popBreakEntry();
			case Tok.FOR:
				forStatement(labelName);
			case Tok.BREAK | Tok.CONTINUE:
				var isCont = t == Tok.CONTINUE;
				nextToken();
				var label:String = !gotLf && tok == Tok.IDENT && !reservedIdent ? str : null;
				emitBreak(label, isCont);
				if (label != null) nextToken();
				expectSemi();
			case Tok.SWITCH:
				switchStatement(labelName);
			case Tok.TRY:
				tryStatement();
			case 59:
				nextToken();
			case Tok.WITH:
				if (fd.strict) fail("invalid keyword: with");
				nextToken();
				exprParen();
				pushScope();
				// (its object in a variable of its scope: the names inside are looked for on it first, Resolve)
				var withIdx = addScopeVar(Emitter.WITH, VarKind.NORMAL);
				emitOp(Op.to_object);
				emitOp(Op.put_loc);
				emitInt(withIdx);
				setEvalRetUndefined();
				fd.inWith++;
				statement();
				fd.inWith--;
				popScope();
			case Tok.FUNCTION:
				if (declMask & DECL_MASK_FUNC == 0) fail("function declarations can't appear in single-statement context");
				if (declMask & DECL_MASK_OTHER == 0 && peekToken(false) == 42) fail("function declarations can't appear in single-statement context");
				functionDecl(FuncType.VAR, FuncKind.NORMAL, null, tokPos);
			case Tok.CLASS:
				if (declMask & DECL_MASK_OTHER == 0) fail("class declarations can't appear in single-statement context");
				classDecl(false);
			case Tok.DEBUGGER:
				nextToken();
				expectSemi();
			case Tok.ENUM | Tok.EXPORT | Tok.EXTENDS:
				unexpected();
			case _:
				expr();
				if (fd.evalRetIdx >= 0) {
					// (the value eval returns)
					emitOp(Op.put_loc);
					emitInt(fd.evalRetIdx);
				} else emitOp(Op.drop);
				expectSemi();
		}
	}

	function forStatement(labelName:String) {
		nextToken();
		setEvalRetUndefined();
		var bits = 0, isAsync = false;
		if (tok == 40) {
			skipParens(false);
			bits = skipBits;
		} else if (tok == Tok.AWAIT) {
			if (fd.module != null) fd.funcKind |= FuncKind.ASYNC;
			if (fd.funcKind & FuncKind.ASYNC == 0) fail("for await is only valid in asynchronous functions");
			isAsync = true;
			nextToken();
		}
		expect(40);
		if (isAsync || bits & SKIP_HAS_SEMI == 0) return forInOf(labelName, isAsync);
		var blockScope = fd.scopeLevel;
		// (the variables the head declares, each iteration its own)
		pushScope();
		var forScope = fd.scopeLevel;
		if (tok != 59) {
			var kind = isLet(DECL_MASK_OTHER) ? Tok.LET : tok;
			if (kind == Tok.VAR || kind == Tok.LET || kind == Tok.CONST) {
				nextToken();
				varDecl(0, kind);
			} else {
				expr2(0);
				emitOp(Op.drop);
			}
			// (closures made by the head keep its values as they were)
			closeScopes(fd.scopeLevel, blockScope);
		}
		expect(59);
		var labelTest = newLabel(), labelCont = newLabel(), labelBreak = newLabel();
		pushBreakEntry(labelName, labelBreak, labelCont, 0);
		emitLabel(labelTest);
		if (tok != 59) {
			expr();
			emitGoto(Op.if_false, labelBreak);
		}
		expect(59);
		var updateCode:Array<Int> = null;
		if (tok != 41) {
			var start = fd.code.length;
			var savedLastOp = fd.lastOpcodePos;
			var savedLastPos = fd.lastPosAt;
			fd.lastOpcodePos = -1;
			fd.lastPosAt = -1;
			expr();
			emitOp(Op.drop);
			updateCode = fd.code.slice(start);
			fd.code.resize(start);
			fd.lastOpcodePos = savedLastOp;
			fd.lastPosAt = savedLastPos;
		}
		expect(41);
		statement();
		emitLabel(labelCont);
		// (each iteration's variables its own: copied before the step, also after continue)
		emitOp(Op.leave_scope);
		emitInt(forScope);
		if (updateCode != null) {
			for (w in updateCode) fd.code.push(w);
			fd.lastOpcodePos = -1;
			fd.lastPosAt = -1;
		}
		emitGoto(Op.goto_, labelTest);
		emitLabel(labelBreak);
		popBreakEntry();
		popScope();
	}

	function switchStatement(labelName:String) {
		nextToken();
		setEvalRetUndefined();
		exprParen();
		pushScope();
		var labelBreak = newLabel();
		pushBreakEntry(labelName, labelBreak, -1, 1);
		expect(123);
		var defaultPos = -1, labelCase = -1;
		while (tok != 125) {
			if (tok == Tok.CASE) {
				var label1 = -1;
				// (falling into this case from the one before: past its test)
				if (labelCase >= 0) label1 = emitGoto(Op.goto_, -1);
				emitLabel(labelCase);
				labelCase = -1;
				while (true) {
					nextToken();
					emitOp(Op.dup);
					expr();
					expect(58);
					emitOp(Op.strict_eq);
					if (tok == Tok.CASE) label1 = emitGoto(Op.if_true, label1);
					else {
						labelCase = emitGoto(Op.if_false, -1);
						emitLabel(label1);
						break;
					}
				}
			} else if (tok == Tok.DEFAULT) {
				nextToken();
				expect(58);
				if (defaultPos >= 0) fail("duplicate default");
				if (labelCase < 0) labelCase = emitGoto(Op.goto_, -1);
				// (a label of no number yet: the last test's, known when the switch ends)
				emitOp(Op.label);
				emitInt(0);
				defaultPos = fd.code.length - 1;
				fd.lastOpcodePos = -1;
			} else {
				if (labelCase < 0) fail("invalid switch statement");
				statementOrDecl(DECL_MASK_ALL);
			}
		}
		expect(125);
		if (defaultPos >= 0) {
			if (labelCase < 0) labelCase = newLabel();
			fd.code[defaultPos] = labelCase;
			fd.labels[labelCase] = defaultPos + 1;
		} else emitLabel(labelCase);
		emitLabel(labelBreak);
		// (the value switched on)
		emitOp(Op.drop);
		popBreakEntry();
		popScope();
	}

	function tryStatement() {
		setEvalRetUndefined();
		nextToken();
		var labelCatch = newLabel(), labelCatch2 = newLabel(), labelFinally = newLabel(), labelEnd = newLabel();
		emitGoto(Op.catch_, labelCatch);
		var be = pushBreakEntry(null, -1, -1, 1);
		be.labelFinally = labelFinally;
		block();
		popBreakEntry();
		if (isLiveCode()) {
			// (the catch offset, then a value in a returned one's place)
			emitOp(Op.drop);
			emitOp(Op.undefined);
			emitGoto(Op.gosub, labelFinally);
			emitOp(Op.drop);
			emitGoto(Op.goto_, labelEnd);
		}
		if (tok == Tok.CATCH) {
			nextToken();
			// (the catch's variable: its scope entered from the throw, its cell made there)
			emitLabel(labelCatch);
			pushScope();
			if (tok == 123) emitOp(Op.drop);
			else {
				expect(40);
				if (!(tok == Tok.IDENT && !reservedIdent)) {
					if (tok == 91 || tok == 123) destructuringElement(Tok.LET, false, true, -1, true);
					else fail("identifier expected");
				} else {
					var name = str;
					nextToken();
					defineName(name, Tok.CATCH);
					emitScope(Op.scope_put_var, name, fd.scopeLevel);
				}
				expect(41);
			}
			emitGoto(Op.catch_, labelCatch2);
			// (the catch's block)
			pushScope();
			be = pushBreakEntry(null, -1, -1, 1);
			be.labelFinally = labelFinally;
			block();
			popBreakEntry();
			popScope();
			popScope();
			if (isLiveCode()) {
				emitOp(Op.drop);
				emitOp(Op.undefined);
				emitGoto(Op.gosub, labelFinally);
				emitOp(Op.drop);
				emitGoto(Op.goto_, labelEnd);
			}
			// (thrown in the catch block: the finally block runs, then it is thrown on)
			emitLabel(labelCatch2);
			emitGoto(Op.gosub, labelFinally);
			emitOp(Op.throw_);
		} else if (tok == Tok.FINALLY) {
			emitLabel(labelCatch);
			emitGoto(Op.gosub, labelFinally);
			emitOp(Op.throw_);
		} else fail("expecting catch or finally");
		emitLabel(labelFinally);
		if (tok == Tok.FINALLY) {
			var saved = fd.evalRetIdx;
			nextToken();
			// on the stack: the value returned, where gosub came from
			pushBreakEntry(null, -1, -1, 2);
			// (a finally block that ends normally leaves eval's value as the try's)
			if (fd.evalRetIdx >= 0) fd.evalRetIdx = Emitter.addVar(fd, Emitter.RET);
			block();
			fd.evalRetIdx = saved;
			popBreakEntry();
		}
		emitOp(Op.ret);
		emitLabel(labelEnd);
	}

	function sourceElement() {
		if (tok == Tok.FUNCTION || isPseudo("async") && peekToken(true) == Tok.FUNCTION)
			functionDecl(FuncType.STATEMENT, FuncKind.NORMAL, null, tokPos);
		else if (tok == Tok.EXPORT && fd.module != null) parseExport();
		else if (tok == Tok.IMPORT && fd.module != null && {
			var t = peekToken(false);
			t != 40 && t != 46;
		}) parseImport();
		else statementOrDecl(DECL_MASK_ALL);
	}

	// ---- functions

	// the directives a body starts with ("use strict"); the body is parsed from its start again after
	function directives() {
		if (tok != Tok.STRING) return;
		var tp = tokPos, lp = lastPos, lf = gotLf;
		while (tok == Tok.STRING) {
			var isUseStrict = (pos - tokPos == 12) && src.substring(tokPos + 1, pos - 1) == "use strict";
			nextToken();
			var over = false;
			switch tok {
				case 59:
					nextToken();
				case 125 | Tok.EOF:
				case Tok.NUMBER | Tok.STRING | Tok.TEMPLATE | Tok.IDENT | Tok.REGEXP | Tok.DEC | Tok.INC | Tok.NULL | Tok.FALSE | Tok.TRUE | Tok.IF | Tok.RETURN
					| Tok.VAR | Tok.THIS | Tok.DELETE | Tok.TYPEOF | Tok.NEW | Tok.DO | Tok.WHILE | Tok.FOR | Tok.SWITCH | Tok.THROW | Tok.TRY | Tok.FUNCTION
					| Tok.DEBUGGER | Tok.WITH | Tok.CLASS | Tok.CONST | Tok.ENUM | Tok.EXPORT | Tok.IMPORT | Tok.SUPER | Tok.INTERFACE | Tok.LET | Tok.PACKAGE
					| Tok.PRIVATE | Tok.PROTECTED | Tok.PUBLIC | Tok.STATIC:
					// (a semicolon where the line ends)
					if (!gotLf) over = true;
				case _:
					over = true;
			}
			if (over) break;
			if (isUseStrict) {
				fd.hasUseStrict = true;
				fd.strict = true;
			}
		}
		seekPos(tp, lp, lf);
	}

	function checkFunctionNames(f:FunctionDef, funcName:String) {
		if (f.strict) {
			if (!f.hasSimpleParameterList && f.hasUseStrict) fail("\"use strict\" not allowed in function with default or destructuring parameter");
			if (funcName == "eval" || funcName == "arguments") fail("invalid function name in strict code");
			for (a in f.args) if (a.name == "eval" || a.name == "arguments") fail("invalid argument name in strict code");
		}
		if (f.strict || !f.hasSimpleParameterList || f.funcType == FuncType.ARROW || f.funcType == FuncType.METHOD) {
			for (i in 0...f.args.length) {
				var name = f.args[i].name;
				if (name == null) continue;
				for (j in 0...i) if (f.args[j].name == name) fail("duplicate argument names not allowed in this context");
				// (a destructuring parameter's variable of the same name)
				for (v in f.vars) if (v.name == name && v.scopeLevel == 0) fail("duplicate argument names not allowed in this context");
			}
		}
	}

	// a function from its `function` (or its parameters: a method, an arrow)
	// to its end, as a constant of the function around it, and what that
	// one does with it: a value on the stack, or a variable's.
	function functionDecl(funcType:Int, funcKind:Int, funcName:String, start:Int) {
		var outer = fd, lexicalFuncIdx = -1;
		if (funcType == FuncType.STATEMENT || funcType == FuncType.VAR || funcType == FuncType.EXPR) {
			if (funcKind == FuncKind.NORMAL && isPseudo("async") && peekToken(true) != TOK_LF) {
				nextToken();
				funcKind = FuncKind.ASYNC;
			}
			nextToken();
			if (tok == 42) {
				nextToken();
				funcKind |= FuncKind.GENERATOR;
			}
			if (tok == Tok.IDENT) {
				if (reservedIdent || str == "yield" && funcType == FuncType.EXPR && funcKind & FuncKind.GENERATOR != 0
					|| str == "await" && funcType == FuncType.EXPR && funcKind & FuncKind.ASYNC != 0) reservedIdentifier();
			}
			if (tok == Tok.IDENT) {
				funcName = str;
				nextToken();
			} else if (defaultFunction) funcName = DEFAULT;
			else if (funcType != FuncType.EXPR) fail("function name expected");
		}
		// (a module's top-level function names are lexical: declared once)
		if (funcType == FuncType.STATEMENT && fd.module != null && findGlobalVar(funcName) != null) fail("invalid redefinition of lexical identifier");
		if (funcType == FuncType.VAR) {
			// (a function declared in a block: a lexical name, made where the block is entered)
			lexicalFuncIdx = defineVar(funcName, funcKind != FuncKind.NORMAL ? Emitter.DEF_NEW_FUNCTION_DECL : Emitter.DEF_FUNCTION_DECL);
		}
		var isExpr = funcType != FuncType.STATEMENT && funcType != FuncType.VAR;
		var f = fd = new FunctionDef(outer, false, isExpr);
		f.funcName = funcName == null ? "" : funcName == DEFAULT ? "default" : funcName;
		f.sourceStart = start;
		f.hasPrototype = (funcType == FuncType.STATEMENT || funcType == FuncType.VAR || funcType == FuncType.EXPR) && funcKind == FuncKind.NORMAL;
		f.hasHomeObject = funcType == FuncType.METHOD || funcType == FuncType.GETTER || funcType == FuncType.SETTER
			|| funcType == FuncType.CLASS_CONSTRUCTOR || funcType == FuncType.DERIVED_CLASS_CONSTRUCTOR;
		f.hasArgumentsBinding = funcType != FuncType.ARROW && funcType != FuncType.CLASS_STATIC_INIT;
		f.hasThisBinding = funcType != FuncType.ARROW;
		f.isDerivedClassConstructor = funcType == FuncType.DERIVED_CLASS_CONSTRUCTOR;
		if (funcType == FuncType.ARROW) {
			f.newTargetAllowed = outer.newTargetAllowed;
			f.superCallAllowed = outer.superCallAllowed;
			f.superAllowed = outer.superAllowed;
			f.argumentsAllowed = outer.argumentsAllowed;
		} else if (funcType == FuncType.CLASS_STATIC_INIT) {
			f.newTargetAllowed = true;
			f.superAllowed = true;
		} else {
			f.newTargetAllowed = true;
			f.superCallAllowed = f.isDerivedClassConstructor;
			f.superAllowed = f.hasHomeObject;
			f.argumentsAllowed = true;
		}
		f.funcKind = funcKind;
		f.funcType = funcType;
		if (funcType == FuncType.CLASS_CONSTRUCTOR || funcType == FuncType.DERIVED_CLASS_CONSTRUCTOR) emitOp(Op.check_ctor);
		if (funcType == FuncType.CLASS_CONSTRUCTOR) emitClassFieldInit();

		// the parameters
		var hasOptArg = false;
		if (funcType == FuncType.ARROW && tok == Tok.IDENT) {
			if (reservedIdent) reservedIdentifier();
			addArg(str);
			f.definedArgCount = 1;
		} else if (funcType != FuncType.CLASS_STATIC_INIT) {
			if (tok == 40) {
				skipParens(false);
				if (skipBits & SKIP_HAS_ASSIGNMENT != 0) f.hasParameterExpressions = true;
				nextToken();
			} else expect(40);
			if (f.hasParameterExpressions) {
				// (the parameters' own scope, above nothing)
				f.scopeLevel = -1;
				pushScope();
			}
			while (tok != 41) {
				var rest = false;
				if (tok == Tok.ELLIPSIS) {
					f.hasSimpleParameterList = false;
					rest = true;
					nextToken();
				}
				if (tok == 91 || tok == 123) {
					f.hasSimpleParameterList = false;
					var idx = addArg(null);
					if (rest) {
						emitOp(Op.rest);
						emitInt(idx);
					} else {
						emitOp(Op.get_loc);
						emitInt(idx | FunctionDef.ARG_OFFSET);
					}
					var hasInit = destructuringElement(f.hasParameterExpressions ? Tok.LET : Tok.VAR, true, true, -1, true);
					if (hasInit) hasOptArg = true;
					if (!hasOptArg && !rest) f.definedArgCount++;
				} else if (tok == Tok.IDENT) {
					if (reservedIdent) reservedIdentifier();
					var name = str;
					if (name == "yield" && f.funcKind == FuncKind.GENERATOR) fail("yield is a reserved identifier");
					if (f.hasParameterExpressions) defineName(name, Tok.LET);
					// (a parameter may be a function of the body's, hoisted: its variable is the argument)
					var idx = addArg(name);
					nextToken();
					if (rest) {
						emitOp(Op.rest);
						emitInt(idx);
						if (f.hasParameterExpressions) {
							emitOp(Op.dup);
							emitScope(Op.scope_put_var_init, name, f.scopeLevel);
						}
						emitOp(Op.put_loc);
						emitInt(idx | FunctionDef.ARG_OFFSET);
						hasOptArg = true;
					} else if (tok == 61) {
						f.hasSimpleParameterList = false;
						hasOptArg = true;
						nextToken();
						var label = newLabel();
						emitOp(Op.get_loc);
						emitInt(idx | FunctionDef.ARG_OFFSET);
						emitOp(Op.dup);
						emitOp(Op.undefined);
						emitOp(Op.strict_eq);
						emitGoto(Op.if_false, label);
						emitOp(Op.drop);
						assignExpr();
						setObjectName(name);
						emitOp(Op.dup);
						emitOp(Op.put_loc);
						emitInt(idx | FunctionDef.ARG_OFFSET);
						emitLabel(label);
						emitScope(Op.scope_put_var_init, name, f.scopeLevel);
					} else {
						if (!hasOptArg) f.definedArgCount++;
						if (f.hasParameterExpressions) {
							// (the argument, in the parameters' scope)
							emitOp(Op.get_loc);
							emitInt(idx | FunctionDef.ARG_OFFSET);
							emitScope(Op.scope_put_var_init, name, f.scopeLevel);
						}
					}
				} else fail("missing formal parameter");
				if (rest && tok != 41) fail("missing closing parenthesis after rest parameter");
				if (tok == 41) break;
				expect(44);
			}
			if (funcType == FuncType.GETTER && f.args.length != 0 || funcType == FuncType.SETTER && f.args.length != 1)
				fail("invalid number of arguments for getter or setter");
		}
		if (f.hasParameterExpressions) {
			// (the parameters' variables are the body's too: each copied to a variable of the function)
			var idx = f.scopes[f.scopeLevel].first;
			while (idx >= 0) {
				var vd = f.vars[idx];
				if (vd.scopeLevel != f.scopeLevel) break;
				if (findFuncVar(f, vd.name) < 0) {
					addFuncVar(f, vd.name);
					emitScope(Op.scope_get_var, vd.name, f.scopeLevel);
					emitScope(Op.scope_put_var, vd.name, 0);
				}
				idx = vd.scopeNext;
			}
			emitOp(Op.leave_scope);
			emitInt(f.scopeLevel);
			f.scopeLevel = 0;
			f.scopeFirst = f.scopes[0].first;
		}
		if (funcType != FuncType.CLASS_STATIC_INIT) nextToken();
		// (a generator starts when next is first called: after its parameters)
		if (funcKind == FuncKind.GENERATOR || funcKind == FuncKind.ASYNC_GENERATOR) emitOp(Op.initial_yield);
		f.inFunctionBody = true;
		pushScope();
		f.bodyScope = f.scopeLevel;
		var expression = false;
		if (funcType == FuncType.ARROW) {
			if (tok != Tok.ARROW) unexpected(Tok.ARROW);
			if (gotLf) fail("line terminator not allowed before '=>'");
			nextToken();
			if (tok != 123) {
				checkFunctionNames(f, funcName);
				assignExpr();
				emitOp(funcKind != FuncKind.NORMAL ? Op.return_async : Op.return_);
				f.sourceEnd = lastPos;
				expression = true;
			}
		}
		if (!expression) {
			expect(123);
			directives();
			checkFunctionNames(f, funcName);
			var skipped = allowLazy && outer != null && outer.inWith == 0
				&& !f.hasParameterExpressions && f.hasSimpleParameterList
				&& funcType != FuncType.CLASS_CONSTRUCTOR && funcType != FuncType.DERIVED_CLASS_CONSTRUCTOR && funcType != FuncType.CLASS_STATIC_INIT
				&& skipFunctionBody(f, outer);
			if (!skipped) {
				while (tok != 125) sourceElement();
				f.sourceEnd = pos;
				// (the body's end: the function around it reads what follows)
				fd = outer;
				nextToken();
				fd = f;
				if (isLiveCode()) emitReturn(false);
			}
		}
		fd = outer;
		// (the token after the function was read in it: an identifier may be another word here)
		if (expression && (tok == Tok.IDENT || tok >= Tok.FIRST_KEYWORD && tok <= Tok.LAST_ANY_KEYWORD) && !hasEscape) identToken(str);

		var idx = cpoolAdd(null);
		f.parentCpoolIdx = idx;
		lastFunc = f;
		if (isExpr) {
			// (a class's constructor is made by its define_class)
			if (funcType != FuncType.CLASS_CONSTRUCTOR && funcType != FuncType.DERIVED_CLASS_CONSTRUCTOR) {
				emitOp(Op.fclosure);
				emitInt(idx);
				if (funcName == null) emitAtom(Op.set_name, "");
			}
		} else if (funcType == FuncType.VAR && lexicalFuncIdx != Emitter.GLOBAL) {
			fd.vars[lexicalFuncIdx].funcPoolIdx = idx;
			if (!fd.strict && funcKind == FuncKind.NORMAL) hoist(funcName);
		} else if (funcType == FuncType.VAR) {
			findGlobalVar(funcName).funcPoolIdx = idx;
		} else {
			// (assigned where the function starts)
			var varIdx = defineVar(funcName, Emitter.DEF_VAR);
			if (varIdx == Emitter.GLOBAL) findGlobalVar(funcName).funcPoolIdx = idx;
			else if (varIdx & FunctionDef.ARG_OFFSET != 0) fd.args[varIdx - FunctionDef.ARG_OFFSET].funcPoolIdx = idx;
			else fd.vars[varIdx].funcPoolIdx = idx;
		}
	}


	// (the function functionDecl parsed last)
	var lastFunc:FunctionDef = null;

	// ---- yield

	function yieldExpr(flags:Int) {
		if (fd.funcKind & FuncKind.GENERATOR == 0) fail("unexpected 'yield' keyword");
		if (!fd.inFunctionBody) fail("yield in default expression");
		nextToken();
		var isStar = false;
		if (tok != 59 && tok != 41 && tok != 93 && tok != 125 && tok != 44 && tok != 58 && tok != Tok.EOF && !gotLf) {
			if (tok == 42) {
				isStar = true;
				nextToken();
			}
			assignExpr2(flags);
		} else emitOp(Op.undefined);
		var isAsync = fd.funcKind == FuncKind.ASYNC_GENERATOR;
		if (!isStar) {
			if (isAsync) emitOp(Op.await_);
			emitOp(Op.yield_);
			// (resumed by return: as a return statement here)
			var next = emitGoto(Op.if_false, -1);
			emitReturn(true);
			emitLabel(next);
			return;
		}
		var labelLoop = newLabel(), labelYield = newLabel();
		emitOp(isAsync ? Op.for_await_of_start : Op.for_of_start);
		// (no catch offset: the inner iterator is closed by the code below)
		emitOp(Op.drop);
		emitOp(Op.undefined);
		emitOp(Op.undefined);
		emitLabel(labelLoop);
		emitOp(Op.iterator_next);
		if (isAsync) emitOp(Op.await_);
		emitOp(Op.iterator_check_object);
		emitAtom(Op.get_field2, "done");
		var labelNext = emitGoto(Op.if_true, -1);
		emitLabel(labelYield);
		if (isAsync) {
			emitAtom(Op.get_field, "value");
			emitOp(Op.async_yield_star);
		} else emitOp(Op.yield_star);
		// on the stack: what the generator was resumed with, and how (0 next, 1 return, 2 throw)
		emitOp(Op.dup);
		var labelReturn = emitGoto(Op.if_true, -1);
		emitOp(Op.drop);
		emitGoto(Op.goto_, labelLoop);
		emitLabel(labelReturn);
		pushNumber(2);
		emitOp(Op.strict_eq);
		var labelThrow = emitGoto(Op.if_true, -1);
		// return
		if (isAsync) emitOp(Op.await_);
		emitOp(Op.iterator_call);
		emitInt(0);
		var labelReturn1 = emitGoto(Op.if_true, -1);
		if (isAsync) emitOp(Op.await_);
		emitOp(Op.iterator_check_object);
		emitAtom(Op.get_field2, "done");
		emitGoto(Op.if_false, labelYield);
		emitAtom(Op.get_field, "value");
		emitLabel(labelReturn1);
		emitOp(Op.nip);
		emitOp(Op.nip);
		emitOp(Op.nip);
		emitReturn(true);
		// throw
		emitLabel(labelThrow);
		emitOp(Op.iterator_call);
		emitInt(1);
		var labelThrow1 = emitGoto(Op.if_true, -1);
		if (isAsync) emitOp(Op.await_);
		emitOp(Op.iterator_check_object);
		emitAtom(Op.get_field2, "done");
		emitGoto(Op.if_false, labelYield);
		emitGoto(Op.goto_, labelNext);
		// (no throw method: the iterator closed, then a TypeError)
		emitLabel(labelThrow1);
		emitOp(Op.iterator_call);
		emitInt(2);
		var labelThrow2 = emitGoto(Op.if_true, -1);
		if (isAsync) emitOp(Op.await_);
		emitLabel(labelThrow2);
		emitOp(Op.throw_error);
		emitInt(atom(""));
		emitInt(4);
		emitLabel(labelNext);
		emitAtom(Op.get_field, "value");
		emitOp(Op.nip);
		emitOp(Op.nip);
		emitOp(Op.nip);
	}

	// ---- destructuring

	function checkDuplicateParameter(name:String) {
		for (a in fd.args) if (a.name == name) fail("duplicate parameter names not allowed in this context");
		for (v in fd.vars) if (v.name == name && v.scopeLevel == 0) fail("duplicate parameter names not allowed in this context");
	}

	function destructuringVar(kind:Int, isArg:Bool):String {
		if (!(tok == Tok.IDENT && !reservedIdent) || fd.strict && (str == "eval" || str == "arguments")) fail("invalid destructuring target");
		var name = str;
		if (isArg) checkDuplicateParameter(name);
		nextToken();
		return name;
	}

	// the rest of an iterator as an array: enum_rec xxx -> enum_rec xxx array
	function emitSpreadCode(depth:Int) {
		emitOp(Op.array_from);
		emitInt(0);
		pushNumber(0);
		var next = newLabel();
		emitLabel(next);
		emitOp(Op.for_of_next);
		emitInt(2 + depth);
		var done = emitGoto(Op.if_true, -1);
		emitOp(Op.define_array_el);
		emitOp(Op.inc);
		emitGoto(Op.goto_, next);
		emitLabel(done);
		emitOp(Op.drop);
		emitOp(Op.drop);
	}

	// a name left out of a rest property: source excludeList (key) -> the same, the key defined in excludeList
	function exclude(name:String) {
		if (name == null) {
			emitOp(Op.perm3);
			emitOp(Op.null_);
			emitOp(Op.define_array_el);
			emitOp(Op.perm3);
		} else {
			emitOp(Op.swap);
			emitOp(Op.null_);
			emitAtom(Op.define_field, name);
			emitOp(Op.swap);
		}
	}

	// a pattern, { ... } or [ ... ]: with `kind` a declaration's (var, let,
	// const), without an assignment's; `hasVal`: the value is on the stack and
	// is taken, else it follows the pattern's = and stays as the expression's.
	// Whether the pattern had an initializer of its own.
	function destructuringElement(kind:Int, isArg:Bool, hasVal:Bool, hasEllipsis:Int, allowInitializer:Bool):Bool {
		if (hasEllipsis < 0) {
			skipParens(false);
			hasEllipsis = skipBits & SKIP_HAS_ELLIPSIS;
		}
		var labelParse = newLabel(), labelAssign = newLabel();
		var startAddr = fd.code.length;
		if (hasVal) {
			emitOp(Op.dup);
			emitOp(Op.undefined);
			emitOp(Op.strict_eq);
			emitGoto(Op.if_true, labelParse);
			emitLabel(labelAssign);
		} else {
			emitGoto(Op.goto_, labelParse);
			emitLabel(labelAssign);
			emitOp(Op.dup);
		}
		var assignAddr = fd.code.length;
		var lexical = kind == Tok.CONST || kind == Tok.LET;
		inline function varTarget(name:String) return new LValue(Op.scope_get_var, fd.scopeLevel, atom(name), 0);
		// (the value's default, and the value stored)
		function setVal(lv:LValue, varName:String) {
			if (kind != 0) {
				defineName(varName, kind);
				lv.scope = fd.scopeLevel;
			}
			if (tok == 61) {
				emitOp(Op.dup);
				emitOp(Op.undefined);
				emitOp(Op.strict_eq);
				var hasValue = emitGoto(Op.if_false, -1);
				nextToken();
				emitOp(Op.drop);
				assignExpr();
				if (lv.opcode == Op.scope_get_var) setObjectName(atomName(lv.name));
				emitLabel(hasValue);
			}
			putLValue(lv, Emitter.PUT_NOKEEP_DEPTH, lexical);
		}
		if (tok == 123) {
			nextToken();
			// (a value that is no object is an error)
			emitOp(Op.to_object);
			if (hasEllipsis != 0) {
				// (the names taken, under the source)
				emitOp(Op.object);
				emitOp(Op.swap);
			}
			while (tok != 125) {
				var lv:LValue, varName:String = null;
				if (tok == Tok.ELLIPSIS) {
					if (hasEllipsis == 0) fail("unexpected ellipsis token");
					nextToken();
					if (kind != 0) {
						varName = destructuringVar(kind, isArg);
						lv = varTarget(varName);
					} else {
						postfixExpr(PF_POSTFIX_CALL);
						lv = getLValue(false, 123);
					}
					if (tok != 125) fail("assignment rest property must be last");
					emitOp(Op.object);
					emitOp(Op.copy_data_properties);
					emitInt(0 | (lv.depth + 1) << 2 | (lv.depth + 2) << 5);
				} else {
					var type = propertyName(false, true, false), name = propName;
					if (type == PROP_IDENT) {
						expect(58);
						var nested = false;
						if (tok == 91 || tok == 123) {
							var after = skipParens(false);
							nested = after == 44 || after == 61 || after == 125;
						}
						if (nested) {
							if (name == null) {
								if (hasEllipsis != 0) {
									emitOp(Op.to_propkey);
									exclude(null);
								}
								emitOp(Op.get_array_el2);
							} else {
								if (hasEllipsis != 0) exclude(name);
								emitAtom(Op.get_field2, name);
							}
							destructuringElement(kind, isArg, true, -1, true);
							if (tok == 125) break;
							expect(44);
							continue;
						}
						if (name == null) {
							emitOp(Op.to_propkey);
							if (hasEllipsis != 0) exclude(null);
							// source prop -> source source prop
							emitOp(Op.dup1);
						} else {
							if (hasEllipsis != 0) exclude(name);
							emitOp(Op.dup);
						}
						if (kind != 0) {
							varName = destructuringVar(kind, isArg);
							lv = varTarget(varName);
						} else {
							postfixExpr(PF_POSTFIX_CALL);
							lv = getLValue(false, 123);
							// (the target's operands under the source)
							if (name == null) switch lv.depth {
								case 1: emitOp(Op.rot3r);
								case 2: emitOp(Op.swap2);
								case 3:
									emitOp(Op.rot5l);
									emitOp(Op.rot5l);
								case _:
							} else switch lv.depth {
								case 1: emitOp(Op.swap);
								case 2: emitOp(Op.rot3l);
								case 3: emitOp(Op.rot4l);
								case _:
							}
						}
						if (name == null) emitOp(Op.get_array_el);
						else emitAtom(Op.get_field, name);
					} else {
						// { a }: the property's name is the variable's
						if (isArg) checkDuplicateParameter(name);
						if (fd.strict && (name == "eval" || name == "arguments")) fail("invalid destructuring target");
						if (hasEllipsis != 0) exclude(name);
						varName = name;
						lv = varTarget(name);
						emitAtom(Op.get_field2, name);
					}
				}
				setVal(lv, varName);
				if (tok == 125) break;
				expect(44);
			}
			emitOp(Op.drop);
			if (hasEllipsis != 0) emitOp(Op.drop);
			nextToken();
		} else if (tok == 91) {
			nextToken();
			// (a yield inside may return: the iterator is closed then)
			var be = pushBreakEntry(null, -1, -1, 2);
			be.hasIterator = true;
			emitOp(Op.for_of_start);
			var hasSpread = false;
			while (tok != 93) {
				if (tok == Tok.ELLIPSIS) {
					nextToken();
					if (tok == 44 || tok == 93) fail("missing binding pattern...");
					hasSpread = true;
				}
				if (tok == 44) {
					// (a hole: the value skipped)
					emitOp(Op.for_of_next);
					emitInt(0);
					emitOp(Op.drop);
					emitOp(Op.drop);
				} else {
					var nested = false, after = 0;
					if (tok == 91 || tok == 123) {
						after = skipParens(false);
						nested = after == 44 || after == 61 || after == 93;
					}
					if (nested) {
						var bits = skipBits;
						if (hasSpread) {
							if (after == 61) fail("rest element cannot have a default value");
							emitSpreadCode(0);
						} else {
							emitOp(Op.for_of_next);
							emitInt(0);
							emitOp(Op.drop);
						}
						destructuringElement(kind, isArg, true, bits & SKIP_HAS_ELLIPSIS, true);
					} else {
						var lv:LValue, varName:String = null;
						if (kind != 0) {
							varName = destructuringVar(kind, isArg);
							defineName(varName, kind);
							lv = varTarget(varName);
						} else {
							postfixExpr(PF_POSTFIX_CALL);
							lv = getLValue(false, 91);
						}
						if (hasSpread) emitSpreadCode(lv.depth);
						else {
							emitOp(Op.for_of_next);
							emitInt(lv.depth);
							emitOp(Op.drop);
						}
						if (tok == 61 && !hasSpread) {
							emitOp(Op.dup);
							emitOp(Op.undefined);
							emitOp(Op.strict_eq);
							var hasValue = emitGoto(Op.if_false, -1);
							nextToken();
							emitOp(Op.drop);
							assignExpr();
							if (lv.opcode == Op.scope_get_var) setObjectName(atomName(lv.name));
							emitLabel(hasValue);
						}
						putLValue(lv, Emitter.PUT_NOKEEP_DEPTH, lexical);
					}
				}
				if (tok == 93) break;
				if (hasSpread) fail("rest element must be the last one");
				expect(44);
			}
			// (an iterator that ended is undefined by now: nothing to close)
			emitOp(Op.iterator_close);
			popBreakEntry();
			nextToken();
		} else fail("invalid assignment syntax");
		if (tok == 61 && allowInitializer) {
			var labelDone = emitGoto(Op.goto_, -1);
			nextToken();
			emitLabel(labelParse);
			if (hasVal) emitOp(Op.drop);
			assignExpr();
			emitGoto(Op.goto_, labelAssign);
			emitLabel(labelDone);
			return true;
		}
		if (!hasVal) fail("too complicated destructuring expression");
		// (no initializer: the test for one is not needed)
		for (i in startAddr...assignAddr) fd.code[i] = Op.nop;
		return false;
	}

	// ---- classes

	static inline var CLASS_FIELDS_INIT = "<class_fields_init>";

	// a constructor's start (a derived one's: after super returns): the class's fields set on this
	function emitClassFieldInit() {
		emitScope(Op.scope_get_var, CLASS_FIELDS_INIT, fd.scopeLevel);
		// (a class without fields has no initializer)
		emitOp(Op.dup);
		var next = emitGoto(Op.if_false, -1);
		emitScope(Op.scope_get_var, Emitter.THIS, 0);
		emitOp(Op.swap);
		emitOp(Op.call_method);
		emitInt(0);
		emitLabel(next);
		emitOp(Op.drop);
	}

	function classDefaultCtor(hasSuper:Bool):FunctionDef {
		var outer = fd;
		var f = fd = new FunctionDef(outer, false, false);
		f.hasHomeObject = true;
		f.superAllowed = true;
		f.hasThisBinding = true;
		f.newTargetAllowed = true;
		pushScope();
		f.bodyScope = f.scopeLevel;
		if (hasSuper) {
			f.isDerivedClassConstructor = true;
			f.superCallAllowed = true;
			f.argumentsAllowed = true;
			f.hasArgumentsBinding = true;
			f.funcType = FuncType.DERIVED_CLASS_CONSTRUCTOR;
			emitOp(Op.init_ctor);
			emitScope(Op.scope_put_var_init, Emitter.THIS, 0);
			emitClassFieldInit();
		} else {
			f.funcType = FuncType.CLASS_CONSTRUCTOR;
			emitOp(Op.check_ctor);
			emitClassFieldInit();
		}
		emitReturn(false);
		fd = outer;
		f.parentCpoolIdx = cpoolAdd(null);
		return f;
	}

	function addPrivateClassField(name:String, kind:Int, isStatic:Bool):Int {
		var idx = addScopeVar(name, kind);
		var vd = fd.vars[idx];
		vd.isLexical = true;
		vd.isConst = true;
		vd.isStaticPrivate = isStatic;
		return idx;
	}

	function findPrivateClassField(name:String, scope:Int):Int {
		var idx = fd.scopes[scope].first;
		while (idx >= 0) {
			var vd = fd.vars[idx];
			if (vd.scopeLevel != scope) break;
			if (vd.name == name) return idx;
			idx = vd.scopeNext;
		}
		return -1;
	}

	// the function that sets a class's fields (its instances', or its own static ones): started
	function classInitStart(cf:ClassFields) {
		var outer = fd;
		var f = new FunctionDef(outer, false, false);
		f.hasHomeObject = true;
		f.hasThisBinding = true;
		f.newTargetAllowed = true;
		f.superAllowed = true;
		f.funcType = FuncType.METHOD;
		f.inFunctionBody = true;
		cf.fd = f;
		fd = f;
		if (!cf.isStatic) {
			// (the class's brand on the new instance, where it has private methods: known when the class ends)
			emitOp(Op.push_false);
			cf.brandPushPos = f.lastOpcodePos;
			var label = emitGoto(Op.if_false, -1);
			emitScope(Op.scope_get_var, Emitter.THIS, 0);
			emitScope(Op.scope_get_var, Emitter.HOME_OBJECT, 0);
			emitOp(Op.add_brand);
			emitLabel(label);
		}
		fd = outer;
	}

	function classInitEnd(cf:ClassFields) {
		var outer = fd;
		fd = cf.fd;
		emitOp(Op.return_undef);
		fd = outer;
		var idx = cpoolAdd(null);
		cf.fd.parentCpoolIdx = idx;
		emitOp(Op.fclosure);
		emitInt(idx);
		emitOp(Op.set_home_object);
	}

	function classDecl(isExpr:Bool) {
		var f = fd, classStart = tokPos;
		// (a class is strict code)
		var savedStrict = f.strict;
		f.strict = true;
		classDepth++;
		nextToken();
		var className:String = null;
		if (tok == Tok.IDENT) {
			if (reservedIdent) reservedIdentifier();
			className = str;
			nextToken();
		} else if (!isExpr) fail("class statement requires a name");
		var classVarName = isExpr ? null : className;
		pushScope();
		var flags = 0;
		if (tok == Tok.EXTENDS) {
			flags = 1;
			nextToken();
			postfixExpr(PF_POSTFIX_CALL);
		} else emitOp(Op.undefined);
		// (the class's name inside it: a constant)
		if (className != null) defineVar(className, Emitter.DEF_CONST);
		expect(123);
		// (this scope has the private names)
		pushScope();
		emitOp(Op.push_const);
		var ctorCpoolOffset = f.code.length;
		emitInt(0);
		emitOp(Op.define_class);
		emitInt(atom(className == null ? "" : className));
		emitInt(flags);
		var defineClassOffset = f.lastOpcodePos;
		var fields = [new ClassFields(false), new ClassFields(true)];
		var ctor:FunctionDef = null;
		while (tok != 125) {
			if (tok == 59) {
				nextToken();
				continue;
			}
			var isStatic = false;
			if (tok == Tok.STATIC) {
				var next = peekToken(false);
				if (!(next == 59 || next == 125 || next == 40 || next == 61)) isStatic = true;
			}
			var type = -1, name:String = null;
			if (isStatic) {
				nextToken();
				if (tok == 123) {
					// static { ... }: a function of the static initializer, called with the class
					var cf = fields[1];
					if (cf.fd == null) classInitStart(cf);
					fd = cf.fd;
					functionDecl(FuncType.CLASS_STATIC_INIT, FuncKind.NORMAL, null, tokPos);
					pushScope();
					emitScope(Op.scope_get_var, Emitter.THIS, 0);
					emitOp(Op.swap);
					emitOp(Op.call_method);
					emitInt(0);
					emitOp(Op.drop);
					popScope();
					fd = f;
					continue;
				}
				// (a field named static)
				if (tok == 59 || tok == 61) {
					isStatic = false;
					name = "static";
					type = PROP_IDENT;
				}
			}
			if (isStatic) emitOp(Op.swap);
			var start = tokPos;
			if (type < 0) {
				type = propertyName(true, false, true);
				name = propName;
			}
			var isPrivate = type & PROP_PRIVATE != 0;
			type &= ~PROP_PRIVATE;
			if (name == "constructor" && !isStatic && type != PROP_IDENT || name == "prototype" && isStatic || name == "#constructor") fail("invalid method name");
			if (type == PROP_GET || type == PROP_SET) {
				var isSet = type == PROP_SET;
				if (isPrivate) {
					var idx = findPrivateClassField(name, f.scopeLevel);
					if (idx >= 0) {
						var k = f.vars[idx].kind, static1 = f.vars[idx].isStaticPrivate;
						if (k == VarKind.PRIVATE_FIELD || k == VarKind.PRIVATE_METHOD || k == VarKind.PRIVATE_GETTER_SETTER
							|| k == (isSet ? VarKind.PRIVATE_SETTER : VarKind.PRIVATE_GETTER)
							|| k == (isSet ? VarKind.PRIVATE_GETTER : VarKind.PRIVATE_SETTER) && isStatic != static1) fail("private class field is already defined");
						f.vars[idx].kind = VarKind.PRIVATE_GETTER_SETTER;
					} else addPrivateClassField(name, isSet ? VarKind.PRIVATE_SETTER : VarKind.PRIVATE_GETTER, isStatic);
					fields[isStatic ? 1 : 0].needBrand = true;
				}
				functionDecl(isSet ? FuncType.SETTER : FuncType.GETTER, FuncKind.NORMAL, null, start);
				if (isPrivate) {
					// (its home object: the brand it checks)
					emitOp(Op.set_home_object);
					if (isSet) {
						var setter = name + "<set>";
						emitScope(Op.scope_put_var_init, setter, f.scopeLevel);
						addPrivateClassField(setter, VarKind.PRIVATE_SETTER, isStatic);
					} else emitScope(Op.scope_put_var_init, name, f.scopeLevel);
				} else {
					if (name == null) emitOp(Op.define_method_computed);
					else emitAtom(Op.define_method, name);
					emitInt(isSet ? 2 : 1);
				}
			} else if (type == PROP_IDENT && tok != 40) {
				// a field
				var cf = fields[isStatic ? 1 : 0], fieldVar:String = null;
				if (name == "constructor" || name == "prototype") fail("invalid field name");
				if (isPrivate) {
					if (findPrivateClassField(name, f.scopeLevel) >= 0) fail("private class field is already defined");
					addPrivateClassField(name, VarKind.PRIVATE_FIELD, isStatic);
					emitAtom(Op.private_symbol, name);
					emitScope(Op.scope_put_var_init, name, f.scopeLevel);
				}
				if (cf.fd == null) classInitStart(cf);
				if (name == null) {
					// (a computed name is evaluated once, where the class is: kept in a variable)
					fieldVar = (isStatic ? "<static_computed_field>" : "<computed_field>") + cf.computedCount;
					defineVar(fieldVar, Emitter.DEF_CONST);
					emitOp(Op.to_propkey);
					emitScope(Op.scope_put_var_init, fieldVar, f.scopeLevel);
				}
				fd = cf.fd;
				emitScope(Op.scope_get_var, Emitter.THIS, 0);
				if (name == null) {
					emitScope(Op.scope_get_var, fieldVar, fd.scopeLevel);
					cf.computedCount++;
				} else if (isPrivate) emitScope(Op.scope_get_var, name, fd.scopeLevel);
				if (tok == 61) {
					nextToken();
					assignExpr();
				} else emitOp(Op.undefined);
				if (isPrivate) {
					setObjectNameComputed();
					emitOp(Op.define_private_field);
				} else if (name == null) {
					setObjectNameComputed();
					emitOp(Op.define_array_el);
					emitOp(Op.drop);
				} else {
					setObjectName(name);
					emitAtom(Op.define_field, name);
				}
				// (this, left by the definition)
				emitOp(Op.drop);
				fd = f;
				expectSemi();
			} else {
				var funcType = FuncType.METHOD, kind = FuncKind.NORMAL;
				if (type == PROP_STAR) kind = FuncKind.GENERATOR;
				else if (type == PROP_ASYNC) kind = FuncKind.ASYNC;
				else if (type == PROP_ASYNC_STAR) kind = FuncKind.ASYNC_GENERATOR;
				else if (name == "constructor" && !isStatic) {
					if (ctor != null) fail("property constructor appears more than once");
					funcType = flags & 1 != 0 ? FuncType.DERIVED_CLASS_CONSTRUCTOR : FuncType.CLASS_CONSTRUCTOR;
				}
				if (isPrivate) fields[isStatic ? 1 : 0].needBrand = true;
				functionDecl(funcType, kind, null, start);
				if (funcType != FuncType.METHOD) ctor = lastFunc;
				else if (isPrivate) {
					if (findPrivateClassField(name, f.scopeLevel) >= 0) fail("private class field is already defined");
					addPrivateClassField(name, VarKind.PRIVATE_METHOD, isStatic);
					emitOp(Op.set_home_object);
					emitAtom(Op.set_name, name);
					emitScope(Op.scope_put_var_init, name, f.scopeLevel);
				} else {
					if (name == null) emitOp(Op.define_method_computed);
					else emitAtom(Op.define_method, name);
					emitInt(0);
				}
			}
			if (isStatic) emitOp(Op.swap);
		}
		if (ctor == null) ctor = classDefaultCtor(flags & 1 != 0);
		f.code[ctorCpoolOffset] = ctor.parentCpoolIdx;
		ctor.funcName = className == null ? "" : className;
		ctor.sourceStart = classStart;
		ctor.sourceEnd = pos;
		nextToken();
		var cf = fields[0];
		if (cf.needBrand) {
			// (the brand its private methods check, on the prototype)
			emitOp(Op.dup);
			emitOp(Op.null_);
			emitOp(Op.swap);
			emitOp(Op.add_brand);
			if (cf.fd == null) classInitStart(cf);
			cf.fd.code[cf.brandPushPos] = Op.push_true;
		}
		// (the fields' initializer, where the constructor finds it)
		defineVar(CLASS_FIELDS_INIT, Emitter.DEF_CONST);
		if (cf.fd != null) classInitEnd(cf);
		else emitOp(Op.undefined);
		emitScope(Op.scope_put_var_init, CLASS_FIELDS_INIT, f.scopeLevel);
		// (the prototype)
		emitOp(Op.drop);
		if (fields[1].needBrand) {
			emitOp(Op.dup);
			emitOp(Op.dup);
			emitOp(Op.add_brand);
		}
		if (className != null) {
			emitOp(Op.dup);
			emitScope(Op.scope_put_var_init, className, f.scopeLevel);
		}
		if (fields[1].fd != null) {
			// the static fields and blocks
			emitOp(Op.dup);
			classInitEnd(fields[1]);
			emitOp(Op.call_method);
			emitInt(0);
			emitOp(Op.drop);
		}
		popScope();
		popScope();
		if (classVarName != null) {
			// (a class declaration is a let of its block)
			defineVar(classVarName, Emitter.DEF_LET);
			emitScope(Op.scope_put_var_init, classVarName, f.scopeLevel);
		} else if (className == null) {
			// (a name given later is the class's before its static initializers run: its define_class's)
			emitOp(Op.set_class_name);
			emitInt(f.lastOpcodePos + 1 - defineClassOffset);
		}
		classDepth--;
		f.strict = savedStrict;
	}
}

private class ClassFields {
	public var fd:FunctionDef = null;
	public var computedCount = 0;
	public var needBrand = false;
	public var brandPushPos = 0;
	public var isStatic:Bool;
	public function new(isStatic:Bool) this.isStatic = isStatic;
}
