# AgyStatusMark (Status Mark HUD for Antigravity)

macOS 版 Antigravity 窗口左外侧 **React Bits `Status-Mark` 风格**透明悬浮圆环指示器（100% 零客户端篡改、零注入、零风控风险）。

## 核心特性

- **零篡改合规架构**：不修改 `Antigravity.app` 的 `app.asar` 与 Apple 代码签名，由官方 `Plugin Sidecar` 托管运行并直接调用官方开放的 `product.v1.ConversationService/ListConversations` 实时读取跨项目顶层主对话状态。
- **窗口左外侧竖向悬浮列 + Google 七彩色流光圆环**：纯透明底（无黑框、无圆底），采用无缝 7 色 Google/Gemini 光谱锥形渐变圆环（`#4285F4` → `#24C1E0` → `#34A853` → `#FBBC05` → `#FF7A18` → `#EA4335` → `#A142F4`）搭配柔和外发光与彗星高光点，60fps 流畅运行（`0` 任务时完全隐藏、待机 CPU ≈ 0%）。
- **智能打钩停留与触感点击涟漪**：当前正查看的对话完成后由七彩渐变闭合并变形为翠绿圆环 + 纯白打钩 `✓`（停留 `2.5s` 自动消失）；后台其他对话完成后保持打钩态（最长 `60s`）等待点击验收；点击瞬间触发七彩扩散涟漪反馈。
- **高可靠精确跳转**：
  - **鼠标悬停（Hover）**：在圆环正右侧浮出亮白通透毛玻璃气泡，显示 `项目名 · 对话标题 · 运行耗时`。
  - **左键点击圆环**：优先在左侧 `Sidebar` 内按 `AXURL` 里的精确 `conversationId` (`/c/<uuid>`) 匹配（完整支持滚动出视口或高度为 `0` 的虚拟化会话行，先 `AXScrollToVisible` 等布局刷新再 `AXPress` 并校验切换结果），侧栏折叠时自动展开，未出现在侧栏列表时安全回退至 `Search Conversations` 搜索弹窗；若未授予辅助功能权限，会在右键菜单给出醒目提示并一键直达系统设置。
  - **右键点击圆环**：弹出原生菜单，支持 `位置微调 (±pt)`、`清除所有已完成绿钩`、`播放七彩 Status-Mark 动效预览`。

## 一键安装（macOS Apple Silicon & Intel 通用）

需要 macOS 13+ 以及系统自带的 Xcode Command Line Tools（`swiftc`）：

```bash
git clone https://github.com/HUBERYPRINCE/AgyStatusMark.git
cd AgyStatusMark
chmod +x build.sh
./build.sh
```

安装完成后：
1. 打开 Antigravity（无需重启），在左侧 **Plugins** 中确认 **Status Mark HUD** 已开启，Sidecar 会自动随软件启停。
2. 首次左键点击圆圈跳转对话时，若 macOS 弹出「辅助功能」授权提示，勾选允许 `AgyStatusMarkHUD` 即可。

## 随时触发动效预览

```bash
./build.sh --demo
```

或在任意圆环上 **右键 -> 播放 Status-Mark 动效预览**。

## License

MIT
