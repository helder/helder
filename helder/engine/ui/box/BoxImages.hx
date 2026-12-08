package helder.engine.ui.box;

import haxe.io.Bytes;
import helder.core.Bitmap;
import helder.engine.ui.svg.Svg;

using StringTools;

// What a document's images are besides a host's rasters: data: URLs
// (decoded here, a host's loader never sees them) and SVG files read as
// text, drawn as vectors (helder.engine.ui.svg's Svg: a document of their own,
// cascaded as an inline <svg> is).
class BoxImages {
	// an SVG picture drawn (DocumentView.useImages: a program that shows none links no SVG renderer)
	public static var drawSvg:Null<(Svg, helder.engine.canvas.Painter, Float, Float, Float, Float, Int) -> Void> = null;

	public static inline function draw(v:Svg, p:helder.engine.canvas.Painter, x:Float, y:Float, w:Float, h:Float, color:Int)
		if (drawSvg != null) drawSvg(v, p, x, y, w, h, color);

	// a data: URL's type and bytes (base64 or percent-encoded); null: not one
	public static function data(url:String):Null<{type:String, bytes:Bytes}> {
		if (!url.startsWith("data:")) return null;
		var comma = url.indexOf(",");
		if (comma < 0) return null;
		var head = url.substring(5, comma), body = url.substr(comma + 1);
		var base64 = head.toLowerCase().endsWith(";base64");
		var type = head.split(";")[0].trim().toLowerCase();
		var bytes = try base64 ? haxe.crypto.Base64.decode(body.split("%20").join("").replace(" ", "")) : Bytes.ofString(body.urlDecode()) catch (_:Dynamic) null;
		return bytes == null ? null : {type: type == "" ? "text/plain" : type, bytes: bytes};
	}

	// a data: URL's raster image, null where it is none (or SVG)
	public static function raster(url:String):Null<Bitmap> {
		var d = data(url);
		if (d == null || d.type == "image/svg+xml") return null;
		return try helder.web.image.Image.decode(d.bytes).toBitmap() catch (_:Dynamic) null;
	}

	// an SVG image by its URL (absolute): a data: URL of image/svg+xml, or a
	// path ending in .svg read by load; null: not one, or not read
	public static function svg(url:String, load:Null<String->Null<String>>):Null<Svg> {
		var d = data(url), text:Null<String> = null;
		if (d != null) {
			if (d.type != "image/svg+xml") return null;
			text = d.bytes.toString();
		} else {
			var path = url.split("#")[0].split("?")[0].toLowerCase();
			if (!path.endsWith(".svg") || load == null) return null;
			text = try load(url) catch (_:Dynamic) null;
		}
		return text == null ? null : try Svg.read(text) catch (_:Dynamic) null;
	}
}
