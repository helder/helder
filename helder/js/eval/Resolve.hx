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

class Resolve {
	static inline var ARG = FunctionDef.ARG_OFFSET;

	public static function create(fd:FunctionDef, src:String):Code {
		// the scopes' chains again, with every variable now known
		for (s in fd.scopes) s.first = -1;
		if (fd.hasParameterExpressions) fd.scopes[FunctionDef.ARG_SCOPE_INDEX].first = FunctionDef.ARG_SCOPE_END;
		for (idx in 0...fd.vars.length) {
			var vd = fd.vars[idx];
			vd.scopeNext = fd.scopes[vd.scopeLevel].first;
			fd.scopes[vd.scopeLevel].first = idx;
		}
		for (i in 2...fd.scopes.length) {
			var sd = fd.scopes[i];
			if (sd.first < 0) sd.first = fd.scopes[sd.parent].first;
		}
		for (vd in fd.vars) if (vd.scopeNext < 0 && vd.scopeLevel > 1) vd.scopeNext = fd.scopes[fd.scopes[vd.scopeLevel].parent].first;

		// (the functions inside first: what they capture is then known here)
		for (child in fd.children) fd.consts[child.parentCpoolIdx] = create(child, src);

		variables(fd);
		labels(fd);

		var c = new Code();
		c.code = fd.code;
		c.consts = fd.consts;
		c.argCount = fd.args.length;
		c.localCount = fd.args.length + fd.vars.length;
		c.definedArgCount = fd.definedArgCount;
		c.closureVars = fd.closureVars;
		c.name = fd.funcName;
		c.funcKind = fd.funcKind;
		c.hasPrototype = fd.hasPrototype;
		c.isConstructor = fd.hasPrototype;
		c.isClassConstructor = fd.funcType == FuncType.CLASS_CONSTRUCTOR || fd.funcType == FuncType.DERIVED_CLASS_CONSTRUCTOR;
		c.isDerivedClassConstructor = fd.isDerivedClassConstructor;
		c.isArrow = fd.funcType == FuncType.ARROW;
		c.needHomeObject = fd.hasHomeObject;
		c.names = [for (a in fd.args) a.name].concat([for (v in fd.vars) v.name]);
		if (!fd.isEval) c.source = src.substring(fd.sourceStart, fd.sourceEnd);
		fd.result = c;
		return c;
	}

	// ---- variables

	static function addVar(fd:FunctionDef, name:String):Int {
		fd.vars.push(new VarDef(name));
		return fd.vars.length - 1;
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

	static function scopeVar(s:FunctionDef, out:Array<Int>, nameIdx:Int, scopeLevel:Int, op:Int) {
		var name:String = s.consts[nameIdx];
		var pseudo = isPseudo(name);
		var isPut = op == Op.scope_put_var || op == Op.scope_put_var_init;
		inline function readOnly() {
			out.push(Op.throw_error);
			out.push(nameIdx);
			out.push(0);
		}
		// this function's scopes, from the one the name is used in
		var varIdx = -1, idx = s.scopes[scopeLevel].first;
		while (idx >= 0) {
			var vd = s.vars[idx];
			if (vd.name == name) {
				if (op == Op.scope_put_var && vd.isConst) return readOnly();
				varIdx = idx;
				break;
			}
			idx = vd.scopeNext;
		}
		var argScope = idx == FunctionDef.ARG_SCOPE_END;
		if (varIdx < 0) {
			// (from the parameters' scope the body's variables are not seen)
			if (!argScope) varIdx = findVar(s, name);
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
		// the functions around it
		var fd = s, found:FunctionDef = null;
		while (fd.parent != null) {
			scopeLevel = fd.parentScopeLevel;
			fd = fd.parent;
			idx = fd.scopes[scopeLevel].first;
			while (idx >= 0) {
				var vd = fd.vars[idx];
				if (vd.name == name) {
					if (op == Op.scope_put_var && vd.isConst) return readOnly();
					varIdx = idx;
					break;
				}
				idx = vd.scopeNext;
			}
			argScope = idx == FunctionDef.ARG_SCOPE_END;
			if (varIdx < 0 && !argScope) varIdx = findVar(fd, name);
			if (varIdx < 0 && pseudo) varIdx = pseudoVar(fd, name);
			if (varIdx < 0 && name == "arguments" && fd.hasArgumentsBinding) varIdx = argumentsVar(fd);
			if (varIdx < 0 && fd.isFuncExpr && fd.funcName == name) varIdx = funcVar(fd, name);
			if (varIdx >= 0) {
				found = fd;
				break;
			}
		}
		if (found == null) {
			// a global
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
		var ci:Int;
		if (varIdx & ARG != 0) {
			found.args[varIdx - ARG].isCaptured = true;
			ci = closureVar(s, found, true, true, varIdx - ARG, name, false, false, VarKind.NORMAL);
		} else {
			var vd = found.vars[varIdx];
			vd.isCaptured = true;
			ci = closureVar(s, found, true, false, varIdx, name, vd.isConst, vd.isLexical, vd.kind);
		}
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
		if (isPut) {
			if (cv.isLexical) out.push(op == Op.scope_put_var_init ? (name == "this" ? Op.put_var_ref_check_init : Op.put_var_ref) : Op.put_var_ref_check);
			else out.push(Op.put_var_ref);
		} else out.push(cv.isLexical ? Op.get_var_ref_check : Op.get_var_ref);
		out.push(ci);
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
			if (fd.parent == null) return Lib.error("SyntaxError", "undefined private field '" + name + "'");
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
		var code = s.code, out:Array<Int> = [];
		var pos = 0, n = code.length;
		while (pos < n) {
			var op = code[pos], next = pos + 1 + Op.SIZE[op];
			switch op {
				case Op.scope_get_var_undef | Op.scope_get_var | Op.scope_put_var | Op.scope_delete_var | Op.scope_put_var_init | Op.scope_get_var_checkthis:
					scopeVar(s, out, code[pos + 1], code[pos + 2], op);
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
					if (scope == s.bodyScope) hoisted(s, out);
					idx = s.scopes[scope].first;
					while (idx >= 0) {
						var vd = s.vars[idx];
						if (vd.scopeLevel != scope) break;
						if (vd.kind == VarKind.FUNCTION_DECL) {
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
				case Op.line_num:
				case _:
					for (i in pos...next) out.push(code[i]);
			}
			pos = next;
		}
		s.code = out;
	}

	// ---- labels, and what a function starts with

	static function labels(s:FunctionDef) {
		var code = s.code, out:Array<Int> = [];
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
					s.consts.push(Run.UNINIT);
					out.push(s.consts.length - 1);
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
		special(s.argumentsVarIdx, Special.ARGUMENTS);
		special(s.funcVarIdx, Special.THIS_FUNC);

		var addr:Array<Int> = [for (_ in 0...s.labels.length) -1];
		// (where a jump's operand is, and the label it names)
		var patches:Array<Int> = [];
		var pos = 0, n = code.length;
		while (pos < n) {
			var op = code[pos], next = pos + 1 + Op.SIZE[op];
			switch op {
				case Op.label:
					addr[code[pos + 1]] = out.length;
				case Op.nop:
				case Op.if_false | Op.if_true | Op.goto_ | Op.catch_ | Op.gosub:
					out.push(op);
					patches.push(out.length);
					out.push(code[pos + 1]);
				case _:
					for (i in pos...next) out.push(code[i]);
			}
			pos = next;
		}
		for (p in patches) {
			var a = addr[out[p]];
			if (a < 0) throw "eval: a label without a place";
			if (out[p - 1] == Op.catch_) {
				s.consts.push(new CatchMark(a));
				out[p] = s.consts.length - 1;
			} else out[p] = a;
		}
		s.code = out;
	}
}
