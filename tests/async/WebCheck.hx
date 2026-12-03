import haxe.Exception;
import haxe.exceptions.CancellationException;
import helder.core.async.*;
import helder.core.async.Async.TimeoutException;

// helder.core.async in the browser's loop (wasm32-wasi, run by browser.mjs with
// helder/core/async/imports.mjs: tests/async/web.mjs, under node): main
// returns at once and the page's event loop turns the loop; timers, tasks,
// cancellation, a timeout, fetches. Prints "ok" and the number of checks,
// exits 1 on a failure.
class WebCheck {
	static var checks = 0;
	static var failures = 0;

	static function eq<T>(got:T, want:T, what:String) {
		checks++;
		if (got != want) {
			failures++;
			Sys.println('FAIL $what: got $got, want $want');
		}
	}

	static function main() {
		var t0 = haxe.Timer.stamp();
		Async.main(task -> {
			eq(haxe.Timer.stamp() - t0 < 0.5, true, "main returned before the body ran");
			var log = [];
			var a = task.async(_ -> {
				Async.delay(0.03);
				log.push("a");
				1;
			});
			var b = task.async(_ -> {
				Async.delay(0.01);
				log.push("b");
				2;
			});
			eq(a.await() + b.await(), 3, "two tasks");
			eq(log.join(","), "b,a", "in the order of their timers");
			var s = haxe.Timer.stamp();
			Async.delay(0.05);
			var dt = haxe.Timer.stamp() - s;
			eq(dt >= 0.045 && dt < 0.5, true, 'delay(0.05): $dt');
			var c = task.async(_ -> try {
				Async.delay(10);
				"no";
			} catch (e:CancellationException) "cancelled");
			Async.yield();
			c.cancel();
			eq(try c.await() catch (e:CancellationException) "await threw", "await threw", "cancellation");
			eq(try Async.timeout(0.02, _ -> {
				Async.delay(10);
				"slow";
			}) catch (e:TimeoutException) "timed out", "timed out", "timeout");
			eq(Fetch.bytes("hello.txt").toString(), "hello from the page\n", "fetch");
			var told = [];
			Fetch.bytes("hello.txt", (loaded, total) -> told.push(loaded + "/" + total));
			eq(told[told.length - 1], "20/20", "a fetch's progress, all of it last");
			eq(try {
				Fetch.bytes("missing.txt");
				"found";
			} catch (e:Exception) "failed", "failed", "a fetch that fails");
			var both = Async.all([task.async(_ -> Fetch.bytes("hello.txt").length), task.async(_ -> {
				Async.delay(0.01);
				7;
			})]);
			eq(both.join(","), "20,7", "a fetch and a timer at once");
			// (Client.request and WebSocket.open: the page's fetch and WebSocket, against the harness's echo)
			var reply = helder.web.async.http.Client.request("echo", {method: "POST", text: "hi"});
			eq(reply.status + " " + reply.text() + " " + reply.header("x-echo"), "200 POST|hi yes", "a request by the page's fetch");
			eq(helder.web.async.http.Client.request("missing.txt").status, 404, "an error status a reply");
			var ws = helder.web.async.http.WebSocket.open("echo-ws");
			ws.send("one");
			eq(ws.receive(), "echo one", "the page's WebSocket");
			ws.close();
			eq(try {
				helder.web.async.http.WebSocket.open("nowhere");
				"opened";
			} catch (e:Exception) "failed", "failed", "a WebSocket refused");
			var df = helder.web.fetch.Fetch.fetch("data:text/plain,hello-wasm").await();
			eq(df.status + " " + df.text().await(), "200 hello-wasm", "Fetch API data: URL on wasm");
			Sys.println(failures == 0 ? 'ok ($checks checks)' : '$failures of $checks checks failed');
			Sys.exit(failures == 0 ? 0 : 1);
		});
	}
}
