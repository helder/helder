package engine;

import haxe.Json;

using StringTools;

// What a content process says, which a page may have taken over: each field
// of the type it is read as (hxmc trusts a cast from Dynamic: a number read
// as a String is memory read at the attacker's choice), the rest left out
@:typescript
class Untrusted {
	static final STRINGS = words("t stage cursor handle file url title script icon from body ct key prev filename mime raw msg text kind method origin db op reason how tag eid cls path name link src sel");
	static final INTS = words("pid seq rid nav bg res miss scripts errs els loadMs active total cid code id n fid sy dh");
	static final FLOATS = words("w h s x y progress heapMb");
	static final BOOLS = words("newTab nocache loading js cred edit");

	static function words(s:String):Map<String, Bool>
		return [for (w in s.split(" ")) w => true];

	@:typescript public static function message(line:String):Null<Dynamic> {
		if (line == null || !line.startsWith("{")) return null;
		var raw:Dynamic = try Json.parse(line) catch (_:Dynamic) null;
		if (raw == null) return null;
		var out = fields(raw);
		if (Reflect.field(out, "t") == null) return null;
		var frames = array(Reflect.field(raw, "frames")), list = array(Reflect.field(raw, "list")), args = array(Reflect.field(raw, "args"));
		if (frames != null) Reflect.setField(out, "frames", [for (f in frames) if (Reflect.isObject(f) && !Std.isOfType(f, String) && array(f) == null) whole(fields(f))]);
		if (list != null) Reflect.setField(out, "list", [for (p in list) {
			var pair = array(p);
			if (pair != null && pair.length == 2 && Std.isOfType(pair[0], String) && Std.isOfType(pair[1], String)) [(pair[0] : String), (pair[1] : String)];
		}]);
		// (texts alone: IdbServer reads them)
		if (args != null) Reflect.setField(out, "args", [for (a in args) Std.isOfType(a, String) ? (a : String) : null]);
		return out;
	}

	static function fields(raw:Dynamic):Dynamic {
		var out:Dynamic = {};
		for (name in Reflect.fields(raw)) {
			var v:Dynamic = Reflect.field(raw, name);
			var good = STRINGS.exists(name) ? Std.isOfType(v, String) : INTS.exists(name) ? Std.isOfType(v, Int) : FLOATS.exists(name) ? Std.isOfType(v, Float) && Math.abs(v) < 1e9 : BOOLS.exists(name)
				&& Std.isOfType(v, Bool);
			if (good) Reflect.setField(out, name, v);
		}
		return out;
	}

	// an IframeInfo
	static function whole(f:Dynamic):Protocol.IframeInfo
		return {fid: f.fid ?? 0, url: f.url ?? "", x: f.x ?? 0.0, y: f.y ?? 0.0, w: f.w ?? 0.0, h: f.h ?? 0.0};

	static function array(v:Dynamic):Null<Array<Dynamic>>
		return Std.isOfType(v, Array) ? cast v : null;

	// A shared texture's name, as the child's own renderer gives it: the backends' other ones (mem:, d3d11:,
	// dmabuf:0:) are addresses and descriptors of the browser's own
	@:typescript public static function texture(handle:String, pid:Int):Bool
		return ~/^iosurface:[0-9]{1,10}$/.match(handle) || ~/^dxgi:[0-9A-Fa-f]{16}$/.match(handle) || pid > 0 && handle.startsWith('dmabuf:$pid:')
			&& ~/^dmabuf(:-?[0-9]{1,10}){7}$/.match(handle);

	// a frame's file, read and then deleted
	@:typescript public static function frameFile(file:String, dir:String):Bool
		return file.startsWith(dir + "/") && ~/^frame-[0-9A-Za-z_-]+\.rgba$/.match(file.substr(dir.length + 1));

	// What a page may have opened (an address without a scheme would be a file's or a search's)
	@:typescript public static function opens(url:String, siteKey:String):Bool {
		var scheme = ~/^([a-z][a-z0-9+.-]*):/i;
		if (!scheme.match(url)) return false;
		return switch scheme.matched(1).toLowerCase() {
			case "file": siteKey == "file:";
			case "view-source" | "javascript": false;
			case _: true;
		}
	}

	// What a right-click was at (a "menu" message's fields, of their types already): each cut short, the
	// addresses the page may open, the rest ""
	@:typescript public static function target(msg:Dynamic, siteKey:String):MenuTarget {
		function text(v:Dynamic, max:Int):String {
			var line = ~/[\x00-\x1f\x7f]+/g.replace(Std.isOfType(v, String) ? v : "", " ");
			return line.length > max ? line.substr(0, max) : line;
		}
		function url(v:Dynamic):String
			return Std.isOfType(v, String) && v.length <= 2000 && opens(v, siteKey) ? v : "";
		function num(v:Dynamic):Float
			return Std.isOfType(v, Float) && Math.isFinite(v) ? v : 0.0;
		var path = text(msg.path, 1000);
		return {
			tag: Std.isOfType(msg.tag, String) && ~/^[a-z][a-z0-9-]{0,39}$/.match(msg.tag) ? msg.tag : "",
			eid: text(msg.eid, 100),
			cls: text(msg.cls, 200),
			path: path.length > 400 ? "… " + path.substr(path.length - 400) : path,
			name: text(msg.name, 120),
			x: num(msg.x),
			y: num(msg.y),
			w: num(msg.w),
			h: num(msg.h),
			link: url(msg.link),
			src: url(msg.src),
			sel: text(msg.sel, 1000),
			edit: msg.edit == true
		};
	}

	// (what a scoped DevtoolsRelay passes on: the page's own domains)
	static final PAGE_DOMAINS = words("Accessibility Animation CSS Console DOM DOMDebugger DOMSnapshot Debugger Emulation HeapProfiler Input Inspector LayerTree Log Memory Network Overlay Page Performance Profiler Runtime Schema");

	// A message to a scoped DevtoolsRelay (Ask an agent's): null, passed on to its page; else the answer
	// refusing it (a session's: another target's; Target, Browser and the rest: beyond the page)
	@:typescript public static function cdp(text:String):Null<String> {
		var msg:Dynamic = try Json.parse(text) catch (_:Dynamic) null;
		var method:Null<String> = msg != null && Std.isOfType(msg.method, String) ? msg.method : null;
		if (method != null && msg.sessionId == null && PAGE_DOMAINS.exists(method.split(".")[0])) return null;
		var id:Int = msg != null && Std.isOfType(msg.id, Int) ? msg.id : 0;
		return Json.stringify({id: id, error: {code: -32601, message: '${method ?? "message"}: not on this tab\'s link'}});
	}
}
