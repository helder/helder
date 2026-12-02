package helder.app.os;

// helder.app.os's functions for TypeScript programs (helder/app): the program's
// arguments and environment, Sys's

@:typescript
function args():Array<String>
	return Sys.args();

@:typescript
function env(name:String):Null<String>
	return Sys.getEnv(name);
