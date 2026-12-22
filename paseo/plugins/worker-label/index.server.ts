import type { PluginServerContext } from "@getpaseo/plugin/server";

const LABEL = "Worker";

// ラベルはワークスペース単位。親と同じワークスペースの担当に付けると、進行役の行に付いてしまうので外す。
export default function contribute(server: PluginServerContext) {
  return server.addHook("agent.create.after", async ({ agent }, { paseo }) => {
    if (!agent.parentAgentId || !agent.workspaceId || agent.background) return;
    const parent = paseo.agents.ref(agent.parentAgentId);
    await parent.refresh();
    if (!parent.workspaceId || parent.workspaceId === agent.workspaceId) return;
    const { labels } = await paseo.workspaces
      .ref(agent.workspaceId)
      .setLabel(LABEL, { assigned: true });
    console.log(`${agent.workspaceId}: ${labels.join(", ")}`);
  });
}
