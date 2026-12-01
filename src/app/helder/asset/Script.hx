package helder.asset;

import helder.async.Task;
import helder.asset.Strings;

// helder.asset's functions for TypeScript programs (helder/app): a file's
// handle by kind (definitions: ScriptAssets), loaded(asset) a promise of its value

@:typescript
function image(path:String, ?file:String):Asset<helder.image.Image>
	return helder.asset.ScriptAssets.image(path, file);

@:typescript
function font(path:String, ?file:String):Asset<helder.text.FontFile>
	return helder.asset.ScriptAssets.font(path, file);

@:typescript
function sound(path:String, ?file:String):Asset<haxe.io.Bytes>
	return helder.asset.ScriptAssets.sound(path, file);

@:typescript
function bytes(path:String, ?file:String):Asset<haxe.io.Bytes>
	return helder.asset.ScriptAssets.bytes(path, file);

@:typescript
function loaded<T>(asset:Asset<T>):Task<T>
	return helder.asset.ScriptAssets.loaded(asset);

@:typescript
function ready<T>(asset:Asset<T>):Bool
	return helder.asset.ScriptAssets.ready(asset);

@:definition
@:typescript.type("(path: string) => Strings")
@:typescript
function strings(path:String, ?compiled:String):Strings
	return helder.asset.ScriptAssets.strings(path, compiled);
