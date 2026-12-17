import { resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

const query = `query($id: ID!) {
  node(id: $id) { ... on PullRequest {
    state headRefName
    reviewThreads(last: 100) { nodes {
      isResolved comments(last: 1) { nodes { id updatedAt viewerDidAuthor } }
    } }
    statusCheckRollup { contexts(first: 100) { nodes {
      ... on CheckRun { id conclusion completedAt }
      ... on StatusContext { id state updatedAt }
    } } }
  } }
}`;

type Comment = { id: string; updatedAt: string; viewerDidAuthor: boolean };
type Check = { id: string } & ({ conclusion: string | null; completedAt: string } | { state: string; updatedAt: string });
type PullRequest = {
	state: string;
	headRefName: string;
	reviewThreads: { nodes: { isResolved: boolean; comments: { nodes: Comment[] } }[] };
	statusCheckRollup: { contexts: { nodes: Check[] } } | null;
};

export default function watchPullRequest(pi: ExtensionAPI) {
	let active: AbortController | undefined;

	pi.on("session_shutdown", stop);
	pi.on("session_tree", stop);
	pi.registerCommand("unwatch-pr", { description: "PR の監視を停止する", handler: async (_, ctx) => stop(_, ctx) });
	pi.registerTool({
		name: "watch_pr",
		label: "Watch PR",
		description: "When asked to monitor a PR, start watching the current branch's open GitHub PR for unresolved review threads and CI failures. One watch per session. Stop with /unwatch-pr.",
		parameters: Type.Object({ cwd: Type.Optional(Type.String({ description: "PR worktree directory (defaults to session cwd)" })) }),
		async execute(_id, { cwd }, signal, _update, ctx) {
			if (!ctx.hasUI) throw new Error("PR watch requires a live Pi session.");
			if (active) throw new Error("Already watching a PR. Stop with /unwatch-pr first.");
			const controller = new AbortController();
			active = controller;
			const dir = resolve(ctx.cwd, cwd ?? ".");
			const seen = new Set<string>();
			const start = signal ? AbortSignal.any([signal, controller.signal]) : controller.signal;
			try {
				const { id, number } = JSON.parse(await run("gh", ["pr", "view", "--json", "id,number"], start));
				const label = `PR #${number}`;
				const current = await check(start);
				if (!current) throw new Error("No open PR on this branch.");
				ctx.ui.setStatus("watch-pr", `${label} 監視中`);
				void monitor();
				return { content: [{ type: "text", text: `Watching ${label}. ${current.join(" / ")}`.trim() }], details: undefined };

				async function monitor() {
					let errors = 0;
					while (await delay(30_000, true, { signal: controller.signal, ref: false }).catch(() => false)) {
						if (!ctx.isIdle()) continue;
						try {
							const changes = await check(controller.signal);
							errors = 0;
							if (!changes) {
								stop(null, ctx);
								ctx.ui.notify(`${label} 監視終了（ブランチ変更またはPR終了）`);
								return;
							}
							if (changes.length) pi.sendMessage(
								{ customType: "watch-pr", content: `${label}: ${changes.join(" / ")}`, display: true },
								{ triggerTurn: true, deliverAs: "followUp" },
							);
						} catch {
							if (controller.signal.aborted) return;
							if (++errors < 3) continue;
							stop(null, ctx);
							ctx.ui.notify(`${label} の確認に3回失敗したため監視を停止しました`, "warning");
							return;
						}
					}
				}

				async function check(signal: AbortSignal) {
					const branch = await run("git", ["branch", "--show-current"], signal);
					const json = await run("gh", ["api", "graphql", "-f", `query=${query}`, "-f", `id=${id}`], signal);
					const pr: PullRequest = JSON.parse(json).data.node;
					if (pr.state !== "OPEN" || branch !== pr.headRefName) return;
					return collectChanges(pr, seen);
				}
			} catch (error) {
				if (active === controller) stop(null, ctx);
				throw error;
			}

			async function run(command: string, args: string[], signal: AbortSignal) {
				const result = await pi.exec(command, args, { cwd: dir, timeout: 15_000, signal });
				signal.throwIfAborted();
				if (result.code !== 0) throw new Error(`${command} ${args[0]} failed. Check the PR, worktree and gh authentication.`);
				return result.stdout.trim();
			}
		},
	});

	function stop(_event: unknown, ctx: ExtensionContext) {
		active?.abort();
		active = undefined;
		ctx.ui.setStatus("watch-pr", undefined);
	}
}

function collectChanges(pr: PullRequest, seen: Set<string>) {
	const changes = new Set<string>();
	for (const thread of pr.reviewThreads.nodes) {
		const comment = thread.comments.nodes[0];
		if (thread.isResolved || !comment || comment.viewerDidAuthor) continue;
		add(`${comment.id}:${comment.updatedAt}`, "未解決のレビュー指摘");
	}
	for (const check of pr.statusCheckRollup?.contexts.nodes ?? []) {
		const status = "state" in check ? check.state : check.conclusion;
		if (status && ["FAILURE", "ERROR", "TIMED_OUT", "STARTUP_FAILURE"].includes(status)) {
			add(`${check.id}:${"updatedAt" in check ? check.updatedAt : check.completedAt}`, "CI失敗");
		}
	}
	return [...changes];

	function add(key: string, label: string) {
		if (!seen.has(key)) changes.add(label);
		seen.add(key);
	}
}
