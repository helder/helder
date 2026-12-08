package helder.app.os;

import helder.core.Seal;

@:typescript
typedef Place = {kind:PlaceKind, name:String, path:String};

@:typescript
enum abstract PlaceKind(String) {
	var Home = "Home";
	var Desktop = "Desktop";
	var Documents = "Documents";
	var Downloads = "Downloads";
	var Pictures = "Pictures";
	var Movies = "Movies";
	var Music = "Music";
}

@:typescript
typedef Volume = {name:String, path:String, total:Float, free:Float, removable:Bool, network:Bool, root:Bool};

// Existing user folders, and mounted volumes a file browser can show.
@:typescript
class Places {
	@:typescript public static function user():Array<Place> {
		Seal.check("helder.app.os.Places.user()");
		return #if helder.headless []
		#elseif (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64") helder.platform.apple.MacPlaces.user()
		#elseif (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")) helder.platform.windows.WinPlaces.user()
		#elseif (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64") helder.platform.linux.LinuxPlaces.user()
		#else [] #end;
	}

	// The system volume first; capacities in bytes (zero when unknown).
	@:typescript public static function volumes():Array<Volume> {
		Seal.check("helder.app.os.Places.volumes()");
		return #if helder.headless []
		#elseif (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64") helder.platform.apple.MacPlaces.volumes()
		#elseif (hxmc.target == "windows-x86_64" || hxmc.target == "windows-arm64" || (!hxmc.target && helder.os == "windows")) helder.platform.windows.WinPlaces.volumes()
		#elseif (hxmc.target == "linux-x86_64" || hxmc.target == "linux-arm64") helder.platform.linux.LinuxPlaces.volumes()
		#else [] #end;
	}

	@:allow(helder.app.os, helder.platform) static final kinds:Array<PlaceKind> = [Home, Desktop, Documents, Downloads, Pictures, Movies, Music];

	#if sys
	@:allow(helder.app.os, helder.platform) static function directory(path:String):Bool
		return try sys.FileSystem.isDirectory(path) catch (_:Dynamic) false;
	#end
}
