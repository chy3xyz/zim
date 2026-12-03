//! Zig OpenIM SDK core (wire-protocol compatible with openim-sdk-core v3).
//!
//! This is the Zig rewrite of the transport layer of the official Go SDK:
//! HTTP login/register, the GOB-over-gzip WebSocket session, 1001 GetMaxSeq,
//! 1003 SendMsg and 2001 push decoding. Local persistence and UI callbacks
//! belong to the client application, not the server compatibility surface.

pub const http = @import("http.zig");
pub const ws = @import("ws.zig");
pub const Client = @import("client.zig").Client;
pub const SendResult = @import("client.zig").SendResult;
