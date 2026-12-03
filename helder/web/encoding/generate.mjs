// Generates helder/web/encoding/tables.bin and prints the exact table offsets
// and label mapping data from WHATWG Encoding Standard's indexes.json and
// encodings.json (https://encoding.spec.whatwg.org/).
//
// Usage:
//   node helder/web/encoding/generate.mjs /tmp/whatwg-indexes.json /tmp/whatwg-encodings.json
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const indexesPath = process.argv[2] ?? '/tmp/whatwg-indexes.json';
const encodingsPath = process.argv[3] ?? '/tmp/whatwg-encodings.json';
const indexes = JSON.parse(fs.readFileSync(indexesPath, 'utf8'));
const encodings = JSON.parse(fs.readFileSync(encodingsPath, 'utf8'));

const SINGLE_BYTE = [
	'ibm866', 'iso-8859-2', 'iso-8859-3', 'iso-8859-4', 'iso-8859-5',
	'iso-8859-6', 'iso-8859-7', 'iso-8859-8', 'iso-8859-10', 'iso-8859-13',
	'iso-8859-14', 'iso-8859-15', 'iso-8859-16', 'koi8-r', 'koi8-u',
	'macintosh', 'windows-874', 'windows-1250', 'windows-1251', 'windows-1252',
	'windows-1253', 'windows-1254', 'windows-1255', 'windows-1256', 'windows-1257',
	'windows-1258', 'x-mac-cyrillic'
];

const MULTI_BYTE = ['gb18030', 'big5', 'jis0208', 'jis0212', 'euc-kr'];

function encodeTable(arr) {
	const out = [];
	let prev = 0;
	let i = 0;
	while (i < arr.length) {
		if (arr[i] == null || arr[i] === 0) {
			let run = 0;
			while (i < arr.length && (arr[i] == null || arr[i] === 0) && run < 255) {
				run++;
				i++;
			}
			out.push(0, run);
		} else {
			const v = arr[i++];
			const diff = v - prev - 1;
			prev = v;
			let zz = (diff >= 0 ? diff * 2 : -diff * 2 - 1) + 1;
			while (zz >= 128) {
				out.push((zz & 0x7f) | 0x80);
				zz >>>= 7;
			}
			out.push(zz);
		}
	}
	return Buffer.from(out);
}

function decodeTable(buf, pos, len) {
	const out = new Int32Array(len);
	let prev = 0;
	let i = 0;
	while (i < len) {
		let b = buf[pos++];
		if (b === 0) {
			let run = buf[pos++];
			while (run-- > 0) out[i++] = 0;
		} else {
			let zz = b & 0x7f;
			let shift = 7;
			while ((b & 0x80) !== 0) {
				b = buf[pos++];
				zz |= (b & 0x7f) << shift;
				shift += 7;
			}
			zz -= 1;
			const diff = (zz & 1) === 0 ? (zz >>> 1) : -((zz >>> 1) + 1);
			prev += diff + 1;
			out[i++] = prev;
		}
	}
	return { out, pos };
}

const chunks = [];
const meta = [];
let offset = 0;

function addTable(name, arr) {
	const enc = encodeTable(arr);
	const dec = decodeTable(enc, 0, arr.length);
	if (dec.pos !== enc.length) throw new Error(`length mismatch for ${name}`);
	for (let i = 0; i < arr.length; i++) {
		const expected = arr[i] ?? 0;
		if (dec.out[i] !== expected) throw new Error(`value mismatch for ${name}[${i}]: ${dec.out[i]} !== ${expected}`);
	}
	meta.push({ name, offset, len: arr.length });
	chunks.push(enc);
	offset += enc.length;
}

for (const name of SINGLE_BYTE) addTable(name, indexes[name]);
for (const name of MULTI_BYTE) addTable(name, indexes[name]);

const ranges = indexes['gb18030-ranges'];
addTable('gb18030-ranges-ptr', ranges.map(r => r[0] + 1));
addTable('gb18030-ranges-cp', ranges.map(r => r[1]));

const raw = Buffer.concat(chunks);
const deflated = zlib.deflateRawSync(raw, { level: 9 });
const outPath = path.join(path.dirname(new URL(import.meta.url).pathname), 'tables.bin');
fs.writeFileSync(outPath, deflated);

console.log(`Wrote ${outPath}: raw=${raw.length} bytes, deflated=${deflated.length} bytes`);
console.log('Offsets:');
for (const m of meta) console.log(`  ${m.name}: offset=${m.offset}, len=${m.len}`);

// Also print all labels grouped by canonical lowercased name
const byEnc = [];
for (const g of encodings) {
	for (const e of g.encodings) {
		byEnc.push({ name: e.name.toLowerCase(), labels: e.labels });
	}
}
console.log(`\nEncodings (${byEnc.length}):`);
for (const e of byEnc) {
	console.log(`  ${JSON.stringify(e.name)} => ${JSON.stringify(e.labels)}`);
}
