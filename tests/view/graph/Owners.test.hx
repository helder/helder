package view.graph;

import helder.tools.test.Test;
import helder.app.view.graph.Graph.*;

// getOwner.test.ts
function tests() {
	Stores.hooks();
	afterEach(() -> flush());

	test("should return current owner", () -> {
		root(_ -> {
			var owner = getOwner();
			assert(owner != null);
			effect(() -> {
				assert(getOwner() != null);
				assert(getOwner() != owner);
			}, () -> {});
		});
	});

	test("should return parent scope from inside untrack", () -> {
		root(_ -> {
			untrack(() -> assert(getOwner() != null));
		});
	});
}
