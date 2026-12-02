package helder.engine.dom;

typedef CustomEventInit = Event.EventInit & {
	var ?detail:Dynamic;
}

// The DOM's CustomEvent (dom.spec.whatwg.org, 2.4): an event carrying detail
class CustomEvent extends Event {
	public var detail(default, null):Dynamic;

	public function new(type:String, ?init:CustomEventInit) {
		super(type, init);
		detail = init?.detail;
	}

	public function initCustomEvent(type:String, bubbles = false, cancelable = false, ?detail:Dynamic) {
		if (dispatching) return;
		initEvent(type, bubbles, cancelable);
		this.detail = detail;
	}
}
