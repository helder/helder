package helder.web.fetch;

import haxe.crypto.Base64;
import haxe.io.Bytes;
import helder.web.crypto.CryptoBackend.CryptoBackends;

typedef Metadata = {alg:String, val:String};

// Subresource Integrity (W3C SRI §3.3): integrity metadata parsed, its
// strongest hashes and whether bytes match one.
class Integrity {
	static final ALGORITHMS = ["sha256", "sha384", "sha512"];

	// (§3.3.2 parse metadata)
	public static function parse(metadata:String):Array<Metadata> {
		var result = [];
		var items = [], start = -1;
		for (i in 0...metadata.length + 1) {
			var c = i < metadata.length ? StringTools.fastCodeAt(metadata, i) : 0x20;
			var space = c == 0x09 || c == 0x0A || c == 0x0C || c == 0x0D || c == 0x20;
			if (!space && start < 0) start = i;
			if (space && start >= 0) {
				items.push(metadata.substring(start, i));
				start = -1;
			}
		}
		for (item in items) {
			var expression = item.split("?")[0];
			var parts = expression.split("-");
			var alg = parts[0];
			if (ALGORITHMS.indexOf(alg.toLowerCase()) < 0) continue;
			result.push({alg: alg, val: parts.length > 1 ? parts[1] : ""});
		}
		return result;
	}

	// (§3.3.3 get the strongest metadata from set)
	public static function strongest(set:Array<Metadata>):Array<Metadata> {
		var result:Array<Metadata> = [], index = -1;
		for (item in set) {
			var i = ALGORITHMS.indexOf(item.alg.toLowerCase());
			if (i < index) continue;
			if (i > index) result = [];
			index = i;
			result.push(item);
		}
		return result;
	}

	// (§3.3.4 do bytes match metadataList?)
	public static function matches(bytes:Bytes, metadata:String):Bool {
		var parsed = parse(metadata);
		if (parsed.length == 0) return true;
		for (item in strongest(parsed)) {
			var actual = digest(item.alg, bytes);
			if (actual != null && Base64.encode(actual) == item.val) return true;
		}
		return false;
	}

	// (SHA-256, SHA-384 or SHA-512 of bytes by its token; null where the platform has none)
	public static function digest(algorithm:String, bytes:Bytes):Null<Bytes> {
		var name = switch algorithm.toLowerCase() {
			case "sha256": "SHA-256";
			case "sha384": "SHA-384";
			case "sha512": "SHA-512";
			case _: return null;
		}
		var backend = CryptoBackends.current();
		if (backend.available()) try return backend.digest(name, bytes) catch (_:Dynamic) {}
		return name == "SHA-256" ? haxe.crypto.Sha256.make(bytes) : null;
	}
}
