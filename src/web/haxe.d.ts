//
// Generated from helder's Haxe types (helder.tsc.api.Declarations: node
// tools/helder/tsc/api/declarations.mjs); edit the Haxe, not this file.
import type {Read} from "helder/app";

declare const __haxe: {ByteSource: "helder.media.ByteSource", FileSource: "helder.media.FileSource", MemorySource: "helder.media.MemorySource", Player: "helder.media.Player", Client: "helder.async.http.Client", Reply: "helder.async.http.Client.Reply", Url: "helder.async.http.Client.Url", Http: "helder.async.http.Http", Request: "helder.async.http.Http.Request", Response: "helder.async.http.Http.Response", WebSocket: "helder.async.http.WebSocket", __module: "helder.lib.Web"};

// An image's pixels: RGBA8, rows top to bottom, straight (not
// premultiplied) alpha. decode reads a PNG file (PngDecoder), a JPEG
// (JpegDecoder), a GIF (GifDecoder) or a WebP (WebpDecoder); renderers
// (helder.ui's ImageNode, a texture: helder.gfx.ImageTexture) upload it
// once (id: their key) and again after changed(); replace(other) puts
// another image's pixels in this one (helder.asset's reload: what shows it
// shows the new one).
//
// Its pixels are dropped once a renderer uploaded them (uploaded()), when
// it can have them again: from the file it was decoded from (source), or
// in a browser from the file the browser decoded (browser images:
// helder.asset's with decodeInBrowser, never in the module's memory unless
// read). Reading pixels after that decodes the file again, on the calling
// thread; retain keeps them, for an image whose pixels are read back (a
// hit test's alpha, a picker's colours).
//
// With hxmc its pixels may be off the collected heap (held: a job's
// decode, ImageJobs), freed once uploaded or when the image is collected.
// On iOS and Android 11 and later the system decodes all but PNGs
// (SystemDecoder: ImageIO, AImageDecoder): decode reads the file's size only, its pixels decoded where they are first used (an
// upload, premultiplied as the system draws them) and dropped after, so an
// image's pixels are never on the heap unless read.
export declare class Image {
	private readonly image: never;
}

export type PlayerOptions = { device?: string; silent?: boolean };

export type RequestOptions = { method?: string; headers?: unknown; body?: Uint8Array; text?: string; contentType?: string; ca?: string };

// A file's bytes at any offset, awaited: what the demuxers read, a box or
// a cluster at a time, never the whole file. read puts at most len bytes
// at offset into b from pos and returns how many (fewer only at the end,
// 0 past it); size is the bytes in all, -1 while not known.
export declare interface ByteSource {
	readonly size: number;
	read(offset: number, b: Uint8Array, pos: number, len: number): Promise<number>;
	close(): void;
}

// A local file as a ByteSource: natively, and on wasm32-wasi where the
// runtime has files (node's WASI; a browser has none: WebSource). Reads
// do not suspend: a local file's are short.
export declare class FileSource {
	constructor(path: string);
	readonly size: number;
	read(offset: number, b: Uint8Array, pos: number, len: number): Promise<number>;
	close(): void;
}

// Bytes already in memory as a ByteSource.
export declare class MemorySource {
	constructor(bytes: Uint8Array);
	readonly size: number;
	read(offset: number, b: Uint8Array, pos: number, len: number): Promise<number>;
	close(): void;
}

// A video or audio file played: its first video and audio tracks decoded
// by the system's decoders (Decoders) a little ahead of the clock
// (Playback) on a task of the loop, the audio into an output of its own
// (helder.os.audio.Audio, at the decoder's rate: the system resamples),
// which is the clock; the picture due now is update()'s. The controls
// are the app's: play, pause, seek, step, rate, volume, muted, loop.
//
//   var p = Player.open(new FileSource("clip.mp4"));
//   p.onLoaded = () -> p.play();
//   // each frame: var f = p.update(); draw f (helder.media.ui.VideoTexture)
export declare class Player {
	static open(source: ByteSource, options?: PlayerOptions): Player;
	readonly media: unknown | null;
	readonly video: unknown | null;
	readonly audio: unknown | null;
	// an audio track this system does not decode, played without it (Vorbis
	// where helder's decoder is not linked: VorbisDecoder.link; null: none)
	readonly unheard: unknown | null;
	// the state, Reads (helder.view.graph: a hole or effect that reads one
	// follows it): seconds (0 until loaded), loaded, the error (null: none),
	// ended, playing, the time (seconds: the clock's, read when asked)
	readonly duration: Read<number>;
	readonly loaded: Read<boolean>;
	readonly error: Read<string | null>;
	readonly ended: Read<boolean>;
	readonly playing: Read<boolean>;
	readonly time: Read<number>;
	// the frame shown at the last update (null: none yet)
	readonly shown: unknown | null;
	rate: number;
	volume: number;
	muted: boolean;
	loop: boolean;
	onLoaded: (() => void) | null;
	onEnded: (() => void) | null;
	onError: ((arg0: string) => void) | null;
	// a frame came in (decoded, or due): what shows it draws again
	onFrame: (() => void) | null;
	play(): void;
	pause(): void;
	// to time (seconds): exact, the frame due then (decoded from the
	// keyframe before it, the frames between not shown); else the keyframe
	// before it, sooner
	seek(time: number, exact?: boolean): void;
	// a frame on (1) or back (-1), paused
	step(n: number): void;
	// the frame to show now: the latest due of those decoded (a frame:
	// update keeps it, its caller must not release it)
	update(): unknown | null;
	close(): void;
}

// An HTTP/1.1 client on helder.async's TCP (one connection a request): the
// body read by Content-Length, chunked or until the server closes. No
// redirects, no compression asked for. An https URL goes to the system's
// stack where there is one: NSURLSession on macOS and iOS (helder.platform.apple.Http: its
// TLS, redirects, HTTP/2 and cache); elsewhere natively this client over
// mbedtls's TLS (TlsSocket: the system's roots, or the ca given); in the
// browser the page's fetch for every url (helder.platform.web.Http).
//
//   var res = Client.request("http://127.0.0.1:4983/", {method: "POST", body: '{"type":"init"}',
//     headers: ["content-type" => "application/json"]});
//   trace(res.status, res.text());
export declare class Client {
	static request(url: string, options?: RequestOptions): Promise<Reply>;
}

export declare class Reply {
	constructor(status: number, headers: unknown, body: Uint8Array);
	readonly status: number;
	// names in lower case
	readonly headers: unknown;
	readonly body: Uint8Array;
	header(name: string): string | null;
	text(): string;
}

export declare class Url {
	// an http, https, ws or wss url (ws: http's, wss: https's)
	static parse(url: string): Url;
	readonly host: string;
	readonly port: number;
	readonly path: string;
	readonly secure: boolean;
}

// A minimal HTTP/1.1 server on helder.async's TCP: enough for a dev server.
// Each connection is a child task of the caller's; its requests (kept alive)
// go to the handler in turn, whose Response is written back; a null one
// means the handler took the connection over (WebSocket.upgrade). Bodies
// by Content-Length (no chunked requests); an error in the handler is a 500
// and the connection closed, the server going on.
//
//   var server = Server.listen("127.0.0.1", 8080);
//   Http.serve(server, req -> Http.file("public", req.path) ?? Response.text("not found", 404));
export declare class Http {
	// the file at root + path (its index.html for a directory), as a response
	// with its type; null when there is none (or the path leaves root)
	static file(root: string, path: string): Response | null;
	static mime(path: string): string;
}

export declare class Request {
	readonly method: string;
	// decoded, without the query
	readonly path: string;
	readonly query: string;
	readonly version: string;
	// names in lower case
	readonly headers: unknown;
	readonly body: Uint8Array;
	header(name: string): string | null;
	keepAlive(): boolean;
}

export declare class Response {
	constructor(status?: number, body?: Uint8Array);
	static text(s: string, status?: number, type?: string): Response;
	status: number;
	// names in lower case
	readonly headers: unknown;
	body: Uint8Array;
}

// A WebSocket (RFC 6455) on a connection: a server's, from an HTTP request
// (upgrade), or a client's (connect). Messages are text (binary ones come
// as their bytes' string); pings are answered, fragments joined, a close
// answered. Sends are whole messages, one at a time (a Lock), so several
// tasks may send while one receives.
//
//   Http.serve(server, req -> {
//     if (req.path != "/ws") return Http.file("public", req.path);
//     var ws = WebSocket.upgrade(req);
//     var m; while ((m = ws.receive()) != null) ws.send("echo " + m);
//     null;
//   });
export declare class WebSocket {
	// whether the request asks for a WebSocket
	static wants(req: Request): boolean;
	// the request's connection taken over (Http.serve's handler returns null after)
	static upgrade(req: Request): Promise<WebSocket>;
	// a client's WebSocket to a ws or wss url: the system's stack where there
	// is one (NSURLSession on macOS and iOS, WinHTTP on Windows, Java's
	// sockets under these frames on Android); else, or with a ca (PEM), wss
	// over mbedtls's TLS (TlsSocket: the system's roots, or ca's)
	static open(url: string, ca?: string): Promise<WebSocket>;
	readonly closed: boolean;
	// the next message; null once closed
	receive(): Promise<string | null>;
	send(text: string): Promise<void>;
	ping(): Promise<void>;
	// a close sent (the other side's answer ends receive), the connection closed
	close(code?: number): Promise<void>;
}

export {};
