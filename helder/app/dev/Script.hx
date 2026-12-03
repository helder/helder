package helder.app.dev;

// helder.app.dev's function for TypeScript programs (helder/app): keep(key,
// () => initial), a value kept across a reload (a definition: Slot)

@:typescript
function keep<T>(key:String, init:() -> T):T
	return helder.core.dev.Slot.keep(key, init);
