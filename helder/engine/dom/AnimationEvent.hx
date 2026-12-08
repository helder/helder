package helder.engine.dom;

typedef AnimationEventInit = Event.EventInit & {
	var ?animationName:String;
	var ?elapsedTime:Float;
	var ?pseudoElement:String;
}

// CSS Animations' AnimationEvent: animationstart, animationiteration,
// animationend, animationcancel
class AnimationEvent extends Event {
	public var animationName(default, null):String;
	public var elapsedTime(default, null):Float;
	public var pseudoElement(default, null):String;

	public function new(type:String, ?init:AnimationEventInit) {
		super(type, init);
		animationName = init?.animationName ?? "";
		elapsedTime = init?.elapsedTime ?? 0;
		pseudoElement = init?.pseudoElement ?? "";
	}
}
