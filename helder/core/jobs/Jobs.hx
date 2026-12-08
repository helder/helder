package helder.core.jobs;

#if macro
import haxe.macro.Expr;
#else
import helder.core.jobs.Wire.Reader;
import helder.core.jobs.Wire.Writer;
import hxmc.Buffer;
import hxmc.I64;
#end

// Background work, awaited from a coroutine: a job runs on another thread
// (natively a pool's, in a browser a worker's instance of the program's own
// module) and its result resumes the awaiting coroutine on its own loop
// (helder.core.async: a coroutine never changes thread, only data crosses).
//
//   // GC-free, the engine's: a checked kernel over off-heap memory
//   var pixels:Buffer = Jobs.job(PngJob.decode).run(file);   // hxmc.Buffer: moved in, the result yours
//   // a GC job, user code: values that can be sent in and out (Sendable)
//   var n:Int = Jobs.job(Words.count).run(text);
//   var t = task.async(_ -> Jobs.job(Words.count).run(text));   // a Task
//
// Two tiers:
// - a GC-free job is a static `@:hxmc.kernel @:hxmc.callback function (job:Job):Int`:
//   its input an hxmc.Buffer moved into the run (closed for the caller),
//   its output one it allocates (Job.output), a Buffer the awaiting task
//   closes; both spans to the job; a result < 0 is a JobError.
//   Natively it runs in a safe region (hxmc.unsafe.Blocking), so the
//   collector never waits for it: no pause of other threads' frames.
// - a GC job is any static function of one sendable argument (or none) to a
//   sendable result (or Void), its argument and result copied across
//   (Sendable, checked at compile time); its exception a JobError. Natively
//   it joins the shared heap's collections, which then wait for its
//   longest loop without an allocation (a 4K PNG's: 35-55 ms): for short
//   work. In a browser's worker it has a heap of its own.
//
// Cancelling the awaiting task resumes it at once (a CancellationException);
// natively the job sees Job.cancelled and may return early, in a browser a
// queued job is dropped and a running one's worker ended (and made again
// for the next). Where there are no workers (workers = 0, a WASI host
// without helder_core_jobs, a browser without Worker) jobs run on the loop
// instead, at its next turn, with the same results.
class Jobs {
	// the pool's threads or a browser's workers, read at the first job: -1
	// for the cores but one (at least one); 0 for none: jobs run on the loop
	// (also once set later)
	public static var workers = -1;

	// a job of f (a definition: Sendable.definition), run(input) its run with
	// input (see above): a GC-free job's output, a GC job's result
	@:definition public static macro function job(f:Expr):Expr
		return Sendable.definition(f);

	#if !macro
	// whether this runs in a job on a worker (natively a thread other than
	// the main one, in a browser a worker's instance)
	public static function onWorker():Bool
		return #if (hxmc.target == "wasm32-wasi") WebJobs.inWorker() #else hxmc.NativeThread.current() != 1 && hxmc.NativeThread.current() != helder.core.async.Driven.MainLoop.program #end;

	// (a GC-free job's run: by its address, Sendable's)
	@:noCompletion @:coroutine public static function runFree(fn:I64, input:Null<Buffer>):Buffer
		return Run.await(fn, true, input, null).result();

	// (a GC job: its input written, its result's bytes, read where it was
	// run: a closure could not return a struct as a type parameter's value)
	@:noCompletion @:coroutine public static function runGc(fn:I64, input:Null<Writer>):Reader
		return Run.await(fn, false, null, input).reader();

	@:noCompletion @:coroutine public static function runGcVoid(fn:I64, input:Null<Writer>):Void
		Run.await(fn, false, null, input).discard();

	// (a GC job's wrapper: an exception as the run's error, its message and
	// where it was thrown the output: JobError.of)
	@:noCompletion @:hxmc.unsafe(gc) public static function failed(job:JobRecord, e:haxe.Exception):Int {
		var w = new Writer();
		w.string(e.message);
		w.string(JobError.lines(e.stack));
		job.setOutput(w.done());
		return -1;
	}

	// (the size the pool will be: workers, else the cores but one)
	@:allow(helder.core.jobs) static function size():Int
		return workers >= 0 ? workers : #if (hxmc.target == "wasm32-wasi") -1 #else Pool.Cores.count() > 1 ? Pool.Cores.count() - 1 : 1 #end;

	// (a worker turn on the native pool; false when workers = 0 or on wasm32-wasi)
	@:allow(helder.web) static function dispatch(f:Void->Void):Bool
		return #if (hxmc.target == "wasm32-wasi") false #else Pool.dispatch(f) #end;
	#end
}
