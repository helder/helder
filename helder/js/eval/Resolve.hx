/*
 * A parsed function made runnable, after QuickJS's js_create_function,
 * resolve_variables, resolve_scope_var and resolve_labels (quickjs.c): each
 * name becomes a local, a variable of an enclosing function or a global,
 * each label an address. A local that a closure captures lives in a cell
 * (Run.Ref) from where its scope is entered, where QuickJS detaches a
 * reference to the frame's slot when the scope is left.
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

// (where a catch's handler is: pushed where its try starts, found when
// something is thrown; 0 marks a for-of's iterator under it)
class CatchMark {
	public var pos:Int;
	public function new(pos:Int) this.pos = pos;
}

// A global name's cache at one place: a global let's cell, or the global
// object's own data property's slot by its shape (a dictionary's, changed
// in place: its key and attributes there checked too), while Run's
// lexical epoch holds.
class GlobalCache {
	public final name:String;
	public var epoch = -1;
	#if !helder_jit3
	public var lex:Null<helder.js.eval.Run.LexRef> = null;
	public var shape:Null<helder.js.Shapes.Shape> = null;
	// (the global object shape is its: MirJit's inline read takes it from here)
	public var obj:Null<helder.js.Values.JsObject> = null;
	#end
	public var slot = 0;
	public var attr = 0;
	public var version = 0;
	public function new(name:String) this.name = name;
}

private class ResolveScope {
	public var fd:FunctionDef;
	public var varMap:Map<String, Int>;
	public var bodyLexMap:Map<String, Int>;
	public var hasWith:Bool;
	public function new(fd:FunctionDef, varMap:Map<String, Int>, bodyLexMap:Map<String, Int>, hasWith:Bool) {
		this.fd = fd;
		this.varMap = varMap;
		this.bodyLexMap = bodyLexMap;
		this.hasWith = hasWith;
	}
}

class Resolve {
	static inline var ARG = FunctionDef.ARG_OFFSET;
	static final EMPTY_CONSTS = new haxe.ds.Vector<Dynamic>(0);
	static final EMPTY_NUMS = new haxe.ds.Vector<Float>(0);
	static final EMPTY_CLOSURE_VARS:Array<ClosureVar> = [];
	static final EMPTY_STRINGS:Array<String> = [];
	static final globalCaches = new Map<String, GlobalCache>();

	// Reusable scratch buffers (cleared/trimmed after Resolve.create)
	static var bufA:Array<Int> = [];
	static var bufB:Array<Int> = [];
	static var constsBuf:Array<Dynamic> = [];
	static var remapBuf:Array<Int> = [];
	static var addrBuf:Array<Int> = [];
	static var patchesBuf:Array<Int> = [];
	static var atBuf:Array<Int> = [];
	static var workBuf:Array<Int> = [];
	static var posBuf:Array<Int> = [];
	static var calleeBuf:Array<Int> = [];
	static var gcMap:Map<String, Int> = new Map();
	static var activeScopes:Array<ResolveScope> = [];
	static var activeDepth = 0;

	public static function resetCaches() {
		globalCaches.clear();
	}

	static function cleanupBuffers() {
		for (i in 0...activeDepth) activeScopes[i] = null;
		activeDepth = 0;
		if (bufA.length > 8192) bufA = [] else bufA.resize(0);
		if (bufB.length > 8192) bufB = [] else bufB.resize(0);
		if (constsBuf.length > 2048) constsBuf = [] else {
			for (i in 0...constsBuf.length) constsBuf[i] = null;
			constsBuf.resize(0);
		}
		if (remapBuf.length > 2048) remapBuf = [] else remapBuf.resize(0);
		if (addrBuf.length > 2048) addrBuf = [] else addrBuf.resize(0);
		if (patchesBuf.length > 2048) patchesBuf = [] else patchesBuf.resize(0);
		if (atBuf.length > 8192) atBuf = [] else atBuf.resize(0);
		if (workBuf.length > 2048) workBuf = [] else workBuf.resize(0);
		if (posBuf.length > 4096) posBuf = [] else posBuf.resize(0);
		if (calleeBuf.length > 2048) calleeBuf = [] else calleeBuf.resize(0);
		gcMap.clear();
	}

	public static function globalCache(name:String):GlobalCache {
		var gc = globalCaches.get(name);
		if (gc == null) {
			gc = new GlobalCache(name);
			globalCaches.set(name, gc);
		}
		return gc;
	}

	static function addNum(s:FunctionDef, fv:Float):Int {
		if (fv == fv) {
			var negZero = fv == 0 && 1 / fv < 0;
			var nc = s.numConsts;
			var lim = nc.length < 32 ? nc.length : 32;
			for (i in 0...lim) {
				var v = nc[i];
				if (v == fv && (fv != 0 || (1 / v < 0) == negZero)) return i;
			}
		}
		var ni = s.numConsts.length;
		s.numConsts.push(fv);
		return ni;
	}

	// each script compiled (devtools: Debugger.scriptParsed)
	public static var parsed:Null<Source->Void> = null;

	public static function create(fd:FunctionDef, src:String):Code {
		activeDepth = 0;
		var text = new Source(src, fd.url);
		var c = try build(fd, src, text, null, fd.module != null) catch (e:Dynamic) {
			cleanupBuffers();
			throw e;
		}
		cleanupBuffers();
		if (parsed != null) parsed(text);
		return c;
	}

	// Lazily parse and resolve a deferred Code stub on its first invocation.
	public static function ensureCompiled(c:Code):Void {
		if (c.code != null) return;
		#if !helder_jit3
		if (c.origin != null) return CodeCache.fill(c);
		#end
		var inMod = c.lazy != null && c.lazy.inModule;
		var fd = Parser.parseLazy(c);
		activeDepth = 0;
		try build(fd, c.text.src, c.text, c, inMod) catch (e:Dynamic) {
			cleanupBuffers();
			throw e;
		}
		cleanupBuffers();
		c.lazy = null;
	}

	static function resolveLazyIdent(s:FunctionDef, name:String):Void {
		var pseudo = isPseudo(name);
		var curDepth = activeDepth;
		var fd = s, found:FunctionDef = null, isClosure = false, varIdx = -1;
		while (fd.parent != null) {
			var scopeLevel = fd.parentScopeLevel;
			fd = fd.parent;
			curDepth--;
			var frs = curDepth >= 0 ? activeScopes[curDepth] : null;
			var fBodyMap = frs != null ? frs.bodyLexMap : null;
			var fBodySc = fd.bodyScope;
			var idx = fd.scopes[scopeLevel].first;
			while (idx >= 0) {
				var vd = fd.vars[idx];
				if (frs != null && !frs.hasWith) {
					if (vd.scopeLevel == 0) {
						idx = -1;
						break;
					}
					if (fBodyMap != null && vd.scopeLevel == fBodySc) {
						var bi = fBodyMap.get(name);
						if (bi != null) varIdx = bi;
						idx = -1;
						break;
					}
				}
				if (vd.name == name) {
					varIdx = idx;
					break;
				}
				idx = vd.scopeNext;
			}
			var argScope = idx == FunctionDef.ARG_SCOPE_END;
			if (varIdx < 0 && !argScope) varIdx = findVarFast(fd, frs, name);
			if (varIdx < 0 && pseudo) varIdx = pseudoVar(fd, name);
			if (varIdx < 0 && name == "arguments" && fd.hasArgumentsBinding) varIdx = argumentsVar(fd);
			if (varIdx < 0 && fd.isFuncExpr && fd.funcName == name) varIdx = funcVar(fd, name);
			if (varIdx >= 0) {
				found = fd;
				break;
			}
		}
		if (found == null && fd.evalClosureCount > 0) {
			if (fd.moduleClosureMap != null) {
				var mi = fd.moduleClosureMap.get(name);
				if (mi != null) {
					found = fd;
					varIdx = mi;
					isClosure = true;
				}
			} else {
				for (i in 0...fd.evalClosureCount) {
					if (fd.closureVars[i].name == name) {
						found = fd;
						varIdx = i;
						isClosure = true;
						break;
					}
				}
			}
		}
		if (found != null) refOf(s, found, varIdx, isClosure);
	}

	static function buildLazy(child:FunctionDef, text:Source, inMod:Bool):Code {
		var idents = child.lazyIdents;
		if (idents != null) {
			for (name in idents) resolveLazyIdent(child, name);
		}
		var c = new Code();
		c.code = null;
		c.consts = EMPTY_CONSTS;
		c.numConsts = EMPTY_NUMS;
		c.argCount = child.args.length;
		c.localCount = child.args.length;
		c.definedArgCount = child.definedArgCount;
		c.closureVars = child.closureVars.length == 0 ? EMPTY_CLOSURE_VARS : child.closureVars;
		c.name = child.funcName;
		c.funcKind = child.funcKind;
		c.strict = child.strict;
		c.url = child.url;
		c.text = text;
		c.hasPrototype = child.hasPrototype;
		c.isConstructor = child.hasPrototype;
		c.isClassConstructor = false;
		c.isDerivedClassConstructor = false;
		c.isArrow = child.funcType == FuncType.ARROW;
		c.needHomeObject = child.hasHomeObject;
		c.sourceStart = child.sourceStart;
		c.sourceEnd = child.sourceEnd;
		var argNames = child.args.length == 0 ? EMPTY_STRINGS : [for (a in child.args) a.name];
		c.lazy = new LazyFunc(
			child.lazyBodyPos, argNames, child.funcType, child.isFuncExpr,
			child.hasArgumentsBinding, child.hasThisBinding,
			child.newTargetAllowed, child.superCallAllowed, child.superAllowed, child.argumentsAllowed,
			child.hasUseStrict, inMod
		);
		return c;
	}

	static function build(fd:FunctionDef, src:String, text:Source, target:Null<Code> = null, inMod:Bool = false):Code {
		// the scopes' chains again, with every variable now known
		for (s in fd.scopes) s.first = -1;
		if (fd.hasParameterExpressions) fd.scopes[FunctionDef.ARG_SCOPE_INDEX].first = FunctionDef.ARG_SCOPE_END;
		var hasWith = false;
		var bodySc = fd.bodyScope;
		var bodyCount = 0;
		for (idx in 0...fd.vars.length) {
			var vd = fd.vars[idx];
			if (vd.name == Emitter.WITH) hasWith = true;
			if (vd.scopeLevel == bodySc) bodyCount++;
			vd.scopeNext = fd.scopes[vd.scopeLevel].first;
			fd.scopes[vd.scopeLevel].first = idx;
		}
		for (i in 2...fd.scopes.length) {
			var sd = fd.scopes[i];
			if (sd.first < 0) sd.first = fd.scopes[sd.parent].first;
		}
		for (vd in fd.vars) if (vd.scopeNext < 0 && vd.scopeLevel > 1) vd.scopeNext = fd.scopes[fd.scopes[vd.scopeLevel].parent].first;

		var rs:ResolveScope = null;
		if (fd.vars.length + fd.args.length >= 16) {
			var varMap = new Map<String, Int>();
			for (i in 0...fd.args.length) {
				var an = fd.args[i].name;
				if (an != null) varMap.set(an, i | ARG);
			}
			var bodyLexMap:Map<String, Int> = null;
			var useBodyMap = !hasWith && bodySc > 0 && bodyCount >= 8 && fd.scopes[bodySc].parent == 0;
			if (useBodyMap) bodyLexMap = new Map<String, Int>();
			for (i in 0...fd.vars.length) {
				var vd = fd.vars[i];
				if (vd.scopeLevel == 0) varMap.set(vd.name, i);
				else if (useBodyMap && vd.scopeLevel == bodySc) bodyLexMap.set(vd.name, i);
			}
			rs = new ResolveScope(fd, varMap, bodyLexMap, hasWith);
		}
		if (activeDepth == activeScopes.length) activeScopes.push(rs) else activeScopes[activeDepth] = rs;
		activeDepth++;

		// (a direct eval: its closure variables first, ordered by scope, before any other lookup)
		if (fd.hasEvalCall) evalVariables(fd);

		// (the functions inside first: what they capture is then known here)
		for (child in fd.children) {
			child.url = fd.url;
			fd.consts[child.parentCpoolIdx] = child.lazyBodyPos >= 0 ? buildLazy(child, text, inMod) : build(child, src, text, null, inMod);
			child.code = null;
			child.consts = null;
			child.numConsts = null;
			child.vars = null;
			child.args = null;
			child.atoms = null;
			child.scopes = null;
			child.children = null;
			child.labels = null;
			child.calleeSpans = null;
			child.globalVars = null;
			child.globalVarMap = null;
			child.moduleClosureMap = null;
			child.lazyIdents = null;
		}
		fd.children = null;

		// a sloppy function of simple parameters: its arguments object's elements are its parameters (QuickJS's js_build_mapped_arguments)
		if (!fd.strict && fd.hasSimpleParameterList && fd.hasArgumentsBinding && (fd.argumentsVarIdx >= 0 || namesArguments(fd))) {
			argumentsVar(fd);
			fd.mappedArguments = true;
			fd.ownParameters = !hasWith && !fd.hasEvalCall && !Lambda.exists(fd.args, a -> a.isCaptured);
			for (a in fd.args) a.isCaptured = true;
		}

		variables(fd);
		var hasRestOrInit = labels(fd);

		var c = target != null ? target : new Code();
		c.code = haxe.ds.Vector.fromArrayCopy(bufB);
		c.consts = constsBuf.length == 0 ? EMPTY_CONSTS : haxe.ds.Vector.fromArrayCopy(constsBuf);
		c.numConsts = fd.numConsts.length == 0 ? EMPTY_NUMS : haxe.ds.Vector.fromArrayCopy(fd.numConsts);
		c.argCount = fd.args.length;
		c.localCount = fd.args.length + fd.vars.length;
		c.definedArgCount = fd.definedArgCount;
		c.closureVars = fd.closureVars.length == 0 ? EMPTY_CLOSURE_VARS : fd.closureVars;
		c.name = fd.funcName;
		c.funcKind = fd.funcKind;
		c.maxStack = depth(bufB, constsBuf);
		// (a large function's locals in fewer slots, where two are never live at once)
		var at = fd.vars.length > Coalesce.MIN && !hasWith && !fd.hasEvalCall ? coalesce(fd, c) : null;
		// (an arguments object, a rest parameter, a derived default constructor: the arguments as given)
		c.needArgs = fd.argumentsVarIdx >= 0 || hasRestOrInit;
		c.strict = fd.strict;
		c.url = fd.url;
		c.positions = posBuf.length == 0 ? null : haxe.ds.Vector.fromArrayCopy(posBuf);
		c.callees = calleeBuf.length == 0 ? null : haxe.ds.Vector.fromArrayCopy(calleeBuf);
		c.text = text;
		if (fd.module != null) c.functions = [for (g in fd.globalVars) if (g.funcPoolIdx >= 0) g.name => g.funcPoolIdx];
		c.hasPrototype = fd.hasPrototype;
		c.isConstructor = fd.hasPrototype;
		c.isClassConstructor = fd.funcType == FuncType.CLASS_CONSTRUCTOR || fd.funcType == FuncType.DERIVED_CLASS_CONSTRUCTOR;
		c.isDerivedClassConstructor = fd.isDerivedClassConstructor;
		c.isArrow = fd.funcType == FuncType.ARROW;
		c.needHomeObject = fd.hasHomeObject;
		var hasLex = false;
		for (v in fd.vars) if (v.isLexical) {
			hasLex = true;
			break;
		}
		if (hasLex) {
			var names = new Array<String>();
			names.resize(c.localCount);
			for (i in 0...fd.args.length) names[i] = fd.args[i].name;
			for (i in 0...fd.vars.length) {
				var j = fd.args.length + i;
				// (a lexical one has its slot to itself: its name where an access before its initialization reads it)
				if (at == null) names[j] = fd.vars[i].name
				else if (fd.vars[i].isLexical || names[at[j]] == null) names[at[j]] = fd.vars[i].name;
			}
			c.names = names;
		}
		if (!fd.isEval) {
			c.sourceStart = fd.sourceStart;
			c.sourceEnd = fd.sourceEnd;
		}
		activeScopes[--activeDepth] = null;
		return c;
	}

	// (c's locals coalesced, where it can be: each local's new index, null none)
	static function coalesce(fd:FunctionDef, c:Code):Null<Array<Int>> {
		var na = fd.args.length, lc = na + fd.vars.length;
		var keep = new haxe.ds.Vector<Bool>(lc), alone = new haxe.ds.Vector<Bool>(lc);
		for (i in 0...lc) {
			keep[i] = i < na;
			alone[i] = false;
		}
		for (i in 0...fd.vars.length) {
			var vd = fd.vars[i];
			if (vd.isCaptured || vd.kind != VarKind.NORMAL || vd.funcPoolIdx >= 0 || vd.isStaticPrivate) keep[na + i] = true;
			if (vd.isLexical) alone[na + i] = true;
		}
		for (idx in [fd.argumentsVarIdx, fd.funcVarIdx, fd.thisVarIdx, fd.newTargetVarIdx, fd.thisActiveFuncVarIdx, fd.homeObjectVarIdx])
			if (idx >= 0 && idx < fd.vars.length) keep[na + idx] = true;
		var at = Coalesce.plan(c.code, na, lc, keep, alone);
		if (at == null) return null;
		Coalesce.apply(c.code, at);
		c.localCount = at[lc];
		return at;
	}

	// ---- variables

	static function addVar(fd:FunctionDef, name:String):Int {
		var idx = fd.vars.length;
		fd.vars.push(new VarDef(name));
		var d = activeDepth;
		while (d-- > 0) {
			var rs = activeScopes[d];
			if (rs != null && rs.fd == fd) {
				if (rs.varMap != null) rs.varMap.set(name, idx);
				break;
			}
		}
		return idx;
	}

	static inline function findVarFast(fd:FunctionDef, rs:ResolveScope, name:String):Int {
		if (rs != null && rs.varMap != null) {
			var r = rs.varMap.get(name);
			return r != null ? r : -1;
		}
		return findVar(fd, name);
	}

	static function findVar(fd:FunctionDef, name:String):Int {
		var i = fd.vars.length;
		while (i-- > 0) {
			var vd = fd.vars[i];
			if (vd.name == name && vd.scopeLevel == 0) return i;
		}
		i = fd.args.length;
		while (i-- > 0) if (fd.args[i].name == name) return i | ARG;
		return -1;
	}

	// this, new.target, the home object and the running function, where a function has its own
	static function pseudoVar(fd:FunctionDef, name:String):Int {
		if (!fd.hasThisBinding) return -1;
		switch name {
			case "<home_object>":
				if (fd.homeObjectVarIdx < 0) fd.homeObjectVarIdx = addVar(fd, name);
				return fd.homeObjectVarIdx;
			case "<this_active_func>":
				if (fd.thisActiveFuncVarIdx < 0) fd.thisActiveFuncVarIdx = addVar(fd, name);
				return fd.thisActiveFuncVarIdx;
			case "new.target":
				if (fd.newTargetVarIdx < 0) fd.newTargetVarIdx = addVar(fd, name);
				return fd.newTargetVarIdx;
			case "this":
				if (fd.thisVarIdx < 0) {
					fd.thisVarIdx = addVar(fd, name);
					// (a derived constructor's is uninitialized until super returns)
					if (fd.isDerivedClassConstructor) fd.vars[fd.thisVarIdx].isLexical = true;
				}
				return fd.thisVarIdx;
			case _:
				return -1;
		}
	}

	static function argumentsVar(fd:FunctionDef):Int {
		if (fd.argumentsVarIdx < 0) fd.argumentsVarIdx = addVar(fd, "arguments");
		return fd.argumentsVarIdx;
	}

	static function funcVar(fd:FunctionDef, name:String):Int {
		if (fd.funcVarIdx < 0) {
			var idx = fd.funcVarIdx = addVar(fd, name);
			fd.vars[idx].kind = VarKind.FUNCTION_NAME;
			if (fd.strict) fd.vars[idx].isConst = true;
		}
		return fd.funcVarIdx;
	}

	// a variable of `fd` as one of `s`'s closure variables, through the functions between
	static function closureVar(s:FunctionDef, fd:FunctionDef, isLocal:Bool, isArg:Bool, varIdx:Int, name:String, isConst:Bool, isLexical:Bool, kind:Int):Int {
		if (fd != s.parent) {
			varIdx = closureVar(s.parent, fd, isLocal, isArg, varIdx, name, isConst, isLexical, kind);
			isLocal = false;
			isArg = false;
		}
		for (i in 0...s.closureVars.length) {
			var cv = s.closureVars[i];
			if (cv.varIdx == varIdx && cv.isArg == isArg && cv.isLocal == isLocal) return i;
		}
		s.closureVars.push(new ClosureVar(isLocal, isArg, varIdx, name, isConst, isLexical, kind));
		return s.closureVars.length - 1;
	}

	static inline function slot(fd:FunctionDef, idx:Int):Int return idx & ARG != 0 ? idx - ARG : fd.args.length + idx;

	static inline function captured(fd:FunctionDef, idx:Int):Bool return idx & ARG != 0 ? fd.args[idx - ARG].isCaptured : fd.vars[idx].isCaptured;

	static function isPseudo(name:String):Bool return name == "this" || name == "new.target" || name == "<home_object>" || name == "<this_active_func>";

	// the with operation testing an object for a name, for a scope operation
	static function withOp(op:Int):Int return switch op {
		case Op.scope_put_var: Op.with_put_var;
		case Op.scope_delete_var: Op.with_delete_var;
		case Op.scope_get_ref: Op.with_get_ref;
		case _: Op.with_get_var;
	}

	// a name looked for on an object (a with's, a sloppy function's
	// variables made by eval) before the scopes further out, the object on
	// the stack (QuickJS's var_object_test): found, the operation is done on
	// it and the code goes on at `done`
	static var done = -1;
	static function objectTest(s:FunctionDef, out:Array<Int>, op:Int, nameIdx:Int, isWith:Bool) {
		if (done < 0) {
			s.labels.push(-1);
			done = s.labels.length - 1;
		}
		out.push(withOp(op));
		out.push(nameIdx);
		out.push(done);
		out.push(isWith ? 1 : 0);
	}

	static function getLocal(s:FunctionDef, out:Array<Int>, idx:Int) {
		out.push(captured(s, idx) ? Op.get_cell : Op.get_loc);
		out.push(slot(s, idx));
	}

	// `fd`'s variable as one of `s`'s closure variables (s's own closure variable where fd is s)
	static function refOf(s:FunctionDef, fd:FunctionDef, varIdx:Int, isClosure:Bool):Int {
		if (isClosure) {
			if (fd == s) return varIdx;
			var cv = fd.closureVars[varIdx];
			return closureVar(s, fd, false, false, varIdx, cv.name, cv.isConst, cv.isLexical, cv.kind);
		}
		if (varIdx & ARG != 0) {
			fd.args[varIdx - ARG].isCaptured = true;
			return closureVar(s, fd, true, true, varIdx - ARG, fd.args[varIdx - ARG].name, false, false, VarKind.NORMAL);
		}
		var vd = fd.vars[varIdx];
		vd.isCaptured = true;
		return closureVar(s, fd, true, false, varIdx, vd.name, vd.isConst, vd.isLexical, vd.kind);
	}

	static function scopeVar(s:FunctionDef, out:Array<Int>, nameIdx:Int, scopeLevel:Int, op:Int) {
		done = -1;
		scopeVar1(s, out, nameIdx, scopeLevel, op);
		if (done >= 0) {
			out.push(Op.label);
			out.push(done);
			done = -1;
		}
	}

	static function scopeVar1(s:FunctionDef, out:Array<Int>, nameIdx:Int, scopeLevel:Int, op:Int) {
		var name:String = s.consts[nameIdx];
		var pseudo = isPseudo(name);
		var isPut = op == Op.scope_put_var || op == Op.scope_put_var_init;
		// (a call by a name: its this, undefined unless a with's object has it)
		var isRef = op == Op.scope_get_ref;
		if (isRef) op = Op.scope_get_var;
		inline function readOnly() {
			out.push(Op.throw_error);
			out.push(nameIdx);
			out.push(0);
		}
		inline function test(isWith:Bool) objectTest(s, out, isRef ? Op.scope_get_ref : op, nameIdx, isWith);
		inline function undefThis() if (isRef) out.push(Op.undefined);
		// this function's scopes, from the one the name is used in
		var curDepth = activeDepth - 1;
		var srs = activeScopes[curDepth];
		var sBodyMap = srs != null ? srs.bodyLexMap : null;
		var sBodySc = s.bodyScope;
		var varIdx = -1, idx = s.scopes[scopeLevel].first;
		while (idx >= 0) {
			var vd = s.vars[idx];
			if (srs != null && !srs.hasWith) {
				if (vd.scopeLevel == 0) {
					idx = -1;
					break;
				}
				if (sBodyMap != null && vd.scopeLevel == sBodySc) {
					var bi = sBodyMap.get(name);
					if (bi != null) {
						vd = s.vars[bi];
						if (op == Op.scope_put_var && vd.isConst) return readOnly();
						varIdx = bi;
					}
					idx = -1;
					break;
				}
			}
			if (vd.name == name) {
				if (op == Op.scope_put_var && vd.isConst) return readOnly();
				varIdx = idx;
				break;
			}
			if (vd.name == Emitter.WITH && !pseudo && op != Op.scope_put_var_init) {
				getLocal(s, out, idx);
				test(true);
			}
			idx = vd.scopeNext;
		}
		var argScope = idx == FunctionDef.ARG_SCOPE_END;
		if (varIdx < 0) {
			// (from the parameters' scope the body's variables are not seen)
			if (!argScope) varIdx = findVarFast(s, srs, name);
			if (varIdx < 0 && pseudo) varIdx = pseudoVar(s, name);
			if (varIdx < 0 && name == "arguments" && s.hasArgumentsBinding) varIdx = argumentsVar(s);
			if (varIdx < 0 && s.isFuncExpr && name == s.funcName) varIdx = funcVar(s, name);
		}
		if (varIdx >= 0) {
			var isArg = varIdx & ARG != 0;
			var vd = isArg ? s.args[varIdx - ARG] : s.vars[varIdx];
			// (a function expression's own name is not written)
			if (op == Op.scope_put_var && !isArg && vd.isConst) return readOnly();
			if (op == Op.scope_delete_var) {
				out.push(Op.push_false);
				return;
			}
			if (op == Op.scope_put_var && !isArg && vd.kind == VarKind.FUNCTION_NAME) {
				out.push(Op.drop);
				return;
			}
			undefThis();
			var cell = vd.isCaptured;
			var lexical = !isArg && vd.isLexical;
			var o:Int;
			if (isPut) {
				if (lexical) {
					if (op == Op.scope_put_var_init) o = name == "this" ? (cell ? Op.put_cell_check_init : Op.put_loc_check_init) : (cell ? Op.put_cell : Op.put_loc);
					else o = cell ? Op.put_cell_check : Op.put_loc_check;
				} else o = cell ? Op.put_cell : Op.put_loc;
			} else o = lexical ? (cell ? Op.get_cell_check : Op.get_loc_check) : (cell ? Op.get_cell : Op.get_loc);
			out.push(o);
			out.push(slot(s, varIdx));
			return;
		}
		// (a sloppy function's variables made by a direct eval)
		if (!argScope && s.varObjectIdx >= 0 && !pseudo) {
			getLocal(s, out, s.varObjectIdx);
			test(false);
		}
		// the functions around it
		var fd = s, found:FunctionDef = null, isClosure = false;
		while (fd.parent != null) {
			scopeLevel = fd.parentScopeLevel;
			fd = fd.parent;
			curDepth--;
			var frs = curDepth >= 0 ? activeScopes[curDepth] : null;
			var fBodyMap = frs != null ? frs.bodyLexMap : null;
			var fBodySc = fd.bodyScope;
			idx = fd.scopes[scopeLevel].first;
			while (idx >= 0) {
				var vd = fd.vars[idx];
				if (frs != null && !frs.hasWith) {
					if (vd.scopeLevel == 0) {
						idx = -1;
						break;
					}
					if (fBodyMap != null && vd.scopeLevel == fBodySc) {
						var bi = fBodyMap.get(name);
						if (bi != null) {
							vd = fd.vars[bi];
							if (op == Op.scope_put_var && vd.isConst) return readOnly();
							varIdx = bi;
						}
						idx = -1;
						break;
					}
				}
				if (vd.name == name) {
					if (op == Op.scope_put_var && vd.isConst) return readOnly();
					varIdx = idx;
					break;
				}
				if (vd.name == Emitter.WITH && !pseudo && op != Op.scope_put_var_init) {
					out.push(Op.get_var_ref);
					out.push(refOf(s, fd, idx, false));
					test(true);
				}
				idx = vd.scopeNext;
			}
			argScope = idx == FunctionDef.ARG_SCOPE_END;
			if (varIdx < 0 && !argScope) varIdx = findVarFast(fd, frs, name);
			if (varIdx < 0 && pseudo) varIdx = pseudoVar(fd, name);
			if (varIdx < 0 && name == "arguments" && fd.hasArgumentsBinding) varIdx = argumentsVar(fd);
			if (varIdx < 0 && fd.isFuncExpr && fd.funcName == name) varIdx = funcVar(fd, name);
			if (varIdx >= 0) {
				found = fd;
				break;
			}
			if (!argScope && fd.varObjectIdx >= 0 && !pseudo) {
				out.push(Op.get_var_ref);
				out.push(refOf(s, fd, fd.varObjectIdx, false));
				test(false);
			}
		}
		// a direct eval's code or a module's top-level bindings: its caller's/module's variables
		if (found == null && fd.evalClosureCount > 0) {
			if (fd.moduleClosureMap != null) {
				var mi = fd.moduleClosureMap.get(name);
				if (mi != null) {
					found = fd;
					varIdx = mi;
					isClosure = true;
				}
			} else {
				for (i in 0...fd.evalClosureCount) {
					var cv = fd.closureVars[i];
					if (cv.name == name) {
						found = fd;
						varIdx = i;
						isClosure = true;
						break;
					}
					if ((cv.name == Emitter.WITH || cv.name == Emitter.VAR_OBJECT) && !pseudo && op != Op.scope_put_var_init) {
						out.push(Op.get_var_ref);
						out.push(refOf(s, fd, i, true));
						test(cv.name == Emitter.WITH);
					}
				}
			}
		}
		if (found == null) {
			// a global
			undefThis();
			switch op {
				case Op.scope_get_var_undef: out.push(Op.get_var_undef);
				case Op.scope_put_var: out.push(Op.put_var);
				case Op.scope_put_var_init: out.push(Op.put_var_init);
				case Op.scope_delete_var: out.push(Op.delete_var);
				case _: out.push(Op.get_var);
			}
			out.push(nameIdx);
			return;
		}
		var ci = refOf(s, found, varIdx, isClosure);
		var cv = s.closureVars[ci];
		if (op == Op.scope_put_var && cv.isConst) return readOnly();
		if (op == Op.scope_delete_var) {
			out.push(Op.push_false);
			return;
		}
		if (op == Op.scope_put_var && cv.kind == VarKind.FUNCTION_NAME) {
			out.push(Op.drop);
			return;
		}
		undefThis();
		if (isPut) {
			if (cv.isLexical) out.push(op == Op.scope_put_var_init ? (name == "this" ? Op.put_var_ref_check_init : Op.put_var_ref) : Op.put_var_ref_check);
			else out.push(Op.put_var_ref);
		} else out.push(cv.isLexical ? Op.get_var_ref_check : Op.get_var_ref);
		out.push(ci);
	}

	// ---- direct eval

	// a function with a direct eval: every variable it and the functions
	// around it have in its closure, in scope order (QuickJS's add_eval_variables)
	static function evalVariables(s:FunctionDef) {
		// (sloppy: eval's vars are made on an object of the caller's)
		if (!s.isEval && !s.strict) s.varObjectIdx = addVar(s, Emitter.VAR_OBJECT);
		var hasThis = s.hasThisBinding;
		inline function pseudos(fd:FunctionDef) {
			pseudoVar(fd, "this");
			pseudoVar(fd, "new.target");
			if (fd.isDerivedClassConstructor) pseudoVar(fd, "<this_active_func>");
			if (fd.hasHomeObject) pseudoVar(fd, "<home_object>");
		}
		if (hasThis) pseudos(s);
		var hasArguments = s.hasArgumentsBinding;
		if (hasArguments) argumentsVar(s);
		if (s.isFuncExpr && s.funcName != "") funcVar(s, s.funcName);
		// (its own: in cells, the eval given them where it runs)
		for (a in s.args) a.isCaptured = true;
		for (v in s.vars) if (v.name != Emitter.RET) v.isCaptured = true;
		var fd = s;
		while (fd.parent != null) {
			var level = fd.parentScopeLevel;
			fd = fd.parent;
			if (!hasThis && fd.hasThisBinding) {
				pseudos(fd);
				hasThis = true;
			}
			if (!hasArguments && fd.hasArgumentsBinding) {
				argumentsVar(fd);
				hasArguments = true;
			}
			if (fd.isFuncExpr && fd.funcName != "") funcVar(fd, fd.funcName);
			var idx = fd.scopes[level].first;
			while (idx >= 0) {
				refOf(s, fd, idx, false);
				idx = fd.vars[idx].scopeNext;
			}
			if (idx != FunctionDef.ARG_SCOPE_END) {
				for (i in 0...fd.args.length) if (fd.args[i].name != null) refOf(s, fd, i | ARG, false);
				for (i in 0...fd.vars.length) {
					var vd = fd.vars[i];
					if (vd.scopeLevel == 0 && vd.name != Emitter.RET) refOf(s, fd, i, false);
				}
			}
			if (fd.evalClosureCount > 0) for (i in 0...fd.evalClosureCount) refOf(s, fd, i, true);
		}
	}

	// what a direct eval at `scopeLevel` of `s` sees (QuickJS's add_closure_variables)
	static function evalScope(s:FunctionDef, scopeLevel:Int):EvalScope {
		var e = new EvalScope();
		e.names = [];
		e.isConst = [];
		e.isLexical = [];
		e.kinds = [];
		e.sources = [];
		inline function add(name:String, isConst:Bool, isLexical:Bool, kind:Int, source:Int) {
			e.names.push(name);
			e.isConst.push(isConst);
			e.isLexical.push(isLexical);
			e.kinds.push(kind);
			e.sources.push(source);
		}
		var idx = s.scopes[scopeLevel].first;
		while (idx >= 0) {
			var vd = s.vars[idx];
			if (vd.scopeLevel != 0) add(vd.name, vd.isConst, vd.isLexical, vd.kind, slot(s, idx));
			idx = vd.scopeNext;
		}
		if (idx != FunctionDef.ARG_SCOPE_END) {
			for (i in 0...s.args.length) if (s.args[i].name != null) add(s.args[i].name, false, false, VarKind.NORMAL, i);
			for (i in 0...s.vars.length) {
				var vd = s.vars[i];
				if (vd.scopeLevel == 0 && vd.name != Emitter.RET) add(vd.name, vd.isConst, vd.isLexical, vd.kind, slot(s, i));
			}
		} else {
			e.inParameters = s.hasArgumentsBinding;
			for (i in 0...s.vars.length) {
				var vd = s.vars[i];
				if (vd.scopeLevel == 0 && isPseudo(vd.name)) add(vd.name, vd.isConst, vd.isLexical, vd.kind, slot(s, i));
			}
		}
		for (i in 0...s.closureVars.length) {
			var cv = s.closureVars[i];
			add(cv.name, cv.isConst, cv.isLexical, cv.kind, -1 - i);
		}
		e.strict = s.strict;
		e.newTargetAllowed = s.newTargetAllowed;
		e.superCallAllowed = s.superCallAllowed;
		e.superAllowed = s.superAllowed;
		e.argumentsAllowed = s.argumentsAllowed;
		e.inWith = e.names.indexOf(Emitter.WITH) >= 0;
		return e;
	}

	// (whether a function reads `arguments` itself: a sloppy one's then aliases its parameters)
	static function namesArguments(s:FunctionDef):Bool {
		var code = s.code, pos = 0;
		while (pos < code.length) {
			var op = code[pos];
			switch op {
				case Op.scope_get_var_undef | Op.scope_get_var | Op.scope_put_var | Op.scope_delete_var | Op.scope_get_ref:
					if (s.consts[code[pos + 1]] == "arguments") return true;
				case _:
			}
			pos += 1 + Op.SIZE[op];
		}
		return false;
	}

	// a private name's variable, in this function or one around it: its
	// kind, and in `privateRef`/`privateIdx` where it is
	static var privateRef = false;
	static var privateIdx = 0;
	static function findPrivate(s:FunctionDef, name:String, scopeLevel:Int):Int {
		var fd = s, isRef = false;
		while (true) {
			var idx = fd.scopes[scopeLevel].first;
			while (idx >= 0) {
				if (fd.vars[idx].name == name) break;
				idx = fd.vars[idx].scopeNext;
			}
			if (idx >= 0) {
				var vd = fd.vars[idx];
				if (isRef) {
					vd.isCaptured = true;
					idx = closureVar(s, fd, true, false, idx, name, true, true, VarKind.NORMAL);
				}
				privateRef = isRef;
				privateIdx = idx;
				return vd.kind;
			}
			scopeLevel = fd.parentScopeLevel;
			if (fd.parent == null) {
				// (a direct eval in a class: its private names are its caller's)
				for (i in 0...fd.evalClosureCount) if (fd.closureVars[i].name == name) {
					privateRef = true;
					privateIdx = refOf(s, fd, i, true);
					return fd.closureVars[i].kind;
				}
				#if helder_jit3
				throw "SyntaxError: undefined private field '" + name + "'";
				#else
				return Lib.error("SyntaxError", "undefined private field '" + name + "'");
				#end
			}
			fd = fd.parent;
			isRef = true;
		}
	}

	static function getPrivate(s:FunctionDef, out:Array<Int>) {
		if (privateRef) {
			out.push(Op.get_var_ref);
			out.push(privateIdx);
		} else {
			out.push(captured(s, privateIdx) ? Op.get_cell : Op.get_loc);
			out.push(slot(s, privateIdx));
		}
	}

	// obj.#x read, written and tested: a field by its key, a method or an accessor by its class's brand
	static function privateField(s:FunctionDef, out:Array<Int>, nameIdx:Int, scopeLevel:Int, op:Int) {
		var name:String = s.consts[nameIdx];
		var kind = findPrivate(s, name, scopeLevel);
		inline function readOnly() {
			out.push(Op.throw_error);
			out.push(nameIdx);
			out.push(0);
		}
		switch op {
			case Op.scope_get_private_field | Op.scope_get_private_field2:
				switch kind {
					case VarKind.PRIVATE_FIELD:
						if (op == Op.scope_get_private_field2) out.push(Op.dup);
						getPrivate(s, out);
						out.push(Op.get_private_field);
					case VarKind.PRIVATE_METHOD:
						getPrivate(s, out);
						out.push(Op.check_brand);
						if (op != Op.scope_get_private_field2) out.push(Op.nip);
					case VarKind.PRIVATE_GETTER | VarKind.PRIVATE_GETTER_SETTER:
						if (op == Op.scope_get_private_field2) out.push(Op.dup);
						getPrivate(s, out);
						out.push(Op.check_brand);
						out.push(Op.call_method);
						out.push(0);
					case _:
						readOnly();
				}
			case Op.scope_put_private_field:
				switch kind {
					case VarKind.PRIVATE_FIELD:
						getPrivate(s, out);
						out.push(Op.put_private_field);
					case VarKind.PRIVATE_SETTER | VarKind.PRIVATE_GETTER_SETTER:
						findPrivate(s, name + "<set>", scopeLevel);
						getPrivate(s, out);
						// obj value func -> value obj func -> obj func value
						out.push(Op.swap);
						out.push(Op.rot3r);
						out.push(Op.check_brand);
						out.push(Op.rot3l);
						out.push(Op.call_method);
						out.push(1);
						out.push(Op.drop);
					case _:
						readOnly();
				}
			case _:
				getPrivate(s, out);
				out.push(Op.private_in);
		}
	}

	// global code's declarations, made where its body starts (Run.instantiate)
	static function globalDecl(s:FunctionDef, out:Array<Int>) {
		var names = [], kinds = [], pool = [];
		for (g in s.globalVars) {
			names.push(g.name);
			kinds.push(g.isLexical ? (g.isConst ? 3 : 2) : g.funcPoolIdx >= 0 ? 1 : 0);
			pool.push(g.funcPoolIdx);
		}
		s.consts.push(new GlobalDecl(names, kinds, pool, !s.isScript));
		out.push(Op.global_decl);
		out.push(s.consts.length - 1);
	}

	// (a local set where its scope is entered: uninitialized, in a cell where captured)
	static function enterVar(s:FunctionDef, out:Array<Int>, idx:Int) {
		var vd = s.vars[idx], at = slot(s, idx);
		out.push(Op.set_loc_uninitialized);
		out.push(at);
		if (vd.isCaptured) {
			out.push(Op.new_cell);
			out.push(at);
		}
	}

	static function putLocal(s:FunctionDef, out:Array<Int>, idx:Int) {
		out.push(captured(s, idx) ? Op.put_cell : Op.put_loc);
		out.push(slot(s, idx));
	}

	// the functions declared at a function's top, made before its body runs
	static function hoisted(s:FunctionDef, out:Array<Int>) {
		for (i in 0...s.args.length) if (s.args[i].funcPoolIdx >= 0) {
			out.push(Op.fclosure);
			out.push(s.args[i].funcPoolIdx);
			putLocal(s, out, i | ARG);
		}
		for (i in 0...s.vars.length) {
			var vd = s.vars[i];
			if (vd.scopeLevel == 0 && vd.funcPoolIdx >= 0) {
				out.push(Op.fclosure);
				out.push(vd.funcPoolIdx);
				putLocal(s, out, i);
			}
		}
	}

	static function variables(s:FunctionDef) {
		var code = s.code, out = bufA;
		out.resize(0);
		var pos = 0, n = code.length;
		while (pos < n) {
			var op = code[pos], next = pos + 1 + Op.SIZE[op];
			switch op {
				case Op.scope_get_var_undef | Op.scope_get_var | Op.scope_put_var | Op.scope_delete_var | Op.scope_put_var_init | Op.scope_get_var_checkthis
					| Op.scope_get_ref:
					scopeVar(s, out, code[pos + 1], code[pos + 2], op);
				case Op.eval:
					s.consts.push(evalScope(s, code[pos + 2]));
					out.push(op);
					out.push(code[pos + 1]);
					out.push(s.consts.length - 1);
				case Op.apply_eval:
					s.consts.push(evalScope(s, code[pos + 1]));
					out.push(op);
					out.push(s.consts.length - 1);
				case Op.scope_get_private_field | Op.scope_get_private_field2 | Op.scope_put_private_field | Op.scope_in_private_field:
					privateField(s, out, code[pos + 1], code[pos + 2], op);
				case Op.set_class_name:
				case Op.get_loc | Op.put_loc | Op.set_loc:
					// (the parser's own: a variable's or an argument's number)
					var idx = code[pos + 1];
					var cell = captured(s, idx);
					out.push(!cell ? op : op == Op.get_loc ? Op.get_cell : op == Op.put_loc ? Op.put_cell : Op.set_cell);
					out.push(slot(s, idx));
				case Op.rest:
					out.push(op);
					out.push(code[pos + 1]);
				case Op.enter_scope:
					var scope = code[pos + 1];
					var idx = s.scopes[scope].first;
					while (idx >= 0) {
						var vd = s.vars[idx];
						if (vd.scopeLevel != scope) break;
						enterVar(s, out, idx);
						idx = vd.scopeNext;
					}
					if (scope == s.bodyScope) {
						// (a module's are made by Modules before it runs)
						if (s.globalVars.length > 0 && s.module == null) globalDecl(s, out);
						hoisted(s, out);
					}
					idx = s.scopes[scope].first;
					while (idx >= 0) {
						var vd = s.vars[idx];
						if (vd.scopeLevel != scope) break;
						if (vd.kind == VarKind.FUNCTION_DECL || vd.kind == VarKind.NEW_FUNCTION_DECL) {
							out.push(Op.fclosure);
							out.push(vd.funcPoolIdx);
							putLocal(s, out, idx);
						}
						idx = vd.scopeNext;
					}
				case Op.leave_scope:
					var scope = code[pos + 1];
					var idx = s.scopes[scope].first;
					while (idx >= 0) {
						var vd = s.vars[idx];
						if (vd.scopeLevel != scope) break;
						if (vd.isCaptured) {
							out.push(Op.close_loc);
							out.push(slot(s, idx));
						}
						idx = vd.scopeNext;
					}
				case _:
					for (i in pos...next) out.push(code[i]);
			}
			pos = next;
		}
		s.code = null;
	}

	// ---- labels, and what a function starts with

	// (its resolved code in bufA, its parameters in cells)
	static function writesParameters(s:FunctionDef):Bool {
		var code = bufA, pos = 0;
		while (pos < code.length) {
			var op = code[pos];
			switch op {
				case Op.put_cell | Op.set_cell | Op.put_cell_check | Op.put_cell_check_init:
					if (code[pos + 1] < s.args.length) return true;
				case _:
			}
			pos += 1 + Op.SIZE[op];
		}
		return false;
	}

	static function labels(s:FunctionDef):Bool {
		var out = bufB;
		out.resize(0);
		var newConsts = constsBuf;
		newConsts.resize(0);
		// a function's own variables and arguments that closures capture: in cells from the start
		for (i in 0...s.args.length) if (s.args[i].isCaptured) {
			out.push(Op.new_cell);
			out.push(i);
		}
		for (i in 0...s.vars.length) if (s.vars[i].scopeLevel == 0 && s.vars[i].isCaptured) {
			out.push(Op.new_cell);
			out.push(slot(s, i));
		}
		inline function special(idx:Int, what:Int) if (idx >= 0) {
			out.push(Op.special_object);
			out.push(what);
			putLocal(s, out, idx);
		}
		special(s.homeObjectVarIdx, Special.HOME_OBJECT);
		special(s.thisActiveFuncVarIdx, Special.THIS_FUNC);
		special(s.newTargetVarIdx, Special.NEW_TARGET);
		if (s.thisVarIdx >= 0) {
			if (s.isDerivedClassConstructor) {
				var at = slot(s, s.thisVarIdx);
				if (s.vars[s.thisVarIdx].isCaptured) {
					// (the cell is there: its value is not)
					out.push(Op.push_const);
					newConsts.push(Code.UNINIT);
					out.push(newConsts.length - 1);
					out.push(Op.put_cell);
					out.push(at);
				} else {
					out.push(Op.set_loc_uninitialized);
					out.push(at);
				}
			} else {
				out.push(Op.push_this);
				putLocal(s, out, s.thisVarIdx);
			}
		}
		special(s.argumentsVarIdx, !s.mappedArguments ? Special.ARGUMENTS : s.ownParameters && !writesParameters(s) ? Special.GIVEN_ARGUMENTS : Special.MAPPED_ARGUMENTS);
		special(s.funcVarIdx, Special.THIS_FUNC);
		special(s.varObjectIdx, Special.VAR_OBJECT);

		elimTdz(s);
		fuse(s);
		var code = bufA;
		var oldConsts = s.consts;
		var ocLen = oldConsts.length;
		if (remapBuf.length < ocLen) remapBuf.resize(ocLen);
		for (i in 0...ocLen) remapBuf[i] = -1;
		var remap = remapBuf;
		var gcMapUsed = false;
		inline function keepConst(oi:Int):Int {
			var ni = remap[oi];
			if (ni < 0) {
				ni = newConsts.length;
				newConsts.push(oldConsts[oi]);
				remap[oi] = ni;
			}
			return ni;
		}
		inline function addGlobalCache(name:String):Int {
			var ni = gcMapUsed ? gcMap.get(name) : null;
			if (ni == null) {
				ni = newConsts.length;
				newConsts.push(globalCache(name));
				gcMap.set(name, ni);
				gcMapUsed = true;
			}
			return ni;
		}
		var labLen = s.labels.length;
		if (addrBuf.length < labLen) addrBuf.resize(labLen);
		for (i in 0...labLen) addrBuf[i] = -1;
		var addr = addrBuf;
		// (where a jump's operand is, and the label it names)
		var patches = patchesBuf;
		patches.resize(0);
		posBuf.resize(0);
		calleeBuf.resize(0);
		var hasRestOrInit = false;
		var pos = 0, n = code.length;
		while (pos < n) {
			var op = code[pos], next = pos + 1 + Op.SIZE[op];
			switch op {
				case Op.label:
					addr[code[pos + 1]] = out.length;
				case Op.line_num if (code[pos + 1] < 0):
					// (a call's callee's source span, kept apart as [pc, start, end] triples)
					var si = (-code[pos + 1] - 1) << 1;
					calleeBuf.push(out.length);
					calleeBuf.push(s.calleeSpans[si]);
					calleeBuf.push(s.calleeSpans[si + 1]);
				case Op.line_num:
					// (the operations' places, kept apart: nothing to run)
					var p = posBuf, pn = p.length;
					if (pn > 0 && p[pn - 2] == out.length) p[pn - 1] = code[pos + 1];
					else {
						p.push(out.length);
						p.push(code[pos + 1]);
					}
				case Op.nop:
				case Op.rest | Op.init_ctor:
					hasRestOrInit = true;
					for (i in pos...next) out.push(code[i]);
				case Op.push_const:
					var cv:Dynamic = oldConsts[code[pos + 1]];
					if (cv != null && Std.isOfType(cv, Float)) {
						out.push(Op.push_num);
						out.push(addNum(s, cv));
					} else {
						out.push(Op.push_const);
						out.push(keepConst(code[pos + 1]));
					}
				case Op.define_field:
					// (each its own, as a field read's: made a Sites.Site where it first runs, the shapes an object literal
					// goes through recorded on it)
					newConsts.push(oldConsts[code[pos + 1]]);
					out.push(op);
					out.push(newConsts.length - 1);
				case Op.fclosure | Op.apply_eval | Op.delete_var | Op.set_name | Op.private_symbol:
					out.push(op);
					out.push(keepConst(code[pos + 1]));
				case Op.throw_error | Op.define_method | Op.define_class:
					out.push(op);
					out.push(keepConst(code[pos + 1]));
					out.push(code[pos + 2]);
				case Op.eval:
					out.push(op);
					out.push(code[pos + 1]);
					out.push(keepConst(code[pos + 2]));
				case Op.global_decl:
					var gd:GlobalDecl = oldConsts[code[pos + 1]];
					for (i in 0...gd.pool.length) if (gd.pool[i] >= 0) gd.pool[i] = keepConst(gd.pool[i]);
					out.push(op);
					out.push(keepConst(code[pos + 1]));
				case Op.if_false | Op.if_true | Op.goto_ | Op.catch_ | Op.gosub:
					out.push(op);
					patches.push(out.length);
					out.push(code[pos + 1]);
				case Op.cmp_jump:
					out.push(op);
					out.push(code[pos + 1]);
					out.push(code[pos + 2]);
					patches.push(out.length);
					out.push(code[pos + 3]);
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
					out.push(op);
					out.push(code[pos + 1]);
					out.push(code[pos + 2]);
					out.push(code[pos + 3]);
					out.push(code[pos + 4]);
					patches.push(out.length);
					out.push(code[pos + 5]);
				case Op.get_field | Op.get_field2 | Op.put_field:
					// (each its own slot, lazily upgraded to Sites.Site on first hit; .length an array's or a string's at once)
					var key:String = oldConsts[code[pos + 1]];
					newConsts.push(key);
					out.push(op == Op.get_field && key == "length" ? Op.get_length : op);
					out.push(newConsts.length - 1);
				case Op.get_loc_field:
					var key:String = oldConsts[code[pos + 2]];
					newConsts.push(key);
					out.push(key == "length" ? Op.get_loc_length : Op.get_loc_field);
					out.push(code[pos + 1]);
					out.push(newConsts.length - 1);
				case Op.get_this_field:
					var key:String = oldConsts[code[pos + 1]];
					newConsts.push(key);
					out.push(Op.get_this_field);
					out.push(newConsts.length - 1);
				case Op.get_var | Op.get_var_undef | Op.put_var | Op.put_var_init:
					out.push(op);
					out.push(addGlobalCache(oldConsts[code[pos + 1]]));
				case Op.with_get_var | Op.with_put_var | Op.with_delete_var | Op.with_get_ref:
					out.push(op);
					out.push(keepConst(code[pos + 1]));
					// (negative: an address alone, what is before it a constant and no operation)
					patches.push(-out.length);
					out.push(code[pos + 2]);
					out.push(code[pos + 3]);
				case _:
					for (i in pos...next) out.push(code[i]);
			}
			pos = next;
		}
		for (patch in patches) {
			var p = patch < 0 ? -patch : patch, a = addr[out[p]];
			if (a < 0) throw "eval: a label without a place";
			if (patch < 0) out[p] = a;
			else if (out[p - 1] == Op.catch_) {
				newConsts.push(new CatchMark(a));
				out[p] = newConsts.length - 1;
			} else {
				out[p] = a;
				if (out[p - 1] == Op.goto_ && a < out.length) {
					var targetOp = out[a];
					if (targetOp == Op.return_ || targetOp == Op.return_undef) {
						out[p - 1] = targetOp;
						out[p] = Op.nop;
					}
				}
			}
		}
		if (s.module != null) for (g in s.globalVars) if (g.funcPoolIdx >= 0) g.funcPoolIdx = keepConst(g.funcPoolIdx);
		if (gcMapUsed) gcMap.clear();
		s.consts = null;
		return hasRestOrInit;
	}

	// Sound forward may-be-uninitialized dataflow for lexical locals/cells (slots 0..61).
	// Rewrites get_loc_check/put_loc_check/get_cell_check/put_cell_check to unchecked forms
	// whenever the slot is provably initialized on all paths, enabling fuse() superinstructions
	// on modern ES6+ let/const code.
	static function elimTdz(s:FunctionDef) {
		var code = bufA, n = code.length;
		var hasCheck = false;
		var hasCatch = false;
		var pos = 0;
		while (pos < n) {
			var op = code[pos];
			if (op == Op.get_loc_check || op == Op.put_loc_check || op == Op.get_cell_check || op == Op.put_cell_check) hasCheck = true;
			else if (op == Op.catch_) hasCatch = true;
			pos += 1 + Op.SIZE[op];
		}
		if (!hasCheck) return;

		var labLen = s.labels.length;
		if (addrBuf.length < labLen) addrBuf.resize(labLen);
		if (remapBuf.length < labLen) remapBuf.resize(labLen);
		var labLo = addrBuf, labHi = remapBuf;
		for (i in 0...labLen) {
			labLo[i] = 0;
			labHi[i] = 0;
		}
		// Derived constructor `this` starts uninitialized at function entry.
		var initLo = 0, initHi = 0;
		if (s.isDerivedClassConstructor && s.thisVarIdx >= 0) {
			var ts = slot(s, s.thisVarIdx);
			if (ts < 31) initLo |= 1 << ts else if (ts < 62) initHi |= 1 << (ts - 31);
		}
		var catchLo = 0, catchHi = 0;

		var changed = true;
		var iter = 0;
		while (changed && iter++ < 8) {
			changed = false;
			var lo = initLo, hi = initHi;
			var reachable = true;
			var seenCatch = false;
			pos = 0;
			while (pos < n) {
				var op = code[pos], next = pos + 1 + Op.SIZE[op];
				if (op == Op.label) {
					var l = code[pos + 1];
					if (reachable) {
						lo |= labLo[l];
						hi |= labHi[l];
					} else {
						lo = labLo[l];
						hi = labHi[l];
						reachable = true;
					}
					pos = next;
					continue;
				}
				if (!reachable) {
					pos = next;
					continue;
				}
				if (seenCatch) {
					var ncl = catchLo | lo, nch = catchHi | hi;
					if (ncl != catchLo || nch != catchHi) {
						catchLo = ncl;
						catchHi = nch;
						changed = true;
					}
				}
				switch op {
					case Op.set_loc_uninitialized:
						var loc = code[pos + 1];
						if (loc < 31) lo |= 1 << loc else if (loc < 62) hi |= 1 << (loc - 31);
					case Op.put_loc | Op.set_loc | Op.put_cell | Op.set_cell | Op.put_loc_check_init | Op.put_cell_check_init:
						var loc = code[pos + 1];
						if (loc < 31) lo &= ~(1 << loc) else if (loc < 62) hi &= ~(1 << (loc - 31));
					case Op.goto_:
						var l = code[pos + 1];
						var nl = labLo[l] | lo, nh = labHi[l] | hi;
						if (nl != labLo[l] || nh != labHi[l]) {
							labLo[l] = nl;
							labHi[l] = nh;
							changed = true;
						}
						reachable = false;
					case Op.if_false | Op.if_true | Op.gosub:
						var l = code[pos + 1];
						var nl = labLo[l] | lo, nh = labHi[l] | hi;
						if (nl != labLo[l] || nh != labHi[l]) {
							labLo[l] = nl;
							labHi[l] = nh;
							changed = true;
						}
					case Op.with_get_var | Op.with_put_var | Op.with_delete_var | Op.with_get_ref:
						var l = code[pos + 2];
						var nl = labLo[l] | lo, nh = labHi[l] | hi;
						if (nl != labLo[l] || nh != labHi[l]) {
							labLo[l] = nl;
							labHi[l] = nh;
							changed = true;
						}
					case Op.catch_:
						seenCatch = true;
						var l = code[pos + 1];
						var nl = labLo[l] | lo | catchLo, nh = labHi[l] | hi | catchHi;
						if (nl != labLo[l] || nh != labHi[l]) {
							labLo[l] = nl;
							labHi[l] = nh;
							changed = true;
						}
					case Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error | Op.ret:
						reachable = false;
					case _:
				}
				pos = next;
			}
		}
		if (changed) return; // did not converge within 8 iterations -> stay conservative

		// Final pass: rewrite provably-initialized *_check ops to unchecked ops.
		var lo = initLo, hi = initHi;
		var reachable = true;
		pos = 0;
		while (pos < n) {
			var op = code[pos], next = pos + 1 + Op.SIZE[op];
			if (op == Op.label) {
				var l = code[pos + 1];
				if (reachable) {
					lo |= labLo[l];
					hi |= labHi[l];
				} else {
					lo = labLo[l];
					hi = labHi[l];
					reachable = true;
				}
				pos = next;
				continue;
			}
			if (!reachable) {
				pos = next;
				continue;
			}
			switch op {
				case Op.set_loc_uninitialized:
					var loc = code[pos + 1];
					if (loc < 31) lo |= 1 << loc else if (loc < 62) hi |= 1 << (loc - 31);
				case Op.put_loc | Op.set_loc | Op.put_cell | Op.set_cell | Op.put_loc_check_init | Op.put_cell_check_init:
					var loc = code[pos + 1];
					if (loc < 31) lo &= ~(1 << loc) else if (loc < 62) hi &= ~(1 << (loc - 31));
				case Op.get_loc_check | Op.put_loc_check | Op.get_cell_check | Op.put_cell_check:
					var loc = code[pos + 1];
					if (loc < 62 && (loc < 31 ? (lo & (1 << loc)) == 0 : (hi & (1 << (loc - 31))) == 0)) {
						code[pos] = switch op {
							case Op.get_loc_check: Op.get_loc;
							case Op.put_loc_check: Op.put_loc;
							case Op.get_cell_check: Op.get_cell;
							case _: Op.put_cell;
						};
					}
				case Op.goto_ | Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error | Op.ret:
					reachable = false;
				case _:
			}
			pos = next;
		}
	}

	// Peephole fusion: strip dead keep-then-drop around assignments, unbox numeric
	// constants to push_num, fuse compare+branch, and combine common local/field/array idioms.
	static function fuse(s:FunctionDef) {
		// Pass 1: push_const(Float) -> push_num, strip dup/insert2/insert3 + put + drop, fuse compare + branch
		// (uses patchesBuf for p1 since bufB already holds the prologue written by labels())
		var code = bufA, p1 = patchesBuf;
		p1.resize(0);
		var pos = 0, n = code.length;
		while (pos < n) {
			var op = code[pos], next = pos + 1 + Op.SIZE[op];
			if (op == Op.push_const) {
				var cv:Dynamic = s.consts[code[pos + 1]];
				if (cv != null && Std.isOfType(cv, Float)) {
					p1.push(Op.push_num);
					p1.push(addNum(s, cv));
					pos = next;
					continue;
				}
			} else if (op == Op.dup && pos + 3 < n && code[pos + 3] == Op.drop) {
				var mop = code[pos + 1];
				if (mop == Op.put_loc || mop == Op.put_loc_check || mop == Op.put_cell || mop == Op.put_cell_check || mop == Op.put_var_ref || mop == Op.put_var_ref_check || mop == Op.put_var) {
					p1.push(mop);
					p1.push(code[pos + 2]);
					pos += 4;
					continue;
				}
			} else if (op == Op.insert2 && pos + 3 < n && code[pos + 1] == Op.put_field && code[pos + 3] == Op.drop) {
				p1.push(Op.put_field);
				p1.push(code[pos + 2]);
				pos += 4;
				continue;
			} else if (op == Op.insert3 && pos + 2 < n && code[pos + 1] == Op.put_array_el && code[pos + 2] == Op.drop) {
				p1.push(Op.put_array_el);
				pos += 3;
				continue;
			}
			var kind = switch op {
				case Op.lt: 0;
				case Op.lte: 1;
				case Op.gt: 2;
				case Op.gte: 3;
				case Op.strict_eq: 4;
				case Op.strict_neq: 5;
				case _: -1;
			};
			if (kind >= 0 && next < n && (code[next] == Op.if_false || code[next] == Op.if_true)) {
				p1.push(Op.cmp_jump);
				p1.push(kind);
				p1.push(code[next] == Op.if_true ? 1 : 0);
				p1.push(code[next + 1]);
				pos = next + 2;
				continue;
			}
			for (i in pos...next) p1.push(code[i]);
			pos = next;
		}
		// Pass 2: fuse local, closure-ref, field, and array superinstructions
		var out = bufA;
		out.resize(0);
		pos = 0;
		n = p1.length;
		while (pos < n) {
			var op = p1[pos], next = pos + 1 + Op.SIZE[op];
			if (op == Op.get_loc) {
				var loc = p1[pos + 1];
				if (pos + 5 < n && p1[pos + 2] == Op.post_inc && p1[pos + 3] == Op.put_loc && p1[pos + 4] == loc && p1[pos + 5] == Op.drop) {
					out.push(Op.inc_loc);
					out.push(loc);
					pos += 6;
					continue;
				}
				if (pos + 4 < n && p1[pos + 2] == Op.inc && p1[pos + 3] == Op.put_loc && p1[pos + 4] == loc) {
					out.push(Op.inc_loc);
					out.push(loc);
					pos += 5;
					continue;
				}
				if (pos + 5 < n && p1[pos + 2] == Op.post_dec && p1[pos + 3] == Op.put_loc && p1[pos + 4] == loc && p1[pos + 5] == Op.drop) {
					out.push(Op.dec_loc);
					out.push(loc);
					pos += 6;
					continue;
				}
				if (pos + 4 < n && p1[pos + 2] == Op.dec && p1[pos + 3] == Op.put_loc && p1[pos + 4] == loc) {
					out.push(Op.dec_loc);
					out.push(loc);
					pos += 5;
					continue;
				}
				if (pos + 6 < n && p1[pos + 2] == Op.get_loc && p1[pos + 4] == Op.add && p1[pos + 5] == Op.put_loc && p1[pos + 6] == loc) {
					out.push(Op.add_loc_loc);
					out.push(loc);
					out.push(p1[pos + 3]);
					pos += 7;
					continue;
				}
				if (pos + 6 < n && p1[pos + 2] == Op.get_loc && p1[pos + 4] == Op.push_num && p1[pos + 6] == Op.put_array_el) {
					out.push(Op.put_array_el_loc_num);
					out.push(loc);
					out.push(p1[pos + 3]);
					out.push(p1[pos + 5]);
					pos += 7;
					continue;
				}
				if (pos + 4 < n && p1[pos + 2] == Op.get_loc && p1[pos + 4] == Op.get_array_el) {
					out.push(Op.get_loc_array_el);
					out.push(loc);
					out.push(p1[pos + 3]);
					pos += 5;
					continue;
				}
				if (pos + 7 < n && p1[pos + 2] == Op.get_loc && p1[pos + 4] == Op.cmp_jump) {
					out.push(Op.cmp_loc_loc_jump);
					out.push(loc);
					out.push(p1[pos + 3]);
					out.push(p1[pos + 5]);
					out.push(p1[pos + 6]);
					out.push(p1[pos + 7]);
					pos += 8;
					continue;
				}
				if (pos + 7 < n && p1[pos + 2] == Op.push_num && p1[pos + 4] == Op.cmp_jump) {
					out.push(Op.cmp_loc_num_jump);
					out.push(loc);
					out.push(p1[pos + 3]);
					out.push(p1[pos + 5]);
					out.push(p1[pos + 6]);
					out.push(p1[pos + 7]);
					pos += 8;
					continue;
				}
				if (pos + 4 < n && p1[pos + 2] == Op.push_num && p1[pos + 4] == Op.sub) {
					out.push(Op.get_loc_sub_num);
					out.push(loc);
					out.push(p1[pos + 3]);
					pos += 5;
					continue;
				}
				if (pos + 4 < n && p1[pos + 2] == Op.push_num && p1[pos + 4] == Op.add) {
					out.push(Op.get_loc_add_num);
					out.push(loc);
					out.push(p1[pos + 3]);
					pos += 5;
					continue;
				}
				if (pos + 3 < n && p1[pos + 2] == Op.get_field) {
					out.push(Op.get_loc_field);
					out.push(loc);
					out.push(p1[pos + 3]);
					pos += 4;
					continue;
				}
			} else if (op == Op.get_var_ref) {
				var r = p1[pos + 1];
				if (pos + 5 < n && p1[pos + 2] == Op.post_inc && p1[pos + 3] == Op.put_var_ref && p1[pos + 4] == r && p1[pos + 5] == Op.drop) {
					out.push(Op.inc_var_ref);
					out.push(r);
					pos += 6;
					continue;
				}
				if (pos + 4 < n && p1[pos + 2] == Op.inc && p1[pos + 3] == Op.put_var_ref && p1[pos + 4] == r) {
					out.push(Op.inc_var_ref);
					out.push(r);
					pos += 5;
					continue;
				}
			} else if (op == Op.push_this && pos + 2 < n && p1[pos + 1] == Op.get_field) {
				out.push(Op.get_this_field);
				out.push(p1[pos + 2]);
				pos += 3;
				continue;
			}
			for (i in pos...next) out.push(p1[i]);
			pos = next;
		}
	}

	// ---- the stack a frame needs, after QuickJS's compute_stack_size: the
	// deepest its operand stack gets on any path (a frame's room is reserved
	// when it is entered, so a call it makes starts past it)
	public static function depth(code:Array<Int>, consts:Array<Dynamic>):Int {
		var need = code.length + 1;
		if (atBuf.length < need) atBuf.resize(need);
		for (i in 0...need) atBuf[i] = -1;
		var at = atBuf, work = workBuf;
		work.resize(0);
		work.push(0);
		var max = 0;
		at[0] = 0;
		inline function reach(pc:Int, d:Int) if (pc < need && at[pc] < d) {
			at[pc] = d;
			work.push(pc);
		}
		while (work.length > 0) {
			var pc = work.pop(), d = at[pc];
			if (pc >= code.length) continue;
			var op = code[pc], next = pc + 1 + Op.SIZE[op];
			var e = switch op {
				case Op.call: -code[pc + 1];
				case Op.call_method | Op.call_constructor: -code[pc + 1] - 1;
				case Op.array_from: 1 - code[pc + 1];
				case Op.eval: -code[pc + 1];
				case _: Op.STACK[op];
			}
			var after = d + e;
			if (after > max) max = after;
			if (d + 4 > max) max = d + 4;
			switch op {
				case Op.return_ | Op.return_undef | Op.return_async | Op.throw_ | Op.throw_error | Op.ret:
				case Op.goto_:
					reach(code[pc + 1], after);
				case Op.if_false | Op.if_true:
					reach(code[pc + 1], after);
					reach(next, after);
				case Op.cmp_jump:
					reach(code[pc + 3], after);
					reach(next, after);
				case Op.cmp_loc_num_jump | Op.cmp_loc_loc_jump:
					reach(code[pc + 5], after);
					reach(next, after);
				case Op.catch_:
					reach((consts[code[pc + 1]] : CatchMark).pos, after);
					reach(next, after);
				case Op.gosub:
					reach(code[pc + 1], d + 1);
					reach(next, d);
				case Op.with_get_var | Op.with_delete_var:
					reach(code[pc + 2], d);
					reach(next, d - 1);
				case Op.with_put_var:
					reach(code[pc + 2], d - 2);
					reach(next, d - 1);
				case Op.with_get_ref:
					reach(code[pc + 2], d + 1);
					reach(next, d - 1);
				case _:
					reach(next, after);
			}
		}
		return max + 2;
	}
}
