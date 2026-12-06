export type BinaryBuffer = typeof globalThis extends {
	Buffer: { from(...args: never[]): infer B };
}
	? B
	: Uint8Array;

export type RenderInput = string | URL | { html: string } | { url: string | URL };

export type RenderFormat = "png" | "pdf" | "tree";

export interface FontInput {
	name?: string;
	path?: string;
	data?: string | Uint8Array;
	weight?: number | string;
	style?: "normal" | "italic" | "oblique";
}

export interface ClipRect {
	x: number;
	y: number;
	width: number;
	height: number;
}

export interface MarginOptions {
	top?: string | number;
	right?: string | number;
	bottom?: string | number;
	left?: string | number;
}

export interface BaseRenderOptions {
	width?: number;
	height?: number;
	scale?: number;
	js?: boolean;
	waitMs?: number;
	waitFor?: string;
	css?: string;
	baseUrl?: string;
	timeoutMs?: number;
	binaryPath?: string;
}

export interface PngOptions extends BaseRenderOptions {
	fullPage?: boolean;
	fonts?: FontInput[];
	dark?: boolean;
	background?: string;
	quality?: number;
	clip?: ClipRect;
}

export interface PdfOptions extends BaseRenderOptions {
	format?: "A4" | "A3" | "A5" | "Letter" | "Legal" | "Tabloid" | string;
	landscape?: boolean;
	margin?: string | number | MarginOptions;
	fonts?: FontInput[];
	printBackground?: boolean;
	headerTemplate?: string;
	footerTemplate?: string;
}

export interface TreeOptions extends BaseRenderOptions {}

export interface FramesOptions extends BaseRenderOptions {
	fps?: number;
	duration?: number;
	count?: number;
	startTime?: number;
	fonts?: FontInput[];
	dark?: boolean;
	background?: string;
}

export interface EvalOptions extends BaseRenderOptions {
	expression?: string;
	script?: string;
}

export type RenderOptions =
	| ({ format?: "png" } & PngOptions)
	| ({ format: "pdf" } & PdfOptions)
	| ({ format: "tree" } & TreeOptions);

export interface TreeNode {
	id?: number | string;
	role?: string;
	tag?: string;
	name?: string;
	text?: string;
	bounds?: [number, number, number, number];
	rect?: { x: number; y: number; width: number; height: number };
	attrs?: Record<string, string>;
	children?: TreeNode[];
	[key: string]: unknown;
}

export interface TreeResult {
	title: string;
	url: string;
	viewport: [number, number];
	scrollHeight: number;
	nodes: TreeNode[];
	[key: string]: unknown;
}

export interface FrameChunk {
	frame: number;
	count: number;
	t: number;
	width: number;
	height: number;
	png: BinaryBuffer;
}

export interface WorkerStats {
	pid?: number;
	renders: number;
	heapMb: number;
	uptimeMs: number;
}

export interface RendererStats {
	renders: number;
	heapMb: number;
	uptimeMs: number;
	workers: WorkerStats[];
}

export interface RendererOptions {
	concurrency?: number;
	binaryPath?: string;
	unrefIdle?: boolean;
	timeoutMs?: number;
}

export interface VNode {
	type: string | symbol | ((props: Record<string, unknown>) => VNodeChild) | null | undefined;
	props?: Record<string, unknown> & {
		children?: VNodeChild;
		style?: string | Record<string, string | number | boolean | null | undefined>;
		className?: string;
		htmlFor?: string;
		dangerouslySetInnerHTML?: { __html: string };
	};
}

export type VNodeChild =
	| VNode
	| string
	| number
	| boolean
	| null
	| undefined
	| VNodeChild[];

export interface ImageResponseOptions {
	width?: number;
	height?: number;
	scale?: number;
	headers?: HeadersInit;
	status?: number;
	statusText?: string;
	fonts?: FontInput[];
	css?: string;
	js?: boolean;
	dark?: boolean;
	background?: string;
	timeoutMs?: number;
	renderer?: Renderer;
	binaryPath?: string;
}

export interface CdpOptions {
	port?: number;
	binaryPath?: string;
	timeoutMs?: number;
	args?: string[];
}

export interface CdpServer {
	port: number;
	wsUrl: string;
	pageWsUrl: string;
	pid: number | undefined;
	close(): Promise<void>;
}

/**
 * Resolve the path to the native `helder-headless` binary.
 */
export function resolveBinary(binaryPath?: string): string;

/**
 * Incremental stdout framing reader for the persistent worker wire protocol.
 */
export class FramedReader {
	constructor(
		onMessage: (header: Record<string, unknown>, payload: BinaryBuffer) => void,
		onError: (err: Error) => void
	);
	push(chunk: BinaryBuffer | Uint8Array): void;
}

/**
 * Pool of persistent `--worker` native renderer processes.
 */
export class Renderer {
	constructor(opts?: RendererOptions);
	readonly concurrency: number;
	readonly binaryPath: string;
	readonly workerPids: number[];

	render(input: RenderInput, opts?: { format?: "png" } & PngOptions): Promise<BinaryBuffer>;
	render(input: RenderInput, opts: { format: "pdf" } & PdfOptions): Promise<BinaryBuffer>;
	render(input: RenderInput, opts: { format: "tree" } & TreeOptions): Promise<TreeResult>;
	render(input: RenderInput, opts?: RenderOptions): Promise<BinaryBuffer | TreeResult>;

	png(input: RenderInput, opts?: PngOptions): Promise<BinaryBuffer>;
	pdf(input: RenderInput, opts?: PdfOptions): Promise<BinaryBuffer>;
	tree(input: RenderInput, opts?: TreeOptions): Promise<TreeResult>;
	frames(input: RenderInput, opts?: FramesOptions): AsyncGenerator<FrameChunk, void, void>;
	eval<T = unknown>(input: RenderInput, expression: string, opts?: EvalOptions): Promise<T>;
	eval<T = unknown>(input: RenderInput, opts: EvalOptions & { expression: string }): Promise<T>;
	stats(): Promise<RendererStats>;
	close(): Promise<void>;
	[Symbol.asyncDispose](): Promise<void>;
}

/**
 * Render HTML or a URL to PNG (default), PDF, or an accessibility tree using the shared default renderer.
 */
export function render(input: RenderInput, opts?: { format?: "png" } & PngOptions): Promise<BinaryBuffer>;
export function render(input: RenderInput, opts: { format: "pdf" } & PdfOptions): Promise<BinaryBuffer>;
export function render(input: RenderInput, opts: { format: "tree" } & TreeOptions): Promise<TreeResult>;
export function render(input: RenderInput, opts?: RenderOptions): Promise<BinaryBuffer | TreeResult>;

/**
 * Render HTML or a URL to a PNG Buffer using the shared default renderer.
 */
export function png(input: RenderInput, opts?: PngOptions): Promise<BinaryBuffer>;

/**
 * Render HTML or a URL to a PDF Buffer using the shared default renderer.
 */
export function pdf(input: RenderInput, opts?: PdfOptions): Promise<BinaryBuffer>;

/**
 * Extract the accessibility/layout tree from HTML or a URL using the shared default renderer.
 */
export function tree(input: RenderInput, opts?: TreeOptions): Promise<TreeResult>;

/**
 * Stream deterministic animation frames as PNG Buffers using the shared default renderer.
 */
export function frames(input: RenderInput, opts?: FramesOptions): AsyncGenerator<FrameChunk, void, void>;

/**
 * Close the lazily-created shared default renderer.
 */
export function closeDefaultRenderer(): Promise<void>;

/**
 * Serialize a React-like VNode tree to an HTML string.
 */
export function vnodeToHtml(node: VNodeChild): string;

/**
 * Drop-in `@vercel/og` / `next/og` compatible `Response` subclass backed by Helder.
 */
export class ImageResponse extends Response {
	constructor(element: string | VNodeChild, opts?: ImageResponseOptions);
}

/**
 * Launch a standalone Helder CDP server for Playwright, Puppeteer, or raw CDP clients.
 */
export function launchCdp(opts?: CdpOptions): Promise<CdpServer>;
