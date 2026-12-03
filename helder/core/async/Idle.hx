package helder.core.async;

// Work done between turns, frames or none (a hidden window draws none),
// the web's requestIdleCallback as the app's loop runs it
// (helder.app.os.App): each a piece of it at a time, saying whether more
// is left; a turn whose frame was long gives it none, at most a few turns
// in a row; while some is left, the loop doesn't sleep (a long document
// laid out to its end)
class Idle {
	public static final tasks:Array<Void->Bool> = [];
}
