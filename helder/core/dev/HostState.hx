package helder.core.dev;

// The state block a dev host (helder.tools.dev.DevHost) keeps across builds, as
// Hosted reads it: slots of 8 bytes, the program's argv and its count among
// them, then the next build's library, a C string at NEXT (empty: none, the
// host ends)
class HostState {
	public static inline var ARGV = 48;
	public static inline var ARGC = 49;
	public static inline var LIBRARY = 50;
	public static inline var NEXT = 512;
	public static inline var NEXT_BYTES = 1024;
	public static inline var BYTES = NEXT + NEXT_BYTES;
}
