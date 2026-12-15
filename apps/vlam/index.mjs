import { spawnSync } from "node:child_process";
import fs from "node:fs";
import { createRequire } from "node:module";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);

const PLATFORM_PKGS = {
	"darwin-arm64": "@helder.build/vlam-darwin-arm64",
	"darwin-x64": "@helder.build/vlam-darwin-x64",
	"linux-x64": "@helder.build/vlam-linux-x64",
	"linux-arm64": "@helder.build/vlam-linux-arm64",
	"win32-x64": "@helder.build/vlam-win32-x64"
};

export function resolveBinary() {
	if (process.env.VLAM_BIN) return path.resolve(process.env.VLAM_BIN);
	const exe = process.platform === "win32" ? "vlam.exe" : "vlam";
	const localCandidates = [
		path.join(__dirname, "bin", exe),
		path.resolve(__dirname, "../../bin", exe)
	];
	for (const p of localCandidates) {
		if (fs.existsSync(p)) return p;
	}
	const key = `${process.platform}-${process.arch}`;
	const pkg = PLATFORM_PKGS[key];
	if (pkg) {
		try {
			const pkgJson = require.resolve(`${pkg}/package.json`);
			const binPath = path.join(path.dirname(pkgJson), "bin", exe);
			if (fs.existsSync(binPath)) return binPath;
		} catch {}
	}
	throw new Error(
		`vlam native binary not found for ${key}. ` +
		`Install ${pkg ?? "a supported platform package"} or set VLAM_BIN.`
	);
}

export function runFile(filePath, { args = [], flags = [], cwd = process.cwd(), env = process.env } = {}) {
	const bin = resolveBinary();
	return spawnSync(bin, [...flags, filePath, ...args], {
		cwd,
		env,
		encoding: "utf8"
	});
}

export function evalCode(code, { flags = [], cwd = process.cwd(), env = process.env } = {}) {
	const bin = resolveBinary();
	return spawnSync(bin, [...flags, "-e", code], {
		cwd,
		env,
		encoding: "utf8"
	});
}
