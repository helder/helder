package helder.js.eval;

import helder.core.url.Url;

typedef SpecifierEntry = {
	var key:String;
	// null represents a blocked (null) entry in the WHATWG specifier map.
	var value:Null<String>;
}

typedef ScopeEntry = {
	var prefix:String;
	var imports:Array<SpecifierEntry>;
}

private typedef ResolvedRecord = {
	var baseURL:Null<String>;
	var specifier:String;
}

// WHATWG HTML Living Standard: Import Maps (parsing, validation, sorting &
// normalization, merging multiple import maps, integrity metadata, and module
// specifier resolution).
class ImportMap {
	// Sentinel inside intermediate String maps to distinguish a spec `null`
	// (blocked) entry from an absent key cleanly under strict null safety.
	static inline var BLOCKED = "\x00";

	public var imports:Array<SpecifierEntry> = [];
	public var scopes:Array<ScopeEntry> = [];
	public var integrity:Map<String, String> = new Map();

	var resolvedSet:Array<ResolvedRecord> = [];

	public function new() {}

	public function clear():Void {
		imports = [];
		scopes = [];
		integrity = new Map();
		resolvedSet = [];
	}

	public function integrityOf(url:String):Null<String> {
		var u = Url.parse(url);
		return integrity.get(u != null ? u.href() : url);
	}

	// WHATWG HTML: parse an import map string(input, baseURL).
	public static function parse(json:String, base:String):ImportMap {
		var parsed:Dynamic = try haxe.Json.parse(json) catch (_:Dynamic) {
			Lib.error("SyntaxError", "Failed to parse import map: invalid JSON");
			null;
		};
		if (!isJsonObject(parsed)) Lib.error("TypeError", "Import map JSON must be an object");

		var baseUrl = Url.parse(base);
		var map = new ImportMap();

		if (Reflect.hasField(parsed, "imports")) {
			var imp:Dynamic = Reflect.field(parsed, "imports");
			if (!isJsonObject(imp)) Lib.error("TypeError", "Import map 'imports' must be a JSON object");
			map.imports = sortAndNormalizeSpecifierMap(imp, baseUrl, base);
		}

		if (Reflect.hasField(parsed, "scopes")) {
			var scp:Dynamic = Reflect.field(parsed, "scopes");
			if (!isJsonObject(scp)) Lib.error("TypeError", "Import map 'scopes' must be a JSON object");
			map.scopes = sortAndNormalizeScopes(scp, baseUrl, base);
		}

		if (Reflect.hasField(parsed, "integrity")) {
			var integ:Dynamic = Reflect.field(parsed, "integrity");
			if (!isJsonObject(integ)) Lib.error("TypeError", "Import map 'integrity' must be a JSON object");
			map.integrity = normalizeIntegrityMap(integ, baseUrl, base);
		}

		return map;
	}

	// WHATWG HTML: merge existing and new import maps.
	// Existing rules and already-resolved specifiers take precedence over new rules.
	public function merge(next:ImportMap):Void {
		// 1. Merge scopes (filtering rules that conflict with resolvedSet)
		var existingScopes = new Map<String, Array<SpecifierEntry>>();
		for (s in scopes) existingScopes.set(s.prefix, s.imports);

		for (ns in next.scopes) {
			var filtered:Array<SpecifierEntry> = [];
			for (entry in ns.imports) {
				if (!conflictsWithResolved(ns.prefix, entry.key)) filtered.push(entry);
			}
			var existing = existingScopes.get(ns.prefix);
			if (existing != null) {
				existingScopes.set(ns.prefix, mergeSpecifierMaps(filtered, existing));
			} else {
				existingScopes.set(ns.prefix, filtered);
			}
		}

		var mergedScopes:Array<ScopeEntry> = [];
		for (prefix => entries in existingScopes) {
			mergedScopes.push({prefix: prefix, imports: entries});
		}
		mergedScopes.sort((a, b) -> compareCodeUnits(b.prefix, a.prefix));
		scopes = mergedScopes;

		// 2. Merge integrity (existing entries win)
		for (url => meta in next.integrity) {
			if (!integrity.exists(url)) integrity.set(url, meta);
		}

		// 3. Merge top-level imports (filtering rules that conflict with resolvedSet)
		var filteredImports:Array<SpecifierEntry> = [];
		for (entry in next.imports) {
			if (!conflictsWithResolved(null, entry.key)) filteredImports.push(entry);
		}
		imports = mergeSpecifierMaps(filteredImports, imports);
	}

	function conflictsWithResolved(scopePrefix:Null<String>, specifier:String):Bool {
		var specIsPrefix = StringTools.endsWith(specifier, "/");
		var scopeIsPrefix = scopePrefix != null && StringTools.endsWith(scopePrefix, "/");
		for (r in resolvedSet) {
			if (scopePrefix != null) {
				var b = r.baseURL;
				if (b == null) continue;
				if (b != scopePrefix && !(scopeIsPrefix && StringTools.startsWith(b, scopePrefix))) continue;
			}
			if (r.specifier == specifier || (specIsPrefix && StringTools.startsWith(r.specifier, specifier))) {
				return true;
			}
		}
		return false;
	}

	// WHATWG HTML: merge module specifier maps(newMap, oldMap). Existing entries win.
	static function mergeSpecifierMaps(newMap:Array<SpecifierEntry>, oldMap:Array<SpecifierEntry>):Array<SpecifierEntry> {
		var byKey = new Map<String, String>();
		for (e in oldMap) byKey.set(e.key, e.value == null ? BLOCKED : e.value);
		for (e in newMap) {
			if (!byKey.exists(e.key)) byKey.set(e.key, e.value == null ? BLOCKED : e.value);
		}
		return mapToSortedEntries(byKey);
	}

	// WHATWG HTML: resolve a module specifier(referringScript, specifier).
	public function resolve(specifier:String, referrer:Null<String>, useMap:Bool = true):String {
		var baseUrl = referrer != null ? Url.parse(referrer) : null;
		var baseURLString = baseUrl != null ? baseUrl.href() : referrer;
		var asURL = resolveUrlLike(specifier, baseUrl, referrer);
		var normalizedSpecifier = asURL != null ? asURL : specifier;

		var result:Null<String> = null;
		if (useMap) {
			if (baseURLString != null) {
				for (scope in scopes) {
					if (scope.prefix == baseURLString || (StringTools.endsWith(scope.prefix, "/") && StringTools.startsWith(baseURLString, scope.prefix))) {
						var match = resolveImportsMatch(normalizedSpecifier, asURL, scope.imports);
						if (match != null) {
							result = match;
							break;
						}
					}
				}
			}
			if (result == null) {
				result = resolveImportsMatch(normalizedSpecifier, asURL, imports);
			}
		}
		if (result == null && asURL != null) {
			result = asURL;
		}
		if (result != null) {
			if (useMap) resolvedSet.push({baseURL: baseURLString, specifier: normalizedSpecifier});
			return result;
		}
		return Lib.error("TypeError", 'Failed to resolve module specifier "$specifier"');
	}

	// WHATWG HTML: resolve an imports match(normalizedSpecifier, asURL, specifierMap).
	static function resolveImportsMatch(normalizedSpecifier:String, asURL:Null<String>, specifierMap:Array<SpecifierEntry>):Null<String> {
		for (entry in specifierMap) {
			var key = entry.key;
			var resolutionResult = entry.value;
			if (key == normalizedSpecifier) {
				if (resolutionResult == null) {
					return Lib.error("TypeError", 'Resolution of specifier "$normalizedSpecifier" was blocked by a null entry');
				}
				return resolutionResult;
			}
			if (StringTools.endsWith(key, "/") && StringTools.startsWith(normalizedSpecifier, key) && (asURL == null || isSpecialUrl(asURL))) {
				if (resolutionResult == null) {
					return Lib.error("TypeError", 'Resolution of specifier "$normalizedSpecifier" was blocked by a null entry');
				}
				var afterPrefix = normalizedSpecifier.substr(key.length);
				var resolved = resolveAfterPrefix(afterPrefix, resolutionResult);
				if (resolved == null) {
					return Lib.error("TypeError", 'Failed to resolve specifier "$normalizedSpecifier" against prefix "$resolutionResult"');
				}
				if (!StringTools.startsWith(resolved, resolutionResult)) {
					return Lib.error("TypeError", 'Resolution of specifier "$normalizedSpecifier" backtracked above its prefix "$resolutionResult"');
				}
				return resolved;
			}
		}
		return null;
	}

	// ---- Normalization & Sorting helpers

	static function isJsonObject(v:Dynamic):Bool
		return v != null && !Std.isOfType(v, String) && !Std.isOfType(v, Array) && Reflect.isObject(v);

	public static function compareCodeUnits(a:String, b:String):Int {
		var n = a.length < b.length ? a.length : b.length;
		for (i in 0...n) {
			var ca = StringTools.fastCodeAt(a, i);
			var cb = StringTools.fastCodeAt(b, i);
			if (ca != cb) return ca < cb ? -1 : 1;
		}
		return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
	}

	static function sortAndNormalizeSpecifierMap(originalMap:Dynamic, baseUrl:Null<Url>, rawBase:String):Array<SpecifierEntry> {
		var normalized = new Map<String, String>();
		for (specifierKey in Reflect.fields(originalMap)) {
			var value:Dynamic = Reflect.field(originalMap, specifierKey);
			var normalizedKey = normalizeSpecifierKey(specifierKey, baseUrl, rawBase);
			if (normalizedKey == null) continue;
			if (!Std.isOfType(value, String)) {
				normalized.set(normalizedKey, BLOCKED);
				continue;
			}
			var addressURL = resolveUrlLike((value : String), baseUrl, rawBase);
			if (addressURL == null) {
				normalized.set(normalizedKey, BLOCKED);
				continue;
			}
			if (StringTools.endsWith(normalizedKey, "/") && !StringTools.endsWith(addressURL, "/")) {
				normalized.set(normalizedKey, BLOCKED);
				continue;
			}
			normalized.set(normalizedKey, addressURL);
		}
		return mapToSortedEntries(normalized);
	}

	static function mapToSortedEntries(m:Map<String, String>):Array<SpecifierEntry> {
		var out:Array<SpecifierEntry> = [];
		for (k => v in m) {
			out.push({key: k, value: v == BLOCKED ? null : v});
		}
		out.sort((a, b) -> compareCodeUnits(b.key, a.key));
		return out;
	}

	static function sortAndNormalizeScopes(originalMap:Dynamic, baseUrl:Null<Url>, rawBase:String):Array<ScopeEntry> {
		var byPrefix = new Map<String, Array<SpecifierEntry>>();
		for (scopePrefix in Reflect.fields(originalMap)) {
			var potentialSpecifierMap:Dynamic = Reflect.field(originalMap, scopePrefix);
			if (!isJsonObject(potentialSpecifierMap)) {
				Lib.error("TypeError", 'The value of the scope with prefix "$scopePrefix" needs to be a JSON object');
			}
			var normalizedPrefix = resolveScopeUrl(scopePrefix, baseUrl, rawBase);
			if (normalizedPrefix == null) continue;
			byPrefix.set(normalizedPrefix, sortAndNormalizeSpecifierMap(potentialSpecifierMap, baseUrl, rawBase));
		}
		var out:Array<ScopeEntry> = [];
		for (prefix => entries in byPrefix) {
			out.push({prefix: prefix, imports: entries});
		}
		out.sort((a, b) -> compareCodeUnits(b.prefix, a.prefix));
		return out;
	}

	static function normalizeIntegrityMap(originalMap:Dynamic, baseUrl:Null<Url>, rawBase:String):Map<String, String> {
		var normalized = new Map<String, String>();
		for (key in Reflect.fields(originalMap)) {
			var value:Dynamic = Reflect.field(originalMap, key);
			var resolvedURL = resolveUrlLike(key, baseUrl, rawBase);
			if (resolvedURL == null) continue;
			if (!Std.isOfType(value, String)) continue;
			normalized.set(resolvedURL, (value : String));
		}
		return normalized;
	}

	static function normalizeSpecifierKey(specifierKey:String, baseUrl:Null<Url>, rawBase:String):Null<String> {
		if (specifierKey == "") return null;
		var url = resolveUrlLike(specifierKey, baseUrl, rawBase);
		return url != null ? url : specifierKey;
	}

	// WHATWG HTML: resolve a URL-like module specifier(specifier, baseURL).
	public static function resolveUrlLike(specifier:String, baseUrl:Null<Url>, rawBase:Null<String>):Null<String> {
		if (StringTools.startsWith(specifier, "/") || StringTools.startsWith(specifier, "./") || StringTools.startsWith(specifier, "../")) {
			if (baseUrl != null) {
				var u = Url.parse(specifier, baseUrl);
				return u == null ? null : u.href();
			}
			if (rawBase != null) return resolvePath(specifier, rawBase);
			return null;
		}
		var u = Url.parse(specifier);
		return u == null ? null : u.href();
	}

	static function resolveScopeUrl(scopePrefix:String, baseUrl:Null<Url>, rawBase:String):Null<String> {
		if (baseUrl != null) {
			var u = Url.parse(scopePrefix, baseUrl);
			return u == null ? null : u.href();
		}
		var abs = Url.parse(scopePrefix);
		if (abs != null) return abs.href();
		var rel = StringTools.startsWith(scopePrefix, "/") || StringTools.startsWith(scopePrefix, "./") || StringTools.startsWith(scopePrefix, "../")
			? scopePrefix : "./" + scopePrefix;
		return resolvePath(rel, rawBase);
	}

	static function resolveAfterPrefix(afterPrefix:String, prefixValue:String):Null<String> {
		var baseU = Url.parse(prefixValue);
		if (baseU != null) {
			var u = Url.parse(afterPrefix, baseU);
			return u == null ? null : u.href();
		}
		if (StringTools.startsWith(afterPrefix, "/")) return resolvePath(afterPrefix, prefixValue);
		return resolvePath("./" + afterPrefix, prefixValue);
	}

	static function isSpecialUrl(urlStr:String):Bool {
		var u = Url.parse(urlStr);
		return u != null ? u.special() : StringTools.startsWith(urlStr, "/");
	}

	// Fallback path resolution when tests pass schemeless POSIX paths (e.g. "/site/index.html").
	static function resolvePath(spec:String, base:String):String {
		var b = base;
		var hash = b.indexOf("#");
		if (hash >= 0) b = b.substr(0, hash);
		var q = b.indexOf("?");
		if (q >= 0) b = b.substr(0, q);
		var suffix = "";
		var sq = spec.indexOf("?");
		var sh = spec.indexOf("#");
		var cut = sq >= 0 && sh >= 0 ? (sq < sh ? sq : sh) : (sq >= 0 ? sq : sh);
		var specPath = if (cut >= 0) {
			suffix = spec.substr(cut);
			spec.substr(0, cut);
		} else spec;
		var parts = StringTools.startsWith(specPath, "/") ? [] : b.split("/");
		if (!StringTools.startsWith(specPath, "/")) parts.pop();
		for (p in specPath.split("/")) switch p {
			case ".":
			case "..": if (parts.length > 1 || (parts.length == 1 && parts[0] != "")) parts.pop();
			case _: parts.push(p);
		}
		var out = parts.join("/");
		if (StringTools.startsWith(specPath, "/") && !StringTools.startsWith(out, "/")) out = "/" + out;
		return out + suffix;
	}
}
