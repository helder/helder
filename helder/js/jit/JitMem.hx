package helder.js.jit;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64" || hxmc.target == "windows-x86_64" || hxmc.target == "linux-x86_64" || hxmc.target == "macos-x86_64"))
import hxmc.I64;
import hxmc.unsafe.BytesPtr;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Posix;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.UInt32;
import hxmc.unsafe.UInt8;

@:hxmc.c @:hxmc.fast extern class MacJitNative {
	static function pthread_jit_write_protect_np(enabled:Int):Void;
	static function sys_icache_invalidate(start:Ptr, len:I64):Void;
}

@:hxmc.c @:hxmc.fast @:hxmc.lib("kernel32") extern class WinJitNative {
	static function VirtualAlloc(addr:Ptr, size:I64, allocType:Int, protect:Int):Ptr;
	static function VirtualProtect(addr:Ptr, size:I64, newProtect:Int, oldProtect:Ptr):Int;
	static function FlushInstructionCache(process:Ptr, baseAddr:Ptr, size:I64):Int;
	static function GetCurrentProcess():Ptr;
}

@:hxmc.c @:hxmc.fast extern class PosixJitNative {
	static function mprotect(addr:Ptr, len:I64, prot:Int):Int;
}

@:hxmc.c @:hxmc.fast extern class JitCall {
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts)
	@:hxmc.indirect static function call4(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr):I64;
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, int64_t depth)
	@:hxmc.indirect static function call5Fast(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr, depth:I64):I64;
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, int64_t depth, int64_t initSp)
	@:hxmc.indirect static function call6Fast(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr, depth:I64, initSp:I64):I64;
}

@:hxmc.c extern class JitCallSafe {
	// Non-@:hxmc.fast: hxmc exits and re-enters the GC safe region around the JIT call,
	// so JIT code can safely invoke GC-allocating @:hxmc.callback helpers.
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, void** helpers)
	@:hxmc.indirect static function call5(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr, helpers:Ptr):I64;
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, void** helpers, int64_t initSp)
	@:hxmc.indirect static function call6(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr, helpers:Ptr, initSp:I64):I64;
}

// Safe W^X executable code allocator for macOS ARM64 (Apple Silicon) and x86_64 (Windows / Linux / macOS).
// - macOS ARM64: MAP_JIT with per-thread APRR write-protect toggling (pthread_jit_write_protect_np) + sys_icache_invalidate.
// - Windows x86_64: VirtualAlloc (PAGE_READWRITE) + page-scoped VirtualProtect W^X (RW -> RX) + FlushInstructionCache.
// - POSIX x86_64: mmap (PROT_READ|PROT_WRITE) + page-scoped mprotect W^X (RW -> RX).
// Enforces a hard 16 MiB total code cap and degrades cleanly to null on any failure.
@:hxmc.unsafe(gc)
class JitMem {
	static inline var PROT_READ = 1;
	static inline var PROT_WRITE = 2;
	static inline var PROT_EXEC = 4;
	static inline var MAP_PRIVATE = 0x0002;
	static inline var MAP_ANON_APPLE = 0x1000;
	static inline var MAP_ANON_LINUX = 0x0020;
	static inline var MAP_JIT = 0x0800;

	static inline var MEM_COMMIT_RESERVE = 0x3000;
	static inline var PAGE_READWRITE = 0x04;
	static inline var PAGE_EXECUTE_READ = 0x20;

	static inline var CHUNK_BYTES = 4 * 1024 * 1024; // 4 MiB per chunk
	static inline var MAX_CHUNKS = 32; // 128 MiB hard cap (each taken as the last is full; release gives code back)

	static var chunks:Array<Ptr> = [];
	static var curBase:Ptr = Ptr.nil();
	static var curOff = 0;
	static var oldProtBuf:Ptr = Ptr.nil();
	static var disabled = false;

	public static var bytesUsed(default, null) = 0;
	public static var allocCount(default, null) = 0;

	// (constants where the target is named: the other architecture's emitters are not linked)
	public static inline function isArm64():Bool {
		return #if (hxmc.target == "macos-arm64") true #elseif hxmc.target false #else hxmc.Platform.target() == 3 #end;
	}

	public static inline function isX64():Bool {
		#if (hxmc.target == "macos-arm64")
		return false;
		#elseif hxmc.target
		return true;
		#else
		var t = hxmc.Platform.target();
		return t == 4 || t == 0 || t == 2 || t == 7;
		#end
	}

	public static function isAvailable():Bool {
		if (disabled) return false;
		if (!isArm64() && !isX64()) return false;
		if (curBase.isNull()) return allocChunk();
		return true;
	}

	static function allocChunk():Bool {
		if (disabled || chunks.length >= MAX_CHUNKS) return false;
		var p:Ptr = Ptr.nil();
		if (hxmc.Platform.target() == 3) {
			var prot = PROT_READ | PROT_WRITE | PROT_EXEC;
			var flags = MAP_PRIVATE | MAP_ANON_APPLE | MAP_JIT;
			p = Posix.mmap(Ptr.nil(), (CHUNK_BYTES : I64), prot, flags, -1, (0 : I64));
			if (p.isNull() || p.toI64() == (-1 : I64)) {
				disabled = true;
				return false;
			}
		} else if (hxmc.Platform.target() == 4) {
			if (oldProtBuf.isNull()) {
				oldProtBuf = LibC.malloc((8 : I64));
				if (oldProtBuf.isNull()) {
					disabled = true;
					return false;
				}
			}
			p = WinJitNative.VirtualAlloc(Ptr.nil(), (CHUNK_BYTES : I64), MEM_COMMIT_RESERVE, PAGE_READWRITE);
			if (p.isNull()) {
				disabled = true;
				return false;
			}
		} else if (hxmc.Platform.target() == 0 || hxmc.Platform.target() == 2 || hxmc.Platform.target() == 7) {
			var mapAnon = hxmc.Platform.os() == 1 ? MAP_ANON_APPLE : MAP_ANON_LINUX;
			p = Posix.mmap(Ptr.nil(), (CHUNK_BYTES : I64), PROT_READ | PROT_WRITE, MAP_PRIVATE | mapAnon, -1, (0 : I64));
			if (p.isNull() || p.toI64() == (-1 : I64)) {
				disabled = true;
				return false;
			}
		} else {
			return false;
		}
		chunks.push(p);
		curBase = p;
		curOff = 0;
		return true;
	}

	// Free ranges by address (16-byte aligned starts and lengths): released code, reused first fit
	static var freeAt:Array<I64> = [];
	static var freeLen:Array<Int> = [];
	public static var bytesFree(default, null) = 0;

	static function place(byteLen:Int):Ptr {
		var len = (byteLen + 15) & ~15;
		for (i in 0...freeAt.length) {
			if (freeLen[i] < len) continue;
			var at = freeAt[i];
			if (freeLen[i] == len) {
				freeAt.splice(i, 1);
				freeLen.splice(i, 1);
			} else {
				freeAt[i] = at + (len : I64);
				freeLen[i] -= len;
			}
			bytesFree -= len;
			return Ptr.ofI64(at);
		}
		var off = (curOff + 15) & ~15;
		if (curBase.isNull() || off + byteLen > CHUNK_BYTES) {
			if (byteLen > CHUNK_BYTES || !allocChunk()) return Ptr.nil();
			off = 0;
		}
		curOff = off + len;
		return curBase.add(off);
	}

	static inline function pageOf(p:Ptr):Ptr
		return Ptr.ofI64(p.toI64() & ~((4095 : I64)));

	static inline function pageSpan(p:Ptr, len:Int):I64
		return ((p.toI64() + (len : I64) + (4095 : I64)) & ~((4095 : I64))) - pageOf(p).toI64();

	/**
		Gives back code of `byteLen` bytes at `p`, as emitted, for reuse: the caller knows nothing runs it
		or returns into it any more. It is overwritten with traps, so a stale jump into it stops at once.
	**/
	public static function release(p:Ptr, byteLen:Int) {
		if (p.isNull() || byteLen <= 0) return;
		var len = (byteLen + 15) & ~15;
		trap(p, len);
		bytesUsed -= byteLen;
		bytesFree += len;
		var at = p.toI64();
		var i = 0;
		while (i < freeAt.length && Mem.ult(freeAt[i], at)) i++;
		if (i > 0 && freeAt[i - 1] + (freeLen[i - 1] : I64) == at) {
			i--;
			freeLen[i] += len;
		} else {
			freeAt.insert(i, at);
			freeLen.insert(i, len);
		}
		if (i + 1 < freeAt.length && freeAt[i] + (freeLen[i] : I64) == freeAt[i + 1]) {
			freeLen[i] += freeLen[i + 1];
			freeAt.splice(i + 1, 1);
			freeLen.splice(i + 1, 1);
		}
	}

	static function trap(p:Ptr, len:Int) {
		var target = hxmc.Platform.target();
		if (target == 3) {
			MacJitNative.pthread_jit_write_protect_np(0);
			var u32:Ptr<UInt32> = p.raw();
			for (i in 0...(len >> 2)) u32[i] = 0xD4200000; // brk #0
			MacJitNative.pthread_jit_write_protect_np(1);
			MacJitNative.sys_icache_invalidate(p, (len : I64));
		} else if (target == 4) {
			var pageBase = pageOf(p), pageLen = pageSpan(p, len);
			if (WinJitNative.VirtualProtect(pageBase, pageLen, PAGE_READWRITE, oldProtBuf) == 0) return;
			LibC.memset(p, 0xCC, (len : I64)); // int3
			WinJitNative.VirtualProtect(pageBase, pageLen, PAGE_EXECUTE_READ, oldProtBuf);
			WinJitNative.FlushInstructionCache(WinJitNative.GetCurrentProcess(), p, (len : I64));
		} else if (target == 0 || target == 2 || target == 7) {
			var pageBase = pageOf(p), pageLen = pageSpan(p, len);
			if (PosixJitNative.mprotect(pageBase, pageLen, PROT_READ | PROT_WRITE) != 0) return;
			LibC.memset(p, 0xCC, (len : I64)); // int3
			PosixJitNative.mprotect(pageBase, pageLen, PROT_READ | PROT_EXEC);
		}
	}

	// Emits ARM64 32-bit instruction words into W^X executable memory and flushes icache.
	// Returns null on cap exhaustion, empty input, or OS refusal (caller stays in interpreter).
	public static function emitWords(words:Array<Int>):Ptr {
		// (folded: macOS's calls below neither compiled nor linked elsewhere, as a host build that names no target
		// types this for Linux too, whose glibc mode has no pthread_jit_write_protect_np)
		if (hxmc.Platform.target() != 3) return Ptr.nil();
		if (disabled || words == null || words.length == 0) return Ptr.nil();
		var byteLen = words.length * 4;
		var dst = place(byteLen);
		if (dst.isNull()) return Ptr.nil();
		var u32:Ptr<UInt32> = dst.raw();

		MacJitNative.pthread_jit_write_protect_np(0);
		try {
			for (i in 0...words.length) {
				u32[i] = words[i];
			}
		} catch (e:Dynamic) {
			MacJitNative.pthread_jit_write_protect_np(1);
			return Ptr.nil();
		}
		MacJitNative.pthread_jit_write_protect_np(1);
		MacJitNative.sys_icache_invalidate(dst, (byteLen : I64));

		bytesUsed += byteLen;
		allocCount++;
		return dst;
	}

	// Emits x86_64 machine code bytes into strict W^X executable memory (RW -> copy -> RX + icache flush).
	public static function emitBytes(bytes:Array<Int>):Ptr {
		if (disabled || bytes == null || bytes.length == 0) return Ptr.nil();
		var byteLen = bytes.length;
		var dst = place(byteLen);
		if (dst.isNull()) return Ptr.nil();
		var pageBase = pageOf(dst), pageLen = pageSpan(dst, byteLen);
		var u8:Ptr<UInt8> = dst.raw();

		if (hxmc.Platform.target() == 4) {
			if (WinJitNative.VirtualProtect(pageBase, (pageLen : I64), PAGE_READWRITE, oldProtBuf) == 0) {
				return Ptr.nil();
			}
			try {
				for (i in 0...byteLen) {
					u8[i] = bytes[i];
				}
			} catch (e:Dynamic) {
				WinJitNative.VirtualProtect(pageBase, (pageLen : I64), PAGE_EXECUTE_READ, oldProtBuf);
				return Ptr.nil();
			}
			if (WinJitNative.VirtualProtect(pageBase, (pageLen : I64), PAGE_EXECUTE_READ, oldProtBuf) == 0) {
				return Ptr.nil();
			}
			WinJitNative.FlushInstructionCache(WinJitNative.GetCurrentProcess(), dst, (byteLen : I64));
		} else if (hxmc.Platform.target() == 0 || hxmc.Platform.target() == 2 || hxmc.Platform.target() == 7) {
			if (PosixJitNative.mprotect(pageBase, (pageLen : I64), PROT_READ | PROT_WRITE) != 0) {
				return Ptr.nil();
			}
			try {
				for (i in 0...byteLen) {
					u8[i] = bytes[i];
				}
			} catch (e:Dynamic) {
				PosixJitNative.mprotect(pageBase, (pageLen : I64), PROT_READ | PROT_EXEC);
				return Ptr.nil();
			}
			if (PosixJitNative.mprotect(pageBase, (pageLen : I64), PROT_READ | PROT_EXEC) != 0) {
				return Ptr.nil();
			}
		} else {
			return Ptr.nil();
		}

		bytesUsed += byteLen;
		allocCount++;
		return dst;
	}

	// Emits raw machine code bytes from haxe.io.Bytes (hxmc MIR backend) into W^X executable memory
	// on both ARM64 (macOS MAP_JIT) and x86-64 (Linux/Windows/macOS).
	// HELDER_CODE_HASH=1: each piece of code installed, as "code <n> <bytes> <hash>" on stderr, so a
	// refactor of the backends can be checked byte-identical (same binary layout aside: run without ASLR).
	static final codeHash = Sys.getEnv("HELDER_CODE_HASH") != null;
	// HELDER_CODE_DUMP=<dir> with it: each piece's bytes too (as hashed: canonical), as <dir>/<n>.bin
	static final codeDump = Sys.getEnv("HELDER_CODE_DUMP");
	static var codeSeq = 0;

	// The addresses of Haxe functions that code embeds (its stubs': the helpers are called through their
	// table), which move with the binary's layout: the hash takes each as its index here.
	static var codeAddrs:Array<I64> = [];

	public static function codeAddr(p:I64):I64 {
		if (!codeHash) return p;
		// (a loop: Array<I64>.indexOf compares through Dyn, which takes the raw value for a reference)
		for (q in codeAddrs) if (q == p) return p;
		codeAddrs.push(p);
		return p;
	}

	// the bytes with each address of codeAddrs replaced by its index: on x86-64 a 64-bit immediate, or a
	// 32-bit one (an address below 4 GB); on ARM64 the 16-bit chunks of a movz, movk... chain
	static function canonical(bytes:haxe.io.Bytes, byteLen:Int):haxe.io.Bytes {
		var c = bytes.sub(0, byteLen);
		for (k in 0...codeAddrs.length) {
			var p = codeAddrs[k], lo = p.toInt(), hi = (p >>> 32).toInt();
			if (isArm64()) {
				var i = 0;
				while (i + 8 <= byteLen) {
					var w = c.getInt32(i);
					// movz x/w, #(p & 0xFFFF) (hw 0), then movk of the next chunks to the same register
					if ((w & 0x7FE00000) == 0x52800000 && ((w >>> 5) & 0xFFFF) == (lo & 0xFFFF)) {
						var rd = w & 31, j = i + 4, hw = 1;
						while (j + 4 <= byteLen && hw < 4) {
							var m = c.getInt32(j);
							var chunk = hw == 1 ? lo >>> 16 : hw == 2 ? hi & 0xFFFF : hi >>> 16;
							if ((m & 0x7FE00000) != (0x72800000 | (hw << 21)) || (m & 31) != rd || ((m >>> 5) & 0xFFFF) != chunk) break;
							c.setInt32(j, (m & ~(0xFFFF << 5)) | ((0xAD00 | k) << 5));
							j += 4;
							hw++;
						}
						if (hw > 1) c.setInt32(i, (w & ~(0xFFFF << 5)) | ((0xAD00 | k) << 5));
						i = j;
					} else i += 4;
				}
			} else {
				var i = 0;
				while (i + 4 <= byteLen) {
					if (c.getInt32(i) == lo && (hi == 0 || i + 8 <= byteLen && c.getInt32(i + 4) == hi)) {
						c.setInt32(i, 0x0AD00000 | k);
						if (hi != 0) c.setInt32(i + 4, 0);
						i += hi == 0 ? 4 : 8;
					} else i++;
				}
			}
		}
		return c;
	}

	static function printCodeHash(bytes:haxe.io.Bytes, byteLen:Int) {
		bytes = canonical(bytes, byteLen);
		// (FNV-1a 32 twice: forwards from the standard basis, and backwards from another)
		var h1 = 0x811c9dc5, h2 = 0x050c5d1f;
		for (i in 0...byteLen) {
			h1 = (h1 ^ bytes.get(i)) * 16777619;
			h2 = (h2 ^ bytes.get(byteLen - 1 - i)) * 16777619;
		}
		if (codeDump != null) sys.io.File.saveBytes(codeDump + "/" + codeSeq + ".bin", bytes);
		Sys.stderr().writeString("code " + (codeSeq++) + " " + byteLen + " " + StringTools.hex(h1, 8) + StringTools.hex(h2, 8) + "\n");
	}

	public static function emitRawBytes(bytes:haxe.io.Bytes, byteLen:Int):Ptr {
		if (disabled || bytes == null || byteLen <= 0 || byteLen > bytes.length) return Ptr.nil();
		if (codeHash) printCodeHash(bytes, byteLen);
		var dst = place(byteLen);
		if (dst.isNull()) return Ptr.nil();
		var target = hxmc.Platform.target();
		if (target == 3) {
			MacJitNative.pthread_jit_write_protect_np(0);
			try {
				LibC.memcpy(dst, BytesPtr.of(bytes, 0, byteLen), (byteLen : I64));
			} catch (e:Dynamic) {
				MacJitNative.pthread_jit_write_protect_np(1);
				return Ptr.nil();
			}
			MacJitNative.pthread_jit_write_protect_np(1);
			MacJitNative.sys_icache_invalidate(dst, (byteLen : I64));
		} else if (target == 4) {
			var pageBase = pageOf(dst), pageLen = pageSpan(dst, byteLen);
			if (WinJitNative.VirtualProtect(pageBase, (pageLen : I64), PAGE_READWRITE, oldProtBuf) == 0) return Ptr.nil();
			try {
				LibC.memcpy(dst, BytesPtr.of(bytes, 0, byteLen), (byteLen : I64));
			} catch (e:Dynamic) {
				WinJitNative.VirtualProtect(pageBase, (pageLen : I64), PAGE_EXECUTE_READ, oldProtBuf);
				return Ptr.nil();
			}
			if (WinJitNative.VirtualProtect(pageBase, (pageLen : I64), PAGE_EXECUTE_READ, oldProtBuf) == 0) return Ptr.nil();
			WinJitNative.FlushInstructionCache(WinJitNative.GetCurrentProcess(), dst, (byteLen : I64));
		} else if (target == 0 || target == 2 || target == 7) {
			var pageBase = pageOf(dst), pageLen = pageSpan(dst, byteLen);
			if (PosixJitNative.mprotect(pageBase, (pageLen : I64), PROT_READ | PROT_WRITE) != 0) return Ptr.nil();
			try {
				LibC.memcpy(dst, BytesPtr.of(bytes, 0, byteLen), (byteLen : I64));
			} catch (e:Dynamic) {
				PosixJitNative.mprotect(pageBase, (pageLen : I64), PROT_READ | PROT_EXEC);
				return Ptr.nil();
			}
			if (PosixJitNative.mprotect(pageBase, (pageLen : I64), PROT_READ | PROT_EXEC) != 0) return Ptr.nil();
		} else {
			return Ptr.nil();
		}
		bytesUsed += byteLen;
		allocCount++;
		return dst;
	}

	// Off-heap C buffer allocation (never traced or moved by hxmc GC).
	public static inline function allocOffHeap(bytes:Int):Ptr {
		return LibC.malloc((bytes : I64));
	}

	public static inline function freeOffHeap(p:Ptr):Void {
		if (!p.isNull()) LibC.free(p);
	}
}
#else
class JitMem {
	public static var bytesUsed(default, null) = 0;
	public static var allocCount(default, null) = 0;

	public static inline function isAvailable():Bool
		return false;
}
#end
