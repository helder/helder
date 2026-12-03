// Go to definition from TypeScript into Haxe through tsgo's language server
// (tsc --lsp --stdio, its content mappers run: runExternalCode): helder's
// content mapper answers a .hx module's declarations with mappings, each
// declaration's name to its name in the .hx (helder.tools.tsc.Mapper), so a
// definition lands on the .hx file and line: helder's App, its member run,
// and a program's own module's class; a CSS module's class on its rule.
//   node tests/typescript/definition.mjs
import {spawn} from 'node:child_process';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import {pathToFileURL, fileURLToPath} from 'node:url';

const repo = process.cwd(), dir = path.join(repo, 'tests/typescript/editor/definition'), main = path.join(dir, 'main.ts');
const server = spawn(process.execPath, ['node_modules/typescript/bin/tsc', '--lsp', '--stdio'], {stdio: ['pipe', 'pipe', 'inherit']});
let buffer = Buffer.alloc(0), next = 1;
const waiting = new Map();
server.stdout.on('data', (chunk) => {
	buffer = Buffer.concat([buffer, chunk]);
	for (;;) {
		const end = buffer.indexOf('\r\n\r\n');
		if (end < 0) return;
		const length = Number(/Content-Length: (\d+)/i.exec(buffer.subarray(0, end).toString())[1]);
		if (buffer.length < end + 4 + length) return;
		const message = JSON.parse(buffer.subarray(end + 4, end + 4 + length).toString());
		buffer = buffer.subarray(end + 4 + length);
		// (the server's own requests: answered empty)
		if (message.method && message.id !== undefined) send({jsonrpc: '2.0', id: message.id, result: null});
		else if (message.id !== undefined && waiting.has(message.id)) {
			waiting.get(message.id)(message);
			waiting.delete(message.id);
		}
	}
});
function send(m) {
	const text = JSON.stringify(m);
	server.stdin.write(`Content-Length: ${Buffer.byteLength(text)}\r\n\r\n${text}`);
}
function request(method, params) {
	const id = next++;
	send({jsonrpc: '2.0', id, method, params});
	return new Promise((resolve, reject) => {
		const timer = setTimeout(() => reject(new Error(`${method}: no answer in 60 s`)), 60000);
		waiting.set(id, (m) => { clearTimeout(timer); m.error ? reject(new Error(`${method}: ${m.error.message}`)) : resolve(m.result); });
	});
}
const notify = (method, params) => send({jsonrpc: '2.0', method, params});

// (where a definition request lands from the name at offset into the code `around` of main.ts: its file and 1-based line)
const text = fs.readFileSync(main, 'utf8');
async function definition(around, offset, name) {
	const at = text.indexOf(around) + offset;
	assert.ok(at >= offset && text.startsWith(name, at), `main.ts: no ${name} in ${around}`);
	const before = text.slice(0, at).split('\n');
	const result = await request('textDocument/definition', {textDocument: {uri: pathToFileURL(main).href}, position: {line: before.length - 1, character: before.at(-1).length + 1}});
	const locations = [].concat(result ?? []);
	assert.ok(locations.length > 0, `${name}: no definition`);
	const l = locations[0], uri = l.uri ?? l.targetUri, range = l.range ?? l.targetSelectionRange;
	return {file: path.relative(repo, fileURLToPath(uri)), line: range.start.line + 1};
}
// (a declaration's line in its .hx: the first line declaring it)
function line(file, pattern) {
	const lines = fs.readFileSync(path.join(repo, file), 'utf8').split('\n');
	const i = lines.findIndex((l) => pattern.test(l));
	assert.ok(i >= 0, `${file}: no ${pattern}`);
	return i + 1;
}

try {
	await request('initialize', {processId: process.pid, rootUri: pathToFileURL(repo).href, capabilities: {}, initializationOptions: {runExternalCode: true}});
	notify('initialized', {});
	notify('textDocument/didOpen', {textDocument: {uri: pathToFileURL(main).href, languageId: 'typescript', version: 1, text}});
	const checks = [
		['import {App}', 8, 'App', 'helder/app/os/App.hx', /^class App\b/],
		['App.run', 4, 'run', 'helder/app/os/App.hx', /function run\(/],
		['new Board()', 4, 'Board', 'tests/typescript/editor/definition/game/Board.hx', /^class Board\b/],
		['.cells', 1, 'cells', 'tests/typescript/editor/definition/game/Board.hx', /var cells\b/],
		['styles.card', 7, 'card', 'tests/typescript/editor/definition/styles.module.css', /^\.card\b/]
	];
	for (const [around, offset, name, file, pattern] of checks) {
		const got = await definition(around, offset, name), want = {file, line: line(file, pattern)};
		assert.deepEqual(got, want, `${name}: lands on ${got.file}:${got.line}, not ${want.file}:${want.line}`);
		console.log(`PASS definition: ${name} -> ${got.file}:${got.line}`);
	}
	await request('shutdown');
	notify('exit');
} finally {
	server.kill();
}
