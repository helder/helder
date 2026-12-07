package engine;

import haxe.Json;
import helder.core.async.Async;

using StringTools;

typedef UpdateState = {
	var status:String;
	var currentVersion:String;
	var currentSha:String;
	var latestVersion:String;
	var latestSha:String;
	var downloadUrl:String;
	var notesUrl:String;
	var sha256:String;
	var error:String;
}

// Non-blocking boot & on-demand SHA update checker against the alpha release manifest.
@:typescript
class UpdateChecker {
	static inline var DEFAULT_MANIFEST_URL = "https://github.com/helder/helder/releases/download/alpha/latest.json";

	static var bootScheduled:Bool = false;
	static var checking:Bool = false;
	static final listeners:Array<UpdateState->Void> = [];

	static var currentState:UpdateState = {
		status: "idle",
		currentVersion: BuildInfo.version(),
		currentSha: BuildInfo.sha(),
		latestVersion: "",
		latestSha: "",
		downloadUrl: "",
		notesUrl: "",
		sha256: "",
		error: ""
	};

	static function manifestUrl():String {
		var overrideUrl = Sys.getEnv("HELDER_UPDATE_URL");
		return (overrideUrl != null && overrideUrl.trim() != "") ? overrideUrl.trim() : DEFAULT_MANIFEST_URL;
	}

	@:typescript public static function state():UpdateState {
		return copyState(currentState);
	}

	@:typescript public static function subscribe(cb:UpdateState->Void):Void {
		if (cb != null) listeners.push(cb);
	}

	@:typescript public static function checkOnBoot():Void {
		if (BuildInfo.isHeadless()) return;
		if (bootScheduled) return;
		bootScheduled = true;
		Async.launch(_ -> {
			Async.delay(1.5);
			runCheck(true);
		});
	}

	@:typescript public static function checkNow():Void {
		if (checking) return;
		currentState.status = "checking";
		currentState.error = "";
		notify();
		Async.launch(_ -> {
			runCheck(false);
		});
	}

	@:coroutine static function runCheck(silent:Bool):Void {
		if (checking) return;
		checking = true;
		try {
			var url = manifestUrl();
			var res = SitePool.shared.network.fetchAsync(url, "update", true);
			if (res == null || !res.ok || res.bytes == null || res.bytes.length == 0) {
				if (silent) {
					currentState.status = "idle";
					currentState.error = "";
				} else {
					currentState.status = "error";
					currentState.error = (res != null && res.err != "") ? res.err : "Could not reach update server";
				}
				checking = false;
				notify();
				return;
			}

			var parsed:Dynamic = try Json.parse(res.bytes.toString()) catch (_:Dynamic) null;
			if (parsed == null) {
				if (silent) {
					currentState.status = "idle";
					currentState.error = "";
				} else {
					currentState.status = "error";
					currentState.error = "Invalid update manifest";
				}
				checking = false;
				notify();
				return;
			}

			var latestVer:String = parsed.version != null ? Std.string(parsed.version).trim() : "";
			var latestSha:String = parsed.sha != null ? Std.string(parsed.sha).trim() : "";
			var notesUrl:String = parsed.notesUrl != null ? Std.string(parsed.notesUrl).trim() : "";
			var downloadUrl = "";
			var sha256 = "";

			var assets:Dynamic = parsed.assets;
			if (assets != null) {
				var plat = BuildInfo.platform();
				var asset:Dynamic = Reflect.field(assets, plat);
				if (asset != null) {
					if (asset.url != null) downloadUrl = Std.string(asset.url).trim();
					if (asset.sha256 != null) sha256 = Std.string(asset.sha256).trim();
				}
			}

			currentState.currentVersion = BuildInfo.version();
			currentState.currentSha = BuildInfo.sha();
			currentState.latestVersion = latestVer;
			currentState.latestSha = latestSha;
			currentState.downloadUrl = downloadUrl;
			currentState.notesUrl = notesUrl;
			currentState.sha256 = sha256;
			currentState.error = "";

			var curSha = BuildInfo.sha();
			var hasUpdate = if (silent) {
				latestSha != "" && curSha != "dev" && latestSha != curSha;
			} else {
				latestSha != "" && latestSha != curSha;
			};

			currentState.status = hasUpdate ? "available" : "up-to-date";
		} catch (e:Dynamic) {
			if (silent) {
				currentState.status = "idle";
				currentState.error = "";
			} else {
				currentState.status = "error";
				currentState.error = Std.string(e);
			}
		}
		checking = false;
		notify();
	}

	static function notify():Void {
		var snap = copyState(currentState);
		for (cb in listeners.copy()) {
			try cb(snap) catch (_:Dynamic) {}
		}
	}

	static inline function copyState(s:UpdateState):UpdateState {
		return {
			status: s.status,
			currentVersion: s.currentVersion,
			currentSha: s.currentSha,
			latestVersion: s.latestVersion,
			latestSha: s.latestSha,
			downloadUrl: s.downloadUrl,
			notesUrl: s.notesUrl,
			sha256: s.sha256,
			error: s.error
		};
	}
}
