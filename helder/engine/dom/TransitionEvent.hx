package helder.engine.dom;

typedef TransitionEventInit = Event.EventInit & {
	var ?propertyName:String;
	var ?elapsedTime:Float;
	var ?pseudoElement:String;
}

// CSS Transitions' TransitionEvent: transitionrun, transitionstart,
// transitionend, transitioncancel
class TransitionEvent extends Event {
	public var propertyName(default, null):String;
	public var elapsedTime(default, null):Float;
	public var pseudoElement(default, null):String;

	public function new(type:String, ?init:TransitionEventInit) {
		super(type, init);
		propertyName = init?.propertyName ?? "";
		elapsedTime = init?.elapsedTime ?? 0;
		pseudoElement = init?.pseudoElement ?? "";
	}
}
