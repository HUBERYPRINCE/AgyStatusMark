# AgyStatusMark (Status Mark HUD for Antigravity)

macOS 版 Antigravity 窗口左外侧 **React Bits `Status-Mark` 风格**透明悬浮圆环指示器（100% 零客户端篡改、零注入、零风控风险）。

## 核心特性

- **零篡改合规架构**：不修改 `Antigravity.app` 的 `app.asar` 与 Apple 代码签名，由官方 `Plugin Sidecar` 托管运行并直接调用官方开放的 `product.v1.ConversationService/ListConversations` 实时读取跨项目顶层主对话状态。
- **窗口左外侧竖向悬浮列**：纯透明底 + 亮白浮动圆环，吸附在 Antigravity 窗口左上角外侧边缘（不占系统顶部菜单栏与程序坞，不遮挡顶栏图标）；当 Chrome 等其他窗口遮挡左上角或最小化时自动隐藏。
- **智能打钩停留**：运行中展示虚线底环 + 呼吸旋转白弧；当前正查看的对话完成后变形为打钩 `✓` 停留 `2.5s` 自动缩回消失；后台其他对话完成后保持打钩态（最长 `60s`）等待点击跳转验收；`0` 任务时完全隐藏（待机 CPU ≈ 0%）。
- **悬停预览 + 点击一键跳转**：
  - **鼠标悬停（Hover）**：在圆环正右侧浮出亮白通透毛玻璃气泡，显示 `项目名 · 对话标题 · 运行耗时`。
  - **左键点击圆环**：激活 Antigravity 并自动定位切换到对应对话窗口。
  - **右键点击圆环**：弹出原生菜单，支持 `位置微调 (±pt)`、`清除所有已完成绿钩`、`播放 Status-Mark 动效预览`。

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
