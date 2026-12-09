/* expect: regexp-unsupported.ts:3: TSHX001: Invalid regular expression */
// (a property of strings in the v flag: tsgo accepts it, helder's RegExp does not yet)
const r = /\p{RGI_Emoji}/v;
console.log(r.test("é"));
