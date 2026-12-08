package helder.app.os;

#if (target.name == "hxmc")
import hxmc.Platform;
#end

@:typescript
enum abstract Permission(String) to String {
	var Camera = "camera";
	var Microphone = "microphone";
	var PhotoLibrary = "photos";
	var Location = "location";
	var Notify = "notifications";
}

@:typescript
enum abstract PermissionStatus(String) to String {
	var Granted = "granted";
	var Denied = "denied";
	var Prompt = "prompt";
	var Unsupported = "unsupported";
}

@:typescript
class Permissions {
	// Android's manifest permissions of one (photos: READ_MEDIA_IMAGES from
	// Android 13, READ_EXTERNAL_STORAGE before it; helder.tools.pack.android.Classes
	// puts them in the manifest)
	@:noCompletion public static function android(p:String):Array<String>
		return switch p {
			case "camera": ["CAMERA"];
			case "microphone": ["RECORD_AUDIO"];
			case "photos": ["READ_MEDIA_IMAGES", "READ_EXTERNAL_STORAGE"];
			case "location": ["ACCESS_COARSE_LOCATION", "ACCESS_FINE_LOCATION"];
			case "notifications": ["POST_NOTIFICATIONS"];
			case _: [];
		}

	// whether the app may use p: Prompt when asking would show the system's dialog
	@:typescript public static function status(p:Permission):PermissionStatus {
		#if (target.name == "hxmc" && !helder.headless)
		#if (!helder.os || helder.os == "web") if (Platform.os() == Platform.WASI) return helder.platform.web.WebServices.status(p); #end
		#if (!helder.os || helder.os == "macos" || helder.os == "ios") if (Platform.os() == Platform.MACOS) return helder.platform.apple.Permissions.status(p); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) return helder.platform.android.AndroidPermissions.status(p); #end
		#end
		return p == Notify ? Granted : Unsupported;
	}

	// the system's dialog where status is Prompt, its answer; otherwise the
	// status. What is asked for is declared by the build (Android's
	// manifest, iOS's usage strings: helder.json's ios.usage)
	@:typescript @:helder.permission @:coroutine public static function request(p:Permission):PermissionStatus {
		// (a coroutine's branches are not folded: each target's own, chosen here)
		#if helder.headless
		return status(p);
		#elseif (hxmc.target == "wasm32-wasi")
		return helder.platform.web.WebServices.request(p);
		#elseif (hxmc.target == "macos-arm64" || hxmc.target == "macos-x86_64" || hxmc.target == "ios-arm64" || hxmc.target == "ios-sim-arm64")
		return helder.platform.apple.Permissions.request(p);
		#elseif (hxmc.target == "android-arm64" || hxmc.target == "android-x86_64")
		return helder.platform.android.AndroidPermissions.request(p);
		#else
		return status(p);
		#end
	}
}
