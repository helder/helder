package helder.web;

import helder.web.async.http.Client.RequestOptions;

// What a program calls itself: navigator.userAgent, and the User-Agent header
// of fetch and XMLHttpRequest. Where a program sets its own (apps/browser),
// every other request has it too (a page, its files, a WebSocket).
class UserAgent {
	public static var own:Null<String> = null;

	public static inline function text():String return own ?? "Mozilla/5.0 (helder)";

	#if (target.name == "hxmc" || macro)
	// What sites know a Chromium browser by (its system and version as Chrome
	// itself rounds them), then the program's own name, as Edge and Opera have it.
	public static function compatible(product:String):String {
		var system = #if macro "" #else switch hxmc.Platform.os() {
			case 2: "Windows NT 10.0; Win64; x64";
			case 1: "Macintosh; Intel Mac OS X 10_15_7";
			case _: "X11; Linux x86_64";
		} #end;
		return 'Mozilla/5.0 ($system) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/$CHROME.0.0.0 Safari/537.36 $product';
	}

	// (Chrome's stable version: sites turn away ones a year or more behind)
	static inline var CHROME = 158;

	#end

	// A request's options with the program's own name, unless they have one.
	public static function named(options:Null<RequestOptions>):Null<RequestOptions> {
		if (own == null) return options;
		var list = if (options?.headerList != null) options.headerList.copy() else [for (k => v in options?.headers ?? new Map<String, String>()) [k, v]];
		for (h in list) if (h[0].toLowerCase() == "user-agent") return options;
		list.push(["User-Agent", own]);
		return {
			method: options?.method,
			headerList: list,
			body: options?.body,
			text: options?.text,
			contentType: options?.contentType,
			followRedirects: options?.followRedirects,
			ca: options?.ca,
			kind: options?.kind,
			credentials: options?.credentials
		};
	}
}
