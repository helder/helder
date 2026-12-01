//
// Generated from helder's Haxe types (helder.tsc.api.Declarations: node
// tools/helder/tsc/api/declarations.mjs); edit the Haxe, not this file.

declare const __haxe: {Fetch: "helder.async.Fetch", Job: "helder.jobs.script.Job", delay: "helder.async.Script.Script_Fields_.delay", job: "helder.jobs.script.Script.Script_Fields_.job", __module: "helder.lib.Core"};

// A colour as 0xAARRGGBB (straight alpha), helder's one colour: ui's,
// canvas' and sprite's (TypeScript's Color: a number or a CSS string).
// From an Int literal written 0xRRGGBB it is opaque only through rgb():
// `Color.rgb(0x3366ff)`; `Color.rgba(0x3366ff, 0.5)`; TRANSPARENT is 0. A
// CSS string converts too, a literal's parsed when compiled (`var c:Color
// = '#3366ff'`), another's when run (parse). A shader's colour is a Vec4
// (toVec4).
export type Color = number | string;

// A file's bytes, awaited: in the browser a fetch of its URL (relative to the
// page; cancelling the coroutine aborts it), natively the file read at once.
// progress, if given, is told the bytes received and how many there will
// be (0 while that is not known): in the browser as they arrive (at most
// every 50 ms), and once all are here.
//
//   var level = Fetch.bytes("levels/2.glb");
//   var map = Fetch.bytes("maps/big.bin", (loaded, total) -> trace(loaded / total));
export declare class Fetch {
	static bytes(path: string, progress?: (loaded: number, total: number) => void): Promise<Uint8Array>;
}

// A TypeScript program's job (helder/jobs: job(f), a definition compiled
// by helder.tsc.lower's Definitions, its Sendable check
// helder.jobs.JobDefinition's, Haxe's Jobs.job the same): f, a module-level
// function of the program, run on a worker (natively a pool's thread, in a
// browser a Web Worker's instance of the program's module) with its input
// and the module-level constants it reads, copied in; its result copied
// back. run(input) is a promise of it (a Task to Haxe).
//
//   import {job} from "helder/jobs";
//   function count(text: string): number { return text.split(" ").length; }
//   const n = await job(count).run("one two three");
declare class Job<In, Out> {
	// f run on a worker with input: its result (its exception a JobError)
	run(input?: In): Promise<Out>;
}

export declare function delay(seconds: number): Promise<void>;

export declare function job<In, Out>(f: (arg0: In) => Out): Job<In, Out>;

export {};
