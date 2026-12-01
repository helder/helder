package helder.async;


// helder.async's function for TypeScript programs (helder/core)

@:typescript
function delay(seconds:Float):Task<Any>
	return helder.async.Tasks.delay(seconds);
