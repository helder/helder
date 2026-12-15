#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { resolveBinary } from "./index.mjs";

const bin = resolveBinary();
const res = spawnSync(bin, process.argv.slice(2), { stdio: "inherit" });
if (res.error) {
	console.error(`vlam: failed to launch ${bin}: ${res.error.message}`);
	process.exit(1);
}
if (res.signal) {
	process.kill(process.pid, res.signal);
}
process.exit(res.status ?? 0);
