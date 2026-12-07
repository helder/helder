/*
 * What the parser writes bytecode with: operations and labels, scopes and
 * variables, the places an assignment writes to. After QuickJS's emit_op,
 * emit_goto, push_scope, define_var, get_lvalue and put_lvalue (quickjs.c).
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
import helder.js.eval.Lexer;

// Where an assignment writes: the operation that would read it, with its
// name and scope, and how many values under the one written it keeps on
// the stack (a variable none, a field its object, an element its object
// and key, a super property this, the home object's prototype and the key).
class LValue {
	public var opcode:Int;
	public var scope:Int;
	public var name:Int;
	public var depth:Int;
	public function new(opcode:Int, scope:Int, name:Int, depth:Int) {
		this.opcode = opcode;
		this.scope = scope;
		this.name = name;
		this.depth = depth;
	}
}

private class EmitterVarCache {
	public var var0Map:Map<String, Int> = new Map();
	public var bodyLexMap:Map<String, Int> = new Map();
	public function new() {}
}

class Emitter extends Lexer {
	static inline var DEF_LET = 1;
	static inline var DEF_CONST = 2;
	static inline var DEF_FUNCTION_DECL = 3;
	// (an async or generator function in a block: never redeclared, sloppy or not)
	static inline var DEF_NEW_FUNCTION_DECL = 4;
	static inline var DEF_CATCH = 5;
	static inline var DEF_VAR = 6;
	// (what defineVar answers for a name of global code: no local)
	public static inline var GLOBAL = -2;

	static inline var PUT_NOKEEP = 0;
	// (the same, where the stack's depth matters)
	static inline var PUT_NOKEEP_DEPTH = 1;
	static inline var PUT_KEEP_TOP = 2;
	static inline var PUT_KEEP_SECOND = 3;
	// (the value under the place's operands)
	static inline var PUT_NOKEEP_BOTTOM = 4;

	// the names of what no program can name
	static inline var THIS = "this";
	static inline var NEW_TARGET = "new.target";
	static inline var HOME_OBJECT = "<home_object>";
	static inline var THIS_ACTIVE_FUNC = "<this_active_func>";
	public static inline var RET = "<ret>";
	public static inline var WITH = "<with>";
	public static inline var VAR_OBJECT = "<var>";

	var fd:FunctionDef = null;
	// (while an export declaration is parsed: the name its declarations are exported as, "" their own)
	var exportAs:Null<String> = null;
	var varCaches:haxe.ds.ObjectMap<FunctionDef, EmitterVarCache> = null;
	var importSet:Map<String, Bool> = null;

	function inModule():Bool {
		var f = fd;
		while (f != null && f.parent != null) f = f.parent;
		return f != null && f.module != null;
	}

	override function strict():Bool return fd == null || fd.strict;

	override function reserved(k:Int):Bool {
		if (k <= Tok.LAST_KEYWORD) return true;
		if (fd == null) return k <= Tok.LAST_STRICT_KEYWORD;
		if (k <= Tok.LAST_STRICT_KEYWORD && fd.strict) return true;
		if (k == Tok.YIELD)
			return fd.funcKind & FuncKind.GENERATOR != 0
				|| fd.funcType == FuncType.ARROW && !fd.inFunctionBody && fd.parent != null && fd.parent.funcKind & FuncKind.GENERATOR != 0;
		if (k == Tok.AWAIT)
			return fd.funcKind & FuncKind.ASYNC != 0 || inModule() || fd.funcType == FuncType.CLASS_STATIC_INIT
				|| fd.funcType == FuncType.ARROW && !fd.inFunctionBody && fd.parent != null
					&& (fd.parent.funcKind & FuncKind.ASYNC != 0 || fd.parent.funcType == FuncType.CLASS_STATIC_INIT);
		return false;
	}

	// ---- operations

	inline function emitOp(op:Int) {
		fd.lastOpcodePos = fd.code.length;
		fd.code.push(op);
	}

	inline function emitInt(v:Int) fd.code.push(v);

	// the callee of the next operation, a call, as its source span (a TypeError's "x.f is not a function")
	function calleeSpan(start:Int, end:Int) {
		while (start < end) {
			var c = at(start);
			if (c == 32 || c == 9 || c == 10 || c == 13) start++ else break;
		}
		while (end > start) {
			var c = at(end - 1);
			if (c == 32 || c == 9 || c == 10 || c == 13) end-- else break;
		}
		var len = end - start;
		if (len <= 0 || len > 80) return;
		if (fd.calleeSpans == null) fd.calleeSpans = [];
		var idx = fd.calleeSpans.length >> 1;
		fd.calleeSpans.push(start);
		fd.calleeSpans.push(end);
		fd.code.push(Op.line_num);
		fd.code.push(-(idx + 1));
	}

	// where the next operation comes from in the source (not an operation: prevOpcode skips it)
	function emitPos(at:Int) {
		var c = fd.code, n = c.length;
		if (fd.lastPosAt == n - 2 && n >= 2) c[n - 1] = at;
		else {
			fd.lastPosAt = n;
			c.push(Op.line_num);
			c.push(at);
		}
	}

	function atom(s:String):Int {
		var i = fd.atoms.get(s);
		if (i == null) {
			i = fd.consts.length;
			fd.consts.push(s);
			fd.atoms.set(s, i);
		}
		return i;
	}

	inline function atomName(i:Int):String return fd.consts[i];

	function cpoolAdd(v:Dynamic):Int {
		fd.consts.push(v);
		return fd.consts.length - 1;
	}

	function emitAtom(op:Int, name:String) {
		emitOp(op);
		emitInt(atom(name));
	}

	function emitScope(op:Int, name:String, scope:Int) {
		emitOp(op);
		emitInt(atom(name));
		emitInt(scope);
	}

	function pushString(s:String) emitAtom(Op.push_const, s);

	function pushNumber(v:Float) {
		var nc = fd.numConsts;
		var ni = -1;
		if (v == v) {
			var negZero = v == 0 && 1 / v < 0;
			var lim = nc.length < 32 ? nc.length : 32;
			for (i in 0...lim) {
				var c = nc[i];
				if (c == v && (v != 0 || (1 / c < 0) == negZero)) {
					ni = i;
					break;
				}
			}
		}
		if (ni < 0) {
			ni = nc.length;
			nc.push(v);
		}
		emitOp(Op.push_num);
		emitInt(ni);
	}

	inline function prevOpcode():Int return fd.lastOpcodePos < 0 ? Op.invalid : fd.code[fd.lastOpcodePos];

	function isLiveCode():Bool return switch prevOpcode() {
		case Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error | Op.goto_ | Op.ret: false;
		case _: true;
	}

	function newLabel():Int {
		fd.labels.push(-1);
		return fd.labels.length - 1;
	}

	function emitLabel(label:Int) {
		if (label < 0) return;
		emitOp(Op.label);
		emitInt(label);
		fd.labels[label] = fd.code.length;
		fd.lastOpcodePos = -1;
	}

	// a jump (not written where the code before never gets there): its label
	function emitGoto(op:Int, label:Int):Int {
		if (!isLiveCode()) return -1;
		if (label < 0) label = newLabel();
		emitOp(op);
		emitInt(label);
		return label;
	}

	function removeLast() {
		fd.code.resize(fd.lastOpcodePos);
		fd.lastOpcodePos = -1;
	}

	// ---- scopes and variables

	function pushScope():Int {
		var scope = fd.scopes.length;
		fd.scopes.push(new Scope(fd.scopeLevel, fd.scopeFirst));
		emitOp(Op.enter_scope);
		emitInt(scope);
		return fd.scopeLevel = scope;
	}

	function firstLexicalVar(scope:Int):Int {
		while (scope >= 0) {
			var first = fd.scopes[scope].first;
			if (first >= 0) return first;
			scope = fd.scopes[scope].parent;
		}
		return -1;
	}

	function popScope() {
		var scope = fd.scopeLevel;
		emitOp(Op.leave_scope);
		emitInt(scope);
		fd.scopeLevel = fd.scopes[scope].parent;
		fd.scopeFirst = firstLexicalVar(fd.scopeLevel);
	}

	function closeScopes(scope:Int, stop:Int) {
		while (scope > stop) {
			emitOp(Op.leave_scope);
			emitInt(scope);
			scope = fd.scopes[scope].parent;
		}
	}

	function getVarCache(f:FunctionDef):EmitterVarCache {
		if (varCaches != null) {
			var c = varCaches.get(f);
			if (c != null) return c;
		}
		if (f.vars.length < 16) return null;
		if (varCaches == null) varCaches = new haxe.ds.ObjectMap();
		var c = new EmitterVarCache();
		var bodySc = f.bodyScope;
		for (i in 0...f.vars.length) {
			var vd = f.vars[i];
			if (vd.scopeLevel == 0) c.var0Map.set(vd.name, i);
			else if (bodySc > 0 && vd.scopeLevel == bodySc && vd.isLexical) c.bodyLexMap.set(vd.name, i);
		}
		varCaches.set(f, c);
		return c;
	}

	function addFuncVar(f:FunctionDef, name:String):Int {
		var idx = f.vars.length;
		f.vars.push(new VarDef(name));
		if (varCaches != null) {
			var c = varCaches.get(f);
			if (c != null) c.var0Map.set(name, idx);
		}
		return idx;
	}

	static function addVar(f:FunctionDef, name:String):Int {
		f.vars.push(new VarDef(name));
		return f.vars.length - 1;
	}

	function addScopeVar(name:String, kind:Int):Int {
		var idx = fd.vars.length;
		var vd = new VarDef(name);
		fd.vars.push(vd);
		vd.kind = kind;
		vd.scopeLevel = fd.scopeLevel;
		vd.scopeNext = fd.scopeFirst;
		fd.scopes[fd.scopeLevel].first = idx;
		fd.scopeFirst = idx;
		return idx;
	}

	function addArg(name:String):Int {
		fd.args.push(new VarDef(name));
		return fd.args.length - 1;
	}

	static function findArg(f:FunctionDef, name:String):Int {
		var i = f.args.length;
		while (i-- > 0) if (f.args[i].name == name) return i | FunctionDef.ARG_OFFSET;
		return -1;
	}

	// (a function's own variable, then an argument)
	function findFuncVar(f:FunctionDef, name:String):Int {
		var c = getVarCache(f);
		if (c != null) {
			var idx = c.var0Map.get(name);
			if (idx != null) return idx;
			return findArg(f, name);
		}
		return findVar(f, name);
	}

	static function findVar(f:FunctionDef, name:String):Int {
		var i = f.vars.length;
		while (i-- > 0) {
			var vd = f.vars[i];
			if (vd.name == name && vd.scopeLevel == 0) return i;
		}
		return findArg(f, name);
	}

	function findLexicalDecl(name:String, scopeIdx:Int, checkCatch:Bool):Int {
		var c = getVarCache(fd);
		var bodySc = fd.bodyScope;
		while (scopeIdx >= 0) {
			var vd = fd.vars[scopeIdx];
			if (c != null && bodySc > 0 && vd.scopeLevel == bodySc) {
				var bi = c.bodyLexMap.get(name);
				return bi != null ? bi : -1;
			}
			if (vd.name == name && (vd.isLexical || vd.kind == VarKind.CATCH && checkCatch)) return scopeIdx;
			scopeIdx = vd.scopeNext;
		}
		return -1;
	}

	function isChildScope(scope:Int, parent:Int):Bool {
		while (scope >= 0) {
			if (scope == parent) return true;
			scope = fd.scopes[scope].parent;
		}
		return false;
	}

	// (a `var` of that name declared in this scope or one inside it)
	function findVarInChildScope(name:String, scope:Int):Int {
		var c = getVarCache(fd);
		if (c != null) {
			var i = c.var0Map.get(name);
			if (i == null) return -1;
			return isChildScope(fd.vars[i].scopeNext, scope) ? i : -1;
		}
		for (i in 0...fd.vars.length) {
			var vd = fd.vars[i];
			if (vd.name == name && vd.scopeLevel == 0 && isChildScope(vd.scopeNext, scope)) return i;
		}
		return -1;
	}

	function findGlobalVar(name:String):GlobalVar {
		return fd.globalVarMap == null ? null : fd.globalVarMap.get(name);
	}

	function addGlobalVar(g:GlobalVar) {
		if (fd.globalVarMap == null) fd.globalVarMap = new Map();
		fd.globalVarMap.set(g.name, g);
		fd.globalVars.push(g);
	}

	// (a module's declaration: no import's name, and an export where one is being parsed)
	function moduleName(name:String) {
		var m = fd.module;
		if (m == null) return;
		if (importSet != null && importSet.exists(name)) fail("invalid redefinition of lexical identifier");
		if (exportAs != null) m.exports.push({local: name, name: exportAs == "" ? name : exportAs});
	}

	// a sloppy block's function as the variable Annex B.3.3 gives the function
	// (or the script) around it, unless a var of its name there would be an
	// error: assigned where the block evaluates the declaration
	function hoist(name:String) {
		if (findArg(fd, name) >= 0 || name == "arguments" && fd.hasArgumentsBinding) return;
		var at = fd.scopeFirst;
		while (at >= 0 && fd.vars[at].scopeLevel == fd.scopeLevel) at = fd.vars[at].scopeNext;
		if (findLexicalDecl(name, at, false) >= 0) return;
		if (fd.isGlobalVar) {
			if (hiddenByCaller(name)) return;
			var g = findGlobalVar(name);
			if (g != null && g.isLexical) return;
			if (g == null) {
				g = new GlobalVar(name);
				g.hoisted = true;
				addGlobalVar(g);
			}
		} else if (findFuncVar(fd, name) < 0) fd.vars[addFuncVar(fd, name)].scopeNext = 0;
		if (fd.hoisted == null) fd.hoisted = new Map();
		var places = fd.hoisted.get(name);
		if (places == null) fd.hoisted.set(name, places = []);
		places.push(fd.code.length);
		emitScope(Op.scope_get_var, name, fd.scopeLevel);
		emitScope(Op.scope_put_var, name, 0);
	}

	// (a let of that name after it: the block's function is the block's alone)
	function unhoist(name:String) {
		var places = fd.hoisted == null ? null : fd.hoisted.get(name);
		if (places == null) return;
		for (at in places) for (i in 0...6) fd.code[at + i] = Op.nop;
		fd.hoisted.remove(name);
		var g = findGlobalVar(name);
		if (g == null || !g.hoisted) return;
		fd.globalVarMap.remove(name);
		fd.globalVars.remove(g);
	}

	// (EvalDeclarationInstantiation: a sloppy direct eval's var may not hide a lexical name of its caller's, up to the caller's variables)
	function hiddenByCaller(name:String):Bool {
		var e = fd.evalScope;
		if (e == null) return false;
		for (i in 0...e.names.length) {
			if (e.names[i] == VAR_OBJECT) break;
			if (e.names[i] == name && e.isLexical[i] && e.kinds[i] != VarKind.CATCH) return true;
		}
		return false;
	}

	function defineVar(name:String, type:Int):Int {
		switch type {
			case DEF_LET | DEF_CONST | DEF_FUNCTION_DECL | DEF_NEW_FUNCTION_DECL:
				if (fd.scopeLevel == fd.bodyScope) unhoist(name);
				var idx = findLexicalDecl(name, fd.scopeFirst, true);
				if (idx >= 0) {
					var vd = fd.vars[idx];
					// (sloppy code may declare a function twice in a block: Annex B.3.3.4)
					if (vd.scopeLevel == fd.scopeLevel && !(!fd.strict && type == DEF_FUNCTION_DECL && vd.kind == VarKind.FUNCTION_DECL)
						|| vd.kind == VarKind.CATCH && vd.scopeLevel + 2 == fd.scopeLevel)
						fail("invalid redefinition of lexical identifier");
				}
				if (type != DEF_FUNCTION_DECL && type != DEF_NEW_FUNCTION_DECL && fd.scopeLevel == fd.bodyScope && findArg(fd, name) >= 0) fail("invalid redefinition of parameter name");
				if (findVarInChildScope(name, fd.scopeLevel) >= 0) fail("invalid redefinition of a variable");
				if (fd.isGlobalVar) {
					var g = findGlobalVar(name);
					if (g != null && isChildScope(g.scopeLevel, fd.scopeLevel)) fail("invalid redefinition of global identifier");
				}
				if ((fd.isScript || fd.module != null) && fd.scopeLevel == fd.bodyScope) {
					// (a script's lexical names are the global scope's, a module's its own: Modules makes them)
					moduleName(name);
					var g = new GlobalVar(name);
					g.isLexical = true;
					g.isConst = type == DEF_CONST;
					g.scopeLevel = fd.scopeLevel;
					addGlobalVar(g);
					return GLOBAL;
				}
				idx = addScopeVar(name, type == DEF_FUNCTION_DECL ? VarKind.FUNCTION_DECL : type == DEF_NEW_FUNCTION_DECL ? VarKind.NEW_FUNCTION_DECL : VarKind.NORMAL);
				var vd = fd.vars[idx];
				vd.isLexical = true;
				vd.isConst = type == DEF_CONST;
				if (varCaches != null && fd.bodyScope > 0 && vd.scopeLevel == fd.bodyScope) {
					var c = varCaches.get(fd);
					if (c != null) c.bodyLexMap.set(name, idx);
				}
				return idx;
			case DEF_CATCH:
				return addScopeVar(name, VarKind.CATCH);
			case _:
				if (findLexicalDecl(name, fd.scopeFirst, false) >= 0) fail("invalid redefinition of lexical identifier");
				if (fd.isGlobalVar) {
					var e = fd.evalScope;
					if (e != null) {
						if (e.inParameters && name == "arguments") fail("invalid redefinition of 'arguments' in a parameter expression");
						if (hiddenByCaller(name)) fail("invalid redefinition of lexical identifier");
					}
					var g = findGlobalVar(name);
					if (g != null) g.hoisted = false;
					if (g == null) {
						moduleName(name);
						g = new GlobalVar(name);
						g.scopeLevel = fd.scopeLevel;
						addGlobalVar(g);
					} else if (g.isLexical || fd.module != null && g.funcPoolIdx >= 0) fail("invalid redefinition of lexical identifier");
					else if (fd.module != null && exportAs != null) moduleName(name);
					return GLOBAL;
				}
				var idx = findFuncVar(fd, name);
				if (idx >= 0) return idx;
				idx = addFuncVar(fd, name);
				if (name == "arguments" && fd.hasArgumentsBinding) fd.argumentsVarIdx = idx;
				fd.vars[idx].scopeNext = fd.scopeLevel;
				return idx;
		}
	}

	function defineName(name:String, tok:Int):Int {
		if (name == "yield" && fd.funcKind & FuncKind.GENERATOR != 0 || name == "await" && fd.funcKind & FuncKind.ASYNC != 0)
			fail("yield is a reserved identifier");
		if ((name == "arguments" || name == "eval") && fd.strict) fail("invalid variable name in strict mode");
		if (name == "let" && (tok == Tok.LET || tok == Tok.CONST)) fail("invalid lexical variable name");
		return defineVar(name, tok == Tok.LET ? DEF_LET : tok == Tok.CONST ? DEF_CONST : tok == Tok.CATCH ? DEF_CATCH : DEF_VAR);
	}

	// ---- break, continue and return

	function pushBreakEntry(labelName:String, labelBreak:Int, labelCont:Int, dropCount:Int):BlockEnv {
		var be = new BlockEnv(fd.topBreak);
		be.labelName = labelName;
		be.labelBreak = labelBreak;
		be.labelCont = labelCont;
		be.dropCount = dropCount;
		be.scopeLevel = fd.scopeLevel;
		return fd.topBreak = be;
	}

	function popBreakEntry() fd.topBreak = fd.topBreak.prev;

	function emitIteratorClose(isAsync:Bool, preserveCompletion:Bool) {
		if (!isAsync) {
			if (preserveCompletion) {
				emitOp(Op.rot3r);
				// (in the catch offset's place)
				emitOp(Op.undefined);
			}
			emitOp(Op.iterator_close);
			return;
		}
		if (preserveCompletion) {
			// iter next completion -> completion iter
			emitOp(Op.nip);
			emitOp(Op.swap);
		} else {
			emitOp(Op.drop);
			emitOp(Op.drop);
		}
		emitOp(Op.dup);
		emitOp(Op.is_undefined);
		var done = emitGoto(Op.if_true, -1);
		emitAtom(Op.get_field2, "return");
		emitOp(Op.dup);
		emitOp(Op.is_undefined_or_null);
		var noReturn = emitGoto(Op.if_true, -1);
		emitOp(Op.call_method);
		emitInt(0);
		emitOp(Op.iterator_check_object);
		emitOp(Op.await_);
		emitGoto(Op.goto_, done);
		emitLabel(noReturn);
		emitOp(Op.drop);
		emitLabel(done);
		emitOp(Op.drop);
	}

	function emitBreak(name:String, isCont:Bool) {
		var scope = fd.scopeLevel, top = fd.topBreak;
		while (top != null) {
			closeScopes(scope, top.scopeLevel);
			scope = top.scopeLevel;
			if (isCont && top.labelCont != -1 && (name == null || top.labelName == name)) {
				emitGoto(Op.goto_, top.labelCont);
				return;
			}
			if (!isCont && top.labelBreak != -1 && (name == null && !top.isRegularStmt || top.labelName == name)) {
				emitGoto(Op.goto_, top.labelBreak);
				return;
			}
			var i = 0;
			if (top.hasIterator) {
				emitIteratorClose(top.isAsyncIterator, false);
				i += 3;
			}
			while (i < top.dropCount) {
				emitOp(Op.drop);
				i++;
			}
			if (top.labelFinally != -1) {
				// (a value in the returned one's place: the finally block's stack is the same)
				emitOp(Op.undefined);
				emitGoto(Op.gosub, top.labelFinally);
				emitOp(Op.drop);
			}
			top = top.prev;
		}
		if (name == null) fail(isCont ? "continue must be inside loop" : "break must be inside loop or switch");
		fail("break/continue label not found");
	}

	function emitReturn(hasVal:Bool) {
		if (fd.funcKind != FuncKind.NORMAL) {
			if (!hasVal) {
				emitOp(Op.undefined);
				hasVal = true;
			} else if (fd.funcKind == FuncKind.ASYNC_GENERATOR) emitOp(Op.await_);
		}
		var top = fd.topBreak;
		while (top != null) {
			if (top.hasIterator || top.labelFinally != -1) {
				if (!hasVal) {
					emitOp(Op.undefined);
					hasVal = true;
				}
				// (everything down to the catch offset: with yield their count is not known here)
				emitOp(Op.nip_catch);
				if (top.hasIterator) {
					if (top.isAsyncIterator) {
						// iter next val -> val iter
						emitIteratorClose(true, true);
					} else {
						emitOp(Op.rot3r);
						emitOp(Op.undefined);
						emitOp(Op.iterator_close);
					}
				} else emitGoto(Op.gosub, top.labelFinally);
			}
			top = top.prev;
		}
		if (fd.isDerivedClassConstructor) {
			// (this may be uninitialized: read only where the constructor returns no object)
			var label = -1;
			if (hasVal) {
				emitOp(Op.check_ctor_return);
				label = emitGoto(Op.if_false, -1);
				emitOp(Op.drop);
			}
			emitScope(Op.scope_get_var_checkthis, THIS, 0);
			emitLabel(label);
			emitOp(Op.return_);
		} else if (fd.funcKind != FuncKind.NORMAL) emitOp(Op.return_async);
		else emitOp(hasVal ? Op.return_ : Op.return_undef);
	}

	// (an eval's value: undefined where a statement starts that has none of its own)
	function setEvalRetUndefined() {
		if (fd.evalRetIdx < 0) return;
		emitOp(Op.undefined);
		emitOp(Op.put_loc);
		emitInt(fd.evalRetIdx);
	}

	// ---- assignment targets

	// the place the expression just written reads, taken back off the code;
	// with `keep`, the code reads it again leaving what a write needs under
	// the value. A variable's place is its name: no reference is made, as
	// strict code without `with` needs none.
	function getLValue(keep:Bool, tok:Int):LValue {
		var p = fd.lastOpcodePos, code = fd.code;
		var lv:LValue;
		switch prevOpcode() {
			case Op.scope_get_var:
				var name = atomName(code[p + 1]);
				if ((name == "arguments" || name == "eval") && fd.strict) fail("invalid lvalue in strict mode");
				if (name == THIS || name == NEW_TARGET || name == "<import.meta>") return invalidLValue(tok);
				lv = new LValue(Op.scope_get_var, code[p + 2], code[p + 1], 0);
			case Op.get_field:
				lv = new LValue(Op.get_field, 0, code[p + 1], 1);
			case Op.scope_get_private_field:
				lv = new LValue(Op.scope_get_private_field, code[p + 2], code[p + 1], 1);
			case Op.get_array_el:
				lv = new LValue(Op.get_array_el, 0, 0, 2);
			case Op.get_super_value:
				lv = new LValue(Op.get_super_value, 0, 0, 3);
			case _:
				return invalidLValue(tok);
		}
		removeLast();
		if (keep) switch lv.opcode {
			case Op.scope_get_var:
				emitOp(Op.scope_get_var);
				emitInt(lv.name);
				emitInt(lv.scope);
			case Op.get_field:
				emitOp(Op.get_field2);
				emitInt(lv.name);
			case Op.scope_get_private_field:
				emitOp(Op.scope_get_private_field2);
				emitInt(lv.name);
				emitInt(lv.scope);
			case Op.get_array_el:
				emitOp(Op.get_array_el3);
			case _:
				emitOp(Op.to_propkey);
				emitOp(Op.dup3);
				emitOp(Op.get_super_value);
		} else if (lv.opcode == Op.get_super_value) emitOp(Op.to_propkey);
		return lv;
	}

	function invalidLValue(tok:Int):Dynamic
		return fail(tok == Tok.FOR ? "invalid for in/of left hand-side" : tok == Tok.INC || tok == Tok.DEC ? "invalid increment/decrement operand"
			: tok == 91 || tok == 123 ? "invalid destructuring target" : "invalid assignment left-hand side");

	function putLValue(lv:LValue, special:Int, isLet = false) {
		switch lv.depth {
			case 0:
				if (special == PUT_KEEP_TOP) emitOp(Op.dup);
			case 1:
				switch special {
					case PUT_KEEP_TOP: emitOp(Op.insert2);
					case PUT_KEEP_SECOND: emitOp(Op.perm3);
					case PUT_NOKEEP_BOTTOM: emitOp(Op.swap);
					case _:
				}
			case 2:
				switch special {
					case PUT_KEEP_TOP: emitOp(Op.insert3);
					case PUT_KEEP_SECOND: emitOp(Op.perm4);
					case PUT_NOKEEP_BOTTOM: emitOp(Op.rot3l);
					case _:
				}
			case _:
				switch special {
					case PUT_KEEP_TOP: emitOp(Op.insert4);
					case PUT_KEEP_SECOND: emitOp(Op.perm5);
					case PUT_NOKEEP_BOTTOM: emitOp(Op.rot4l);
					case _:
				}
		}
		switch lv.opcode {
			case Op.scope_get_var:
				emitOp(isLet ? Op.scope_put_var_init : Op.scope_put_var);
				emitInt(lv.name);
				emitInt(lv.scope);
			case Op.get_field:
				emitOp(Op.put_field);
				emitInt(lv.name);
			case Op.scope_get_private_field:
				emitOp(Op.scope_put_private_field);
				emitInt(lv.name);
				emitInt(lv.scope);
			case Op.get_array_el:
				emitOp(Op.put_array_el);
			case _:
				emitOp(Op.put_super_value);
		}
	}

	// the function just written given a name (an anonymous function or class
	// as the value of a name: its fclosure's set_name carries it)
	function setObjectName(name:String) {
		var op = prevOpcode();
		if (op == Op.set_name) {
			removeLast();
			emitAtom(Op.set_name, name);
		} else if (op == Op.set_class_name) {
			var definePos = fd.lastOpcodePos + 1 - fd.code[fd.lastOpcodePos + 1];
			fd.code[definePos + 1] = atom(name);
			fd.lastOpcodePos = -1;
		}
	}

	function setObjectNameComputed() {
		var op = prevOpcode();
		if (op == Op.set_name) {
			removeLast();
			emitOp(Op.set_name_computed);
		} else if (op == Op.set_class_name) {
			var definePos = fd.lastOpcodePos + 1 - fd.code[fd.lastOpcodePos + 1];
			fd.code[definePos] = Op.define_class_computed;
			fd.lastOpcodePos = -1;
		}
	}
}
