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
	static inline var MAX_CHUNKS = 32; // 128 MiB hard cap (each taken as the last is full; code is never freed, a tab open for long goes on compiling)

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

	// Emits ARM64 32-bit instruction words into W^X executable memory and flushes icache.
	// Returns null on cap exhaustion, empty input, or OS refusal (caller stays in interpreter).
	public static function emitWords(words:Array<Int>):Ptr {
		// (folded: macOS's calls below neither compiled nor linked elsewhere, as a host build that names no target
		// types this for Linux too, whose glibc mode has no pthread_jit_write_protect_np)
		if (hxmc.Platform.target() != 3) return Ptr.nil();
		if (disabled || words == null || words.length == 0) return Ptr.nil();
		var byteLen = words.length * 4;
		// 16-byte align each function entry for optimal ARM64 fetch
		var alignedOff = (curOff + 15) & ~15;
		if (curBase.isNull() || alignedOff + byteLen > CHUNK_BYTES) {
			if (byteLen > CHUNK_BYTES || !allocChunk()) return Ptr.nil();
			alignedOff = 0;
		}
		var dst = curBase.add(alignedOff);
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

		curOff = alignedOff + byteLen;
		bytesUsed += byteLen;
		allocCount++;
		return dst;
	}

	// Emits x86_64 machine code bytes into strict W^X executable memory (RW -> copy -> RX + icache flush).
	public static function emitBytes(bytes:Array<Int>):Ptr {
		if (disabled || bytes == null || bytes.length == 0) return Ptr.nil();
		var byteLen = bytes.length;
		// 16-byte align each function entry for optimal x86_64 instruction fetch
		var alignedOff = (curOff + 15) & ~15;
		if (curBase.isNull() || alignedOff + byteLen > CHUNK_BYTES) {
			if (byteLen > CHUNK_BYTES || !allocChunk()) return Ptr.nil();
			alignedOff = 0;
		}
		var dst = curBase.add(alignedOff);
		var pageStart = alignedOff & ~4095;
		var pageEnd = (alignedOff + byteLen + 4095) & ~4095;
		var pageLen = pageEnd - pageStart;
		var pageBase = curBase.add(pageStart);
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

		curOff = alignedOff + byteLen;
		bytesUsed += byteLen;
		allocCount++;
		return dst;
	}

	// Emits raw machine code bytes from haxe.io.Bytes (hxmc MIR backend) into W^X executable memory
	// on both ARM64 (macOS MAP_JIT) and x86-64 (Linux/Windows/macOS).
	public static function emitRawBytes(bytes:haxe.io.Bytes, byteLen:Int):Ptr {
		if (disabled || bytes == null || byteLen <= 0 || byteLen > bytes.length) return Ptr.nil();
		var alignedOff = (curOff + 15) & ~15;
		if (curBase.isNull() || alignedOff + byteLen > CHUNK_BYTES) {
			if (byteLen > CHUNK_BYTES || !allocChunk()) return Ptr.nil();
			alignedOff = 0;
		}
		var dst = curBase.add(alignedOff);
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
			var pageStart = alignedOff & ~4095;
			var pageEnd = (alignedOff + byteLen + 4095) & ~4095;
			var pageLen = pageEnd - pageStart;
			var pageBase = curBase.add(pageStart);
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
			var pageStart = alignedOff & ~4095;
			var pageEnd = (alignedOff + byteLen + 4095) & ~4095;
			var pageLen = pageEnd - pageStart;
			var pageBase = curBase.add(pageStart);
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
		curOff = alignedOff + byteLen;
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
