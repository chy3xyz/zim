# RTC 媒体面实施方案（4–8 周）

> 当前 zim 已具备：19 个会议端点、持久化、1004 信令跨副本投递、房间/参与者状态。
> 缺失：SFU 媒体面与客户端通话 UI。这是独立工程，不是 IM 后端改动能覆盖的。

## 1. 目标架构

```text
Flutter/Expo 客户端
   │  WebRTC (ICE/DTLS/SRTP)
   ▼
SFU（LiveKit / mediasoup / Janus）── 录制/转码（可选）
   │  webhook / server API
   ▼
zim：会议生命周期、鉴权、邀请、踢人、布局、录制状态（已有）
```

- **SFU 选型**：LiveKit（Go，部署成熟，Flutter SDK 可用，TURN/录制/转码齐全）优先；mediasoup 适合自研深度定制。
- **zim 职责**：签发 SFU token（带 room/identity/权限）、会议与 SFU room 生命周期对齐、webhook 回写参与者状态、录制开关。
- **客户端**：`livekit_client` Flutter 包；会议页、成员网格、麦克风/摄像头/屏幕共享、布局切换、录制提示。

## 2. 后端改造（约 1–2 周）

1. `[rtc]` 配置：`sfu_url`、`api_key`、`api_secret`、`token_ttl`。
2. `POST /rtc-meeting/join` 返回 `sfuToken` + `sfuUrl`（按 userID/room/role 签发 JWT）。
3. SFU webhook → zim：`participant_joined/left/track_published` 回写 `rtc_participants`，驱动 1004/2001 通知。
4. `record/start|stop` 调 SFU 录制 API；`close` 删除 SFU room。
5. 测试：token 签发/过期、webhook 幂等、SFU 不可用时 join 返回可读错误（503）。

## 3. 客户端改造（约 2–3 周）

1. 会议页路由与入口（会话/群聊"发起会议"）。
2. LiveKit 连接、本地/远端轨道渲染、成员网格。
3. 静音/关摄像头/共享屏幕/离开/踢人/布局/录制控制。
4. 前后台切换、弱网重连、权限申请（麦克风/摄像头）。
5. 通话中消息/邀请通知（复用 1501/2101 通知通道）。

## 4. 部署与运维

- SFU 独立部署（UDP 端口范围、TURN/TLS、带宽与 CPU 规划）。
- 与 zim 分开发布；zim 仅依赖 SFU HTTP API。
- 监控：房间数、参与者数、丢包/卡顿、录制失败。

## 5. 里程碑

| 周 | 交付 |
|----|------|
| 1 | SFU 选型验证 + token 签发 + 后端 join 返回 sfuToken |
| 2 | webhook 回写 + 录制 API + 后端测试 |
| 3–4 | Flutter 会议页 + 音视频 + 成员网格 |
| 5 | 屏幕共享/布局/录制/踢人 |
| 6 | 弱网/重连/权限/后台策略 |
| 7–8 | 压测、故障演练、灰度 |

## 6. 风险

- SFU 与 zim 的状态双写一致性（以 SFU webhook 为准，zim 做投影）。
- NAT/防火墙（TURN 必需）。
- 移动端后台限制（iOS 后台音视频需特殊 entitlement）。
- 成本：媒体带宽远高于信令，需要单独容量规划。
