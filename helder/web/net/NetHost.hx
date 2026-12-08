package helder.web.net;

import helder.core.async.Task;
import helder.core.url.Url;
import helder.web.net.WebSocketClient;

// Who makes a program's connections where it may make none itself (Client.host
// its requests): a browser's content process asks the browser
interface NetHost {
	function events(url:Url, headers:Array<Array<String>>):Task<HttpStream>;
	function socket(url:Url, ?options:WebSocketOptions):Task<WebSocketClient>;
}

class NetHosts {
	public static var current:Null<NetHost> = null;
}
