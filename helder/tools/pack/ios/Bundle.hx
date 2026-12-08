package helder.tools.pack.ios;

import haxe.io.Bytes;
import helder.tools.pack.ios.Plist;

// An iOS app without Xcode or the SDK, around the program's Mach-O
// executable (hxmc's output for ios-arm64 or ios-sim-arm64): the bundle
// <name>.app holds the program (named <name>), its Info.plist (XML: the
// bundle id, the executable, UILaunchScreen as an empty dictionary, so the
// app gets the screen's own size without a storyboard; the platform, the
// minimum version) and _CodeSignature/CodeResources (the hashes of the
// bundle's other files, with codesign's default rules). The two files are
// written first; then hxmc links the executable into the bundle and signs
// it ad hoc as `codesign -s -` signs one (-D hxmc.codesign-id: the bundle
// id; -D hxmc.codesign-info-plist and -D hxmc.codesign-resources: those
// files, bound by their hashes; -D hxmc.codesign-entitlements: an XML
// plist of entitlements), enough for the simulator. A .ipa is that bundle
// under Payload/ in a zip (the executable with its Unix mode); a device's
// (the App Store's, TestFlight's) is signed again with a certificate and
// a provisioning profile (helder.tools.pack.apple.CodeSign, helder.tools.cli.Ios).
// Pure: the bytes (helder.tools.cli.Ios writes the files and links). Ported from
// hxmc (hxmc.ios.Bundle), MIT.
class Bundle {
	// whether id is a bundle id (reverse DNS: letters, digits, '-')
	public static function validId(id:String):Bool
		return ~/^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$/.match(id);

	// the bundle's files (paths in it): the executable, Info.plist,
	// CodeResources, and others (helder.app.asset's assets/<key>)
	public static function files(name:String, exe:Bytes, info:Bytes, resources:Bytes, ?other:Array<{path:String, data:Bytes}>):Array<{path:String, data:Bytes, exec:Bool}>
		return [
			{path: name, data: exe, exec: true},
			{path: "Info.plist", data: info, exec: false},
			{path: "_CodeSignature/CodeResources", data: resources, exec: false}
		].concat([for (o in other ?? []) {path: o.path, data: o.data, exec: isBinary(o.path)}]);

	// (a framework's binary: Frameworks/<name>.framework/<name>)
	static function isBinary(path:String):Bool {
		var p = path.split("/");
		return p.length == 3 && p[0] == "Frameworks" && p[1] == p[2] + ".framework";
	}

	// the .ipa: Payload/<name>.app/ in a stored zip, the executable 0755
	public static function ipa(name:String, exe:Bytes, info:Bytes, resources:Bytes, ?other:Array<{path:String, data:Bytes}>):Bytes {
		var entries:Array<helder.tools.pack.Zip.ZipEntry> = [];
		for (f in files(name, exe, info, resources, other))
			entries.push({name: "Payload/" + name + ".app/" + f.path, data: f.data, align: 1, mode: f.exec ? 0x1ed : 0x1a4});
		return helder.tools.pack.Zip.stored(entries);
	}

	// (exe: CFBundleExecutable, the bundle's name; label: the home screen's;
	// orientation: "portrait" (an iPhone's upright only, an iPad's either
	// way up), "landscape" (either side), else any (all four), the first
	// two with UIRequiresFullScreen, without which an iPad's multitasking
	// takes every orientation; fullscreen: UIStatusBarHidden, from the
	// launch on; extra: other keys, over these: helder.tools.cli.Ios's icons and
	// launch screen)
	public static function infoPlist(exe:String, id:String, label:String, version:String, versionName:String, min:String, simulator:Bool,
			?orientation:String, fullscreen = false, ?extra:Map<String, PValue>):Bytes {
		var o = (names:Array<String>) -> PArray([for (n in names) PString("UIInterfaceOrientation" + n)]);
		var phone = switch orientation {
			case "portrait": o(["Portrait"]);
			case "landscape": o(["LandscapeLeft", "LandscapeRight"]);
			case _: o(["Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight"]);
		}
		var pad = orientation == "portrait" ? o(["Portrait", "PortraitUpsideDown"]) : phone;
		var keys = [
			"CFBundleDevelopmentRegion" => PString("en"),
			"CFBundleDisplayName" => PString(label),
			"CFBundleExecutable" => PString(exe),
			"CFBundleIdentifier" => PString(id),
			"CFBundleInfoDictionaryVersion" => PString("6.0"),
			"CFBundleName" => PString(label),
			"CFBundlePackageType" => PString("APPL"),
			"CFBundleShortVersionString" => PString(versionName),
			"CFBundleSupportedPlatforms" => PArray([PString(simulator ? "iPhoneSimulator" : "iPhoneOS")]),
			"CFBundleVersion" => PString(version),
			"DTPlatformName" => PString(simulator ? "iphonesimulator" : "iphoneos"),
			"LSRequiresIPhoneOS" => PBool(true),
			"MinimumOSVersion" => PString(min),
			"UIApplicationSupportsIndirectInputEvents" => PBool(true),
			"UIDeviceFamily" => PArray([PInt(1), PInt(2)]),
			"UILaunchScreen" => PDict([]),
			"UIRequiredDeviceCapabilities" => PArray([PString("arm64")]),
			"UISupportedInterfaceOrientations" => phone,
			"UISupportedInterfaceOrientations~ipad" => pad
		];
		if (orientation == "portrait" || orientation == "landscape") keys.set("UIRequiresFullScreen", PBool(true));
		if (fullscreen) keys.set("UIStatusBarHidden", PBool(true));
		if (extra != null) for (k => v in extra) keys.set(k, v);
		return Plist.xml(PDict(keys));
	}

	// the Info.plist key of why the app asks for a permission (helder.app.os.Permissions', faceid Biometrics'; null: none needed)
	public static function usageKey(permission:String):Null<String>
		return switch permission {
			case "camera": "NSCameraUsageDescription";
			case "microphone": "NSMicrophoneUsageDescription";
			case "photos": "NSPhotoLibraryUsageDescription";
			case "location": "NSLocationWhenInUseUsageDescription";
			case "faceid": "NSFaceIDUsageDescription";
			case _: null;
		}

	// the permissions used whose usage strings are not given (an iOS app asking without one ends)
	public static function missingUsage(used:Array<String>, given:Array<String>):Array<String>
		return [for (p in used) if (usageKey(p) != null && !given.contains(p)) p];

	// keys set true in a bundle's Info.plist written already, and its hash in
	// CodeResources (a program's keys by use: Usage; false: none was new)
	public static function addKeys(info:String, resources:Null<String>, keys:Array<String>):Bool {
		var plist = Plist.parse(sys.io.File.getContent(info));
		var d = switch plist {
			case PDict(d): d;
			case _: return false;
		}
		var fresh = [for (k in keys) if (d.get(k) == null) k];
		if (fresh.length == 0) return false;
		for (k in fresh) d.set(k, PBool(true));
		var bytes = Plist.xml(plist);
		sys.io.File.saveBytes(info, bytes);
		if (resources != null && sys.FileSystem.exists(resources))
			switch Plist.parse(sys.io.File.getContent(resources)) {
				case PDict(r):
					switch r.get("files") {
						case PDict(files): files.set("Info.plist", PData(haxe.crypto.Sha1.make(bytes)));
						case _:
					}
					sys.io.File.saveBytes(resources, Plist.xml(PDict(r)));
				case _:
			}
		return true;
	}

	// files put in a bundle written already, their hashes in its
	// CodeResources (helder.tools.pack.apple.Frameworks')
	public static function addFiles(resources:String, files:Map<String, Bytes>) {
		switch Plist.parse(sys.io.File.getContent(resources)) {
			case PDict(r):
				switch [r.get("files"), r.get("files2")] {
					case [PDict(v1), PDict(v2)]:
						for (path => data in files) {
							v1.set(path, PData(haxe.crypto.Sha1.make(data)));
							v2.set(path, PDict(["hash" => PData(haxe.crypto.Sha1.make(data)), "hash2" => PData(haxe.crypto.Sha256.make(data))]));
						}
					case _:
				}
				sys.io.File.saveBytes(resources, Plist.xml(PDict(r)));
			case _:
		}
	}

	// Info.plist's keys of the app's usage strings and URL schemes
	public static function serviceKeys(id:String, usage:Null<haxe.DynamicAccess<String>>, schemes:Array<String>):Map<String, PValue> {
		var keys = new Map<String, PValue>();
		if (usage != null)
			for (p => text in usage)
				if (usageKey(p) != null) keys.set(usageKey(p), PString(text));
		if (schemes.length > 0)
			keys.set("CFBundleURLTypes", PArray([PDict(["CFBundleURLName" => PString(id), "CFBundleURLSchemes" => PArray([for (s in schemes) PString(s)])])]));
		return keys;
	}

	// _CodeSignature/CodeResources: each file's SHA-1 (files: the first
	// version's rules) and SHA-1 and SHA-256 (files2), the rules codesign
	// writes for an iOS bundle (Info.plist is in files only: files2's rules
	// omit it, the code signature binds it)
	public static function codeResources(files:Map<String, Bytes>):Bytes {
		function rule(?optional:Bool, ?omit:Bool, weight:Int):PValue {
			var d = ["weight" => PInt(weight)];
			if (optional == true) d.set("optional", PBool(true));
			if (omit == true) d.set("omit", PBool(true));
			return PDict(d);
		}
		var v1 = new Map<String, PValue>(), v2 = new Map<String, PValue>();
		for (path => data in files) {
			v1.set(path, PData(haxe.crypto.Sha1.make(data)));
			if (path != "Info.plist" && path != "PkgInfo")
				v2.set(path, PDict(["hash" => PData(haxe.crypto.Sha1.make(data)), "hash2" => PData(haxe.crypto.Sha256.make(data))]));
		}
		return Plist.xml(PDict([
			"files" => PDict(v1),
			"files2" => PDict(v2),
			"rules" => PDict([
				"^.*" => PBool(true),
				"^.*\\.lproj/" => rule(true, 1000),
				"^.*\\.lproj/locversion.plist$" => rule(false, true, 1100),
				"^Base\\.lproj/" => rule(1010),
				"^version.plist$" => PBool(true)
			]),
			"rules2" => PDict([
				".*\\.dSYM($|/)" => rule(11),
				"^(.*/)?\\.DS_Store$" => rule(false, true, 2000),
				"^.*" => PBool(true),
				"^.*\\.lproj/" => rule(true, 1000),
				"^.*\\.lproj/locversion.plist$" => rule(false, true, 1100),
				"^Base\\.lproj/" => rule(1010),
				"^Info\\.plist$" => rule(false, true, 20),
				"^PkgInfo$" => rule(false, true, 20),
				"^embedded\\.provisionprofile$" => rule(20),
				"^version\\.plist$" => rule(20)
			])
		]));
	}
}
