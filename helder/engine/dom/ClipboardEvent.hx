package helder.engine.dom;

typedef ClipboardEventInit = Event.EventInit & {
	var ?clipboardData:DataTransfer;
}

// The Clipboard API's ClipboardEvent: copy, cut and paste, their data
// (what a copy puts on the clipboard where its default is prevented; what a
// paste has)
class ClipboardEvent extends Event {
	public var clipboardData(default, null):Null<DataTransfer>;

	public function new(type:String, ?init:ClipboardEventInit) {
		super(type, init);
		clipboardData = init?.clipboardData;
	}
}
