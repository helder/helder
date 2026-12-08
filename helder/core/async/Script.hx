package helder.core.async;


// helder.core.async's function for TypeScript programs (helder/core)

@:typescript
function delay(seconds:Float):Task<Any>
	return helder.core.async.Tasks.delay(seconds);
