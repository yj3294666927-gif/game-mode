# 更新日志 (CHANGELOG)

本项目遵循语义化版本规范（[Semantic Versioning](https://semver.org/lang/zh-CN/)）。每一次功能更新均在本地实机确认可用后打 Tag 发布 GitHub Release，**所有历史版本的源码与成品压缩包永久保留**，确保随时可无损回退。

---

## [v2.4.0] - 2026-11-29

- **成品归档下载**：[GameMode-v2.4.0-win64.zip](https://github.com/yj3294666927-gif/game-mode/releases/download/v2.4.0/GameMode-v2.4.0-win64.zip)
- **源码快照**：[Tag v2.4.0](https://github.com/yj3294666927-gif/game-mode/tree/v2.4.0)

### 稳定压低至 ~8% 内存占用 & 双屏安全 DWM+桌面联动重置
- **实时采样 DWM 共享 GPU 内存 + 三保险双屏安全重置**：
  - 新增 `Get-DwmSharedGpuMB` 实时读取 `\GPU Process Memory(*)\Shared Usage`，解决长时间开机（数十小时）后 `dwm.exe` 锁死 `1.5~2 GB` GPU 共享物理内存、普通工作集裁剪无法释放导致占用反弹至 15%~16% 的问题。
  - **按需智能触发**：仅在无运行中游戏且 DWM 明显膨胀（共享显存 ≥ 350 MB、私有提交 ≥ 600 MB 或工作集 ≥ 250 MB）时触发；刚开机轻量状态自动跳过零闪烁。
  - **双屏零丢图标三保险**：先用官方 `-control quit` 彻底退掉动态壁纸归位 `WorkerW` → 重建 `dwm.exe` 瞬间归还共享显存 → 借助系统 `AutoRestartShell=1` 自动以普通桌面权限平滑重建 `explorer.exe`，既释放壳层泄漏句柄又 100% 保证双屏桌面图标完好绑定。
- **防反弹双保险（延迟二次补刀 + 末步收尾裁剪）**：
  - 前置重置 `steamwebhelper.exe` 网页容器；大清场后等待 1 秒自动二次扫描，精准拦截 `SearchHost.exe` 重生的 `msedgewebview2.exe` 及退出残留子进程。
  - 在双轮深度内存回收结束 `1.5 秒` 后新增 `FinalTrimPass()` 轻量收尾裁剪，彻底压瘪刚完成重建的 Steam 网页与 Explorer 尾波工作集（实机 32 GB 内存压至 **7.1% 已用 / 29.38 GB 可用**）。
- **服务清单与报告完善**：
  - 在 [服务清理清单.txt](服务清理清单.txt) 新增 `ssh-agent`（OpenSSH 密钥代理后台服务）。
  - 执行完成报告与运行日志新增 **DWM 共享显存释放前后对比** 与最终占用百分比，便于直观验收。

---

## [v2.3.0] - 2026-11-27

- **成品归档下载**：[GameMode-v2.3.0-win64.zip](https://github.com/yj3294666927-gif/game-mode/releases/download/v2.3.0/GameMode-v2.3.0-win64.zip)
- **源码快照**：[Tag v2.3.0](https://github.com/yj3294666927-gif/game-mode/tree/v2.3.0)

### 桌面组件联动闭环 & 双屏防丢桌面图标重大修复
- **桌面悬浮窗全生命周期纳入清场与恢复**：
  - 在 `Get-ProtectedAncestorPids` 祖先进程保护链中豁免 `SubScreenWidget.exe`，即使通过桌面悬浮窗按钮直接启动「游戏模式」，也能稳定将其清理（彻底消除主屏置顶透明窗口打断 DX11/DX12 全屏直通导致的异频双屏 `1% Low` / `0.1% Low` 卡断）。
  - 在「恢复服务（`-RestoreServices`）」新增第 5 步，打完游戏后自动以普通桌面权限重新拉起 `SubScreenWidget.exe`（并在 `.gitignore` 补充忽略 `上次关闭的悬浮窗.log`）。
  - **防失联兜底**：清理桌面悬浮窗时自动检测并在桌面兜底生成 `恢复服务.lnk`，杜绝清场后找不到恢复按钮的问题。
- **彻底修复 Windows 11 双屏环境下桌面图标消失 Bug**：
  - 永久移除高危的暴力强杀 `dwm.exe` 操作，改为通过优雅卸载动态壁纸/悬浮窗 + 内核工作集裁剪温和释放 DWM 图形提交内存，避免冲坏双屏桌面图标层。
  - 升级 Wallpaper Engine 退出机制：优先调用官方命令行 `wallpaper64.exe -control quit` 优雅卸载 `WorkerW` 宿主层，再做兜底清理，防止残留黑层遮挡桌面图标。
  - 兜底 `taskkill` 去除 `/T` 杀进程树参数，避免误伤父进程或桌面关联宿主进程。

---

## [v2.2.0] - 2026-11-27

- **成品归档下载**：[GameMode-v2.2.0-win64.zip](https://github.com/yj3294666927-gif/game-mode/releases/download/v2.2.0/GameMode-v2.2.0-win64.zip)
- **源码快照**：[Tag v2.2.0](https://github.com/yj3294666927-gif/game-mode/tree/v2.2.0)

### 首个 GitHub 正式归档版本（集成本地 v1.0 ~ v2.2 全部实机验证特性）
- **白名单极速清场与安全防线**：
  - 内置 Windows 内核、桌面环境（`explorer.exe` / `dwm.exe`）、中文输入法（`ctfmon.exe` / `TextInputHost.exe` / `ChsIME.exe`）、AMD 显卡驱动、安全软件以及当前脚本父进程链保护，保障游戏中切屏回桌面查攻略、输入中文与操作修改器 100% 正常。
  - 默认白名单保护主流游戏平台（Steam / Epic / WeGame / Xbox / EA / Ubisoft / Rockstar / 战网 / Riot / GOG / 米哈游启动器）与常见反作弊组件，并智能识别游戏库目录下的运行中游戏本体（同时强制豁免排除 Wallpaper Engine 动态壁纸）。
  - 独立配置 [白名单_不清理.txt](白名单_不清理.txt)，预留语音软件（Discord / KOOK / YY / Oopz / AMD 降噪等）、网络代理与修改器注释缺口。
- **交互式预览确认循环**：
  - 执行前完整展示待关闭进程与内存占用排行、待暂停服务与定时任务以及预计释放空间；支持 `[Y]` 确认清场、`[M]` 仅深度释放内存、`[W]` 记事本即时编辑白名单、`[R]` 重新扫描刷新预览、`[N]` 取消退出。
- **后台服务与高频计划任务临时暂停/一键恢复**：
  - 通过 [服务清理清单.txt](服务清理清单.txt) 暂停 `Spooler`、`DiagTrack`、`UsoSvc`、`wuauserv`、`BITS`、`WpnService`、`Tailscale`、`WSLService`（停前自动 `wsl --shutdown`）、`ProtonVPN`、主板/网卡更新等非核心服务。
  - 通过 [计划任务暂停清单.txt](计划任务暂停清单.txt) 临时暂停 `DSH-ServiceGuard`（每分钟唤醒脚本）、夸克更新、Chrome 体验指标上传等后台定时任务，消除高帧率游戏 1% Low 掉帧微卡顿。
- **进阶无损瘦身与防呆保障**：
  - **Steam 网页无损瘦身**：仅重启臃肿的 `steamwebhelper.exe`，绝不退出 Steam 主程序或影响登录。
  - **DWM 图形缓冲重置**：清理动态壁纸/开机动画或 DWM 私有提交 ≥ 300 MB 时无损重置 `dwm.exe` 吐出图形提交缓冲（检测到运行中游戏本体时自动跳过防呆）。
  - **代理断网防呆 + 优雅退场**：优先向托盘软件发送优雅关闭信号并刷新通知区域减少幽灵图标；清理代理进程后自动关闭残留本地系统代理并调用 WinINET 刷新网络，保障切屏直连上网。
- **Windows 原生双轮深度内存回收**：
  - 零第三方依赖，内嵌 Win32 API 裁剪所有存活进程工作集、缩减系统文件缓存、刷盘等待、调用 `SystemCombinePhysicalMemoryInformation` 物理内存页去重合并，并执行双轮 Standby List 清空。
- **一键恢复服务与桌面环境（`恢复服务.bat`）**：
  - 自动还原上次暂停的全部后台服务与定时计划任务，并借由 `explorer.exe` 普通桌面权限自动拉起 Wallpaper Engine 与 Gemini 开机动画（`AntigravityBootAnimation.exe`）回托盘，无需手动确认。
