package helder.engine.dom;

// What slots need told of the DOM's changes (Node.shadows: Slots, once a
// shadow root is attached): a node inserted or removed, an attribute
// changed (a slot's name, a slottable's slot), an element cloned (its
// shadow root, where clonable).
interface ShadowHooks {
	function inserted(node:Node, parent:Node):Void;
	function removed(node:Node, parent:Node):Void;
	function attributeChanged(el:Element, name:String, namespace:Null<String>, old:Null<String>, value:Null<String>):Void;
	function cloned(from:Element, copy:Element, document:Document):Void;
}

// (a slottable's slots and a slot's nodes: the DOM's assigned slot, manual
// slot assignment, assigned nodes and manually assigned nodes)
@:noCompletion class Slotting {
	public var slot:Null<Element> = null;
	public var manualSlot:Null<Element> = null;
	public var assigned:Array<Node> = [];
	public var manual:Array<Node> = [];

	public function new() {}
}
