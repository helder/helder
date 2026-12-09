package helder.js.dom;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.core.url.Url;
import helder.engine.dom.Element;
import helder.engine.dom.Event;
import helder.engine.ui.box.BoxImages;
import helder.engine.ui.box.ImageSource;
import helder.engine.ui.svg.Svg;
import helder.js.Promises;
import helder.js.Values;
import helder.js.dom.Bind.*;
import helder.js.dom.Bind.JsDom;
import helder.web.file.ObjectUrl;

// The images scripts load without a page (new Image()): their files asked
// of the host, load or error fired. One in the page by the time its script
// has run is the page's to load.
class Images {
	// a file by its URL, done later (null: not there)
	public static var later:Null<(url:String, done:Null<Bytes>->Void) -> Void> = null;

	static inline var SLOT = "\x00image";

	public static function install()
		ImageLoad.of = of;

	static function of(el:Element):Null<ImageLoad> {
		if (el.localName != "img") return null;
		var o:JsObject = wrap(el), x:Dynamic = o.getOwn(SLOT);
		return Std.isOfType(x, JsDom) ? (x : JsDom).target : null;
	}

	public static function changed(el:Element) {
		var o:JsObject = wrap(el);
		o.setOwn(SLOT, null, Attr.HIDDEN);
		Promises.enqueue(() -> if (of(el) == null && !el.isConnected) start(el, o));
	}

	static function start(el:Element, o:JsObject) {
		var media = Frames.context(), src = ImageSource.pick(el, media.width, media.height, media.resolution);
		if (src == null || el.getAttribute("loading") == "lazy") return;
		var url = Url.parse(src, Url.parse(Locations.base(el.ownerDocument)))?.href() ?? src;
		var l = new ImageLoad(url);
		function done(b:Null<Bytes>) {
			l.done = true;
			if (b != null) read(l, b);
			var waiting = l.waiting;
			l.waiting = [];
			for (f in waiting) f();
			if (of(el) == l) el.dispatchEvent(new Event(l.bytes == null ? "error" : "load"));
		}
		o.setOwn(SLOT, new JsDom(null, l), Attr.HIDDEN);
		if (helder.engine.dom.Policies.request(el.ownerDocument, el, "image", url)) {
			Promises.enqueue(() -> done(null));
			return;
		}
		var inside = StringTools.startsWith(url, "blob:") ? ObjectUrl.resolve(url)?.data : BoxImages.data(url)?.bytes;
		if (inside != null || later == null) Promises.enqueue(() -> done(inside));
		else later(url, done);
	}

	static function read(l:ImageLoad, b:Bytes) {
		var size = helder.web.image.Image.size(b);
		if (size != null) {
			l.width = size.width;
			l.height = size.height;
		} else {
			var svg = vector(b);
			if (svg == null) return;
			l.width = svg.width;
			l.height = svg.height;
		}
		l.bytes = b;
	}

	static function vector(b:Bytes):Null<Svg> {
		var svg = try Svg.read(b.toString()) catch (_:Dynamic) null;
		return svg == null || svg.width <= 0 || svg.height <= 0 ? null : svg;
	}

	// its pixels (null: not loaded, or none)
	public static function pixels(l:ImageLoad):Null<Bitmap> {
		if (l.bitmap == null && l.bytes != null)
			l.bitmap = helder.web.image.Image.size(l.bytes) == null ? vector(l.bytes).render().toBitmap() : try helder.web.image.Image.decodeBitmap(l.bytes) catch (_:Dynamic) null;
		return l.bitmap;
	}
}
