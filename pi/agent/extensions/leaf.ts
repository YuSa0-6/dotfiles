import { statSync } from "node:fs";
import { isAbsolute, resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

export default function leaf(pi: ExtensionAPI) {
	const block = process.env.REX_BLOCK;
	if (!block) return;
	pi.registerCommand("leaf", {
		description: "左半分でブランチ差分を開く: /leaf [review | plan <path> | open <path>]",
		async handler(args, { cwd, mode: ui }) {
			if (ui !== "tui") return;
			args = args.trim();
			const file = /^(plan|open)\s+(.+)$/.exec(args);
			if (args && args !== "review" && !file) throw new Error("使い方: /leaf [review | plan <path> | open <path>]");

			const options = { cwd, timeout: 5000 };
			if (!file) {
				const git = await pi.exec("git", ["rev-parse", "--show-toplevel"], options);
				if (git.code) throw new Error(`Git worktree を確認できません: ${cwd} ${git.stderr.trim()}`);
			}
			const target = file ? resolve(cwd, file[2]) : "--branch";
			if (file && !statSync(target, { throwIfNoEntry: false })?.isFile()) throw new Error(`ファイルがありません: ${target}`);
			const which = await pi.exec("which", ["leaf"], options);
			const bin = which.stdout.trimEnd();
			if (which.code || !isAbsolute(bin)) throw new Error("PATH に leaf が見つかりません");
			const mode = file?.[1] ?? (args || "diff");
			const review = mode === "review" || mode === "plan";
			const result = await pi.exec("rex", ["split", "-b", block, "--split=left", "--ratio", "50", "--focus=false",
				"--shell", "none", "--env", "PATH", "-c", cwd, ...(review ? ["--keep-open"] : []),
				"--", bin, mode, ...(review ? ["--print"] : []), target], { timeout: 15_000 });
			if (result.code) throw new Error(`Rex で Leaf を開けません: ${result.stderr.trim()}`);
		},
	});
}
