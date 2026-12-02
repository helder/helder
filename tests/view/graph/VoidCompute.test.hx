package view.graph;

import helder.tools.test.Test;
import helder.app.view.graph.Graph.*;

function tests() {
	Stores.hooks();
	test("a compute returning nothing", () -> {
		var x = signal(1), runs = 0;
		root(_ -> {
			effect(() -> {
				x();
				runs++;
			}, () -> {});
			effect(() -> onCleanup(() -> {}), () -> {});
		});
		flush();
		x(2);
		flush();
		equals(runs, 2);
	});
}
