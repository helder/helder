package helder.app.os;

import helder.web.storage.Storage;
import helder.core.Seal;
import helder.core.Seal.SealError;

import helder.tools.test.Test;
import helder.engine.ui.ScreenContext;

// (a path that is not there: a seal that did not hold would trash nothing)
private final NOWHERE = "/helder-seal-test/not-there";

function tests() {
	test("a sealed screen's trash, places and store files refused, thrown and kept; outside it nothing", () -> {
		var c = new ScreenContext("sealed", true), seal = new Seal("a test's screen");
		c.seal = seal;
		var thrown = [];
		c.run(() -> {
			var effects:Array<Void->Void> = [() -> Trash.move(NOWHERE), () -> Places.user(), () -> Places.volumes(), () -> Storage.open("sealed-test", "bin/test/seal")];
			for (f in effects)
				try f() catch (e:SealError) thrown.push(e.message.split(" refused")[0]);
			// (its own stores: in memory, not refused)
			Storage.open("sealed-test").setItem("a", "1");
		});
		equals(thrown, ['helder.app.os.Trash.move("$NOWHERE")', "helder.app.os.Places.user()", "helder.app.os.Places.volumes()", 'helder.web.storage.Storage.open("sealed-test", "bin/test/seal")']);
		equals(seal.refused.length, 4);
		equals(Seal.current, null);
		equals(sys.FileSystem.exists("bin/test/seal/sealed-test.json"), false);
	});
}
