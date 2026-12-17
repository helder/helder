package helder.js;

import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;
import helder.js.Ir;
import helder.js.Val.Heap;
import helder.js.eval.Def;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;

// What a host gives the engine's module loader: a specifier resolved against its referrer's URL, and a
// module's source. The browser's are its own (import maps, CSP, SRI, its fetch); test262's read files.
typedef ModuleHost = {
	// the module's URL, or null with an error thrown (Rt.throwError)
	resolve:(spec:String, referrer:Null<String>) -> Null<String>,
	// its source, or null where it cannot be had
	fetch:(url:String) -> Null<String>,
}

// A Source Text Module Record (ECMA-262 16.2.1.6) and what Cyclic Module Records add (16.2.1.5): its
// bindings are engine cells, its function's upvalues, an import's the exporting module's own cell (so
// a binding is live), `import * as` a cell of the namespace.
class ModuleRecord {
	public var index:Int;
	public var url:String;
	public var def:ModuleDef;
	public var code:Code;
	public var proto:Proto = null;
	public var fn:I64 = (0 : I64);
	public var requested:Array<ModuleRecord> = [];
	// (each closure variable's cell: imports first, then its declarations, import.meta last)
	public var cells:Array<I64> = [];
	public var status = UNLINKED;
	public var error:I64 = (0 : I64);
	public var hasError = false;
	public var dfsIndex = 0;
	public var dfsAncestorIndex = 0;
	public var cycleRoot:ModuleRecord = null;
	public var hasTLA = false;
	public var asyncEvaluation = false;
	public var asyncOrder = 0;
	public var asyncParents:Array<ModuleRecord> = [];
	public var pendingAsyncDeps = 0;
	public var topLevelPromise:I64 = (0 : I64);
	public var namespace:I64 = (0 : I64);

	public static inline var UNLINKED = 0;
	public static inline var LINKING = 1;
	public static inline var LINKED = 2;
	public static inline var EVALUATING = 3;
	public static inline var EVALUATING_ASYNC = 4;
	public static inline var EVALUATED = 5;

	public function new(index:Int, url:String) {
		this.index = index;
		this.url = url;
	}
}

// ES modules on the engine (ECMA-262 16.2.1): loaded through the host, linked (InnerModuleLinking,
// InitializeEnvironment, ResolveExport) and evaluated (InnerModuleEvaluation and the async module
// algorithms: top-level await), namespaces (10.4.6) and import(). Errors are the engine's: a call that
// fails returns null or EXC with Rt.hasExc set.
class ModuleRt {
	public static var host:Null<ModuleHost> = null;

	static var registry = new Map<String, ModuleRecord>();
	static var all:Array<ModuleRecord> = [];
	static var asyncOrderNext = 1;

	public static inline var B_MOD_FULFILLED = 340;
	public static inline var B_MOD_REJECTED  = 341;
	public static inline var B_NS_TRAP       = 342; // a namespace's handler's traps: bound to [module index, trap]
	public static inline var B_IMPORT_DONE   = 343; // import()'s evaluation fulfilled: bound to [module index, promise]
	public static inline var B_IMPORT_FAIL   = 344; // or rejected

	// (a fresh module map: a new page's)
	public static function reset() {
		registry = new Map();
		all = [];
	}

	public static function traceRoots(markVal:I64->Void) {
		for (m in all) {
			for (c in m.cells) markVal(c);
			markVal(m.fn);
			markVal(m.error);
			markVal(m.topLevelPromise);
			markVal(m.namespace);
		}
		for (cells in nsCells) for (c in cells) markVal(c);
	}

	// ---- loading

	static function fail(type:String, message:String):Null<ModuleRecord> {
		Rt.throwError(type, message);
		return null;
	}

	// a module and those it requests, each parsed once by its URL
	public static function load(url:String):Null<ModuleRecord> {
		var m = registry.get(url);
		if (m != null) return m;
		var src = host == null ? null : host.fetch(url);
		if (Rt.hasExc) return null;
		if (src == null) return fail("TypeError", "Failed to fetch module " + url);
		return compile(url, src);
	}

	// a module from its source (a page's inline module script, a test's file), and what it requests
	public static function compile(url:String, src:String):Null<ModuleRecord> {
		var fd = try Parser.program(src, Parser.MODULE) catch (e:Dynamic) return parseError(e, url);
		fd.url = url;
		var code = try Resolve.create(fd, src) catch (e:Dynamic) return parseError(e, url);
		var m = new ModuleRecord(all.length, url);
		m.def = fd.module;
		m.code = code;
		m.hasTLA = code.funcKind != FuncKind.NORMAL;
		registry.set(url, m);
		all.push(m);
		// (its own bindings' cells, made now: a module that imports from it in a cycle finds them)
		var cvs = code.closureVars, n = m.def.imports.length;
		for (i in 0...cvs.length) m.cells.push(i < n ? (0 : I64) : Val.ofCell(Heap.newCell(cvs[i].isLexical ? Val.HOLE() : Val.UNDEF())));
		var meta = Heap.newObj(Val.NULL());
		Rt.objSetOwn(meta, Heap.internHx("url"), Val.ofStr(Heap.fromHx(url)));
		Mem.setI64(Val.asPtr(m.cells[cvs.length - 1]), 0, Val.ofObj(meta));
		for (spec in m.def.requests) {
			var target = host == null ? null : host.resolve(spec, url);
			if (target == null) {
				if (!Rt.hasExc) Rt.throwError("TypeError", "Cannot resolve module specifier '" + spec + "' from " + url);
				return dropFailed(m);
			}
			var r = load(target);
			if (r == null) return dropFailed(m);
			m.requested.push(r);
		}
		return m;
	}

	// (a module whose graph did not load: gone from the map, so that a later import tries again)
	static function dropFailed(m:ModuleRecord):Null<ModuleRecord> {
		if (m.status == ModuleRecord.UNLINKED) registry.remove(m.url);
		return null;
	}

	// (a parse error: the front end's text, "SyntaxError: ...", as an engine error, with the module's URL)
	static function parseError(e:Dynamic, url:String):Null<ModuleRecord> {
		var s = Std.string(e);
		var colon = s.indexOf(":");
		var type = colon > 0 ? s.substr(0, colon) : "SyntaxError";
		var message = colon > 0 ? StringTools.trim(s.substr(colon + 1)) : s;
		return fail(type, message + " in " + url);
	}

	// ---- linking (16.2.1.5.1)

	public static function link(m:ModuleRecord):Bool {
		var stack:Array<ModuleRecord> = [];
		if (innerLink(m, stack, 0) < 0) {
			for (s in stack) s.status = ModuleRecord.UNLINKED;
			return false;
		}
		return true;
	}

	static function innerLink(m:ModuleRecord, stack:Array<ModuleRecord>, index:Int):Int {
		if (m.status != ModuleRecord.UNLINKED) return index;
		m.status = ModuleRecord.LINKING;
		m.dfsIndex = index;
		m.dfsAncestorIndex = index;
		index++;
		stack.push(m);
		for (r in m.requested) {
			index = innerLink(r, stack, index);
			if (index < 0) return -1;
			if (r.status == ModuleRecord.LINKING && r.dfsAncestorIndex < m.dfsAncestorIndex) m.dfsAncestorIndex = r.dfsAncestorIndex;
		}
		if (!initializeEnvironment(m)) return -1;
		if (m.dfsAncestorIndex == m.dfsIndex) {
			while (true) {
				var s = stack.pop();
				s.status = ModuleRecord.LINKED;
				if (s == m) break;
			}
		}
		return index;
	}

	// a ResolveExport result: a module's binding, or its namespace (name null); AMBIGUOUS a star's conflict
	static final AMBIGUOUS:{module:ModuleRecord, name:Null<String>} = {module: null, name: null};

	static function resolveExport(m:ModuleRecord, name:String, seen:Array<String>):Null<{module:ModuleRecord, name:Null<String>}> {
		var key = m.index + "\x00" + name;
		if (seen.indexOf(key) >= 0) return null;
		seen.push(key);
		for (e in m.def.exports) if (e.name == name) {
			// (a local export of an imported binding is that import's)
			var imp = importEntry(m, e.local);
			if (imp == null) return {module: m, name: e.local};
			var from = m.requested[imp.request];
			return imp.name == "*" ? {module: from, name: null} : resolveExport(from, imp.name, seen);
		}
		for (e in m.def.indirect) if (e.name == name) {
			var from = m.requested[e.request];
			return e.imported == "*" ? {module: from, name: null} : resolveExport(from, e.imported, seen);
		}
		if (name == "default") return null;
		var found:{module:ModuleRecord, name:Null<String>} = null;
		for (s in m.def.stars) {
			var r = resolveExport(m.requested[s], name, seen);
			if (r == AMBIGUOUS) return r;
			if (r != null) {
				if (found == null) found = r;
				else if (r.module != found.module || r.name != found.name) return AMBIGUOUS;
			}
		}
		return found;
	}

	static function importEntry(m:ModuleRecord, local:String):Null<ImportEntry> {
		for (i in m.def.imports) if (i.local == local) return i;
		return null;
	}

	// (the cell a resolved binding is: a module's own binding's, or a cell holding its namespace)
	static function cellOf(r:{module:ModuleRecord, name:Null<String>}):I64 {
		if (r.name == null) {
			var ns = namespace(r.module);
			return ns == Val.EXC() ? ns : Val.ofCell(Heap.newCell(ns));
		}
		var cvs = r.module.code.closureVars;
		for (i in 0...cvs.length) if (cvs[i].name == r.name) return r.module.cells[i];
		return Rt.throwError("SyntaxError", "The module '" + r.module.url + "' has no binding '" + r.name + "'");
	}

	// InitializeEnvironment (16.2.1.6.4): indirect exports must resolve; each import its cell; function
	// declarations made (a cycle sees them before any module runs)
	static function initializeEnvironment(m:ModuleRecord):Bool {
		for (e in m.def.indirect) if (e.imported != "*") {
			var r = resolveExport(m.requested[e.request], e.imported, []);
			if (r == null || r == AMBIGUOUS) {
				Rt.throwError("SyntaxError", "The requested module '" + m.requested[e.request].url + "' does not provide an export named '" + e.imported + "'");
				return false;
			}
		}
		var cvs = m.code.closureVars;
		for (i in 0...m.def.imports.length) {
			var imp = m.def.imports[i];
			var from = m.requested[imp.request];
			var r = imp.name == "*" ? {module: from, name: null} : resolveExport(from, imp.name, []);
			if (r == null || r == AMBIGUOUS) {
				Rt.throwError("SyntaxError", "The requested module '" + from.url + "' " + (r == null ? "does not provide an export named '" : "provides an ambiguous export named '") + imp.name + "'");
				return false;
			}
			var c = cellOf(r);
			if (c == Val.EXC()) return false;
			// (the closure variable this import is: by its local name)
			for (j in 0...cvs.length) if (cvs[j].name == imp.local) m.cells[j] = c;
		}
		m.proto = Ir.compile(m.code, false);
		var upvals = Heap.newUpvals(m.cells.length);
		for (i in 0...m.cells.length) Mem.setPtr(upvals, i * 8, Val.asPtr(m.cells[i]));
		m.fn = Val.ofFn(Heap.newFn(m.proto.id, 0, m.proto.meta, upvals, Val.NULL()));
		if (m.code.functions != null && m.proto.childProtoIds != null) {
			for (i in m.def.imports.length...cvs.length - 1) {
				var pool:Null<Int> = m.code.functions.get(cvs[i].name);
				if (pool == null) continue;
				var childPid = m.proto.childProtoIds.get(pool);
				if (childPid == null) continue;
				var f = Vm.makeClosure(childPid, m.proto, Ptr.nil(), upvals);
				var cell = Val.asPtr(m.cells[i]);
				Mem.setI64(cell, 0, f);
				Heap.writeBarrierVal(cell, f);
			}
		}
		return true;
	}

	// ---- evaluation (16.2.1.5.3)

	// Evaluate(): the promise of its evaluation
	public static function evaluate(module:ModuleRecord):I64 {
		var m = module;
		if (m.status == ModuleRecord.EVALUATING_ASYNC || m.status == ModuleRecord.EVALUATED) m = m.cycleRoot != null ? m.cycleRoot : m;
		if (m.topLevelPromise != (0 : I64)) return m.topLevelPromise;
		var stack:Array<ModuleRecord> = [];
		var p = PromiseRt.makePromise();
		m.topLevelPromise = p;
		if (innerEvaluate(m, stack, 0) < 0) {
			var err = Rt.excVal;
			Rt.hasExc = false;
			for (s in stack) {
				s.status = ModuleRecord.EVALUATED;
				s.error = err;
				s.hasError = true;
			}
			PromiseRt.rejectPromise(p, err);
		} else if (!m.asyncEvaluation) PromiseRt.resolvePromise(p, Val.UNDEF());
		return p;
	}

	static function throwStored(m:ModuleRecord):Int {
		Rt.throwExc(m.error);
		return -1;
	}

	static function innerEvaluate(m:ModuleRecord, stack:Array<ModuleRecord>, index:Int):Int {
		if (m.status == ModuleRecord.EVALUATING_ASYNC || m.status == ModuleRecord.EVALUATED) return m.hasError ? throwStored(m) : index;
		if (m.status == ModuleRecord.EVALUATING) return index;
		m.status = ModuleRecord.EVALUATING;
		m.dfsIndex = index;
		m.dfsAncestorIndex = index;
		m.pendingAsyncDeps = 0;
		index++;
		stack.push(m);
		for (r0 in m.requested) {
			var r = r0;
			index = innerEvaluate(r, stack, index);
			if (index < 0) return -1;
			if (r.status == ModuleRecord.EVALUATING) {
				if (r.dfsAncestorIndex < m.dfsAncestorIndex) m.dfsAncestorIndex = r.dfsAncestorIndex;
			} else {
				r = r.cycleRoot != null ? r.cycleRoot : r;
				if (r.hasError) return throwStored(r);
			}
			if (r.asyncEvaluation) {
				m.pendingAsyncDeps++;
				r.asyncParents.push(m);
			}
		}
		if (m.pendingAsyncDeps > 0 || m.hasTLA) {
			m.asyncEvaluation = true;
			m.asyncOrder = asyncOrderNext++;
			if (m.pendingAsyncDeps == 0) executeAsync(m);
		} else if (!executeSync(m)) return -1;
		if (m.dfsAncestorIndex == m.dfsIndex) {
			while (true) {
				var s = stack.pop();
				s.status = s.asyncEvaluation ? ModuleRecord.EVALUATING_ASYNC : ModuleRecord.EVALUATED;
				s.cycleRoot = m;
				if (s == m) break;
			}
		}
		return index;
	}

	// (its body, run now: false with the error thrown)
	static function executeSync(m:ModuleRecord):Bool {
		var f = Val.asPtr(m.fn);
		var r = Vm.execJs(f, Mem.getI32(f, Val.FN_PROTO_ID), Val.UNDEF(), Ptr.nil(), 0, false);
		return r != Val.EXC() && !Rt.hasExc;
	}

	// ExecuteAsyncModule: its body as an async function, its end reported to the algorithms below
	static function executeAsync(m:ModuleRecord) {
		var f = Val.asPtr(m.fn);
		var p = Vm.execJs(f, Mem.getI32(f, Val.FN_PROTO_ID), Val.UNDEF(), Ptr.nil(), 0, false);
		if (p == Val.EXC() || Rt.hasExc) {
			// (an async body does not throw: its promise rejects; a body that is not async, here for its
			// dependencies, does)
			var err = Rt.excVal;
			Rt.hasExc = false;
			p = PromiseRt.makePromise();
			PromiseRt.rejectPromise(p, err);
		} else if (!PromiseRt.isPromise(p)) {
			var q = PromiseRt.makePromise();
			PromiseRt.resolvePromise(q, Val.UNDEF());
			p = q;
		}
		var onFul = Rt.makeBoundNative(B_MOD_FULFILLED, 1, Val.ofInt(m.index));
		var onRej = Rt.makeBoundNative(B_MOD_REJECTED, 1, Val.ofInt(m.index));
		PromiseRt.promiseThen(p, onFul, onRej);
	}

	// AsyncModuleExecutionFulfilled
	static function asyncFulfilled(m:ModuleRecord) {
		if (m.status == ModuleRecord.EVALUATED) return;
		// (done: a module that imports it later waits for nothing of it; asyncOrder still orders its parents)
		m.asyncEvaluation = false;
		m.status = ModuleRecord.EVALUATED;
		if (m.topLevelPromise != (0 : I64)) PromiseRt.resolvePromise(m.topLevelPromise, Val.UNDEF());
		var execList:Array<ModuleRecord> = [];
		gatherAvailableAncestors(m, execList);
		execList.sort((a, b) -> a.asyncOrder - b.asyncOrder);
		for (e in execList) {
			if (e.status == ModuleRecord.EVALUATED) continue;
			if (e.hasTLA) executeAsync(e);
			else if (!executeSync(e)) {
				var err = Rt.excVal;
				Rt.hasExc = false;
				asyncRejected(e, err);
			} else {
				e.asyncEvaluation = false;
				e.status = ModuleRecord.EVALUATED;
				if (e.topLevelPromise != (0 : I64)) PromiseRt.resolvePromise(e.topLevelPromise, Val.UNDEF());
			}
		}
	}

	static function gatherAvailableAncestors(m:ModuleRecord, execList:Array<ModuleRecord>) {
		for (p in m.asyncParents) {
			var root = p.cycleRoot != null ? p.cycleRoot : p;
			if (execList.indexOf(p) < 0 && !root.hasError) {
				p.pendingAsyncDeps--;
				if (p.pendingAsyncDeps == 0) {
					execList.push(p);
					if (!p.hasTLA) gatherAvailableAncestors(p, execList);
				}
			}
		}
	}

	// AsyncModuleExecutionRejected
	static function asyncRejected(m:ModuleRecord, err:I64) {
		if (m.status == ModuleRecord.EVALUATED) return;
		m.error = err;
		m.hasError = true;
		m.status = ModuleRecord.EVALUATED;
		for (p in m.asyncParents) asyncRejected(p, err);
		if (m.topLevelPromise != (0 : I64)) PromiseRt.rejectPromise(m.topLevelPromise, err);
	}

	// ---- namespaces (10.4.6): an exotic object; until the object model has exotic kinds of its own, a
	// proxy whose handler's traps are native, over a non-extensible target with the same keys

	static inline var T_GET = 0;
	static inline var T_SET = 1;
	static inline var T_HAS = 2;
	static inline var T_DELETE = 3;
	static inline var T_OWNKEYS = 4;
	static inline var T_GETDESC = 5;
	static inline var T_DEFINE = 6;
	static inline var T_GETPROTO = 7;
	static inline var T_SETPROTO = 8;
	static inline var T_ISEXT = 9;
	static inline var T_PREVENT = 10;
	static final TRAP_NAMES = ["get", "set", "has", "deleteProperty", "ownKeys", "getOwnPropertyDescriptor", "defineProperty",
		"getPrototypeOf", "setPrototypeOf", "isExtensible", "preventExtensions"];

	// (its export names, sorted by code units, and each one's cell)
	static var nsNames:Map<Int, Array<String>> = new Map();
	static var nsCells:Map<Int, Map<String, I64>> = new Map();

	static function exportNames(m:ModuleRecord, seen:Array<ModuleRecord>):Array<String> {
		if (seen.indexOf(m) >= 0) return [];
		seen.push(m);
		var out = [for (e in m.def.exports) e.name].concat([for (e in m.def.indirect) e.name]);
		for (s in m.def.stars) for (n in exportNames(m.requested[s], seen)) if (n != "default" && out.indexOf(n) < 0) out.push(n);
		return out;
	}

	// GetModuleNamespace
	public static function namespace(m:ModuleRecord):I64 {
		if (m.namespace != (0 : I64)) return m.namespace;
		var names:Array<String> = [];
		var cells = new Map<String, I64>();
		for (n in exportNames(m, [])) {
			var r = resolveExport(m, n, []);
			if (r == null || r == AMBIGUOUS) continue;
			names.push(n);
		}
		names.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		nsNames.set(m.index, names);
		nsCells.set(m.index, cells);
		var target = Heap.newObj(Val.NULL());
		for (n in names) Rt.defineOwnRaw(target, Heap.internHx(n), Val.UNDEF(), Val.A_PERMANENT);
		Rt.defineOwnRaw(target, Rt.symToStringTag, Val.ofStr(Heap.internHx("Module")), Val.A_HIDDEN | Val.A_READONLY | Val.A_PERMANENT);
		Rt.setObjFlags(target, Rt.getObjFlags(target) | Val.DF_NOT_EXTENSIBLE);
		var handler = Heap.newObj(Val.NULL());
		for (t in 0...TRAP_NAMES.length) {
			var st = Heap.newArr(2, 2, Val.ELEM_VAL, Rt.arrProto);
			Heap.arrSet(st, 0, Val.ofInt(m.index));
			Heap.arrSet(st, 1, Val.ofInt(t));
			Rt.objSetOwn(handler, Heap.internHx(TRAP_NAMES[t]), Rt.makeBoundNative(B_NS_TRAP, 3, Val.ofArr(st)));
		}
		// (set before the cells are resolved: an export of its own namespace finds it)
		m.namespace = ProxyRt.makeProxy(Val.ofObj(target), Val.ofObj(handler)).proxy;
		for (n in names) {
			var c = cellOf(resolveExport(m, n, []));
			if (c == Val.EXC()) return c;
			cells.set(n, c);
		}
		return m.namespace;
	}

	// a namespace's binding's value: a ReferenceError before it is initialized
	static function bindingValue(cells:Map<String, I64>, name:String):I64 {
		var v = Mem.getI64(Val.asPtr(cells.get(name)), 0);
		if (v == Val.HOLE()) return Rt.throwError("ReferenceError", "Cannot access '" + name + "' before initialization");
		return v;
	}

	static function nsTrap(m:ModuleRecord, trap:Int, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		var target = argAt(0);
		var names = nsNames.get(m.index);
		var cells = nsCells.get(m.index);
		var key = argAt(1);
		inline function exportName():Null<String> return Val.isStr(key) && names.indexOf(Heap.toHx(Val.asPtr(key))) >= 0 ? Heap.toHx(Val.asPtr(key)) : null;
		switch trap {
			case T_GET:
				if (Val.isSym(key)) return Rt.getProp(target, Val.asPtr(key));
				var n = exportName();
				return n == null ? Val.UNDEF() : bindingValue(cells, n);
			case T_SET:
				return Val.FALSE();
			case T_HAS:
				if (Val.isSym(key)) return Val.ofBool(Rt.hasOwnProp(target, Val.asPtr(key)));
				return Val.ofBool(exportName() != null);
			case T_DELETE:
				if (Val.isSym(key)) return Rt.delElem(target, key);
				return Val.ofBool(exportName() == null);
			case T_OWNKEYS:
				var out = Heap.newArr(0, names.length + 1, Val.ELEM_VAL, Rt.arrProto);
				for (n in names) Heap.arrPush(out, Val.ofStr(Heap.internHx(n)));
				Heap.arrPush(out, Val.ofSym(Rt.symToStringTag));
				return Val.ofArr(out);
			case T_GETDESC:
				if (Val.isSym(key)) return Rt.getOwnDescObj(target, Val.asPtr(key));
				var n = exportName();
				if (n == null) return Val.UNDEF();
				var v = bindingValue(cells, n);
				if (v == Val.EXC()) return v;
				var d = Heap.newObj(Rt.objProto);
				Rt.objSetOwn(d, Rt.sValue, v);
				Rt.objSetOwn(d, Heap.internHx("writable"), Val.TRUE());
				Rt.objSetOwn(d, Heap.internHx("enumerable"), Val.TRUE());
				Rt.objSetOwn(d, Heap.internHx("configurable"), Val.FALSE());
				return Val.ofObj(d);
			case T_DEFINE:
				// ([[DefineOwnProperty]]: a symbol's the ordinary one; an export's only what it already is)
				var desc = argAt(2);
				if (Val.isSym(key)) {
					var r = Rt.defineOwnProp(target, Val.asPtr(key), desc);
					if (Rt.hasExc) {
						Rt.hasExc = false;
						return Val.FALSE();
					}
					return r == Val.EXC() ? Val.FALSE() : Val.TRUE();
				}
				var n = exportName();
				if (n == null) return Val.FALSE();
				var d = Rt.toPropDesc(desc);
				if (Rt.hasExc) return Val.EXC();
				if (d.hasC && d.c || d.hasE && !d.e || d.hasG || d.hasS || d.hasW && !d.w) return Val.FALSE();
				if (d.hasV) {
					var v = bindingValue(cells, n);
					if (v == Val.EXC()) return v;
					return Val.ofBool(Rt.sameValue(d.v, v));
				}
				return Val.TRUE();
			case T_GETPROTO:
				return Val.NULL();
			case T_SETPROTO:
				return Val.ofBool(key == Val.NULL());
			case T_ISEXT:
				return Val.FALSE();
			case _:
				return Val.TRUE();
		}
	}

	// ---- import() (HostLoadImportedModule, ContinueDynamicImport)

	public static function dynamicImport(specVal:I64, referrer:String):I64 {
		var p = PromiseRt.makePromise();
		inline function reject():I64 {
			var err = Rt.excVal;
			Rt.hasExc = false;
			PromiseRt.rejectPromise(p, err);
			return p;
		}
		var sp = Rt.toStrPtr(specVal);
		if (Rt.hasExc) return reject();
		var ref = referrer == "" || referrer == "<anonymous>" ? null : referrer;
		var url = host == null ? null : host.resolve(Heap.toHx(sp), ref);
		if (url == null) {
			if (!Rt.hasExc) Rt.throwError("TypeError", "Cannot resolve module specifier '" + Heap.toHx(sp) + "'");
			return reject();
		}
		var m = load(url);
		if (m == null || !link(m)) return reject();
		var ev = evaluate(m);
		var st = Heap.newArr(2, 2, Val.ELEM_VAL, Rt.arrProto);
		Heap.arrSet(st, 0, Val.ofInt(m.index));
		Heap.arrSet(st, 1, p);
		PromiseRt.promiseThen(ev, Rt.makeBoundNative(B_IMPORT_DONE, 1, Val.ofArr(st)), Rt.makeBoundNative(B_IMPORT_FAIL, 1, Val.ofArr(st)));
		return p;
	}

	public static function callBuiltin(bid:Int, self:I64, args:Ptr, argc:Int):I64 {
		inline function argAt(i:Int):I64 return i < argc ? Mem.getI64(args, i * 8) : Val.UNDEF();
		var home = Mem.getI64(Rt.curBuiltinFn, Val.FN_HOME);
		switch bid {
			case B_MOD_FULFILLED:
				asyncFulfilled(all[Val.asInt(home)]);
				return Val.UNDEF();
			case B_MOD_REJECTED:
				asyncRejected(all[Val.asInt(home)], argAt(0));
				return Val.UNDEF();
			case B_NS_TRAP:
				var st = Val.asPtr(home);
				return nsTrap(all[Val.asInt(Heap.arrGet(st, 0))], Val.asInt(Heap.arrGet(st, 1)), args, argc);
			case B_IMPORT_DONE:
				var st = Val.asPtr(home);
				var m = all[Val.asInt(Heap.arrGet(st, 0))];
				var p = Heap.arrGet(st, 1);
				var ns = namespace(m);
				if (ns == Val.EXC()) {
					var err = Rt.excVal;
					Rt.hasExc = false;
					PromiseRt.rejectPromise(p, err);
				} else PromiseRt.resolvePromise(p, ns);
				return Val.UNDEF();
			case B_IMPORT_FAIL:
				PromiseRt.rejectPromise(Heap.arrGet(Val.asPtr(home), 1), argAt(0));
				return Val.UNDEF();
			case _:
				return Rt.throwError("Error", "unknown builtin " + bid);
		}
	}
}
