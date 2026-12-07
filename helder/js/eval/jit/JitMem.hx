package helder.js.eval.jit;

#if (target.name == "hxmc" && (!hxmc.target || hxmc.target == "macos-arm64"))
import hxmc.I64;
import hxmc.unsafe.LibC;
import hxmc.unsafe.Mem;
import hxmc.unsafe.Posix;
import hxmc.unsafe.Ptr;
import hxmc.unsafe.UInt32;

@:hxmc.c @:hxmc.fast extern class MacJitNative {
	static function pthread_jit_write_protect_np(enabled:Int):Void;
	static function sys_icache_invalidate(start:Ptr, len:I64):Void;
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
	// so JIT code can safely invoke GC-allocating @:hxmc.callback helpers via BLR.
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, void** helpers)
	@:hxmc.indirect static function call5(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr, helpers:Ptr):I64;
	// Signature: int64_t fn(double* locals, double* stack, uint8_t* tags, double* consts, void** helpers, int64_t initSp)
	@:hxmc.indirect static function call6(fn:Ptr, locals:Ptr, stack:Ptr, tags:Ptr, consts:Ptr, helpers:Ptr, initSp:I64):I64;
}

// Safe W^X executable code allocator for macOS ARM64 (Apple Silicon).
// Uses MAP_JIT with per-thread APRR write-protect toggling (pthread_jit_write_protect_np)
// inside try/finally so the thread is NEVER left writable, followed by sys_icache_invalidate.
// Enforces a hard 16 MiB total code cap and degrades cleanly to null on any failure.
@:hxmc.unsafe(gc)
class JitMem {
	static inline var PROT_READ = 1;
	static inline var PROT_WRITE = 2;
	static inline var PROT_EXEC = 4;
	static inline var MAP_PRIVATE = 0x0002;
	static inline var MAP_ANON = 0x1000;
	static inline var MAP_JIT = 0x0800;

	static inline var CHUNK_BYTES = 4 * 1024 * 1024; // 4 MiB per chunk
	static inline var MAX_CHUNKS = 4; // 16 MiB hard cap

	static var chunks:Array<Ptr> = [];
	static var curBase:Ptr = Ptr.nil();
	static var curOff = 0;
	static var disabled = false;

	public static var bytesUsed(default, null) = 0;
	public static var allocCount(default, null) = 0;

	public static function isAvailable():Bool {
		if (hxmc.Platform.target() != 3 || disabled) return false;
		if (curBase.isNull()) return allocChunk();
		return true;
	}

	static function allocChunk():Bool {
		if (hxmc.Platform.target() != 3) return false;
		if (disabled || chunks.length >= MAX_CHUNKS) return false;
		var prot = PROT_READ | PROT_WRITE | PROT_EXEC;
		var flags = MAP_PRIVATE | MAP_ANON | MAP_JIT;
		var p = Posix.mmap(Ptr.nil(), (CHUNK_BYTES : I64), prot, flags, -1, (0 : I64));
		// MAP_FAILED is (void*)-1
		if (p.isNull() || p.toI64() == (-1 : I64)) {
			disabled = true;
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
