package helder.app.os;

// helder.app.os's functions for TypeScript programs (helder/app): the program's
// arguments and environment, Sys's

@:typescript
function args():Array<String>
	return Sys.args();

@:typescript
function env(name:String):Null<String>
	return Sys.getEnv(name);

@:typescript
function openUrl(url:String):Void {
	#if (target.name == "hxmc" && hxmc.target != "wasm32-wasi")
	var cmd = switch hxmc.Platform.os() {
		case 1: {bin: "open", args: [url]};
		case 2: {bin: "cmd", args: ["/c", "start", "", url]};
		case _: {bin: "xdg-open", args: [url]};
	};
	try {
		var p = new helder.core.async.Process(cmd.bin, cmd.args);
		p.closeStdin();
	} catch (_:Dynamic) {}
	#end
}
