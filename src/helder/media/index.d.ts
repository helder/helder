// helder.media for TypeScript programs (helder.typescript): <video> in a
// window's markup (its node, VideoNode: play, pause, seek, step and its
// time, duration and playing signals), a Player for audio alone, the
// byte sources a file is read from.
//
// Generated from helder's Haxe types (helder.typescript.api.Declarations: node
// src/helder/typescript/api/declarations.mjs); edit the Haxe, not this file.
import type {Read} from "helder/view";

declare const __haxe: {Player: "helder.media.Player", ByteSource: "helder.media.ByteSource", FileSource: "helder.media.FileSource", MemorySource: "helder.media.MemorySource", __module: "helder.media.TypeScript"};

export type PlayerOptions = { device?: string; silent?: boolean };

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

export {};
