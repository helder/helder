package helder.core.async;

// A loop another loop drives (helder.app.os's App.run: its frames), typed
// without the rest of helder.core.async: `MainLoop.main` is the main thread's
// Loop once something made one, else null, and App.run then links none of
// it.
interface Driven {
	// what is ready runs, then due timers, then a wait of at most seconds; whether anything is left
	function turn(seconds:Float):Bool;
	// a wait of at most seconds (-1: no limit) for the loop's I/O, a post from
	// another thread or the descriptor fd (-1: none) to be readable, bounded
	// by the next timer; nothing runs (what completes runs at the next turn)
	function wait(seconds:Float, fd:Int):Void;
	// seconds (-1: no limit) bounded by the next timer, by 0 while something
	// is ready, and by 10 ms while I/O or a post may come that a wait of the
	// driver's own does not watch (its descriptors are not the loop's)
	function bound(seconds:Float):Float;
	// inside turn: what runs there may not turn it again (helder.app.asset's Assets.poll)
	var turning(default, null):Bool;
	// a wait until every post promised by work on another thread has come
	// (a job's run on the pool, Loop.promise): a headless run's frame
	// boundary, so what lands in a frame is the same whatever the machine's
	// speed; nothing runs (the next turn runs them)
	function settle():Void;
}

class MainLoop {
	// (the first Loop made: the main thread's, as nothing makes one on another thread first)
	public static var main:Null<Driven>;
	// the Haxe id of the thread the program's loop runs on besides the main
	// one (helder.core.async.OsThread), whose loop is main's too; 0: none
	public static var program = 0;
}
