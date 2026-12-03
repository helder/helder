package helder.engine.dom;

// HTML's activation behaviours an element may have beyond a popover
// button's (Element.behaviours: HtmlActivation's where linked): whether it
// has one, its legacy-pre-activation and legacy-canceled-activation
// behaviours, its activation behaviour (true: done)
interface Behaviours {
	function has(el:Element):Bool;
	function pre(el:Element, event:Event):Void;
	function cancel(el:Element, event:Event):Void;
	function activate(el:Element, event:Event):Bool;
}
