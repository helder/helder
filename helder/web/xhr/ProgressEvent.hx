package helder.web.xhr;

import helder.engine.dom.Event;

typedef ProgressEventInit = {
	var ?bubbles:Bool;
	var ?cancelable:Bool;
	var ?composed:Bool;
	var ?lengthComputable:Bool;
	var ?loaded:Float;
	var ?total:Float;
}

// The XMLHttpRequest Standard's ProgressEvent (xhr.spec.whatwg.org, 6).
@:typescript
class ProgressEvent extends Event {
	public final lengthComputable:Bool;
	public final loaded:Float;
	public final total:Float;

	public function new(type:String, ?init:ProgressEventInit) {
		super(type, init);
		lengthComputable = init?.lengthComputable ?? false;
		loaded = init?.loaded ?? 0.0;
		total = init?.total ?? 0.0;
	}
}
