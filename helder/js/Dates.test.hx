package helder.js;

import helder.tools.test.Test;

function tests() {
	test("the offset of each instant is the system's", () -> {
		var hour = 3600000.0, wrong = [];
		function check(t:Float)
			if (@:privateAccess Dates.offsetAt(t) != -Date.fromTime(t).getTimezoneOffset() * 60000.0) wrong.push(t);
		// (each hour of two years, then every 31 hours of a century)
		for (i in 0...17544) check(1704067200000 + i * hour);
		for (i in 0...28000) check(-1577923200000 + i * 31 * hour);
		equals(wrong.length, 0);
	});
}
