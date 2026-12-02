package helder.engine.dom;

typedef UIEventInit = Event.EventInit & {
	var ?view:Window;
	var ?detail:Int;
}

// UI Events' UIEvent (w3c.github.io/uievents)
class UIEvent extends Event {
	public var view(default, null):Null<Window>;
	public var detail(default, null):Int;

	public function new(type:String, ?init:UIEventInit) {
		super(type, init);
		view = init?.view;
		detail = init?.detail ?? 0;
	}

	public function initUIEvent(type:String, bubbles = false, cancelable = false, ?view:Window, detail = 0) {
		if (dispatching) return;
		initEvent(type, bubbles, cancelable);
		this.view = view;
		this.detail = detail;
	}
}
