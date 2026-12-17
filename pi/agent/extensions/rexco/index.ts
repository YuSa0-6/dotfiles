import { statSync } from "node:fs";
import { isAbsolute, resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { attention } from "./attention.ts";
import { watchRexco } from "./rexco.ts";

export default function rexco(pi: ExtensionAPI) {
	const block = process.env.REX_BLOCK;
	if (!block) return;
	let lifetime = new AbortController();
	let watches: ReturnType<typeof watchRexco> | undefined;
	pi.on("session_start", (_, ctx) => {
		if (ctx.mode !== "tui") return;
		const inbox = attention(pi, ctx);
		watches = watchRexco(pi, ctx, inbox, block);
		pi.on("session_shutdown", () => { lifetime.abort(); watches?.clear(); inbox.stop(); });
		pi.on("session_tree", () => {
			lifetime.abort();
			lifetime = new AbortController();
			watches?.restore();
		});
	});
	pi.registerCommand("leaf", {
		description: "左半分でブランチ差分を開く: /leaf [review | plan <path> | open <path>]",
		async handler(args, ctx) {
			const currentWatches = watches;
			if (!currentWatches) return;
			args = args.trim();
			const file = /^(plan|open)\s+(.+)$/.exec(args);
			if (args && args !== "review" && !file) throw new Error("使い方: /leaf [review | plan <path> | open <path>]");
			const { signal } = lifetime;
			const current = `現在  ${ctx.cwd}`;
			const choices = new Map([[current, { cwd: ctx.cwd, verify: async () => true }]]);
			for (const run of currentWatches.runs.values()) {
				const cwd = await currentWatches.worktree(run, signal);
				if (signal.aborted) return;
				if (!cwd) continue;
				choices.set(run.task + "  " + cwd, { cwd, verify: async () => await currentWatches.worktree(run, signal) === cwd });
			}
			const choice = choices.size === 1 ? current : await ctx.ui.select("Leaf で開く場所", [...choices.keys()], { signal });
			const selected = choice && choices.get(choice);
			if (!selected || signal.aborted) return;
			const { cwd } = selected;
			if (!await selected.verify()) throw new Error("worktree を確認できません");

			const options = { cwd, signal, timeout: 5000 };
			if (!file) {
				const git = await pi.exec("git", ["rev-parse", "--show-toplevel"], options);
				if (git.code && !signal.aborted)
					throw new Error(`Git worktree を確認できません: ${cwd} ${git.stderr.trim()}`);
			}
			if (signal.aborted) return;
			const target = file ? resolve(cwd, file[2]) : "--branch";
			if (file && !statSync(target, { throwIfNoEntry: false })?.isFile()) throw new Error(`ファイルがありません: ${target}`);
			const which = await pi.exec("which", ["leaf"], options);
			if (signal.aborted) return;
			const leaf = which.stdout.trimEnd();
			if (which.code || !isAbsolute(leaf)) throw new Error("PATH に leaf が見つかりません");
			const mode = file?.[1] ?? (args || "diff");
			const review = mode === "review" || mode === "plan";
			if (!await selected.verify()) throw new Error("worktree が変更されました");
			if (signal.aborted) return;
			const result = await pi.exec("rex", ["split", "-b", block, "--split=left", "--ratio", "50", "--focus=false",
				"--shell", "none", "--env", "PATH", "-c", cwd, ...(review ? ["--keep-open"] : []),
				"--", leaf, mode, ...(review ? ["--print"] : []), target], { signal, timeout: 15_000 });
			if (result.code && !signal.aborted) throw new Error(`Rex で Leaf を開けません: ${result.stderr.trim()}`);
		},
	});
}
