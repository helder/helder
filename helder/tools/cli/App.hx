package helder.tools.cli;

import helder.tools.pack.android.Apk;
import helder.tools.pack.ios.Bundle;

using StringTools;

// An app's identity on Android and iOS (Entry.config): the project's
// helder.webmanifest, read by Manifest into this shape (with its own
// members: icons, colours, splash; its ids as "android": {"id"} and "ios":
// {"id"}), else, deprecated, package.json's "helder" key, every field optional:
//
//   "helder": {
//     "id": "org.example.game",       the application id and bundle id (org.helder.<name>)
//     "label": "Game",                the launcher's and the home screen's (the name)
//     "version": 3,                   versionCode, CFBundleVersion (1)
//     "versionName": "1.2",           versionName, CFBundleShortVersionString (1.0)
//     "orientation": "landscape",     portrait, landscape or any (any): screenOrientation, UISupportedInterfaceOrientations
//     "fullscreen": true,             the system's bars hidden (false): Window.immersive from the start, UIStatusBarHidden
//     "android": {"permissions": ["INTERNET"], "minSdk": 29, "targetSdk": 36, "key": "<file>", "cleartext": true},
//     "ios": {"minVersion": "15.0", "entitlements": "<file>"}
//   }
//
// (permissions: android.permission.<name> unless it has a dot; minSdk 29 is
// the floor, Bionic's ELF TLS; key: the debug key's file, DebugKey;
// minVersion: 15.0 the floor, hxmc's; entitlements: an XML plist signed
// with the executable; fullscreen: -D helder.fullscreen for the build too,
// defines.) Pure: an error is a thrown message.
class App {
	// the Android manifest's options; dev: helder dev's host, which asks for
	// INTERNET (its socket to the dev server, through adb reverse)
	public static function android(name:String, config:Dynamic, dev = false):ApkOptions {
		var a:Dynamic = config?.android;
		var id = field(a, "id") ?? field(config, "id") ?? "org.helder." + androidName(name);
		if (!Apk.validId(id)) throw 'package.json\'s "helder": {"id": "$id"} is not an application id (a.b.c: letters, digits, _; each part starting with a letter)';
		var permissions:Array<String> = a?.permissions == null ? [] : [for (p in (a.permissions : Array<Dynamic>)) Std.string(p).trim()];
		if (dev && !permissions.contains("INTERNET") && !permissions.contains("android.permission.INTERNET")) permissions.push("INTERNET");
		var minSdk = int(a?.minSdk, 29, "android.minSdk"), targetSdk = int(a?.targetSdk, 36, "android.targetSdk");
		if (minSdk < 29) throw 'package.json\'s "helder": {"android": {"minSdk": $minSdk}}: 29 is the lowest (Android 10: Bionic\'s ELF TLS)';
		var o:ApkOptions = {
			id: id,
			label: field(config, "label") ?? name,
			versionCode: int(config?.version, 1, "version"),
			versionName: field(config, "versionName") ?? "1.0",
			minSdk: minSdk,
			targetSdk: targetSdk,
			permissions: permissions,
			orientation: orientation(config),
			services: [],
			links: links(config),
		};
		if (a?.cleartext == true) o.cleartext = true;
		if (fullscreen(config)) o.fullscreen = true;
		return o;
	}

	// the iOS bundle's: its id, label, versions, minimum version, entitlements' file (null: none)
	public static function ios(name:String, config:Dynamic):IosOptions {
		var i:Dynamic = config?.ios;
		var id = field(i, "id") ?? field(config, "id") ?? "org.helder." + ~/[^a-zA-Z0-9-]/g.replace(name, "-");
		if (!Bundle.validId(id)) throw 'package.json\'s "helder": {"id": "$id"} is not a bundle id (a.b.c: letters, digits, -)';
		var min = i?.minVersion == null ? "15.0" : Std.string(i.minVersion);
		if (!~/^[0-9]+\.[0-9]+$/.match(min)) throw 'package.json\'s "helder": {"ios": {"minVersion": "$min"}}: a version, major.minor (15.0)';
		return {
			id: id,
			label: field(config, "label") ?? name,
			version: Std.string(int(config?.version, 1, "version")),
			versionName: field(config, "versionName") ?? "1.0",
			minVersion: min,
			entitlements: i?.entitlements == null ? null : Std.string(i.entitlements),
			signing: i?.signing,
			sdk: i?.sdk,
			nonExemptEncryption: i?.nonExemptEncryption,
			privacy: i?.privacy,
			infoPlist: i?.infoPlist,
			usage: i?.usage,
			orientation: orientation(config),
			fullscreen: fullscreen(config),
		};
	}

	// the deep links (the manifest's "links"); null: none
	public static function links(config:Dynamic):Null<helder.tools.pack.android.Apk.Links> {
		var l:Dynamic = config?.links;
		var schemes:Array<String> = (l?.schemes : Null<Array<String>>) ?? [], domains:Array<String> = (l?.domains : Null<Array<String>>) ?? [];
		return schemes.length == 0 && domains.length == 0 ? null : {schemes: schemes, domains: domains};
	}

	// the build's defines of the app's options: helder.fullscreen
	public static function defines(config:Dynamic):Array<String>
		return fullscreen(config) ? ["-D", "helder.fullscreen"] : [];

	// "portrait", "landscape" or "any"
	static function orientation(config:Dynamic):String {
		var o = field(config, "orientation") ?? "any";
		if (o != "portrait" && o != "landscape" && o != "any") throw 'package.json\'s "helder": {"orientation": "$o"}: portrait, landscape or any';
		return o;
	}

	static function fullscreen(config:Dynamic):Bool {
		var f:Dynamic = config == null ? null : Reflect.field(config, "fullscreen");
		if (f != null && f != true && f != false) throw 'package.json\'s "helder": {"fullscreen": $f}: true or false';
		return f == true;
	}

	// Play Console's license key (Monetization setup: base64 RSA), which
	// helder.store verifies purchases with; null: none, never verified
	public static function licenseKey(config:Dynamic):Null<String> {
		var k:Dynamic = config?.android?.licenseKey;
		if (k == null) return null;
		var key = ~/\s/g.replace(Std.string(k), "");
		if (!~/^[A-Za-z0-9+\/]+=*$/.match(key)) throw 'package.json\'s "helder": {"android": {"licenseKey"}}: Play Console\'s base64 key';
		return key;
	}

	// the debug key's file: HELDER_ANDROID_KEY, else package.json's
	// "android": {"key"} (from the project's directory), else in helder's cache
	public static function androidKey(config:Dynamic, root:String, cache:String, env:Null<String>):String {
		if (env != null && env != "") return env;
		var k:Dynamic = config?.android?.key;
		if (k != null) return haxe.io.Path.isAbsolute(Std.string(k)) || root == "." ? Std.string(k) : '$root/$k';
		return '$cache/android/debug-key';
	}

	// a name as an id's last part: lower case, letters, digits and _, starting with a letter
	static function androidName(name:String):String {
		var n = ~/[^a-z0-9_]/g.replace(name.toLowerCase(), "_");
		return ~/^[a-z]/.match(n) ? n : "app_" + n;
	}

	static function field(config:Dynamic, key:String):Null<String> {
		var v:Dynamic = config == null ? null : Reflect.field(config, key);
		return v == null ? null : Std.string(v);
	}

	static function int(v:Dynamic, def:Int, what:String):Int {
		if (v == null) return def;
		var n = Std.parseInt(Std.string(v));
		if (n == null || n < 1) throw 'package.json\'s "helder": $what: a whole number from 1, not $v';
		return n;
	}
}

typedef IosOptions = {
	id:String,
	label:String,
	version:String,
	versionName:String,
	minVersion:String,
	entitlements:Null<String>,
	// the manifest's signing identity's files ({certificate, key, profile}), its SDK's values (Ios.SDK's names),
	// ITSAppUsesNonExemptEncryption, PrivacyInfo.xcprivacy's API reasons ({category: [reason]}): null when not given
	signing:Null<{?certificate:String, ?key:String, ?profile:String}>,
	sdk:Null<Dynamic<String>>,
	nonExemptEncryption:Null<Bool>,
	privacy:Null<Dynamic<Array<String>>>,
	// Info.plist's keys over helder's (JSON's values: strings, booleans, integers, arrays, objects); null: none
	infoPlist:Null<Dynamic>,
	// why the app asks for each permission (camera, microphone, photos, location, faceid): Info.plist's usage strings; null: none given
	usage:Null<Dynamic<String>>,
	// "portrait", "landscape" or "any"; the status bar hidden
	orientation:String,
	fullscreen:Bool,
}
