// keep's key is not empty (in Haxe: RejectKeepEmptyKey.hx).
// expect: keep: the key is empty
import {keep} from "helder/app";

export const n = keep("", () => 0);
