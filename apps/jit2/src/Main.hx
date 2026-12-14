import Rt.*;
import Rt.CCall;
import Rt.W;
import Jit.Fn;
import helder.js.eval.Def;
import helder.js.eval.Parser;
import helder.js.eval.Resolve;
import hxmc.I64;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Ptr;

// helder-jit2 [--dump] [--stats] script.js: runs a script on jit2.
@:hxmc.unsafe(gc)
class Main {
	static function main() {
		// (without addRootRange: the roots area below every frame for as long as main runs)
		var base = Mem.tlsGet("rt_sp");
		#if !jit2_root_range Mem.tlsSet("rt_sp", base.add(ROOT_WORDS * 8)); #end
		var code = run(base, Sys.args());
		if (Jit.mirOps != null) {
			var tot = 0.0, rows = [for (k in Jit.mirOps.keys()) {op: k, v: Jit.mirOps.get(k)}];
			for (r in rows) tot += r.v[0];
			rows.sort((a, b) -> Std.int(b.v[0] - a.v[0]));
			for (r in rows.slice(0, 25)) Sys.stderr().writeString('MIROP ${helder.js.eval.Op.NAMES[r.op]} mir=${Std.int(r.v[0])} steps=${Std.int(r.v[1])} per=${Math.round(r.v[0] / r.v[1] * 10) / 10} share=${Math.round(r.v[0] / tot * 1000) / 10}%\n');
		}
		Sys.exit(code);
	}

	static var avx = true;

	static function run(base:Ptr, args:Array<String>):Int {
		var file = null, stats = false, bytecode = false;
		for (a in args) {
			if (a == "--dump") Jit.dump = true;
			else if (a == "--versions") Jit.traceVers = true;
			else if (a == "--syms") {
				// (the helpers' addresses: to read profiles of the stripped binary)
				Lib.symbols();
				for (k in Lib.syms.keys()) Sys.println(StringTools.hex(Lib.syms.get(k).toI64().toInt()) + " " + k);
				return 0;
			}
			else if (a == "--bytecode") bytecode = true;
			else if (a == "--stats") stats = true;
			else if (StringTools.startsWith(a, "--ver-cap=")) Jit.verCap = Std.parseInt(a.substr(10));
			else if (a == "--opt") Jit.optimize = true;
			else if (a == "--no-inline") Jit.inlining = false;
			else if (StringTools.startsWith(a, "--inline-budget=")) Jit.inlineBudget = Std.parseInt(a.substr(16));
			else if (StringTools.startsWith(a, "--exact-cap=")) Jit.exactCap = Std.parseInt(a.substr(12));
			else if (a == "--region-loop") Jit.regionLoop = true;
			else if (a == "--region-no-inline") Jit.regionNoInline = true;
			else if (a == "--layout-guards") Jit.layoutGuards = true;
			else if (a == "--no-layout-guards") Jit.layoutGuards = false;
			else if (a == "--no-recompile-at-exit") Jit.recompileAtExit = false;
			else if (a == "--no-osr-kinds") Jit.osrKinds = false;
			else if (a == "--no-ref-word") Jit.refWord = false;
			else if (a == "--opt-join") Jit.optJoin = true;
			else if (a == "--no-opt-join") Jit.optJoin = false;
			else if (a == "--miss-call") Jit.missCall = true;
			else if (a == "--no-miss-call") Jit.missCall = false;
			else if (StringTools.startsWith(a, "--inst-cap=")) Obj.instCap = Std.parseInt(a.substr(11));
			else if (a == "--no-num-merge") Jit.numMerge = false;
			else if (a == "--base-generic") Jit.baseGeneric = true;
			else if (a == "--no-base-generic") Jit.baseGeneric = false;
			else if (a == "--no-header-kinds") Jit.headerKinds = false;
			else if (a == "--no-canon-num") Jit.canonNum = false;
			else if (a == "--canon-num") Jit.canonNum = true;
			else if (a == "--no-base-resume") Jit.baseResume = false;
			else if (a == "--no-frame-home") Jit.frameHome = false;
			else if (a == "--no-fast-int") Jit.fastInt = false;
			else if (a == "--fast-int") Jit.fastInt = true;
			else if (a == "--join-all") Jit.joinAll = true;
			else if (StringTools.startsWith(a, "--compile-share=")) Jit.compileShare = Std.parseFloat(a.substr(16));
			else if (StringTools.startsWith(a, "--compile-grace=")) Jit.compileGrace = Std.parseFloat(a.substr(16));
			else if (StringTools.startsWith(a, "--step-budget=")) Jit.stepBudget = Std.parseInt(a.substr(14));
			else if (a == "--no-hdr-join") Jit.hdrJoin = false;
			else if (a == "--no-hdr-num") Jit.hdrNum = false;
			else if (a == "--single-version") Jit.singleVersion = true;
			else if (a == "--sv-no-inline") Jit.svInline = false;
			else if (a == "--sv-arms") Jit.svArms = true;
			else if (a == "--sv-no-hdr") Jit.svHdr = false;
			else if (a == "--sv-plain-feedback") Jit.svIntFeedback = false;
			else if (a == "--no-ovf-exit") Jit.ovfExit = false;
			else if (a == "--outcome-counts") Jit.outcomeCounts = true;
			else if (a == "--no-outcome-counts") Jit.outcomeCounts = false;
			else if (StringTools.startsWith(a, "--cold-ratio=")) Jit.coldRatio = Std.parseInt(a.substr(13));
			else if (a == "--final-exits") Jit.finalExits = true;
			else if (a == "--no-final-exits") Jit.finalExits = false;
			else if (a == "--num-merge") Jit.numMerge = true;
			else if (a == "--cap-num") Jit.capNum = true;
			else if (a == "--base-ic") Base.inlineIc = true;
			else if (a == "--no-base-ic") Base.inlineIc = false;
			else if (a == "--budget-join") Jit.budgetJoin = true;
			else if (a == "--num-check") Jit.numCheck = true;
			else if (a == "--field-reps") Obj.Shape.fieldReps = true;
			else if (a == "--raw-fields") Obj.Shape.rawFields = true;
			else if (a == "--no-avx") avx = false;
			else if (a == "--dbl-arrays") Obj.dblArrays = true;
			else if (a == "--no-graph-cold") Jit.graphCold = false;
			else if (a == "--graph") {
				Jit.graph = true;
				Jit.singleVersion = true;
				Jit.finalExits = true;
				// (inlined bodies exit too, into their own baseline: else they
				// split as BBV does, E32)
				Jit.inlExits = true;
			}
			else if (a == "--graph2") Graph.on = true;
			else if (a == "--graph2-inline") Graph.inlines = true;
			else if (a == "--no-inl-exits") Jit.inlExits = false;
			else if (a == "--no-guard-pass") Jit.guardPass = false;
			else if (a == "--no-guard-hoist") Guards.on = false;
			else if (a == "--no-ranges") Guards.ranges = false;
			else if (a == "--no-poly-layouts") Jit.polyLayouts = false;
			else if (a == "--no-nested-ctors") Jit.nestedCtors = false;
			else if (a == "--no-class-ctors") Jit.classCtors = false;
			else if (a == "--no-exits-out") Jit.exitsOut = false;
			else if (a == "--no-exits-quiet") Jit.exitsQuiet = false;
			else if (a == "--no-frame-stores") Guards.frameStores = false;
			else if (a == "--no-dom-tests") Guards.testsOn = false;
			else if (a == "--no-path-loads") Guards.loadsOn = false;
			else if (StringTools.startsWith(a, "--no-spec-after=")) Jit.noSpecAfter = Std.parseInt(a.substr(16));
			// (tiers: no prototype epoch facts; a class declared at each call changes
			// the epoch at each, which failed their loop-entry proofs at each: E19)
			else if (a == "--tiers") { Jit.tiers = true; Jit.lazyVers = true; Jit.lazyMode = 2; Jit.epochFacts = false; }
			else if (a == "--base-emit") Base.on = true;
			else if (a == "--base-any-pc") Base.anyPc = true;
			else if (a == "--inl-exits") Jit.inlExits = true;
			else if (a == "--miss-exits") Jit.missExits = true;
			else if (a == "--loop-facts") Jit.loopFacts = true;
			else if (a == "--builtins") Jit.builtins = true;
			else if (a == "--epoch-facts") Jit.epochFacts = true;
			else if (StringTools.startsWith(a, "--tier-up=")) Jit.tierUp = Std.parseInt(a.substr(10));
			else if (StringTools.startsWith(a, "--tier-per-op=")) Jit.tierPerOp = Std.parseInt(a.substr(14));
			else if (StringTools.startsWith(a, "--tier-cap=")) Jit.tierCap = Std.parseInt(a.substr(11));
			else if (StringTools.startsWith(a, "--deopt-limit=")) Jit.deoptLimit = Std.parseInt(a.substr(14));
			else if (StringTools.startsWith(a, "--base-ver-cap=")) Jit.baseVerCap = Std.parseInt(a.substr(15));
			else if (StringTools.startsWith(a, "--base-budget=")) Jit.baseBudget = Std.parseInt(a.substr(14));
			else if (StringTools.startsWith(a, "--tier-inline=")) Jit.tierInline = Std.parseInt(a.substr(14));
			else if (a == "--no-shapes") Jit.shapes = false;
			else if (a == "--first") Jit.firstCall = true;
			else if (a == "--learn") Jit.learnRegions = true;
			else if (a == "--no-learn") Jit.learnRegions = false;
			else if (a == "--no-shape-vers") Jit.shapeVersions = false;
			else if (StringTools.startsWith(a, "--shape-cap=")) Jit.shapeCap = Std.parseInt(a.substr(12));
			else if (StringTools.startsWith(a, "--array-vers=")) Jit.arrayVers = Std.parseInt(a.substr(13));
			else if (a == "--no-alias-vers") Jit.aliasVers = false;
			else if (a == "--alias-vers") Jit.aliasVers = true;
			else if (a == "--no-arr-alias") Jit.arrAlias = false;
			else if (a == "--no-inline-alloc") Jit.inlineAlloc = false;
			else if (a == "--no-new-facts") Jit.newFacts = false;
			else if (a == "--new-facts") Jit.newFacts = true;
			else if (a == "--stack-scan") Jit.stackScan = true;
			else if (a == "--no-string-proofs") Jit.stringProofs = false;
			else if (a == "--no-skip-normal") Jit.skipNormal = false;
			else if (a == "--no-keep-facts") Jit.keepFacts = false;
			else if (a == "--no-split-joins") Jit.splitJoins = false;
			else if (a == "--no-epoch-facts") Jit.epochFacts = false;
			else if (a == "--no-stack-scan") Jit.stackScan = false;
			else if (a == "--arr-alias") Jit.arrAlias = true;
			else if (StringTools.startsWith(a, "--learn-inner=")) Jit.learnInner = Std.parseInt(a.substr(14));
			else if (StringTools.startsWith(a, "--learn-iters=")) Jit.learnIters = Std.parseInt(a.substr(14));
			else if (StringTools.startsWith(a, "--first-after=")) Jit.firstAfter = Std.parseInt(a.substr(14));
			else if (a == "--no-mega") Jit.mega = false;
			else if (a == "--lazy") Jit.lazyVers = true;
			else if (a == "--eager") Jit.lazyVers = false;
			else if (StringTools.startsWith(a, "--lazy=")) {
				Jit.lazyVers = true;
				Jit.lazyMode = Std.parseInt(a.substr(7));
			}
			else if (StringTools.startsWith(a, "--probe=")) Jit.probe = Std.parseInt(a.substr(8));
			else if (StringTools.startsWith(a, "--ways=")) Jit.ways = Std.parseInt(a.substr(7));
			else if (StringTools.startsWith(a, "--policy=")) Jit.policy = Std.parseInt(a.substr(9));
			else if (StringTools.startsWith(a, "--ver-budget=")) Jit.verBudget = Std.parseInt(a.substr(13));
			else file = a;
		}
		// (AVX's three-operand double arithmetic where this processor has it
		// and the OS saves its registers: cpuid and xgetbv, Lib.hasAvx)
		hxmc.x64.Isel.avx = avx && Lib.hasAvx();
		if (file == null) {
			Sys.stderr().writeString("usage: helder-jit2 [--dump] [--stats] script.js\n");
			return 2;
		}
		Jit.startStamp = haxe.Timer.stamp();
		Lib.symbols();
		Rt.init(base);
		// (built-ins' properties: not enumerable)
		Obj.hideAll = true;
		Obj.init();
		Lib.init();
		Obj.hideAll = false;
		Jit.initAlloc();
		var src = sys.io.File.getContent(file);
		var t0 = haxe.Timer.stamp();
		var c = try Resolve.create(Parser.program(src, Parser.SCRIPT), src) catch (e:Dynamic) {
			Sys.stderr().writeString("SyntaxError: " + Std.string(e) + "\n");
			return 1;
		}
		var parseMs = (haxe.Timer.stamp() - t0) * 1000;
		if (bytecode) {
			dumpCode(c, "");
			return 0;
		}
		var f = Fn.of(c);
		f.top = true;
		var r = callTop(Obj.newFn(Lib.sym("jit2_lazy"), f.id, special(NULL)));
		var status = 0;
		if (r == (HOLE : I64)) {
			var e = pending();
			var msg = Obj.isObj(e) ? "Uncaught " + toStr(Obj.getProp(e, "name")) + ": " + toStr(Obj.getProp(e, "message")) : "Uncaught " + Lib.show(e, false);
			Sys.stderr().writeString(msg + "\n");
			status = 1;
		}
		if (Jit.clog != null) {
			// (op compilations: in all, distinct ops, distinct op and kinds)
			var all = 0, ops = 0;
			for (n in Jit.clogOps) {
				all += n;
				ops++;
			}
			var ks = 0;
			for (_ in Jit.clogKinds.keys()) ks++;
			Jit.clog.writeString('T steps=$all ops=$ops opkinds=$ks\n');
			for (k => n in Jit.clogOps) Jit.clog.writeString('O $k $n\n');
			Jit.clog.close();
		}
		if (stats) {
			var total = (haxe.Timer.stamp() - t0) * 1000;
			Sys.stderr().writeString(haxe.Json.stringify({
				parseMs: parseMs,
				compiled: Jit.compiled,
				baseEmitted: Base.compiled,
				baseFallbacks: Base.fallbacks,
				baseEmitMs: Base.ms,
				baseEmitBytes: Base.bytes,
				builtinsInlined: Jit.builtinsInlined,
				baseWhy: [for (k in Base.why.keys()) k + ":" + Base.why.get(k)].join(" "),
				compileMs: Jit.totalMs,
				codeBytes: Jit.totalBytes,
				versions: Jit.totalVers,
				rootWords: Rt.rootsUsed,
				readSites: Jit.readSites,
				lazyExits: Jit.lazyExits,
				noSpecs: Jit.noSpecs,
				preheaders: Guards.preheaders,
				guardsHoisted: Guards.hoisted,
				rangeFolds: Guards.rangeFolds,
				oneLayouts: Jit.oneLayouts,
				polyReads: Jit.polyReads,
				nestedInlined: Jit.nestedInlined,
				storesRemoved: Guards.storesRemoved,
				testsFolded: Guards.testsFolded,
				loadsReused: Guards.loadsReused,
				boundsHoisted: Guards.boundsHoisted,
				boundsFolded: Guards.boundsFolded,
				overflowFolded: Guards.overflowFolded,
				rangeChecks: Guards.rangeChecks,
				coldGeneric: Jit.coldGeneric,
				tierUps: Jit.tierUps,
				exitRecompiles: Jit.exitRecompiles,
				layoutTests: Jit.layoutTests,
				numMerges: Jit.numMerges,
				capNums: Jit.capNums,
				idealCompiles: Jit.idealCompiles,
				graph2: Graph.on ? Graph.summary() : null,
				coldExits: Jit.coldExits,
				exits: Jit.Exit.all.length,
				exitIns: Jit.exitIns,
				mirIns: Jit.mirIns,
				coldArms: Jit.coldArms,
				narrowExits: Jit.narrowExits,
				overSteps: Jit.overSteps,
				unaffordable: Jit.unaffordable,
				demotions: Jit.demotions,
				baseRecompiles: Jit.baseRecompiles,
				baseResumes: Jit.baseResumes,
				phases: [for (x in Jit.phase) Math.round(x * 10000) / 10],
				raRounds: Jit.raRounds,
				raInsns: Jit.raInsns,
				waited: Jit.waited,
				osrs: Jit.osrs,
				deoptRecompiles: Jit.deoptRecompiles,
				inlined: Jit.inlined,
				specialized: Jit.specialized,
				emptySites: Jit.emptySites,
				polySites: Jit.polySites,
				feedbackRecompiles: Jit.feedbackRecompiles,
				learning: Jit.learning,
				shapeVers: Jit.shapeVers,
				entryProofs: Jit.entryProofs, allocs: Jit.allocs,
				specCalls: Jit.specCalls,
				learnBytes: Jit.learnBytes,
				regions: Jit.regions,
				totalMs: total
			}) + "\n");
		}
		return status;
	}

	static function dumpCode(c:Code, indent:String) {
		helder.js.eval.Resolve.ensureCompiled(c);
		Sys.println(indent + "function " + c.name + " args=" + c.argCount + " locals=" + c.localCount + " stack=" + c.maxStack);
		var pc = 0, code = c.code;
		while (pc < code.length) {
			var op = code[pc];
			var s = indent + "  " + pc + ": " + helder.js.eval.Op.NAMES[op];
			for (k in 1...helder.js.eval.Op.SIZE[op] + 1) s += " " + code[pc + k];
			Sys.println(s);
			pc += 1 + helder.js.eval.Op.SIZE[op];
		}
		for (k in c.consts) if (Std.isOfType(k, Code)) dumpCode(k, indent + "  ");
	}

	// a function of no arguments called from Haxe: its frame at the shadow stack's top
	public static function callTop(f:W):I64 {
		var fp = Mem.tlsGet("rt_sp");
		Mem.setI64(fp, 0, f.bits());
		Mem.setI64(fp, 8, UNDEF);
		Mem.setI64(fp, 16, UNDEF); // (new.target)
		Mem.tlsSet("rt_sp", fp.add(24));
		var r = CCall.c2(Ptr.ofI64(Mem.getI64(f.ptr(), Obj.W_ENTRY * 8)), fp, 0);
		Mem.tlsSet("rt_sp", fp);
		return r;
	}
}
