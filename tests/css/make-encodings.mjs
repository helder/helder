// WHATWG Encoding's labels and single-byte indexes as
// helder/core/css/EncodingData.hx (Css.decode's): every label to its
// encoding's name, and each single-byte encoding's bytes 0x80 to 0xFF as
// a string of 128 code points (U+FFFD where the index has none). The
// Shift_JIS decoder uses the same representation for the JIS0208 index.
//
//   node tests/css/make-encodings.mjs <encodings.json> <indexes.json>
//
// (both from https://encoding.spec.whatwg.org/, BSD-3-Clause)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const [encodingsPath, indexesPath] = process.argv.slice(2);
if (!indexesPath) throw new Error('usage: node make-encodings.mjs <encodings.json> <indexes.json>');
const groups = JSON.parse(fs.readFileSync(encodingsPath, 'utf8'));
const indexes = JSON.parse(fs.readFileSync(indexesPath, 'utf8'));

const labels = [];
const single = [];
const escaped = (c) => '\\u' + (c ?? 0xfffd).toString(16).toUpperCase().padStart(4, '0');
for (const g of groups)
	for (const e of g.encodings) {
		const name = e.name.toLowerCase();
		labels.push(`${name}: ${e.labels.join(' ')} \\n`);
		if (g.heading === 'Legacy single-byte encodings') {
			// (ISO-8859-8-I decodes as ISO-8859-8: only its direction differs)
			const index = indexes[name === 'iso-8859-8-i' ? 'iso-8859-8' : name];
			if (!index || index.length !== 128) throw new Error(`no index for ${name}`);
			const text = index.map(escaped).join('');
			single.push(`\t\t\tcase "${name}": "${text}";`);
		}
	}

const jis = indexes.jis0208;
if (!jis || jis.some((c) => c > 0xffff)) throw new Error('invalid BMP index for JIS0208');
const jisParts = [];
for (let i = 0; i < jis.length; i += 128)
	jisParts.push(`\t\t"${jis.slice(i, i + 128).map(escaped).join('')}"`);

const out = `package helder.core.css;

// WHATWG Encoding's labels to their encodings' names and its single-byte
// encodings' bytes 0x80 to 0xFF, with JIS0208; made by tests/css/make-encodings.mjs
class EncodingData {
	// (a string and a switch, not maps: nothing made or initialized before the first use)
	public static function name(label:String):Null<String> {
		var at = label == "" || label.indexOf(" ") >= 0 ? -1 : LABELS.indexOf(" " + label + " ");
		if (at < 0) return null;
		var line = LABELS.lastIndexOf("\\n", at) + 1;
		return LABELS.substring(line, LABELS.indexOf(": ", line));
	}

	// (a line an encoding: its name, then its labels)
	static inline var LABELS = "${labels.join('')}";

	public static function single(name:String):Null<String>
		return switch name {
${single.join('\n')}
			default: null;
		}

	public static final jis0208 =
${jisParts.join(' +\n')};
}
`;
fs.writeFileSync(path.join(here, '../../helder/core/css/EncodingData.hx'), out);
console.log(`${labels.length} encodings' labels, ${single.length} single-byte encodings`);
