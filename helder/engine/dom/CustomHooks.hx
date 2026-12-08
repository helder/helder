package helder.engine.dom;

// What custom elements need told of the DOM's changes (Element.custom:
// helder.js.dom's custom element registry, where a script has one): an
// element connected (its connectedCallback, or its upgrade where its name
// is defined), disconnected, adopted into another document, an attribute
// changed. Each a reaction queued, run when the operation that made it ends.
interface CustomHooks {
	function connected(el:Element):Void;
	function disconnected(el:Element):Void;
	function adopted(el:Element, old:Document, now:Document):Void;
	function attributeChanged(el:Element, name:String, old:Null<String>, value:Null<String>, namespace:Null<String>):Void;
	// (its definition's disabledFeatures: "shadow", attachShadow refused)
	function shadowDisabled(el:Element):Bool;
}
