package helder.web.file;

import haxe.io.Bytes;
import helder.core.async.Async;
import helder.tools.test.Test;
import helder.web.file.Blob.FileError;

function tests() {
	describe("MimeType", () -> {
		test("parses and serializes valid MIME types with parameters", () -> {
			var m = MimeType.parse("  TEXT/HTML ; Charset=UTF-8 ; foo=\"bar \\\"baz\\\"\" ");
			assert(m != null);
			if (m != null) {
				equals(m.type, "text");
				equals(m.subtype, "html");
				equals(m.essence, "text/html");
				equals(m.getParameter("charset"), "UTF-8");
				equals(m.getParameter("foo"), 'bar "baz"');
				equals(m.serialize(), 'text/html;charset=UTF-8;foo="bar \\"baz\\""');
				assert(m.isHtml());
				assert(!m.isJson());
				assert(!m.isXml());
				assert(!m.isJavaScript());
			}
		});

		test("ignores duplicate parameters and invalid parameters", () -> {
			var m = MimeType.parse("application/json; charset=utf-8; charset=latin1; bad name=1; ok=yes");
			assert(m != null);
			if (m != null) {
				equals(m.getParameter("charset"), "utf-8");
				equals(m.getParameter("ok"), "yes");
				assert(!m.hasParameter("bad name"));
				assert(m.isJson());
			}
		});

		test("rejects invalid MIME types and detects groups", () -> {
			equals(MimeType.parse(""), null);
			equals(MimeType.parse("text"), null);
			equals(MimeType.parse("text/"), null);
			equals(MimeType.parse("/plain"), null);
			equals(MimeType.parse("text /plain"), null);
			equals(MimeType.parse("text/pla in"), null);

			var xml = MimeType.parse("image/svg+xml");
			assert(xml != null && xml.isXml());
			var js = MimeType.parse("text/javascript");
			assert(js != null && js.isJavaScript());
			var json2 = MimeType.parse("application/ld+json");
			assert(json2 != null && json2.isJson());
		});

		test("normalizes Blob type strings", () -> {
			equals(MimeType.normalizeBlobType("Text/Plain; Charset=UTF-8"), "text/plain; charset=utf-8");
			equals(MimeType.normalizeBlobType("text/plain\n"), "");
			equals(MimeType.normalizeBlobType("text/plain\x7f"), "");
			equals(MimeType.normalizeBlobType("text/plain\u0100"), "");
		});

		test("parses and serializes Blob/File MIME types via parseBlobType", () -> {
			equals(MimeType.parseBlobType("  TEXT/HTML ; CHARSET=GBK "), "text/html;charset=GBK");
			equals(MimeType.parseBlobType("text/html;charset=gbk;charset=utf-8"), "text/html;charset=gbk");
			equals(MimeType.parseBlobType("not-a-mime-type"), "");
			equals(MimeType.parseBlobType("text/plain\u0100"), "");
		});
	});

	describe("Blob", () -> {
		test("constructs from strings, bytes, and other blobs with endings", () -> {
			var b1 = new Blob(["hello", " ", "world"], {type: "TEXT/PLAIN"});
			equals(b1.size, 11);
			equals(b1.type, "text/plain");

			var b2 = new Blob([b1, Bytes.ofString("!")]);
			equals(b2.size, 12);
			equals(b2.type, "");

			var native = new Blob(["a\r\nb\rc\nd"], {endings: "native"});
			var text = Async.run(_ -> native.text().await());
			equals(text, "a\nb\nc\nd");

			var transparent = new Blob(["a\r\nb\rc\nd"], {endings: "transparent"});
			var rawText = Async.run(_ -> transparent.text().await());
			equals(rawText, "a\r\nb\rc\nd");

			throws(() -> new Blob([], {endings: "invalid"}));
		});

		test("slice clamps positive and negative offsets and normalizes contentType", () -> {
			var b = new Blob(["0123456789"], {type: "text/plain"});
			var s1 = b.slice(2, 5, "Text/HTML");
			equals(s1.size, 3);
			equals(s1.type, "text/html");
			equals(Async.run(_ -> s1.text().await()), "234");

			var s2 = b.slice(-3);
			equals(s2.size, 3);
			equals(Async.run(_ -> s2.text().await()), "789");

			var s3 = b.slice(5, 2);
			equals(s3.size, 0);

			var s4 = b.slice(0, 2, "bad\x1f");
			equals(s4.type, "");
		});

		test("text, arrayBuffer, and bytes methods", () -> {
			var res = Async.run(_ -> {
				var b = new Blob([Bytes.ofHex("EFBBBF6869")]);
				var t = b.text().await();
				var ab = b.arrayBuffer().await();
				var by = b.bytes().await();
				t + "|" + ab.length + "|" + by.length;
			});
			equals(res, "hi|5|5");
		});
	});

	describe("File", () -> {
		test("preserves name, lastModified, webkitRelativePath, and inherits Blob", () -> {
			var f = new File(["abc"], "hello.txt", {type: "Text/Plain", lastModified: 1700000000000.0});
			equals(f.name, "hello.txt");
			equals(f.size, 3);
			equals(f.type, "text/plain");
			equals(f.lastModified, 1700000000000.0);
			equals(f.webkitRelativePath, "");
			assert(Std.isOfType(f, Blob));

			var f2 = new File(["x"], "now.bin");
			assert(f2.lastModified > 0);
		});
	});

	describe("FileReader", () -> {
		test("reads as text, arrayBuffer, dataURL, and binaryString", () -> {
			Async.run(_ -> {
				var b = new Blob(["Hello!"], {type: "text/plain"});
				var events:Array<String> = [];
				var fr = new FileReader();
				equals(fr.readyState, FileReader.EMPTY);
				fr.addEventListener("loadstart", _ -> events.push("loadstart"));
				fr.addEventListener("progress", _ -> events.push("progress"));
				fr.addEventListener("load", _ -> events.push("load"));
				fr.addEventListener("loadend", _ -> events.push("loadend"));
				fr.readAsText(b);
				equals(fr.readyState, FileReader.LOADING);
				throws(() -> fr.readAsText(b));
				Async.yield();
				equals(fr.readyState, FileReader.DONE);
				equals(fr.result, "Hello!");
				equals(events.join(","), "loadstart,progress,load,loadend");

				var fr2 = new FileReader();
				fr2.readAsDataURL(b);
				var fr3 = new FileReader();
				fr3.readAsArrayBuffer(b);
				var fr4 = new FileReader();
				fr4.readAsBinaryString(new Blob([Bytes.ofHex("41FF")]));
				Async.yield();

				equals(fr2.result, "data:text/plain;base64,SGVsbG8h");
				assert(Std.isOfType(fr3.result, Bytes));
				equals((cast fr3.result : Bytes).toString(), "Hello!");
				var binStr:String = cast fr4.result;
				equals(binStr.length, 2);
				equals(binStr.charCodeAt(0), 0x41);
				equals(binStr.charCodeAt(1), 0xFF);
			});
		});

		test("BOM sniffing overrides encoding in readAsText", () -> {
			Async.run(_ -> {
				var utf8Bom = new Blob([Bytes.ofHex("EFBBBF6F6B")]);
				var fr = new FileReader();
				fr.readAsText(utf8Bom, "windows-1252");

				var utf16Le = new Blob([Bytes.ofHex("FFFE68006900")]);
				var fr2 = new FileReader();
				fr2.readAsText(utf16Le);
				Async.yield();

				equals(fr.result, "ok");
				equals(fr2.result, "hi");
			});
		});
	});

	describe("ObjectUrl", () -> {
		test("creates, resolves, strips fragment, and revokes blob URLs", () -> {
			var b = new Blob(["payload"], {type: "application/octet-stream"});
			var url = ObjectUrl.create(b);
			assert(StringTools.startsWith(url, "blob:"));
			equals(ObjectUrl.resolve(url), b);
			equals(ObjectUrl.resolve(url + "#frag"), b);
			ObjectUrl.revoke(url);
			equals(ObjectUrl.resolve(url), null);
		});
	});
}
