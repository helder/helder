package helder.dom;

typedef UIEventInit = Event.EventInit & {
	var ?detail:Int;
}

// UI Events' UIEvent (w3c.github.io/uievents)
class UIEvent extends Event {
	public var detail(default, null):Int;

	public function new(type:String, ?init:UIEventInit) {
		super(type, init);
		detail = init?.detail ?? 0;
	}
}
