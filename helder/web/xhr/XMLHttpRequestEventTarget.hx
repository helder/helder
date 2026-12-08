package helder.web.xhr;

import helder.engine.dom.EventTarget;

// Base EventTarget for XMLHttpRequest and XMLHttpRequestUpload (xhr.spec.whatwg.org, 4).
@:access(helder.engine.dom.EventTarget)
@:typescript
class XMLHttpRequestEventTarget extends EventTarget {
	public function new()
		super();

	@:noCompletion public function hasAnyListeners():Bool {
		var ls = listeners;
		return ls != null && ls.length > 0;
	}
}
