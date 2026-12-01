package helder.dom;

// The DOM's AbortController (dom.spec.whatwg.org, 3.1)
@:allow(helder.dom)
class AbortController {
	public final signal = new AbortSignal();

	public function new() {}

	public function abort(?reason:Dynamic)
		signal.signalAbort(reason);
}
