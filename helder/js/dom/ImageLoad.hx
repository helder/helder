package helder.js.dom;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.dom.Element;

// An <img>'s source a script set while the image was in no page (new
// Image()): its file, decoded when a canvas draws it (Images loads them).
class ImageLoad {
	// an image's (null: none, the page's own, or no scripts run from source)
	public static var of:Element->Null<ImageLoad> = _ -> null;

	public final url:String;
	public var done = false;
	public var width = 0.0;
	public var height = 0.0;
	public var bytes:Null<Bytes> = null;
	public var bitmap:Null<Bitmap> = null;
	public var waiting:Array<Void->Void> = [];

	public function new(url:String)
		this.url = url;
}
