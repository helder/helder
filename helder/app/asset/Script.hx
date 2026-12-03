package helder.app.asset;

import helder.core.async.Task;
import helder.app.asset.Strings;

// helder.app.asset's functions for TypeScript programs (helder/app): a file's
// handle by kind (definitions: ScriptAssets), loaded(asset) a promise of its value

@:typescript
function image(path:String, ?file:String):Asset<helder.web.image.Image>
	return helder.app.asset.ScriptAssets.image(path, file);

@:typescript
function font(path:String, ?file:String):Asset<helder.engine.text.FontFile>
	return helder.app.asset.ScriptAssets.font(path, file);

@:typescript
function sound(path:String, ?file:String):Asset<haxe.io.Bytes>
	return helder.app.asset.ScriptAssets.sound(path, file);

@:typescript
function bytes(path:String, ?file:String):Asset<haxe.io.Bytes>
	return helder.app.asset.ScriptAssets.bytes(path, file);

@:typescript
function loaded<T>(asset:Asset<T>):Task<T>
	return helder.app.asset.ScriptAssets.loaded(asset);

@:typescript
function ready<T>(asset:Asset<T>):Bool
	return helder.app.asset.ScriptAssets.ready(asset);

@:definition
@:typescript.type("(path: string) => import('./Strings.hx').Strings")
@:typescript
function strings(path:String, ?compiled:String):Strings
	return helder.app.asset.ScriptAssets.strings(path, compiled);
