package helder.app.os;

#if (target.name == "hxmc")
import hxmc.Platform;
#end

// Local notifications: shown at a time (at), after some seconds (after),
// or now; a tap opens the app and gives onOpen the notification's id,
// those tapped before it was set given when it is. Asking to show them
// is Permissions.request(Notify)'s.
@:typescript
class Notifications {
	@:typescript public static var onOpen(default, set):Null<String->Void> = null;

	static final opened:Array<String> = [];

	// whether it was scheduled (false where the system has none for the app)
	@:typescript public static function schedule(n:{id:String, title:String, ?body:String, ?at:Date, ?after:Float}):Bool {
		var seconds = n.at != null ? (n.at.getTime() - Date.now().getTime()) / 1000 : n.after ?? 0;
		if (seconds < 0) seconds = 0;
		#if (target.name == "hxmc" && !helder.headless)
		#if (!helder.os || helder.os == "web") if (Platform.os() == Platform.WASI) return helder.platform.web.Notifications.schedule(n.id, n.title, n.body ?? "", seconds); #end
		#if (!helder.os || helder.os == "macos" || helder.os == "ios") if (Platform.os() == Platform.MACOS) return helder.platform.apple.AppleNotifications.schedule(n.id, n.title, n.body ?? "", seconds, n.at); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) return helder.platform.android.AndroidNotifications.schedule(n.id, n.title, n.body ?? "", seconds); #end
		#end
		return false;
	}

	@:typescript public static function cancel(id:String) {
		#if (target.name == "hxmc" && !helder.headless)
		#if (!helder.os || helder.os == "web") if (Platform.os() == Platform.WASI) helder.platform.web.Notifications.cancel(id); #end
		#if (!helder.os || helder.os == "macos" || helder.os == "ios") if (Platform.os() == Platform.MACOS) helder.platform.apple.AppleNotifications.cancel(id); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9) helder.platform.android.AndroidNotifications.cancel(id); #end
		#end
	}

	static function set_onOpen(f:Null<String->Void>) {
		onOpen = f;
		#if (target.name == "hxmc" && !helder.headless)
		// (a tap that started the app: told once something listens)
		#if (!helder.os || helder.os == "macos" || helder.os == "ios") if (Platform.os() == Platform.MACOS && f != null) helder.platform.apple.AppleNotifications.listen(); #end
		#if (!helder.os || helder.os == "android") if (Platform.target() >= 9 && f != null) helder.platform.android.AndroidNotifications.listen(); #end
		#end
		if (f != null && opened.length > 0) {
			var ids = opened.copy();
			opened.resize(0);
			for (id in ids) f(id);
		}
		return f;
	}

	@:allow(helder.app.os, helder.platform) static function open(id:String) {
		var f = onOpen;
		if (f == null) {
			opened.push(id);
			return;
		}
		helder.core.async.Errors.guard(() -> {
			f(id);
			helder.app.view.graph.Graph.flush();
		}, "event");
	}
}
