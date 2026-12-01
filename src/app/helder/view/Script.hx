package helder.view;

import helder.view.graph.*;
import helder.view.Flow;

// helder.view's functions for TypeScript programs (helder/app): signals and
// the flow components, as Graph and Flow have them (render and insert are
// Render's, macros)

// a signal holding value: what it reads, read back as written
@:typescript
function signal<T>(@:typescript.type("T extends Function ? never : T") value:T):Signal<T>
	return helder.view.graph.Graph.signalValue(value);

@:typescript
function memo<T>(fn:Compute<T>, ?options:NodeOptions<T>):Memo<T>
	return helder.view.graph.Graph.memo(fn, options);

@:typescript
function effect<T>(compute:Compute<T>, apply:Apply<T>, ?error:Dynamic->Void):Void
	helder.view.graph.Graph.effect(compute, apply, error);

@:typescript
function renderEffect<T>(compute:Compute<T>, apply:Apply<T>, ?error:Dynamic->Void):Void
	helder.view.graph.Graph.renderEffect(compute, apply, error);

@:typescript
function flush():Void
	helder.view.graph.Scheduler.flush();

@:typescript
function untrack<T>(fn:Void->T):T
	return helder.view.graph.Graph.untrack(fn);

@:typescript
function root<T>(fn:(dispose:Void->Void)->T):T
	return helder.view.graph.Graph.root(fn);

@:typescript
function onCleanup(fn:Void->Void):Void
	helder.view.graph.Graph.onCleanup(fn);

@:typescript
function onSettled(fn:Void->Void):Void
	helder.view.graph.Graph.onSettled(fn);

@:typescript
function isPending(fn:Void->Any):Bool
	return helder.view.graph.Graph.isPending(fn);

@:typescript
function For<T>(props:ForProps<T>):Any
	return helder.view.Flow.For(props);

@:typescript
function Repeat(props:{count:Read<Int>, children:Int->Any}):Any
	return helder.view.Flow.Repeat(props);

@:typescript
function Show<T>(props:{when:Read<T>, ?fallback:Any, ?children:haxe.extern.EitherType<Any, Read<T>->Any>}):Any
	return helder.view.Flow.Show(props);

@:typescript
function Switch(props:{?fallback:Any, ?children:Any}):Any
	return helder.view.Flow.Switch(props);

@:typescript
function Match<T>(props:{when:Read<T>, ?children:Any}):Any
	return helder.view.Flow.Match(props);

@:typescript
function Loading(props:{?fallback:Any, ?children:Any}):Any
	return helder.view.Flow.Loading(props);

@:typescript
function Errored(props:{fallback:(error:Dynamic, reset:Void->Void)->Any, ?children:Any}):Any
	return helder.view.Flow.Errored(props);
