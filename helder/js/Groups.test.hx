package helder.js;

import helder.tools.test.Test;

// Groups: the runtime's parts a TypeScript program installs by use, each
// named once, each installer its own, each name one group's
function tests() {
	describe("Groups", () -> {
		test("each group named once, its installer its own", () -> {
			var names = [for (g in Groups.list) g.name], installers = [for (g in Groups.list) g.installer];
			for (n in names) equals(names.indexOf(n), names.lastIndexOf(n));
			for (i in installers) equals(installers.indexOf(i), installers.lastIndexOf(i));
		});
		test("a name needs one group", () -> {
			var owner = new Map<String, String>();
			for (g in Groups.list) for (n in g.names) {
				// (DOMParser: dom's interface, dom.open's opener)
				if (n != "DOMParser") equals(owner.get(n), null);
				owner.set(n, g.name);
			}
		});
		test("named: a group by its name, null for none", () -> {
			equals(Groups.named("storage")?.installer, "Storage");
			equals(Groups.named("navigator")?.installer, "Navigator");
			equals(Groups.named("fetch")?.installer, "Fetch");
			equals(Groups.named("nothing"), null);
		});
	});
}
