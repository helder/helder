package helder.js.eval.jit;

import haxe.ds.Vector;
import helder.js.eval.Op as JsOp;

// The locals live at each pc of a function MirJit compiles (its ops only): a deopt stores only those, so a local
// whose value no later op reads is not kept alive (and carried through every phi) for the bails alone, as V8's
// bytecode liveness for its deopt frames.
class Liveness {
	public final words:Int;

	final bits:Vector<Int>;

	function new(len:Int, lc:Int) {
		words = (lc + 31) >> 5;
		bits = new Vector<Int>(len * words);
		for (i in 0...bits.length) bits[i] = 0;
	}

	public inline function live(pc:Int, s:Int):Bool
		return bits[pc * words + (s >> 5)] & (1 << (s & 31)) != 0;

	// null where the function has an op it does not know: every local is then live
	// (the pcs any path from 0 reaches, by the jumps this knows: 0 each, -1 the rest; for a compile that left some out)
	public static function reachAll(code:Vector<Int>, len:Int):Vector<Int> {
		var r = new Vector<Int>(len), wl = [0];
		for (i in 0...len) r[i] = -1;
		while (wl.length > 0) {
			var p = wl.pop();
			if (p >= len || r[p] == 0) continue;
			r[p] = 0;
			var op = code[p], next = p + 1 + JsOp.SIZE[op];
			switch op {
				case JsOp.goto_: wl.push(code[p + 1]);
				case JsOp.if_false | JsOp.if_true: wl.push(code[p + 1]); wl.push(next);
				case JsOp.cmp_jump: wl.push(code[p + 3]); wl.push(next);
				case JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: wl.push(code[p + 5]); wl.push(next);
				case JsOp.return_ | JsOp.return_undef | JsOp.throw_:
				case _: wl.push(next);
			}
		}
		return r;
	}

	public static function of(code:Vector<Int>, len:Int, lc:Int, reach:Vector<Int>, ?b:helder.js.eval.Def.Code):Null<Liveness> {
		var l = new Liveness(len, lc), w = l.words;
		var gen = new Vector<Int>(w), kill = new Vector<Int>(w), out = new Vector<Int>(w);
		function use(s:Int) if (s < lc) gen[s >> 5] |= 1 << (s & 31);
		function def(s:Int) if (s < lc && gen[s >> 5] & (1 << (s & 31)) == 0) kill[s >> 5] |= 1 << (s & 31);
		var changed = true;
		while (changed) {
			changed = false;
			var p = len;
			while (--p >= 0) {
				if (reach[p] < 0) continue;
				var op = code[p], next = p + 1 + JsOp.SIZE[op];
				for (i in 0...w) { gen[i] = 0; kill[i] = 0; out[i] = 0; }
				function succ(t:Int) if (t < len) for (i in 0...w) out[i] |= l.bits[t * w + i];
				switch op {
					case JsOp.goto_: succ(code[p + 1]);
					case JsOp.if_false | JsOp.if_true: succ(code[p + 1]); succ(next);
					case JsOp.cmp_jump: succ(code[p + 3]); succ(next);
					case JsOp.cmp_loc_num_jump | JsOp.cmp_loc_loc_jump: succ(code[p + 5]); succ(next);
					// (a throw's handler none: a function with a try is not one this knows)
					case JsOp.return_ | JsOp.return_undef | JsOp.throw_:
					case _: succ(next);
				}
				switch op {
					case JsOp.get_loc | JsOp.get_loc_check | JsOp.get_cell | JsOp.get_cell_check | JsOp.put_cell
						| JsOp.put_cell_check | JsOp.put_cell_check_init | JsOp.set_cell | JsOp.new_cell | JsOp.close_loc
						| JsOp.put_loc_check | JsOp.inc_loc | JsOp.dec_loc | JsOp.get_loc_add_num | JsOp.get_loc_sub_num
						| JsOp.get_loc_field | JsOp.get_loc_length | JsOp.put_array_el_loc_num | JsOp.cmp_loc_num_jump:
						use(code[p + 1]);
					case JsOp.add_loc_loc | JsOp.get_loc_array_el | JsOp.cmp_loc_loc_jump:
						use(code[p + 1]);
						use(code[p + 2]);
					case JsOp.put_loc | JsOp.put_loc_check_init | JsOp.set_loc | JsOp.set_loc_uninitialized | JsOp.new_cell_uninit:
						def(code[p + 1]);
					// (a closure takes its captured cells from the frame's locals: those its closure vars name, given b, else all)
					case JsOp.fclosure:
						var c:Dynamic = b != null ? b.consts[code[p + 1]] : null;
						if (Std.isOfType(c, helder.js.eval.Def.Code)) {
							for (cv in (c : helder.js.eval.Def.Code).closureVars)
								if (cv.isLocal) use(cv.isArg ? cv.varIdx : b.argCount + cv.varIdx);
						} else for (s in 0...lc) use(s);
					case JsOp.nop | JsOp.push_num | JsOp.push_const | JsOp.push_true | JsOp.push_false | JsOp.undefined
						| JsOp.null_ | JsOp.push_this | JsOp.get_var | JsOp.get_var_ref | JsOp.get_var_ref_check
						| JsOp.put_var_ref | JsOp.put_var_ref_check | JsOp.set_var_ref | JsOp.inc_var_ref | JsOp.drop | JsOp.nip
						| JsOp.dup | JsOp.dup1 | JsOp.dup2 | JsOp.swap | JsOp.perm3 | JsOp.rot3l | JsOp.rot3r | JsOp.add | JsOp.sub
						| JsOp.mul | JsOp.div | JsOp.mod | JsOp.and | JsOp.or | JsOp.xor | JsOp.shl | JsOp.sar | JsOp.shr | JsOp.lt
						| JsOp.lte | JsOp.gt | JsOp.gte | JsOp.eq | JsOp.neq | JsOp.strict_eq | JsOp.strict_neq | JsOp.neg
						| JsOp.plus | JsOp.inc | JsOp.dec | JsOp.post_inc | JsOp.post_dec | JsOp.not | JsOp.lnot
						| JsOp.is_undefined_or_null | JsOp.is_undefined | JsOp.is_null | JsOp.get_field | JsOp.get_field2
						| JsOp.call | JsOp.call_method | JsOp.call_constructor | JsOp.array_from | JsOp.get_array_el2
						| JsOp.get_this_field | JsOp.put_field | JsOp.get_length | JsOp.get_array_el | JsOp.put_array_el
						| JsOp.goto_ | JsOp.if_false | JsOp.if_true | JsOp.cmp_jump | JsOp.object | JsOp.define_field
						| JsOp.put_var | JsOp.put_var_init | JsOp.to_string | JsOp.set_name | JsOp.copy_data_properties
						| JsOp.for_of_start | JsOp.for_of_next | JsOp.iterator_close | JsOp.return_ | JsOp.return_undef
						| JsOp.typeof_ | JsOp.for_in_start | JsOp.for_in_next | JsOp.to_object | JsOp.throw_ | JsOp.insert2 | JsOp.insert3 | JsOp.in_
						| JsOp.special_object | JsOp.rest:
					case _:
						return null;
				}
				var at = p * w;
				for (i in 0...w) {
					var v = gen[i] | (out[i] & ~kill[i]);
					if (v != l.bits[at + i]) {
						l.bits[at + i] = v;
						changed = true;
					}
				}
			}
		}
		return l;
	}
}
