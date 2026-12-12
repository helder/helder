package helder.js.eval;

import haxe.ds.Vector;
import helder.js.eval.Op as JsOp;
import helder.js.eval.jit.Liveness;

// A large function's locals in fewer slots: two that are never live at once
// share one, as a register allocator's do (a bundle's 140 `var`s of a switch's
// cases, each live in its own case). Its frame is then small enough for the
// interpreter to touch less and for MirJit to compile it at all.
//
// Only where every op is one the liveness knows (no try, no with, no eval),
// and only `var`s and what the compiler adds that nothing names: arguments,
// captured variables (a closure takes their cells by index) and the special
// variables keep their slots; a lexical one keeps a slot of its own, as its
// name (c.names, an access before its initialization) is read by slot.
class Coalesce {
	// locals at least, past the arguments, for a function to be tried
	public static inline var MIN = 64;

	// The new index of each local (-1 none: unchanged), its count the last.
	// keep: a local that keeps its index; alone: one that shares with none.
	public static function plan(code:Vector<Int>, argCount:Int, lc:Int, keep:Vector<Bool>, alone:Vector<Bool>):Null<Array<Int>> {
		var len = code.length;
		// (every op one whose local operands are known: as Liveness)
		var p = 0;
		while (p < len) {
			var op = code[p];
			if (op < 0 || op >= JsOp.SIZE.length || !known(op)) return null;
			p += 1 + JsOp.SIZE[op];
		}
		if (p != len) return null;
		var reach = new Vector<Int>(len);
		for (i in 0...len) reach[i] = -1;
		var work = [0];
		while (work.length > 0) {
			var q = work.pop();
			if (q >= len || reach[q] >= 0) continue;
			reach[q] = 0;
			var op = code[q], next = q + 1 + JsOp.SIZE[op];
			switch op {
				case JsOp.goto_: work.push(code[q + 1]);
				case JsOp.if_false | JsOp.if_true: work.push(code[q + 1]); work.push(next);
				case JsOp.cmp_jump: work.push(code[q + 3]); work.push(next);
				case JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: work.push(code[q + 5]); work.push(next);
				case JsOp.return_ | JsOp.return_undef | JsOp.throw_:
				case _: work.push(next);
			}
		}
		var live = Liveness.of(code, len, lc, reach);
		if (live == null) return null;
		var w = live.words;
		// (x and y interfere: both live at an op, or y live after an op that writes x)
		var conflict = new Vector<Int>(lc * w);
		for (i in 0...conflict.length) conflict[i] = 0;
		var set = new Vector<Int>(w);
		function add(set:Vector<Int>) {
			for (x in 0...lc) if (set[x >> 5] & (1 << (x & 31)) != 0) for (i in 0...w) conflict[x * w + i] |= set[i];
		}
		p = 0;
		while (p < len) {
			var op = code[p], next = p + 1 + JsOp.SIZE[op];
			if (reach[p] >= 0) {
				for (i in 0...w) set[i] = 0;
				for (x in 0...lc) if (live.live(p, x)) set[x >> 5] |= 1 << (x & 31);
				add(set);
				var d = defined(code, p);
				if (d >= 0) {
					for (i in 0...w) set[i] = 0;
					if (next < len && reach[next] >= 0) for (x in 0...lc) if (live.live(next, x)) set[x >> 5] |= 1 << (x & 31);
					set[d >> 5] |= 1 << (d & 31);
					add(set);
				}
			}
			p = next;
		}
		// (a local an op takes for a reference (1) or a number (2) as it reads it, MirJit typing its slot so: one of each
		// kind never in one slot)
		var kind = [for (x in 0...lc) 0];
		p = 0;
		while (p < len) {
			var op = code[p];
			switch op {
				case JsOp.get_loc_field | JsOp.get_loc_length | JsOp.put_array_el_loc_num | JsOp.get_cell | JsOp.get_cell_check
					| JsOp.put_cell | JsOp.put_cell_check | JsOp.put_cell_check_init | JsOp.set_cell | JsOp.new_cell
					| JsOp.new_cell_uninit | JsOp.close_loc:
					kind[code[p + 1]] |= 1;
				case JsOp.get_loc_array_el:
					kind[code[p + 1]] |= 1;
					kind[code[p + 2]] |= 2;
				case JsOp.inc_loc | JsOp.dec_loc | JsOp.get_loc_add_num | JsOp.get_loc_sub_num | JsOp.cmp_loc_num_jump:
					kind[code[p + 1]] |= 2;
				case JsOp.add_loc_loc | JsOp.cmp_loc_loc_jump:
					kind[code[p + 1]] |= 2;
					kind[code[p + 2]] |= 2;
				// (a for-in loop's key, where its body starts)
				case JsOp.for_in_next:
					var q = p + 1 + JsOp.SIZE[op];
					if (q < len && (code[q] == JsOp.if_false || code[q] == JsOp.if_true)) {
						var t = code[q] == JsOp.if_false ? code[q + 1] : q + 1 + JsOp.SIZE[code[q]];
						if (t >= 0 && t < len && (code[t] == JsOp.put_loc || code[t] == JsOp.put_loc_check)) kind[code[t + 1]] |= 1;
					}
				case _:
			}
			p += 1 + JsOp.SIZE[op];
		}
		var at = [for (x in 0...lc) -1];
		var held = new Array<Array<Int>>();
		var taken = [for (x in 0...lc) false];
		for (x in 0...lc) if (x < argCount || keep[x]) {
			at[x] = x;
			taken[x] = true;
		}
		var count = 0;
		for (x in 0...lc) if (at[x] >= 0 && at[x] + 1 > count) count = at[x] + 1;
		for (x in argCount...lc) {
			if (at[x] >= 0) continue;
			var s = argCount;
			while (true) {
				if (s < lc && taken[s]) {
					s++;
					continue;
				}
				var ok = true;
				var on = s < held.length ? held[s] : null;
				if (on != null) {
					if (alone[x] && on.length > 0) ok = false;
					else for (y in on) if (alone[y] || kind[x] | kind[y] == 3 || conflict[x * w + (y >> 5)] & (1 << (y & 31)) != 0) {
						ok = false;
						break;
					}
				}
				if (ok) break;
				s++;
			}
			while (held.length <= s) held.push([]);
			held[s].push(x);
			at[x] = s;
			if (s + 1 > count) count = s + 1;
		}
		if (count >= lc) return null;
		at.push(count);
		return at;
	}

	// The code with its locals at their new indices.
	public static function apply(code:Vector<Int>, at:Array<Int>):Void {
		var p = 0, len = code.length;
		while (p < len) {
			var op = code[p];
			switch op {
				case JsOp.add_loc_loc | JsOp.get_loc_array_el | JsOp.cmp_loc_loc_jump:
					code[p + 1] = at[code[p + 1]];
					code[p + 2] = at[code[p + 2]];
				case _ if (oneLocal(op)):
					code[p + 1] = at[code[p + 1]];
				case _:
			}
			p += 1 + JsOp.SIZE[op];
		}
	}

	// (the local an op writes, -1 none)
	static function defined(code:Vector<Int>, p:Int):Int {
		return switch code[p] {
			case JsOp.put_loc | JsOp.put_loc_check_init | JsOp.set_loc | JsOp.set_loc_uninitialized | JsOp.new_cell_uninit
				| JsOp.put_loc_check | JsOp.inc_loc | JsOp.dec_loc | JsOp.new_cell | JsOp.close_loc: code[p + 1];
			case _: -1;
		}
	}

	static function oneLocal(op:Int):Bool {
		return switch op {
			case JsOp.get_loc | JsOp.get_loc_check | JsOp.get_cell | JsOp.get_cell_check | JsOp.put_cell | JsOp.put_cell_check
				| JsOp.put_cell_check_init | JsOp.set_cell | JsOp.new_cell | JsOp.close_loc | JsOp.put_loc_check | JsOp.inc_loc
				| JsOp.dec_loc | JsOp.get_loc_add_num | JsOp.get_loc_sub_num | JsOp.get_loc_field | JsOp.get_loc_length
				| JsOp.put_array_el_loc_num | JsOp.cmp_loc_num_jump | JsOp.put_loc | JsOp.put_loc_check_init | JsOp.set_loc
				| JsOp.set_loc_uninitialized | JsOp.new_cell_uninit: true;
			case _: false;
		}
	}

	// (the ops Liveness knows, the same list)
	static function known(op:Int):Bool {
		if (oneLocal(op)) return true;
		return switch op {
			case JsOp.add_loc_loc | JsOp.get_loc_array_el | JsOp.cmp_loc_loc_jump | JsOp.fclosure | JsOp.nop | JsOp.push_num
				| JsOp.push_const | JsOp.push_true | JsOp.push_false | JsOp.undefined | JsOp.null_ | JsOp.push_this | JsOp.get_var
				| JsOp.get_var_ref | JsOp.get_var_ref_check | JsOp.put_var_ref | JsOp.put_var_ref_check | JsOp.set_var_ref
				| JsOp.inc_var_ref | JsOp.drop | JsOp.nip | JsOp.dup | JsOp.dup1 | JsOp.dup2 | JsOp.swap | JsOp.perm3 | JsOp.rot3l
				| JsOp.rot3r | JsOp.add | JsOp.sub | JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl
				| JsOp.sar | JsOp.shr | JsOp.lt | JsOp.lte | JsOp.gt | JsOp.gte | JsOp.eq | JsOp.neq | JsOp.strict_eq
				| JsOp.strict_neq | JsOp.neg | JsOp.plus | JsOp.inc | JsOp.dec | JsOp.post_inc | JsOp.post_dec | JsOp.not
				| JsOp.lnot | JsOp.is_undefined_or_null | JsOp.is_undefined | JsOp.is_null | JsOp.get_field | JsOp.get_field2
				| JsOp.call | JsOp.call_method | JsOp.call_constructor | JsOp.array_from | JsOp.get_array_el2
				| JsOp.get_this_field | JsOp.put_field | JsOp.get_length | JsOp.get_array_el | JsOp.put_array_el | JsOp.goto_
				| JsOp.if_false | JsOp.if_true | JsOp.cmp_jump | JsOp.object | JsOp.define_field | JsOp.put_var
				| JsOp.put_var_init | JsOp.to_string | JsOp.set_name | JsOp.copy_data_properties | JsOp.for_of_start
				| JsOp.for_of_next | JsOp.iterator_close | JsOp.return_ | JsOp.return_undef | JsOp.typeof_ | JsOp.for_in_start
				| JsOp.for_in_next | JsOp.to_object | JsOp.throw_ | JsOp.insert2 | JsOp.in_: true;
			case _: false;
		}
	}
}
