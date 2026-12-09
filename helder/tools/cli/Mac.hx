package helder.tools.cli;

import haxe.io.Path;
import helder.tools.pack.apple.Fat;
import helder.tools.pack.apple.Icns;
import helder.tools.pack.ios.Plist;
import sys.FileSystem;
import sys.io.File;

using StringTools;

// `helder build --target macos`: a macOS app bundle, universal
// (bin/macos/<Label>.app: Contents/Info.plist, MacOS/<name> both arm64's and
// x86-64's slices; `--target macos-arm64 --bundle` one slice alone, quicker,
// for this machine: bin/macos-arm64/<Label>.app; Resources/AppIcon.icns from the manifest's icons, the
// "any" icon on Apple's grid, 824 of 1024, transparent around; then sealed,
// _CodeSignature/CodeResources, and each slice signed binding it (helder's
// libraries the program uses signed alike beside it, Contents/Frameworks/:
// helder.tools.pack.apple.Frameworks):
// helder.tools.pack.apple.MacBundle, ad hoc, or with a Developer ID identity,
// HELDER_MACOS_IDENTITY or HELDER_MACOS_CERTIFICATE and HELDER_MACOS_KEY,
// with the hardened runtime and Apple's timestamp, as notarisation asks:
// Desktop.macSigning): its document types
// (CFBundleDocumentTypes) from helder.webmanifest's file_handlers (the W3C
// manifest's: {"accept": {"image/jpeg": [".jpg", ".jpeg"]}}): Finder's
// "Open With", a document's double click, the Dock's icon (helder.app.os's
// App.onOpen); its URL schemes (CFBundleURLTypes: the manifest's links,
// App.onOpen's URLs) and usage strings. Launched with `open bin/macos/<Label>.app`.
class Mac {
	// (a MIME type's uniform type identifier, for LSItemContentTypes)
	static final UTIS = [
		"image/jpeg" => "public.jpeg", "image/png" => "public.png", "image/gif" => "com.compuserve.gif", "image/webp" => "org.webmproject.webp",
		"image/tiff" => "public.tiff", "image/heic" => "public.heic", "image/avif" => "public.avif", "image/bmp" => "com.microsoft.bmp",
		"application/pdf" => "com.adobe.pdf"
	];

	public static function out(e:Entry):String {
		var o = App.ios(e.name, e.config);
		return Entry.clean('${e.root}/bin/macos/${o.label}.app');
	}

	// the file handlers' types: each MIME type and its extensions
	public static function fileTypes(config:Dynamic):Array<{mime:String, extensions:Array<String>}> {
		var out = [];
		var handlers:Array<Dynamic> = config?.file_handlers ?? [];
		for (h in handlers) {
			var accept:haxe.DynamicAccess<Array<String>> = h.accept;
			if (accept == null) continue;
			for (mime => exts in accept)
				out.push({mime: mime, extensions: [for (x in exts) x.startsWith(".") ? x.substr(1) : x]});
		}
		return out;
	}

	public static function infoPlist(exe:String, id:String, label:String, version:String, versionName:String, types:Array<{mime:String, extensions:Array<String>}>,
			icon:Bool, ?extra:Map<String, PValue>):haxe.io.Bytes {
		var keys = [
			"CFBundleDevelopmentRegion" => PString("en"),
			"CFBundleDisplayName" => PString(label),
			"CFBundleExecutable" => PString(exe),
			"CFBundleIdentifier" => PString(id),
			"CFBundleInfoDictionaryVersion" => PString("6.0"),
			"CFBundleName" => PString(label),
			"CFBundlePackageType" => PString("APPL"),
			"CFBundleShortVersionString" => PString(versionName),
			"CFBundleVersion" => PString(version),
			"LSMinimumSystemVersion" => PString("11.0"),
			"LSApplicationCategoryType" => PString(types.length > 0 && Lambda.exists(types, t -> t.mime.startsWith("image/")) ? "public.app-category.photography" : "public.app-category.utilities"),
			"NSHighResolutionCapable" => PBool(true),
			"NSPrincipalClass" => PString("NSApplication")
		];
		if (icon) keys.set("CFBundleIconFile", PString("AppIcon"));
		if (types.length > 0) keys.set("CFBundleDocumentTypes", PArray([
			PDict([
				"CFBundleTypeName" => PString(label + " document"),
				"CFBundleTypeRole" => PString("Viewer"),
				"LSHandlerRank" => PString("Alternate"),
				"LSItemContentTypes" => PArray([for (t in types) PString(UTIS.exists(t.mime) ? UTIS.get(t.mime) : t.mime)]),
				"CFBundleTypeExtensions" => PArray([for (t in types) for (x in t.extensions) PString(x)])
			])
		]));
		if (extra != null) for (k => v in extra) keys.set(k, v);
		return Plist.xml(PDict(keys));
	}

	// Hardened Runtime (Developer ID) blocks MAP_JIT unless com.apple.security.cs.allow-jit
	// is embedded in the signed executable's entitlements (needed by helder.js JIT).
	static function needsJit(e:Entry):Bool {
		for (d in e.defines)
			if (d == "helder.eval" || d.startsWith("helder.eval=")) return true;
		if (e.hxml != null && FileSystem.exists(e.hxml)) {
			for (line in File.getContent(e.hxml).split("\n")) {
				var t = line.trim();
				if (t.startsWith("#")) continue;
				if (~/\bhelder\.eval\b/.match(t)) return true;
			}
		}
		return false;
	}

	// a single slice's bundle: bin/macos-arm64/<Label>.app
	public static function outFor(e:Entry, target:String):String {
		var o = App.ios(e.name, e.config);
		return Entry.clean('${e.root}/bin/$target/${o.label}.app');
	}

	// both slices built (or those of targets), joined, the bundle written around them
	@:coroutine public static function build(e:Entry, out:String, mode:BuildCommand.Mode, ?signing:Desktop.MacSigning,
			?targets:Array<String>):{ok:Bool, ms:Int, messages:String} {
		if (!out.endsWith(".app")) throw '$out: a macOS app is a .app';
		var o = App.ios(e.name, e.config);
		var t0 = haxe.Timer.stamp(), slices = [], messages = "";
		targets = targets ?? ["macos-arm64", "macos-x86_64"];
		for (target in targets) {
			e.target = target;
			var exe = Entry.clean('${e.root}/bin/$target/${e.name}');
			// (helder's libraries the program uses: their names in <exe>.frameworks)
			var r = BuildCommand.build(e, exe, mode, null, ["-D", 'helder.apple.frameworks=${FileSystem.fullPath(e.root)}/bin/$target/${e.name}.frameworks', "--macro", "helder.tools.pack.apple.Frameworks.check()"]);
			messages += r.messages;
			if (!r.ok) return {ok: false, ms: Math.round((haxe.Timer.stamp() - t0) * 1000), messages: messages};
			slices.push(File.getBytes(exe));
		}
		e.target = "macos";
		if (FileSystem.exists(out)) TestCommand.rmrf(out);
		TestCommand.mkdirs('$out/Contents/MacOS');
		TestCommand.mkdirs('$out/Contents/Resources');
		var exe = '$out/Contents/MacOS/${e.name}';
		var m:Manifest.AppConfig = e.config, icon = false;
		var resources = new Map<String, haxe.io.Bytes>();
		if (m != null && m.icons != null) {
			var icons = new Icons(m, e.root);
			if (icons.has("any") || icons.has("maskable")) {
				// (macOS draws no mask: the icon as it is, on Apple's grid, its corners transparent)
				var icns = Icns.write(px -> icons.png(["any", "maskable"], px, 824 / 1024, null, "macOS's app icon"));
				File.saveBytes('$out/Contents/Resources/AppIcon.icns', icns);
				resources.set("Resources/AppIcon.icns", icns);
				icon = true;
			}
		}
		var s = signing ?? Desktop.macSigning();
		var nested = new Map<String, {cdhash:haxe.io.Bytes, requirement:String}>();
		var list = Entry.clean('${e.root}/bin/${targets[0]}/${e.name}.frameworks');
		var used = FileSystem.exists(list) ? File.getContent(list).split("\n").filter(n -> n != "") : [];
		for (n in used) {
			var lib = helder.tools.pack.apple.Frameworks.mac(n, helder.tools.pack.apple.Frameworks.binary(e.helder, n, "macos"), s?.identity, s == null ? null : 0x0B0000, s?.timestamp);
			TestCommand.mkdirs('$out/Contents/Frameworks');
			File.saveBytes('$out/Contents/${lib.path}', lib.data);
			nested.set(lib.path, {cdhash: lib.cdhash, requirement: lib.requirement});
		}
		var info = infoPlist(e.name, o.id, o.label, o.version, o.versionName, fileTypes(e.config), icon,
			helder.tools.pack.ios.Bundle.serviceKeys(o.id, o.usage, App.links(e.config)?.schemes ?? []));
		File.saveBytes('$out/Contents/Info.plist', info);
		// (sealed, then each slice signed binding Info.plist and the seal)
		var seal = helder.tools.pack.apple.MacBundle.codeResources(resources, nested);
		TestCommand.mkdirs('$out/Contents/_CodeSignature');
		File.saveBytes('$out/Contents/_CodeSignature/CodeResources', seal);
		var entitlements:Null<Map<String, PValue>> = s != null && needsJit(e) ? ["com.apple.security.cs.allow-jit" => PBool(true)] : null;
		File.saveBytes(exe, helder.tools.pack.apple.MacBundle.sign(slices, {
			identifier: o.id,
			identity: s?.identity,
			infoPlist: info,
			resources: seal,
			entitlements: entitlements,
			runtime: s == null ? null : 0x0B0000,
			timestamp: s?.timestamp
		}));
		if (Sys.systemName() != "Windows") Sys.command("chmod", ["+x", exe]);
		var ms = Math.round((haxe.Timer.stamp() - t0) * 1000);
		Term.out(Style.status("bundled", Ok, Style.path(out) + Style.dim(Style.sep() + [for (t in targets) t.substr(6)].join(", ") + Style.sep() + (s == null ? "signed ad hoc" : "signed: " + s.identity.leaf.commonName))));
		return {ok: true, ms: ms, messages: messages};
	}
}
