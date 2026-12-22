//! Bot module public surface.
//!
//! Subdomains: `agents` owns robot account profiles/config persistence;
//! `runtime` owns message detection, the bounded AI job queue and replies.
//! This composition file keeps the public API used by main/gateway/tests stable.

const store = @import("agents/store.zig");
const model = @import("agents/model.zig");
const worker = @import("runtime/worker.zig");

pub const Agent = model.Agent;
pub const AgentCreateInput = model.AgentCreateInput;
pub const AgentUpdateInput = model.AgentUpdateInput;
pub const agent_prefix = model.agent_prefix;
pub const isAgentUserId = model.isAgentUserId;

pub const getAgent = store.getAgent;
pub const agentExists = store.agentExists;
pub const createAgent = store.createAgent;
pub const updateAgent = store.updateAgent;
pub const deleteAgents = store.deleteAgents;
pub const listAgents = store.listAgents;
pub const countAgents = store.countAgents;

pub const onMessageSent = worker.onMessageSent;

pub fn init() !void {
    return worker.start();
}

pub fn deinit() void {
    worker.stop();
}
