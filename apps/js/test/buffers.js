function assert(cond, msg) {
  if (!cond) throw new Error("FAIL: " + msg);
}
function assertThrows(fn, msg) {
  var threw = false;
  try { fn(); } catch (e) { threw = true; }
  if (!threw) throw new Error("FAIL (expected throw): " + msg);
}

// 1. ArrayBuffer + shared TypedArray views
var ab = new ArrayBuffer(16);
assert(ab.byteLength === 16, "ab.byteLength");
assert(ab instanceof ArrayBuffer, "instanceof ArrayBuffer");
assert(!ArrayBuffer.isView(ab) && !ArrayBuffer.isView([]), "isView false");

var u8 = new Uint8Array(ab);
var i32 = new Int32Array(ab, 4, 2);
var f64 = new Float64Array(ab, 8, 1);
assert(ArrayBuffer.isView(u8) && ArrayBuffer.isView(i32), "isView true for TypedArrays");
assert(u8.buffer === ab && i32.buffer === ab, "shared .buffer");
assert(i32.byteOffset === 4 && i32.byteLength === 8 && i32.length === 2, "i32 view offsets");
assert(Int32Array.BYTES_PER_ELEMENT === 4 && i32.BYTES_PER_ELEMENT === 4, "BYTES_PER_ELEMENT");

i32[0] = 0x11223344;
// Little-endian on ARM64 & x86-64
assert(u8[4] === 0x44 && u8[5] === 0x33 && u8[6] === 0x22 && u8[7] === 0x11, "shared memory write visible across views");

f64[0] = 3.141592653589793;
var abCopy = ab.slice(8, 16);
assert(abCopy.byteLength === 8, "ab.slice byteLength");
assert(new Float64Array(abCopy)[0] === 3.141592653589793, "ab.slice preserves bytes");
f64[0] = 0;
assert(new Float64Array(abCopy)[0] === 3.141592653589793, "ab.slice is independent copy");

// 2. Zero-copy subarray vs independent slice + overlapping set
var a = new Uint8Array([10, 20, 30, 40, 50, 60]);
var sub = a.subarray(1, 5);
assert(sub.length === 4 && sub.byteOffset === 1 && sub.buffer === a.buffer, "subarray shares buffer");
sub[0] = 99;
assert(a[1] === 99, "subarray mutation affects parent");
var sl = a.slice(1, 4);
sl[0] = 77;
assert(a[1] === 99 && sl[0] === 77, "slice is independent copy");

// Overlapping set
var ov = new Uint8Array([1, 2, 3, 4, 5, 6]);
ov.set(ov.subarray(0, 4), 2);
assert(ov.join(",") === "1,2,1,2,3,4", "overlapping set: " + ov.join(","));

// 3. Uint8ClampedArray (ES6 ToUint8Clamp round-half-to-even)
var uc = new Uint8ClampedArray([-10, 0, 0.5, 1.5, 2.5, 3.5, 255, 300, NaN]);
assert(uc.join(",") === "0,0,0,2,2,4,255,255,0", "Uint8ClampedArray: " + uc.join(","));

// 4. DataView (big-endian & little-endian, sub-window, bounds)
var dvBuf = new ArrayBuffer(16);
var dv = new DataView(dvBuf);
assert(ArrayBuffer.isView(dv) && dv.buffer === dvBuf && dv.byteOffset === 0 && dv.byteLength === 16, "DataView props");
dv.setInt8(0, -42);
dv.setUint8(1, 200);
dv.setInt16(2, -1234, false); // BE
dv.setUint16(4, 0xABCD, true); // LE
dv.setInt32(6, -0x12345678, false); // BE
dv.setFloat32(10, 1.5, true); // LE
assert(dv.getInt8(0) === -42, "dv getInt8");
assert(dv.getUint8(1) === 200, "dv getUint8");
assert(dv.getInt16(2, false) === -1234, "dv getInt16 BE");
assert(dv.getUint16(4, true) === 0xABCD && dv.getUint16(4, false) === 0xCDAB, "dv getUint16 LE/BE");
assert(dv.getInt32(6, false) === -0x12345678, "dv getInt32 BE");
assert(dv.getFloat32(10, true) === 1.5, "dv getFloat32 LE");

var dvF64 = new DataView(new ArrayBuffer(16), 4, 8);
dvF64.setFloat64(0, -123456.789, false);
assert(dvF64.getFloat64(0, false) === -123456.789, "dv getFloat64 BE with byteOffset");
assertThrows(function() { dvF64.getUint8(8); }, "DataView OOB throws RangeError");
assertThrows(function() { dvF64.getInt32(6); }, "DataView partial OOB throws RangeError");

// 5. GC safety: drop ArrayBuffer ref, keep only subarray view, trigger GC
function makeLiveSubarray() {
  var buf = new ArrayBuffer(64);
  var full = new Int32Array(buf);
  for (var i = 0; i < 16; i++) full[i] = i * 100 + 7;
  return full.subarray(4, 12);
}
var kept = makeLiveSubarray();
for (var j = 0; j < 20000; j++) {
  var tmp = new Uint8Array(64);
  tmp[0] = j & 255;
}
for (var i = 0; i < 8; i++) {
  assert(kept[i] === (i + 4) * 100 + 7, "GC preserved shared subarray[" + i + "]");
}

console.log("PASS buffers");
