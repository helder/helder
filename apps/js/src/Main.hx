import helder.js.Gc;
import helder.js.Ir;
import helder.js.PromiseRt;
import helder.js.Rt;
import helder.js.Val;
import helder.js.Vm;
import helder.js.jit.JitA64;
#if (hxmc.arch != "arm64")
import helder.js.jit.JitX64;
#end
import helder.js.jit.SsaIr;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;
import helder.js.jit.JitMem;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

@:hxmc.unsafe(gc)
class Main {
	// a module and its graph: loaded, linked, evaluated, the event loop run; 1 on an uncaught error
	static function runModule(path:String, src:String):Int {
		var m = helder.js.ModuleRt.compile(path, src);
		var ok = m != null && helder.js.ModuleRt.link(m);
		var p = ok ? helder.js.ModuleRt.evaluate(m) : Val.EXC();
		if (ok) PromiseRt.drainAll();
		if (ok && PromiseRt.getState(p) != PromiseRt.STATE_REJECTED && !Rt.hasExc) return 0;
		var ev = ok && !Rt.hasExc ? PromiseRt.getResult(p) : Rt.excVal;
		Rt.hasExc = false;
		var msg = Val.isObj(ev) ? Heap.toHx(Rt.toStrPtr(Rt.getProp(ev, Rt.sName))) + ": " + Heap.toHx(Rt.toStrPtr(Rt.getProp(ev, Rt.sMessage))) : Heap.toHx(Rt.toStrPtr(ev));
		Sys.stderr().writeString("Uncaught " + msg + "\n");
		return 1;
	}

	static function main() {
		var args = Sys.args();
		var file:String = null;
		var stats = false;
		var noJit = false;
		for (a in args) {
			if (a == "--stats") stats = true;
			else if (a == "--no-jit") noJit = true;
			else if (a == "--trace-jit") JitA64.trace = true;
			else if (a == "--trace-ssa") SsaBuilder.trace = true;
			else if (a == "--no-ssa") SsaBuilder.enabled = false;
			else if (a == "--ssa-all") SsaBuilder.forceAll = true;
			else if (a == "--profile") JitA64.profile = true;
			else if (a == "--trace-deopt") SsaBuilder.traceDeopt = true;
			else if (a == "--jit-map") SsaBuilder.jitMap = true;
			else if (a == "--print-opt-code") SsaBuilder.printCode = true;
			else if (StringTools.startsWith(a, "--print-opt-code=")) {
				SsaBuilder.printCode = true;
				SsaBuilder.codeFilter = a.substr("--print-opt-code=".length);
			} else if (a == "--dump-ssa") SsaBuilder.dumpSsa = true;
			else if (StringTools.startsWith(a, "--dump-ssa=")) {
				SsaBuilder.dumpSsa = true;
				SsaBuilder.ssaFilter = a.substr("--dump-ssa=".length);
			} else if (StringTools.startsWith(a, "--")) {}
			else file = a;
		}
		if (file == null) {
			Sys.stderr().writeString("usage: helder-js [--stats] [--no-jit] script.js\n");
			Sys.exit(2);
		}

		var mainSp = Mem.stack(8);
		var t0 = haxe.Timer.stamp();
		Vm.init();
		Gc.init(mainSp);
		Vm.jitEnabled = !noJit;
		if (!noJit) {
			#if (hxmc.arch != "x86_64")
			if (JitMem.isArm64()) JitA64.init();
			#end
			#if (hxmc.arch != "arm64")
			if (JitMem.isX64()) JitX64.init();
			#end
		}

		var src = sys.io.File.getContent(file);
		var tp0 = haxe.Timer.stamp();
		// (a .mjs file runs as a module: its imports from files beside it)
		helder.js.ModuleRt.host = helder.js.ModuleFiles.host();
		if (StringTools.endsWith(file, ".mjs")) Sys.exit(runModule(haxe.io.Path.normalize(sys.FileSystem.absolutePath(file)), src));
		var c = try Resolve.create(Parser.program(src, Parser.SCRIPT), src) catch (e:Dynamic) {
			Sys.stderr().writeString("SyntaxError: " + Std.string(e) + "\n");
			Sys.exit(1);
			null;
		};
		var proto = Ir.compile(c, true);
		var parseMs = (haxe.Timer.stamp() - tp0) * 1000.0;

		var fn = Heap.newFn(proto.id, 0, proto.meta, Ptr.nil(), Val.NULL());
		var r = Vm.execJs(fn, proto.id, Rt.globalThisVal, Ptr.nil(), 0, false);
		if (r != Val.EXC() && !Rt.hasExc) PromiseRt.drainAll();

		var totalMs = (haxe.Timer.stamp() - t0) * 1000.0;
		var status = 0;
		if (r == Val.EXC()) {
			var ev = Rt.excVal;
			var msg = if (Val.isObj(ev)) {
				var n = Rt.getProp(ev, Rt.sName);
				var m = Rt.getProp(ev, Rt.sMessage);
				"Uncaught " + Heap.toHx(Rt.toStrPtr(n)) + ": " + Heap.toHx(Rt.toStrPtr(m));
			} else {
				"Uncaught " + Heap.toHx(Rt.toStrPtr(ev));
			};
			Sys.stderr().writeString(msg + "\n");
			status = 1;
		}

		if (stats) {
			var codeBytes = 0;
			var compiledFns = 0;
			for (p in Ir.protos) {
				if (p.jitCodeBytes > 0) {
					compiledFns++;
					codeBytes += p.jitCodeBytes;
				}
			}
			Sys.stderr().writeString(haxe.Json.stringify({
				parseMs: Math.round(parseMs * 100) / 100,
				totalMs: Math.round(totalMs * 100) / 100,
				protos: Ir.protos.length,
				compiled: compiledFns,
				compileMs: Math.round(JitA64.compileMs * 100) / 100,
				codeBytes: codeBytes,
				t2: {count: JitA64.t2Count, bytes: JitA64.t2Bytes, cold: JitA64.t2ColdBytes, deopt: JitA64.t2DeoptBytes, deopts: JitA64.t2Deopts, table: JitA64.t2TableBytes},
				heapMB: Math.round(((Heap.currentSlabBytes >>> 10).toInt() : Float) / 1024.0 * 10) / 10,
				allocMB: Math.round(((Heap.totalBytes >>> 10).toInt() : Float) / 1024.0 * 10) / 10,
				gcCount: Heap.gcCount,
				gcMs: Math.round(Heap.gcMs * 100) / 100,
				markMs: Math.round(Gc.markMs * 100) / 100,
				internMs: Math.round(Gc.internMs * 100) / 100,
				sweepMs: Math.round(Gc.sweepMs * 100) / 100,
				minorGC: Gc.minorTotal,
				majorGC: Gc.majorTotal
			}) + "\n");
		}
		JitA64.dumpProfile();
		Sys.exit(status);
	}
}
