import type { SpawnSyncReturns } from "node:child_process";

export interface VlamRunOptions {
	args?: string[];
	flags?: string[];
	cwd?: string;
	env?: NodeJS.ProcessEnv;
}

export function resolveBinary(): string;
export function runFile(filePath: string, options?: VlamRunOptions): SpawnSyncReturns<string>;
export function evalCode(code: string, options?: Omit<VlamRunOptions, "args">): SpawnSyncReturns<string>;
