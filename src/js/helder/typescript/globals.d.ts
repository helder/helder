// Globals tshx provides beyond the ECMAScript library and the DOM's (lib.dom: the window, its document, timers, console...).
declare function setImmediate(callback: (...args: any[]) => void, ...args: any[]): number;
declare function clearImmediate(id: number | undefined): void;
// (V8's, which node's types declare: an object's stack from here, and how many frames a stack keeps)
interface ErrorConstructor {
	captureStackTrace(target: object, constructorOpt?: Function): void;
	stackTraceLimit: number;
}
