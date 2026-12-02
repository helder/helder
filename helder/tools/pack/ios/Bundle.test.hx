package helder.tools.pack.ios;

import haxe.io.Bytes;
import helder.tools.pack.Zip;
import helder.tools.pack.ios.Plist;
import helder.tools.test.Test;

// The iOS bundle's files (Bundle, Plist): Info.plist read back, its keys as
// CoreFoundation sorts them, CodeResources' hashes, the .ipa's layout and modes
function tests() {
	final info = Bundle.infoPlist("Hello", "org.example.hello", "Hello & Co", "3", "1.2", "15.0", true);
	final dict = (v:PValue) -> switch v {
		case PDict(d): d;
		case _: throw "not a dictionary";
	};

	test("Info.plist: an XML property list, read back", () -> {
		var d = dict(Plist.parse(info.toString()));
		equals(d.get("CFBundleExecutable"), PString("Hello"));
		equals(d.get("CFBundleIdentifier"), PString("org.example.hello"));
		equals(d.get("CFBundleDisplayName"), PString("Hello & Co"));
		equals(d.get("CFBundleVersion"), PString("3"));
		equals(d.get("CFBundleShortVersionString"), PString("1.2"));
		equals(d.get("CFBundlePackageType"), PString("APPL"));
		equals(d.get("MinimumOSVersion"), PString("15.0"));
		equals(d.get("UILaunchScreen"), PDict(new Map()));
		equals(d.get("LSRequiresIPhoneOS"), PBool(true));
		equals(d.get("UIDeviceFamily"), PArray([PInt(1), PInt(2)]));
		// (the simulator's platform; a device's iPhoneOS)
		equals(d.get("CFBundleSupportedPlatforms"), PArray([PString("iPhoneSimulator")]));
		equals(d.get("DTPlatformName"), PString("iphonesimulator"));
		var device = dict(Plist.parse(Bundle.infoPlist("Hello", "org.example.hello", "Hello", "1", "1.0", "16.0", false).toString()));
		equals(device.get("DTPlatformName"), PString("iphoneos"));
		equals(device.get("CFBundleSupportedPlatforms"), PArray([PString("iPhoneOS")]));
	});
	test("Info.plist: the orientations and the status bar of the app's options", () -> {
		final o = (names:Array<String>) -> PArray([for (n in names) PString("UIInterfaceOrientation" + n)]);
		var any = dict(Plist.parse(info.toString()));
		equals(any.get("UISupportedInterfaceOrientations"), o(["Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight"]));
		equals(any.get("UISupportedInterfaceOrientations~ipad"), o(["Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight"]));
		equals([any.get("UIRequiresFullScreen"), any.get("UIStatusBarHidden")], [null, null]);
		var portrait = dict(Plist.parse(Bundle.infoPlist("Hello", "org.example.hello", "Hello", "1", "1.0", "15.0", true, "portrait", true).toString()));
		equals(portrait.get("UISupportedInterfaceOrientations"), o(["Portrait"]));
		equals(portrait.get("UISupportedInterfaceOrientations~ipad"), o(["Portrait", "PortraitUpsideDown"]));
		equals([portrait.get("UIRequiresFullScreen"), portrait.get("UIStatusBarHidden")], [PBool(true), PBool(true)]);
		var landscape = dict(Plist.parse(Bundle.infoPlist("Hello", "org.example.hello", "Hello", "1", "1.0", "15.0", true, "landscape").toString()));
		equals(landscape.get("UISupportedInterfaceOrientations"), o(["LandscapeLeft", "LandscapeRight"]));
		equals(landscape.get("UISupportedInterfaceOrientations~ipad"), o(["LandscapeLeft", "LandscapeRight"]));
		equals([landscape.get("UIRequiresFullScreen"), landscape.get("UIStatusBarHidden")], [PBool(true), null]);
	});
	test("keys sorted, text escaped: the same values, the same bytes", () -> {
		var s = info.toString();
		assert(s.indexOf("<key>CFBundleDevelopmentRegion</key>") < s.indexOf("<key>CFBundleDisplayName</key>"));
		assert(s.indexOf("<key>UISupportedInterfaceOrientations</key>") < s.indexOf("<key>UISupportedInterfaceOrientations~ipad</key>"));
		assert(s.indexOf("<string>Hello &amp; Co</string>") > 0);
		equals(Bundle.infoPlist("Hello", "org.example.hello", "Hello & Co", "3", "1.2", "15.0", true).compare(info), 0);
		assert(s.indexOf('<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"') > 0);
	});
	test("a property list's values round trip", () -> {
		var v = PDict(["a" => PArray([]), "b" => PData(Bytes.ofHex("00ff10")), "c" => PBool(false), "d" => PInt(-3), "e" => PDict(new Map())]);
		equals(Plist.parse(Plist.xml(v).toString()), v);
	});
	test("CodeResources: Info.plist's SHA-1 in files, codesign's rules", () -> {
		var d = dict(Plist.parse(Bundle.codeResources(["Info.plist" => info]).toString()));
		equals(dict(d.get("files")).get("Info.plist"), PData(haxe.crypto.Sha1.make(info)));
		// (files2 leaves Info.plist out: the signature binds it)
		equals([for (k in dict(d.get("files2")).keys()) k], []);
		equals(dict(d.get("rules2")).get("^Info\\.plist$"), PDict(["omit" => PBool(true), "weight" => PInt(20)]));
		var more = dict(Plist.parse(Bundle.codeResources(["Info.plist" => info, "assets/a.png" => Bytes.ofString("png")]).toString()));
		equals(dict(more.get("files2")).get("assets/a.png"),
			PDict(["hash" => PData(haxe.crypto.Sha1.make(Bytes.ofString("png"))), "hash2" => PData(haxe.crypto.Sha256.make(Bytes.ofString("png")))]));
	});
	test("the .ipa: Payload/<name>.app/, stored, the executable 0755", () -> {
		var res = Bundle.codeResources(["Info.plist" => info]);
		var es = Zip.read(Bundle.ipa("Hello", Bytes.ofString("exe"), info, res));
		equals([for (e in es) e.name], ["Payload/Hello.app/Hello", "Payload/Hello.app/Info.plist", "Payload/Hello.app/_CodeSignature/CodeResources"]);
		equals([for (e in es) e.mode], [0x1ed, 0x1a4, 0x1a4]);
		equals(es[1].data.compare(info), 0);
	});
	test("usage strings: the permissions asked for without one, Info.plist's keys", () -> {
		equals(Bundle.missingUsage(["camera", "notifications", "photos"], ["camera"]), ["photos"]);
		equals(Bundle.missingUsage(["notifications"], []), []);
		var keys = Bundle.serviceKeys("org.example.app", {camera: "Scans receipts.", nothing: "x"}, ["myapp"]);
		equals([for (k in keys.keys()) k].length, 2);
		equals(Std.string(keys.get("NSCameraUsageDescription")), Std.string(PString("Scans receipts.")));
		equals(Plist.xml(PDict(["u" => keys.get("CFBundleURLTypes")])).toString().indexOf("<string>myapp</string>") > 0, true);
		equals([for (k in Bundle.serviceKeys("a.b", null, []).keys()) k], []);
		// (Face ID's: Biometrics.verify)
		equals(Bundle.missingUsage(["faceid", "camera"], ["camera"]), ["faceid"]);
		equals(Std.string(Bundle.serviceKeys("a.b", {faceid: "Unlocks notes."}, []).get("NSFaceIDUsageDescription")), Std.string(PString("Unlocks notes.")));
	});
	test("keys by use: set in a written Info.plist, CodeResources' hash of it", () -> {
		var dir = sys.FileSystem.absolutePath("bin/test-bundle-keys");
		if (!sys.FileSystem.exists(dir)) sys.FileSystem.createDirectory(dir);
		sys.io.File.saveBytes('$dir/Info.plist', info);
		sys.io.File.saveBytes('$dir/CodeResources', Bundle.codeResources(["Info.plist" => info]));
		equals(Bundle.addKeys('$dir/Info.plist', '$dir/CodeResources', ["UIFileSharingEnabled", "LSSupportsOpeningDocumentsInPlace"]), true);
		var written = sys.io.File.getBytes('$dir/Info.plist');
		var d = dict(Plist.parse(written.toString()));
		equals([d.get("UIFileSharingEnabled"), d.get("LSSupportsOpeningDocumentsInPlace")], [PBool(true), PBool(true)]);
		equals(d.get("CFBundleIdentifier"), PString("org.example.hello"));
		var res = dict(Plist.parse(sys.io.File.getContent('$dir/CodeResources')));
		equals(dict(res.get("files")).get("Info.plist"), PData(haxe.crypto.Sha1.make(written)));
		// (none new: the files left as they are)
		equals(Bundle.addKeys('$dir/Info.plist', '$dir/CodeResources', ["UIFileSharingEnabled"]), false);
	});
	test("a bundle id: reverse DNS", () -> {
		assert(Bundle.validId("org.example.hello-world"));
		assert(!Bundle.validId("hello"));
		assert(!Bundle.validId("org.example.hello_world"));
	});
}
