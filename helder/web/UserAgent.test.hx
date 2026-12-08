package helder.web;

import helder.tools.test.Test;

function tests() {
	describe("UserAgent", () -> {
		test("a program's own name goes with a request, one given stays", () -> {
			var given = {method: "POST", headers: ["X-A" => "1"], followRedirects: false};
			equals(UserAgent.named(given).headerList, null);
			UserAgent.own = "own/1";
			var o = UserAgent.named(given);
			equals(o.headerList.map(h -> h.join("=")).join(" "), "X-A=1 User-Agent=own/1");
			equals(o.method, "POST");
			equals(o.followRedirects, false);
			equals(UserAgent.named(null).headerList.length, 1);
			equals(UserAgent.named({headerList: [["user-agent", "b"]]}).headerList.length, 1);
			UserAgent.own = null;
		});
	});
}
