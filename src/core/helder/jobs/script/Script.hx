package helder.jobs.script;


// helder.jobs' function for TypeScript programs (helder/core): job(f) (a
// definition: its calls are compiled, Job.of is never called)

@:typescript
function job<In, Out>(f:In->Out):Job<In, Out>
	return helder.jobs.script.Job.of(f);
