import { type Static, Type, type TSchema } from "typebox";
import { Value } from "typebox/value";

export const query = `query($id: ID!) {
  node(id: $id) { ... on PullRequest {
    url state headRefName headRefOid isDraft mergeable mergeStateStatus reviewDecision
    repository { viewerPermission }
    isInMergeQueue isMergeQueueEnabled
    reviews(last: 1, states: [COMMENTED]) { nodes { id updatedAt } }
    latestOpinionatedReviews(first: 100) { totalCount nodes { id updatedAt state } }
    reviewThreads(first: 100) { totalCount nodes {
      isResolved comments(last: 1) { nodes { id updatedAt } }
    } }
    statusCheckRollup { state commit { oid } contexts(first: 100) { totalCount nodes {
      ... on CheckRun { id status conclusion completedAt }
      ... on StatusContext { id state createdAt }
    } } }
  } }
}`;

const text = Type.String({ minLength: 1 });
const nullable = Type.Union([text, Type.Null()]);
const page = <T extends TSchema>(item: T) => Type.Object({ totalCount: Type.Integer(), nodes: Type.Array(item) });
const comment = { id: text, updatedAt: text };
const identity = Type.Object({ url: text, state: text, headRefName: text });
const PR = Type.Object({
	...identity.properties, headRefOid: Type.String({ pattern: "^[0-9a-f]{40}$" }),
	isDraft: Type.Boolean(), mergeable: text, mergeStateStatus: text, reviewDecision: nullable,
	repository: Type.Object({ viewerPermission: nullable }),
	isInMergeQueue: Type.Boolean(), isMergeQueueEnabled: Type.Boolean(),
	reviews: Type.Object({ nodes: Type.Array(Type.Object(comment)) }),
	latestOpinionatedReviews: page(Type.Object({ ...comment, state: text })),
	reviewThreads: page(Type.Object({
		isResolved: Type.Boolean(), comments: Type.Object({ nodes: Type.Array(Type.Object(comment), { minItems: 1 }) }),
	})),
	statusCheckRollup: Type.Union([Type.Null(), Type.Object({
		state: text, commit: Type.Object({ oid: text }),
		contexts: page(Type.Union([
			Type.Object({ id: text, status: text, conclusion: nullable, completedAt: nullable }),
			Type.Object({ id: text, state: text, createdAt: text }),
		])),
	})]),
});

export const ready = "マージ可能";
export type Snapshot = { head: string; status: string; facts: Map<string, string>; review?: string };

export function snapshot(json: string, url: string, branch: string, localHead: string): Snapshot | undefined {
	const { data, errors } = JSON.parse(json);
	const pr: unknown = data?.node;
	if (errors || !Value.Check(identity, pr) || pr.url !== url)
		throw new Error("PR を確認できません");
	if (pr.state === "MERGED" || pr.state === "CLOSED" || pr.headRefName !== branch) return;
	if (pr.state !== "OPEN" || !Value.Check(PR, pr)) throw new Error("PR の情報が不足しています");
	const { headRefOid: head, latestOpinionatedReviews: reviews, reviewThreads: threads, statusCheckRollup: ci } = pr;
	if (head !== localHead || (ci && ci.commit.oid !== head) ||
		[reviews, threads, ci?.contexts].some(p => p && p.totalCount !== p.nodes.length))
		throw new Error("PR の HEAD または取得件数が一致しません");

	const facts = new Map<string, string>();
	if (pr.mergeable === "CONFLICTING" || pr.mergeStateStatus === "DIRTY") facts.set("conflict", "競合");
	if (pr.mergeStateStatus === "BEHIND") facts.set("behind", "ベース更新待ち");
	for (const review of reviews.nodes) {
		if (review.state === "CHANGES_REQUESTED") facts.set(`${review.id}:${review.updatedAt}`, "変更要求");
	}
	if (pr.reviewDecision === "CHANGES_REQUESTED") facts.set("changes", "変更要求");
	for (const thread of threads.nodes) {
		if (thread.isResolved) continue;
		const latest = thread.comments.nodes[0];
		facts.set(`${latest.id}:${latest.updatedAt}`, "未解決レビュー");
	}
	let passed = ci?.state === "SUCCESS";
	for (const check of ci?.contexts.nodes ?? []) {
		if ("state" in check) {
			if (check.state !== "SUCCESS") passed = false;
			if (["FAILURE", "ERROR"].includes(check.state)) facts.set(`${check.id}:${check.createdAt}`, "CI 失敗");
		} else {
			const result = check.conclusion ?? "";
			if (check.status !== "COMPLETED" || !check.completedAt || !["SUCCESS", "NEUTRAL", "SKIPPED"].includes(result)) passed = false;
			if (check.status === "COMPLETED" && ["ACTION_REQUIRED", "CANCELLED", "FAILURE", "STALE", "STARTUP_FAILURE", "TIMED_OUT"].includes(result))
				facts.set(`${check.id}:${result}:${check.completedAt}`, "CI 失敗");
		}
	}
	const status = facts.size ? [...new Set(facts.values())].join("・") : mergeStatus(pr, passed);
	const review = pr.reviews.nodes[0];
	return { head, status, facts, review: review && `${review.id}:${review.updatedAt}` };
}

function mergeStatus(pr: Static<typeof PR>, passed: boolean) {
	if (pr.isDraft) return "ドラフト";
	if (!passed) return pr.statusCheckRollup ? "CI 待ち" : "確認中";
	if (pr.mergeable !== "MERGEABLE" || !pr.latestOpinionatedReviews.nodes.every(r => ["APPROVED", "DISMISSED"].includes(r.state))) return "確認中";
	if (pr.reviewDecision === "REVIEW_REQUIRED") return "承認待ち";
	if (pr.isInMergeQueue || pr.isMergeQueueEnabled) return "マージキュー";
	if (pr.mergeStateStatus !== "CLEAN" || (pr.reviewDecision !== null && pr.reviewDecision !== "APPROVED")) return "確認中";
	return ["WRITE", "MAINTAIN", "ADMIN"].includes(pr.repository.viewerPermission ?? "") ? ready : "権限未確認";
}
