package helder.engine.dom;

// HTML's SubmitEvent: a form's submit, the button that submitted it (null: none)
class SubmitEvent extends Event {
	public var submitter(default, null):Null<Element>;

	public function new(type:String, ?init:Event.EventInit, ?submitter:Element) {
		super(type, init);
		this.submitter = submitter;
	}
}
