package helder.js;

// A JS value as one word where hxmc has hxmc.Value (-D helder_word_fields, a build against hxmc's
// claude/hxmc-value): a reference, an Int or a Float without a box, so an object's slots hold numbers
// without allocating. Elsewhere Dynamic, as before. Converts to and from Dynamic implicitly (a number
// boxed on the way out, a box decoded on the way in), so code written for Dynamic slots reads the same.
// The word's layout is hxmc's (hxmc/std/hxmc/Value.hx): null 0, a reference below 2^49, a Float its
// bits plus 2^49, an Int under the prefix 0xFFFF; undefined and the booleans are references (their
// objects). Code generated at run time reads it through MirJit's word helpers, the one place there that
// knows the layout.
#if helder_word_fields
abstract Word(hxmc.Value) {
	inline function new(v:hxmc.Value) this = v;

	@:from public static inline function ofDynamic(v:Dynamic):Word
		return new Word(hxmc.Value.ofRef(v));

	@:to public inline function toDynamic():Dynamic
		return this.toDynamic();

	public inline function value():hxmc.Value
		return this;

	public static inline function ofValue(v:hxmc.Value):Word
		return new Word(v);

	@:hxmc.unsafe public static inline function ofBits(b:hxmc.I64):Word
		return new Word(hxmc.Value.ofBits(b));
}

// an object's slots past its INLINE ones: words, as many as the shape has, room for more
typedef WordSlots = haxe.ds.Vector<Word>;
#else
typedef Word = Dynamic;
typedef WordSlots = Array<Dynamic>;
#end
