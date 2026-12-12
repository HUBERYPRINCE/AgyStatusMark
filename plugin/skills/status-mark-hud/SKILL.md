---
name: status-mark-hud
description: 控制或预览 Antigravity 窗口左上角 Status-Mark 动态圆环悬浮指示器（播放动效预览、重置位置偏移或打开辅助面板）。当用户询问左上角圆圈状态指示器、想预览 Status-Mark 动效或调整左上角圆圈偏移时使用。
---

# Status Mark HUD

管理窗口左上角 React Bits `Status-Mark` 原生悬浮圆环组件（插件目录：`~/.gemini/config/plugins/agy-status-mark`）。

## 常用操作

1. **立即触发左上角 3 圆环动态打钩预览（Demo）**：
   ```bash
   if pgrep -x "AgyStatusMarkHUD" >/dev/null 2>&1; then
     ~/.gemini/config/plugins/agy-status-mark/sidecars/hud/bin/AgyStatusMarkHUD.app/Contents/MacOS/AgyStatusMarkHUD --trigger-demo
   else
     nohup ~/.gemini/config/plugins/agy-status-mark/sidecars/hud/bin/AgyStatusMarkHUD.app/Contents/MacOS/AgyStatusMarkHUD --demo >/dev/null 2>&1 &
   fi
   ```

2. **打开插件设置或右侧辅助控制面板**：
   - 若用户尚未在 Plugins 页面开启 `Status Mark HUD` Sidecar，引导点击 `[agy-status-mark](customization://agy-status-mark)` 开启。
   - 若 Sidecar 已开启运行，可提供面板快捷胶囊：`[Status Mark](sidecar://agy-status-mark/hud/)`。
