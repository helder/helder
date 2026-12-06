#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { launchCdp, Renderer } from "./index.mjs";

const USAGE = `Usage: helder-headless <command> [options]

Commands:
  png <input>      Render HTML, file, or URL to PNG
  pdf <input>      Render HTML, file, or URL to PDF
  tree <input>     Extract accessibility/layout tree as JSON
  frames <input>   Export deterministic animation frames as PNG sequence
  cdp              Start a standalone Chrome DevTools Protocol (CDP) server

Input:
  http(s)://...    URL to load
  path/to/file     Local HTML file
  -                Read HTML from stdin
  "<html>..."      Inline HTML string

Common options:
  -o, --out <path>       Output file path (or directory for frames)
  --width <px>           Viewport width (default: 1200 for png, 1280 for tree)
  --height <px>          Viewport height (default: 630 for png, 800 for tree)
  --scale <n>            Device scale factor (default: 1)
  --no-js                Disable JavaScript execution
  --wait <ms>            Extra wait time after load in milliseconds
  --css <css>            Extra CSS to inject
  --dark                 Prefer dark color scheme
  --bin <path>           Override native helder-headless binary path
  -h, --help             Show this help message

PNG options:
  --full-page            Capture full scrollable page height

PDF options:
  --format <size>        Paper format (A4, Letter, Legal, A3, A5, Tabloid)
  --landscape            Landscape page orientation

Frames options:
  --fps <n>              Frames per second (default: 60)
  --duration <sec>       Duration in seconds
  --count <n>            Total frame count

CDP options:
  --port <n>             Listen port (default: 9222, 0 for ephemeral)
`;

function parseArgs(argv) {
	const flags = {};
	const positional = [];
	for (let i = 0; i < argv.length; i++) {
		const arg = argv[i];
		if (arg === "-h" || arg === "--help") {
			flags.help = true;
		} else if (arg === "--full-page") {
			flags.fullPage = true;
		} else if (arg === "--no-js") {
			flags.js = false;
		} else if (arg === "--js") {
			flags.js = true;
		} else if (arg === "--landscape") {
			flags.landscape = true;
		} else if (arg === "--dark") {
			flags.dark = true;
		} else if (arg === "--pretty") {
			flags.pretty = true;
		} else if (arg.startsWith("--") && arg.includes("=")) {
			const eq = arg.indexOf("=");
			flags[arg.slice(2, eq)] = arg.slice(eq + 1);
		} else if (arg === "-o" || arg === "--out" || arg === "--output") {
			flags.out = argv[++i];
		} else if (arg.startsWith("--")) {
			const key = arg.slice(2);
			flags[key] = argv[++i];
		} else {
			positional.push(arg);
		}
	}
	return { flags, positional };
}

function num(val) {
	if (val === undefined) return undefined;
	const n = Number(val);
	if (!Number.isFinite(n)) {
		throw new Error(`Expected numeric argument, got "${val}"`);
	}
	return n;
}

async function readStdin() {
	const chunks = [];
	for await (const chunk of process.stdin) {
		chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
	}
	return Buffer.concat(chunks).toString("utf8");
}

async function resolveInput(raw) {
	if (!raw) {
		throw new Error("Missing <input> argument (URL, file path, inline HTML, or '-')");
	}
	if (raw === "-") {
		return await readStdin();
	}
	if (/^(?:https?:\/\/|file:\/\/|data:|about:)/i.test(raw)) {
		return raw;
	}
	if (!raw.trimStart().startsWith("<") && fs.existsSync(raw)) {
		return fs.readFileSync(raw, "utf8");
	}
	return raw;
}

async function main() {
	const argv = process.argv.slice(2);
	const { flags, positional } = parseArgs(argv);

	if (flags.help || positional.length === 0) {
		process.stdout.write(USAGE);
		process.exit(0);
	}

	const cmd = positional[0];
	const binaryPath = flags.bin || undefined;

	if (cmd === "cdp") {
		const port = num(flags.port) ?? 9222;
		const server = await launchCdp({ port, binaryPath });
		process.stdout.write(JSON.stringify({
			t: "ready",
			port: server.port,
			wsUrl: server.wsUrl,
			pageWsUrl: server.pageWsUrl,
			pid: server.pid
		}) + "\n");

		const shutdown = async () => {
			await server.close();
			process.exit(0);
		};
		process.once("SIGINT", shutdown);
		process.once("SIGTERM", shutdown);
		return;
	}

	const input = await resolveInput(positional[1]);
	const renderer = new Renderer({ concurrency: 1, binaryPath });

	try {
		if (cmd === "png") {
			const buf = await renderer.png(input, {
				width: num(flags.width),
				height: num(flags.height),
				scale: num(flags.scale),
				fullPage: flags.fullPage,
				js: flags.js,
				waitMs: num(flags.wait),
				css: flags.css,
				dark: flags.dark
			});
			if (flags.out) {
				fs.mkdirSync(path.dirname(path.resolve(flags.out)), { recursive: true });
				fs.writeFileSync(flags.out, buf);
			} else if (process.stdout.isTTY) {
				throw new Error("Refusing to write binary PNG to a terminal. Pass -o <file.png>.");
			} else {
				process.stdout.write(buf);
			}
		} else if (cmd === "pdf") {
			const buf = await renderer.pdf(input, {
				format: flags.format,
				landscape: flags.landscape,
				width: num(flags.width),
				height: num(flags.height),
				scale: num(flags.scale),
				js: flags.js,
				waitMs: num(flags.wait),
				css: flags.css
			});
			if (flags.out) {
				fs.mkdirSync(path.dirname(path.resolve(flags.out)), { recursive: true });
				fs.writeFileSync(flags.out, buf);
			} else if (process.stdout.isTTY) {
				throw new Error("Refusing to write binary PDF to a terminal. Pass -o <file.pdf>.");
			} else {
				process.stdout.write(buf);
			}
		} else if (cmd === "tree") {
			const data = await renderer.tree(input, {
				width: num(flags.width),
				height: num(flags.height),
				scale: num(flags.scale),
				js: flags.js,
				waitMs: num(flags.wait),
				css: flags.css
			});
			const json = JSON.stringify(data, null, flags.pretty ? 2 : 0) + "\n";
			if (flags.out) {
				fs.mkdirSync(path.dirname(path.resolve(flags.out)), { recursive: true });
				fs.writeFileSync(flags.out, json);
			} else {
				process.stdout.write(json);
			}
		} else if (cmd === "frames") {
			const outDir = flags.out || "frames";
			fs.mkdirSync(outDir, { recursive: true });
			let written = 0;
			for await (const frame of renderer.frames(input, {
				width: num(flags.width),
				height: num(flags.height),
				scale: num(flags.scale),
				fps: num(flags.fps),
				duration: num(flags.duration),
				count: num(flags.count),
				js: flags.js,
				css: flags.css,
				dark: flags.dark
			})) {
				const name = `frame-${String(frame.frame).padStart(5, "0")}.png`;
				fs.writeFileSync(path.join(outDir, name), frame.png);
				written++;
			}
			process.stderr.write(`Wrote ${written} frames to ${outDir}\n`);
		} else {
			throw new Error(`Unknown command "${cmd}". Run with --help for usage.`);
		}
	} finally {
		await renderer.close();
	}
}

main().catch(err => {
	process.stderr.write(`helder-headless: ${err.message}\n`);
	process.exit(1);
});
