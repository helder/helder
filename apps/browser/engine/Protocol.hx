package engine;

import haxe.Json;
import haxe.crypto.Base64;
import haxe.io.Bytes;
import haxe.io.Output;

using StringTools;

// Transport seam so JSON-line stdio can be swapped to binary sockets later
// without touching ContentProcess or SiteProcess.
interface Transport {
	public function send(msg:Dynamic):Void;
	public function close():Void;
}

class JsonLineTransport implements Transport {
	final writer:Null<String->Void>;
	final out:Null<Output>;

	public function new(?out:Output, ?writer:String->Void) {
		this.out = out;
		this.writer = writer;
	}

	public static function stdout():JsonLineTransport {
		return new JsonLineTransport(Sys.stdout(), null);
	}

	public function send(msg:Dynamic):Void {
		var line = Protocol.encode(msg);
		if (writer != null) {
			writer(line);
		} else if (out != null) {
			out.writeString(line);
			out.flush();
		}
	}

	public function close():Void {
		if (out != null) {
			try out.flush() catch (_:Dynamic) {}
		}
	}
}

// ---- Parent -> Child command typedefs ----

typedef CmdCreate = {
	t:String,
	pid:Int,
	w:Float,
	h:Float,
	s:Float,
	js:Bool,
	dark:Bool,
	visible:Bool
}

typedef CmdClose = {t:String, pid:Int}
typedef CmdVis = {t:String, pid:Int, on:Bool}
// (nav: the number of the Navigation kept for it, asked for with by its net_req)
typedef CmdNav = {t:String, pid:Int, url:String, ?storageDir:String, ?nav:Int}
typedef CmdFrameNav = {t:String, pid:Int, key:String, url:String}
typedef CmdReload = {t:String, pid:Int}
typedef CmdStop = {t:String, pid:Int}
typedef CmdJs = {t:String, pid:Int, on:Bool}
typedef CmdDark = {t:String, pid:Int, on:Bool}
typedef CmdResize = {t:String, pid:Int, w:Float, h:Float, s:Float}
typedef CmdPointerMove = {t:String, pid:Int, x:Float, y:Float}
typedef CmdPointerDown = {t:String, pid:Int, x:Float, y:Float, b:Int, m:Int}
typedef CmdPointerUp = {t:String, pid:Int, x:Float, y:Float, b:Int}
typedef CmdWheel = {t:String, pid:Int, x:Float, y:Float, dx:Float, dy:Float, m:Int, eased:Bool, phase:Int, momentum:Int}
// (clip: the clipboard's text, with the key that pastes it)
typedef CmdKey = {t:String, pid:Int, key:String, code:String, m:Int, ?clip:String}
typedef CmdText = {t:String, pid:Int, text:String}
typedef CmdAck = {t:String, pid:Int, seq:Int}
typedef CmdFind = {t:String, pid:Int, q:String, dir:Int, clear:Bool}
typedef CmdNetRes = {t:String, rid:Int, ok:Bool, status:Int, ct:String, url:String, b64:Null<String>, err:Null<String>, ?cd:Null<String>}
typedef CmdQuit = {t:String}

// ---- Child -> Parent event typedefs ----

typedef EvtHb = {t:String, stage:String, pages:Int}
typedef EvtDevtools = {t:String, pid:Int, port:Int, targetId:String}
typedef EvtFrame = {t:String, pid:Int, seq:Int, w:Int, h:Int, s:Float, ?handle:Null<String>, ?file:Null<String>, bg:Int, cursor:String, ?sy:Int, ?dh:Int}
typedef EvtCursor = {t:String, pid:Int, cursor:String}
typedef EvtState = {
	t:String,
	pid:Int,
	url:String,
	title:String,
	stage:String,
	progress:Float,
	loading:Bool,
	js:Bool,
	res:Int,
	miss:Int,
	scripts:Int,
	errs:Int,
	els:Int,
	heapMb:Float,
	script:String,
	?loadMs:Int,
	?icon:String
}
// (from: the URL of the document it is in; body: a form's POST, base64)
typedef EvtLink = {t:String, pid:Int, url:String, ?newTab:Bool, ?from:String, ?body:String, ?ct:String}
typedef EvtFrameNav = {t:String, pid:Int, key:String, url:String, prev:String}
typedef EvtFind = {t:String, pid:Int, active:Int, total:Int}
typedef EvtDownload = {t:String, pid:Int, url:String, filename:String, mime:String}
typedef EvtErr = {t:String, pid:Int, msg:String}
// (from, body, ct: a form's POST in a frame of the page's own origin)
typedef EvtNetReq = {t:String, rid:Int, pid:Int, url:String, kind:String, nocache:Bool, ?nav:Int, ?from:String, ?body:String, ?ct:String}
typedef IframeInfo = {fid:Int, url:String, x:Float, y:Float, w:Float, h:Float}
typedef EvtIframes = {t:String, pid:Int, frames:Array<IframeInfo>}
typedef EvtCookieSet = {t:String, pid:Int, url:String, raw:String}
typedef CmdCookieSync = {t:String, pid:Int, cookie:String}
typedef CmdSiteTrustState = {t:String, pid:Int, topSite:String, trusted:Bool, storageDir:String, clear:Bool}
typedef CmdTrustSite = {t:String, pid:Int, topSite:String, storageDir:String}
typedef CmdForgetSite = {t:String, pid:Int, topSite:String, storageDir:String}

// Typed message builders and JSON-line framing helpers for Browser <-> ContentProcess IPC.
class Protocol {
	public static inline function encode(msg:Dynamic):String {
		return Json.stringify(msg) + "\n";
	}

	// Zero-Base64 binary frame: JSON header line (with binLen) immediately followed by raw body bytes.
	public static function encodeBinary(msg:Dynamic, body:Null<Bytes>):Bytes {
		var len = body != null ? body.length : 0;
		if (len > 0) Reflect.setField(msg, "binLen", len);
		var head = Bytes.ofString(Json.stringify(msg) + "\n");
		if (len <= 0) return head;
		var out = Bytes.alloc(head.length + len);
		out.blit(0, head, 0, head.length);
		out.blit(head.length, body, 0, len);
		return out;
	}

	public static function decode(line:String):Null<Dynamic> {
		if (line == null) return null;
		var s = line.trim();
		if (s.length == 0 || !s.startsWith("{")) return null;
		return try Json.parse(s) catch (_:Dynamic) null;
	}

	// ---- Parent -> Child commands ----

	public static inline function cmdCreate(pid:Int, w:Float, h:Float, s:Float, js:Bool, dark:Bool, visible:Bool):CmdCreate {
		return {
			t: "create",
			pid: pid,
			w: w,
			h: h,
			s: s,
			js: js,
			dark: dark,
			visible: visible
		};
	}

	public static inline function cmdClose(pid:Int):CmdClose {
		return {t: "close", pid: pid};
	}

	public static inline function cmdVis(pid:Int, on:Bool):CmdVis {
		return {t: "vis", pid: pid, on: on};
	}

	public static function cmdNav(pid:Int, url:String, ?storageDir:String, nav:Int = 0):CmdNav {
		var msg:CmdNav = {t: "nav", pid: pid, url: url, nav: nav};
		if (storageDir != null && storageDir != "") msg.storageDir = storageDir;
		return msg;
	}

	public static inline function cmdFrameNav(pid:Int, key:String, url:String):CmdFrameNav {
		return {t: "frame_nav", pid: pid, key: key, url: url};
	}

	public static inline function cmdReload(pid:Int):CmdReload {
		return {t: "reload", pid: pid};
	}

	public static inline function cmdStop(pid:Int):CmdStop {
		return {t: "stop", pid: pid};
	}

	public static inline function cmdJs(pid:Int, on:Bool):CmdJs {
		return {t: "js", pid: pid, on: on};
	}

	public static inline function cmdDark(pid:Int, on:Bool):CmdDark {
		return {t: "dark", pid: pid, on: on};
	}

	public static inline function cmdResize(pid:Int, w:Float, h:Float, s:Float):CmdResize {
		return {t: "resize", pid: pid, w: w, h: h, s: s};
	}

	public static inline function cmdPointerMove(pid:Int, x:Float, y:Float):CmdPointerMove {
		return {t: "pmove", pid: pid, x: x, y: y};
	}

	public static inline function cmdPointerDown(pid:Int, x:Float, y:Float, b:Int, m:Int):CmdPointerDown {
		return {t: "pdown", pid: pid, x: x, y: y, b: b, m: m};
	}

	public static inline function cmdPointerUp(pid:Int, x:Float, y:Float, b:Int):CmdPointerUp {
		return {t: "pup", pid: pid, x: x, y: y, b: b};
	}

	public static inline function cmdWheel(pid:Int, x:Float, y:Float, dx:Float, dy:Float, m:Int, eased:Bool = false, phase:Int = 0, momentum:Int = 0):CmdWheel {
		return {
			t: "wheel",
			pid: pid,
			x: x,
			y: y,
			dx: dx,
			dy: dy,
			m: m,
			eased: eased,
			phase: phase,
			momentum: momentum
		};
	}

	public static inline function cmdKeyDown(pid:Int, key:String, code:String, m:Int, ?clip:String):CmdKey {
		return {t: "kdown", pid: pid, key: key, code: code, m: m, clip: clip};
	}

	public static inline function cmdKeyUp(pid:Int, key:String, code:String, m:Int):CmdKey {
		return {t: "kup", pid: pid, key: key, code: code, m: m};
	}

	public static inline function cmdText(pid:Int, text:String):CmdText {
		return {t: "text", pid: pid, text: text};
	}

	public static inline function cmdAck(pid:Int, seq:Int):CmdAck {
		return {t: "ack", pid: pid, seq: seq};
	}

	public static inline function cmdFind(pid:Int, q:String, dir:Int = 1, clear:Bool = false):CmdFind {
		return {t: "find", pid: pid, q: q, dir: dir, clear: clear};
	}

	public static inline function cmdNetRes(rid:Int, ok:Bool, status:Int, ct:String, url:String, b64:Null<String>, err:Null<String>, ?cd:Null<String>):CmdNetRes {
		return {
			t: "net_res",
			rid: rid,
			ok: ok,
			status: status,
			ct: ct,
			url: url,
			b64: b64,
			err: err,
			cd: cd
		};
	}

	public static inline function cmdQuit():CmdQuit {
		return {t: "quit"};
	}

	// ---- Child -> Parent events ----

	public static inline function evtHb(stage:String, pages:Int):EvtHb {
		return {t: "hb", stage: stage, pages: pages};
	}

	public static inline function evtDevtools(pid:Int, port:Int, targetId:String):EvtDevtools {
		return {t: "devtools", pid: pid, port: port, targetId: targetId};
	}

	public static function evtFrame(pid:Int, seq:Int, w:Int, h:Int, s:Float, handle:Null<String>, bg:Int, cursor:String, ?file:String, sy:Int = 0, dh:Int = 0):EvtFrame {
		var msg:EvtFrame = {
			t: "frame",
			pid: pid,
			seq: seq,
			w: w,
			h: h,
			s: s,
			bg: bg,
			cursor: cursor,
			sy: sy,
			dh: dh
		};
		if (handle != null) msg.handle = handle;
		if (file != null) msg.file = file;
		return msg;
	}

	public static inline function evtCursor(pid:Int, cursor:String):EvtCursor {
		return {t: "cursor", pid: pid, cursor: cursor};
	}

	public static inline function evtState(pid:Int, url:String, title:String, stage:String, progress:Float, loading:Bool, js:Bool, res:Int, miss:Int,
			scripts:Int, errs:Int, els:Int, heapMb:Float, script:String, loadMs:Int = 0, icon:String = ""):EvtState {
		return {
			t: "state",
			pid: pid,
			url: url,
			title: title,
			stage: stage,
			progress: progress,
			loading: loading,
			js: js,
			res: res,
			miss: miss,
			scripts: scripts,
			errs: errs,
			els: els,
			heapMb: heapMb,
			script: script,
			loadMs: loadMs,
			icon: icon
		};
	}

	public static inline function evtLink(pid:Int, url:String, newTab:Bool = false, from:String = "", ?body:Bytes, ct:String = ""):EvtLink {
		return {t: "link", pid: pid, url: url, newTab: newTab, from: from, body: body == null ? null : Base64.encode(body), ct: ct};
	}

	public static inline function evtFrameNav(pid:Int, key:String, url:String, prev:String):EvtFrameNav {
		return {t: "frame_nav", pid: pid, key: key, url: url, prev: prev};
	}

	public static inline function evtFind(pid:Int, active:Int, total:Int):EvtFind {
		return {t: "find", pid: pid, active: active, total: total};
	}

	public static inline function evtDownload(pid:Int, url:String, filename:String, mime:String):EvtDownload {
		return {t: "download", pid: pid, url: url, filename: filename, mime: mime};
	}

	public static inline function evtErr(pid:Int, msg:String):EvtErr {
		return {t: "err", pid: pid, msg: msg};
	}

	public static inline function evtNetReq(rid:Int, pid:Int, url:String, kind:String, nocache:Bool, nav:Int = 0):EvtNetReq {
		return {
			t: "net_req",
			rid: rid,
			pid: pid,
			url: url,
			kind: kind,
			nocache: nocache,
			nav: nav
		};
	}

	public static inline function evtIframes(pid:Int, frames:Array<IframeInfo>):EvtIframes {
		return {t: "iframes", pid: pid, frames: frames};
	}

	public static inline function evtCookieSet(pid:Int, url:String, raw:String):EvtCookieSet {
		return {t: "cookie_set", pid: pid, url: url, raw: raw};
	}

	public static inline function evtCookieResp(pid:Int, url:String, raw:String):EvtCookieSet {
		return {t: "cookie_resp", pid: pid, url: url, raw: raw};
	}

	public static inline function evtFetchReq(rid:Int, url:String, method:String, headers:Array<Array<String>>, bodyB64:Null<String>, kind:String):Dynamic {
		return {t: "fetch_req", rid: rid, url: url, method: method, headers: headers, body: bodyB64, kind: kind};
	}

	public static inline function cmdFetchRes(rid:Int, ok:Bool, status:Int, statusText:String, url:String, redirected:Bool, headers:Array<Array<String>>,
			bodyB64:Null<String>, err:Null<String>):Dynamic {
		return {t: "fetch_res", rid: rid, ok: ok, status: status, statusText: statusText, url: url, redirected: redirected, headers: headers, body: bodyB64, err: err};
	}

	public static inline function cmdCookieSync(pid:Int, cookie:String):CmdCookieSync {
		return {t: "cookie_sync", pid: pid, cookie: cookie};
	}

	public static inline function cmdSiteTrustState(pid:Int, topSite:String, trusted:Bool, storageDir:String, clear:Bool = false):CmdSiteTrustState {
		return {
			t: "site_trust_state",
			pid: pid,
			topSite: topSite,
			trusted: trusted,
			storageDir: storageDir,
			clear: clear
		};
	}

	public static inline function cmdTrustSite(pid:Int, topSite:String, storageDir:String):CmdTrustSite {
		return {
			t: "trust_site",
			pid: pid,
			topSite: topSite,
			storageDir: storageDir
		};
	}

	public static inline function cmdForgetSite(pid:Int, topSite:String, storageDir:String):CmdForgetSite {
		return {
			t: "forget_site",
			pid: pid,
			topSite: topSite,
			storageDir: storageDir
		};
	}
}
