package engine;

import helder.web.storage.Storage;

// Lightweight persistent key-value store for Helder Browser preferences & bookmarks.
// Uses Storage.open("helder-browser"), which persists to the OS app-data folder
// in native runs and stays cleanly in memory during --headless test runs.
@:typescript
class BrowserStore {
	static var store:Null<Storage> = null;

	static function open():Storage {
		if (store == null) store = Storage.open("helder-browser");
		return store;
	}

	@:typescript public static function getItem(key:String):Null<String> {
		return open().getItem(key);
	}

	@:typescript public static function setItem(key:String, value:String):Void {
		open().setItem(key, value);
	}
}
