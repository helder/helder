// Globals tshx provides beyond the ECMAScript library and the DOM's (lib.dom: the window, its document, timers, console...).
declare function setImmediate(callback: (...args: any[]) => void, ...args: any[]): number;
declare function clearImmediate(id: number | undefined): void;
// (V8's, which node's types declare: an object's stack from here, and how many frames a stack keeps)
interface ErrorConstructor {
	captureStackTrace(target: object, constructorOpt?: Function): void;
	stackTraceLimit: number;
}
interface URLPatternInit {
	protocol?: string;
	username?: string;
	password?: string;
	hostname?: string;
	port?: string;
	pathname?: string;
	search?: string;
	hash?: string;
	baseURL?: string;
}
type URLPatternInput = string | URLPatternInit;
interface URLPatternOptions {
	ignoreCase?: boolean;
}
interface URLPatternComponentResult {
	input: string;
	groups: Record<string, string | undefined>;
}
interface URLPatternResult {
	inputs: URLPatternInput[];
	protocol: URLPatternComponentResult;
	username: URLPatternComponentResult;
	password: URLPatternComponentResult;
	hostname: URLPatternComponentResult;
	port: URLPatternComponentResult;
	pathname: URLPatternComponentResult;
	search: URLPatternComponentResult;
	hash: URLPatternComponentResult;
}
interface URLPattern {
	readonly protocol: string;
	readonly username: string;
	readonly password: string;
	readonly hostname: string;
	readonly port: string;
	readonly pathname: string;
	readonly search: string;
	readonly hash: string;
	readonly hasRegExpGroups: boolean;
	test(input?: URLPatternInput, baseURL?: string): boolean;
	exec(input?: URLPatternInput, baseURL?: string): URLPatternResult | null;
}
declare var URLPattern: {
	prototype: URLPattern;
	new (input?: URLPatternInput, options?: URLPatternOptions): URLPattern;
	new (input: URLPatternInput, baseURL: string, options?: URLPatternOptions): URLPattern;
};

