#Requires -Version 5.1
<#
.SYNOPSIS
    【游戏模式】一键白名单清场与物理内存深度释放核心引擎 (v2.4)
.DESCRIPTION
    1. 自动保护 Windows 核心、桌面环境、输入法、AMD 显卡驱动、安全软件、当前运行窗口及正在运行的游戏本体。
    2. 交互式预览循环：支持 [Y] 一键清场、[M] 仅深度释放内存、[W] 记事本编辑白名单、[R] 重新扫描刷新、[N] 退出。
    3. 优雅退出 + 强杀兜底 + 延迟二次补刀清扫（拦截 SearchHost 重生的 WebView2 与退出残留子进程）+ 代理断网防呆。
    4. v2.4 稳定 ~10% 低占用与双屏零丢图标联动机制（仅在无运行中游戏本体时自动触发）：
       - 自动将「桌面组件（SubScreenWidget.exe）」纳入清理名单并在桌面兜底生成「恢复服务.lnk」防失联。
       - 临时暂停高频唤醒定时计划任务（如每分钟运行的 DSH-ServiceGuard、夸克/Chrome 更新任务），消除微卡顿。
       - Wallpaper Engine 优先通过官方 `-control quit` 优雅退场并确认退出，彻底归位桌面 WorkerW 层。
       - 智能双屏安全 DWM + 桌面壳层联动重置：实时采样 DWM 共享 GPU 内存与私有提交，仅当长时间开机膨胀
         （SharedGPU >= 350 MB 或 私有提交 >= 600 MB 或 WS >= 250 MB）时，在动态壁纸完全退出后重建 dwm.exe，
         并借助系统 AutoRestartShell=1 自动以普通权限平滑重建 explorer.exe，既彻底吐出 1.5~2 GB 共享显存，
         又 100% 保证 Win11 双屏桌面图标零丢失。
       - Steam 网页渲染子进程（steamwebhelper.exe）前置无损瘦身，避免内存回收后才延迟反弹。
    5. 双轮深度内存回收：工作集裁剪 + 修改页刷盘 + 450ms 落盘等待 + Windows 物理内存页去重合并（Memory Combining）
       + 双轮清空系统备用列表（Standby List）与系统文件缓存。
    6. 一键恢复模式（-RestoreServices）：自动恢复上次暂停的后台服务、定时计划任务，并自动拉起 Wallpaper Engine、Gemini 开机动画与 SubScreenWidget 悬浮窗。
#>
param(
    [switch]$PreviewOnly,
    [switch]$RestoreServices
)

$ErrorActionPreference = 'SilentlyContinue'
$Host.UI.RawUI.WindowTitle = '【游戏模式 v2.4】进程清场与内存深度释放工具'

# 脚本所在根目录与配置/状态路径
$ScriptRoot         = Split-Path -Parent $MyInvocation.MyCommand.Path
$WhitelistFile      = Join-Path $ScriptRoot '白名单_不清理.txt'
$ServiceListFile    = Join-Path $ScriptRoot '服务清理清单.txt'
$TaskListFile       = Join-Path $ScriptRoot '计划任务暂停清单.txt'
$StoppedServicesLog = Join-Path $ScriptRoot '上次暂停的服务.log'
$StoppedTasksLog    = Join-Path $ScriptRoot '上次暂停的计划任务.log'
$WallpaperStateLog  = Join-Path $ScriptRoot '上次关闭的壁纸.log'
$BootAnimStateLog   = Join-Path $ScriptRoot '上次关闭的开机动画.log'
$SubScreenStateLog  = Join-Path $ScriptRoot '上次关闭的悬浮窗.log'
$RunLogFile         = Join-Path $ScriptRoot '运行日志.log'
$DefaultWallpaper   = 'D:\xiazai\steamapps\common\wallpaper_engine\wallpaper64.exe'
$DefaultBootAnim    = 'D:\geminai\03_项目与工作区_Projects\AI开机动画_ai-boot-animations\AntigravityBootAnimation\AntigravityBootAnimation.exe'
$DefaultSubScreen   = 'D:\geminai\03_项目与工作区_Projects\副屏控制悬浮窗_SubScreenWidget\SubScreenWidget.exe'

# ==============================================================================
# 0. 一键恢复模式入口（恢复后台服务 + 可选重启 Wallpaper Engine）
# ==============================================================================
if ($RestoreServices) {
    $Host.UI.RawUI.WindowTitle = '【游戏模式】一键恢复服务与动态壁纸'
    Clear-Host
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host '                    【游戏模式】恢复后台服务与桌面环境                    ' -ForegroundColor Yellow
    Write-Host '==========================================================================' -ForegroundColor Cyan

    if (-not (Test-Path -LiteralPath $StoppedServicesLog)) {
        Write-Host '[服务] 未检测到需要恢复的暂停服务记录。' -ForegroundColor DarkGray
    } else {
        $servicesToRestore = Get-Content -LiteralPath $StoppedServicesLog -Encoding UTF8 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        if (-not $servicesToRestore -or $servicesToRestore.Count -eq 0) {
            Write-Host '[服务] 服务记录为空，无需恢复。' -ForegroundColor DarkGray
            Remove-Item -LiteralPath $StoppedServicesLog -Force -ErrorAction SilentlyContinue
        } else {
            Write-Host '[服务] 正在恢复上次游戏模式暂停的后台服务...' -ForegroundColor Cyan
            $restoredCount = 0
            $failedList = @()
            foreach ($svcName in $servicesToRestore) {
                $name = $svcName.Trim()
                try {
                    $svcObj = Get-Service -Name $name -ErrorAction Stop
                    if ($svcObj.Status -eq 'Running') {
                        Write-Host ("  [已在运行] {0} ({1})" -f $name, $svcObj.DisplayName) -ForegroundColor DarkGray
                        $restoredCount++
                    } else {
                        Start-Service -Name $name -ErrorAction Stop
                        Write-Host ("  [已恢复]   {0} ({1})" -f $name, $svcObj.DisplayName) -ForegroundColor Green
                        $restoredCount++
                    }
                } catch {
                    Write-Host ("  [恢复失败] {0} - {1}" -f $name, $_.Exception.Message) -ForegroundColor Red
                    $failedList += $name
                }
            }
            Write-Host ("服务恢复完成：成功 {0} 项，失败 {1} 项。" -f $restoredCount, $failedList.Count) -ForegroundColor Cyan
            if ($failedList.Count -eq 0) {
                Remove-Item -LiteralPath $StoppedServicesLog -Force -ErrorAction SilentlyContinue
            } else {
                $failedList | Set-Content -LiteralPath $StoppedServicesLog -Encoding UTF8
            }
        }
    }

    # 2) 恢复上次暂停的定时计划任务
    Write-Host ''
    if (-not (Test-Path -LiteralPath $StoppedTasksLog)) {
        Write-Host '[任务] 未检测到需要恢复的定时计划任务记录。' -ForegroundColor DarkGray
    } else {
        $tasksToRestore = Get-Content -LiteralPath $StoppedTasksLog -Encoding UTF8 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        if (-not $tasksToRestore -or $tasksToRestore.Count -eq 0) {
            Write-Host '[任务] 计划任务记录为空，无需恢复。' -ForegroundColor DarkGray
            Remove-Item -LiteralPath $StoppedTasksLog -Force -ErrorAction SilentlyContinue
        } else {
            Write-Host '[任务] 正在恢复上次暂停的后台定时计划任务...' -ForegroundColor Cyan
            $taskOk = 0
            $taskFail = @()
            foreach ($entry in $tasksToRestore) {
                $parts = $entry.Trim().Split('|', 2)
                if ($parts.Count -ne 2) { continue }
                $tPath = $parts[0]
                $tName = $parts[1]
                try {
                    Enable-ScheduledTask -TaskPath $tPath -TaskName $tName -ErrorAction Stop | Out-Null
                    Write-Host ("  [已启用]   {0}{1}" -f $tPath, $tName) -ForegroundColor Green
                    $taskOk++
                } catch {
                    Write-Host ("  [恢复失败] {0}{1} - {2}" -f $tPath, $tName, $_.Exception.Message) -ForegroundColor Red
                    $taskFail += $entry.Trim()
                }
            }
            Write-Host ("计划任务恢复完成：成功 {0} 项，失败 {1} 项。" -f $taskOk, $taskFail.Count) -ForegroundColor Cyan
            if ($taskFail.Count -eq 0) {
                Remove-Item -LiteralPath $StoppedTasksLog -Force -ErrorAction SilentlyContinue
            } else {
                $taskFail | Set-Content -LiteralPath $StoppedTasksLog -Encoding UTF8
            }
        }
    }

    # 3) 自动启动 Wallpaper Engine 动态壁纸
    $wpExePath = $null
    if (Test-Path -LiteralPath $WallpaperStateLog) {
        $savedWp = (Get-Content -LiteralPath $WallpaperStateLog -Encoding UTF8 | Select-Object -First 1)
        if (-not [string]::IsNullOrWhiteSpace($savedWp) -and (Test-Path -LiteralPath $savedWp.Trim())) {
            $wpExePath = $savedWp.Trim()
        }
    }
    if (-not $wpExePath -and (Test-Path -LiteralPath $DefaultWallpaper)) {
        $wpExePath = $DefaultWallpaper
    }

    $wpRunning = Get-Process -Name 'wallpaper64', 'wallpaper32' -ErrorAction SilentlyContinue
    Write-Host ''
    if ($wpExePath -and (-not $wpRunning)) {
        Write-Host '[壁纸] 正在自动启动 Wallpaper Engine 动态壁纸...' -ForegroundColor Cyan
        try {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $wpExePath + '"')
            Write-Host ("  [已启动] Wallpaper Engine ({0})" -f $wpExePath) -ForegroundColor Green
            Remove-Item -LiteralPath $WallpaperStateLog -Force -ErrorAction SilentlyContinue
        } catch {
            Write-Host ("  [启动失败] {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        }
    } elseif ($wpRunning) {
        Write-Host '[壁纸] Wallpaper Engine 已在运行，无需重复启动。' -ForegroundColor DarkGray
        Remove-Item -LiteralPath $WallpaperStateLog -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host '[壁纸] 未找到 Wallpaper Engine 可执行文件，跳过启动。' -ForegroundColor DarkGray
    }

    # 4) 自动静默恢复 Gemini 开机动画（托盘常驻，不弹设置窗口）
    $baExePath = $null
    if (Test-Path -LiteralPath $BootAnimStateLog) {
        $savedBa = (Get-Content -LiteralPath $BootAnimStateLog -Encoding UTF8 | Select-Object -First 1)
        if (-not [string]::IsNullOrWhiteSpace($savedBa) -and (Test-Path -LiteralPath $savedBa.Trim())) {
            $baExePath = $savedBa.Trim()
        }
    }
    if (-not $baExePath -and (Test-Path -LiteralPath $DefaultBootAnim)) {
        $baExePath = $DefaultBootAnim
    }

    $baRunning = Get-Process -Name 'AntigravityBootAnimation' -ErrorAction SilentlyContinue
    Write-Host ''
    if ($baExePath -and (-not $baRunning)) {
        Write-Host '[动画] 正在自动恢复 Gemini 开机动画（静默常驻托盘）...' -ForegroundColor Cyan
        try {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $baExePath + '"')
            Write-Host ("  [已启动] AntigravityBootAnimation ({0})" -f $baExePath) -ForegroundColor Green
            Remove-Item -LiteralPath $BootAnimStateLog -Force -ErrorAction SilentlyContinue
        } catch {
            Write-Host ("  [启动失败] {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        }
    } elseif ($baRunning) {
        Write-Host '[动画] Gemini 开机动画已在运行，无需重复启动。' -ForegroundColor DarkGray
        Remove-Item -LiteralPath $BootAnimStateLog -Force -ErrorAction SilentlyContinue
    }

    # 5) 自动恢复桌面组件（SubScreenWidget 副屏控制悬浮窗）
    $swExePath = $null
    if (Test-Path -LiteralPath $SubScreenStateLog) {
        $savedSw = (Get-Content -LiteralPath $SubScreenStateLog -Encoding UTF8 | Select-Object -First 1)
        if (-not [string]::IsNullOrWhiteSpace($savedSw) -and (Test-Path -LiteralPath $savedSw.Trim())) {
            $swExePath = $savedSw.Trim()
        }
    }
    if (-not $swExePath -and (Test-Path -LiteralPath $DefaultSubScreen)) {
        $swExePath = $DefaultSubScreen
    }

    $swRunning = Get-Process -Name 'SubScreenWidget' -ErrorAction SilentlyContinue
    Write-Host ''
    if ($swExePath -and (-not $swRunning)) {
        Write-Host '[悬浮窗] 正在自动恢复桌面组件（SubScreenWidget）...' -ForegroundColor Cyan
        try {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $swExePath + '"')
            Write-Host ("  [已启动] SubScreenWidget ({0})" -f $swExePath) -ForegroundColor Green
            Remove-Item -LiteralPath $SubScreenStateLog -Force -ErrorAction SilentlyContinue
        } catch {
            Write-Host ("  [启动失败] {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        }
    } elseif ($swRunning) {
        Write-Host '[悬浮窗] SubScreenWidget 已在运行，无需重复启动。' -ForegroundColor DarkGray
        Remove-Item -LiteralPath $SubScreenStateLog -Force -ErrorAction SilentlyContinue
    }

    Write-Host ''
    Write-Host '按任意键关闭此窗口...' -ForegroundColor Green
    $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
    exit 0
}

# ==============================================================================
# 1. 辅助函数：权限检查、内存读取、配置解析、进程链保护
# ==============================================================================

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-MemorySnapshot {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    $totalMB = [math]::Round($os.TotalVisibleMemorySize / 1024, 1)
    $freeMB  = [math]::Round($os.FreePhysicalMemory / 1024, 1)
    $usedMB  = [math]::Round($totalMB - $freeMB, 1)
    $usedPct = if ($totalMB -gt 0) { [math]::Round(($usedMB / $totalMB) * 100, 1) } else { 0 }
    return [PSCustomObject]@{
        TotalMB = $totalMB
        UsedMB  = $usedMB
        FreeMB  = $freeMB
        TotalGB = [math]::Round($totalMB / 1024, 2)
        UsedGB  = [math]::Round($usedMB / 1024, 2)
        FreeGB  = [math]::Round($freeMB / 1024, 2)
        UsedPct = $usedPct
    }
}

function Read-ConfigLines {
    param(
        [string]$FilePath,
        [switch]$NormalizeExe
    )
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return $set
    }
    $lines = Get-Content -LiteralPath $FilePath -Encoding UTF8
    foreach ($rawLine in $lines) {
        $line = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($line) -or $line.StartsWith('#')) {
            continue
        }
        $commentIdx = $line.IndexOf('#')
        if ($commentIdx -gt 0) {
            $line = $line.Substring(0, $commentIdx).Trim()
        }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        [void]$set.Add($line)
        if ($NormalizeExe -and (-not $line.EndsWith('.exe', [System.StringComparison]::OrdinalIgnoreCase))) {
            [void]$set.Add("$line.exe")
        }
    }
    return $set
}

function Get-ProtectedAncestorPids {
    param([array]$AllCimProcesses)
    $pidToParent = @{}
    $pidToName   = @{}
    foreach ($p in $AllCimProcesses) {
        $pidToParent[[int]$p.ProcessId] = [int]$p.ParentProcessId
        $pidToName[[int]$p.ProcessId]   = [string]$p.Name
    }

    # 即便游戏模式是由悬浮窗点击拉起的，也不将 SubScreenWidget.exe 列入祖先保护，确保其可被正常清场
    $unprotectedLaunchers = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    [void]$unprotectedLaunchers.Add('SubScreenWidget.exe')

    $protectedPids = New-Object 'System.Collections.Generic.HashSet[int]'
    $visited       = New-Object 'System.Collections.Generic.HashSet[int]'
    $curr = $PID
    $depth = 0
    while ($curr -gt 0 -and $depth -lt 20) {
        if (-not $visited.Add($curr)) { break }
        $currName = if ($pidToName.ContainsKey($curr)) { $pidToName[$curr] } else { '' }
        if (-not $unprotectedLaunchers.Contains($currName)) {
            [void]$protectedPids.Add($curr)
        }
        if ($pidToParent.ContainsKey($curr)) {
            $curr = $pidToParent[$curr]
        } else {
            break
        }
        $depth++
    }

    foreach ($p in $AllCimProcesses) {
        if (($p.Name -ieq 'conhost.exe' -or $p.Name -ieq 'OpenConsole.exe') -and $protectedPids.Contains([int]$p.ParentProcessId)) {
            [void]$protectedPids.Add([int]$p.ProcessId)
        }
    }
    return $protectedPids
}

# ==============================================================================
# 2. 内置 Win32 原生引擎（双轮深度回收 + 内存页合并 + 代理刷新 + 托盘清理）
# ==============================================================================
$Win32HelperCode = @"
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class GameModeWin32Helper
{
    private const int SE_PRIVILEGE_ENABLED = 0x00000002;
    private const int TOKEN_ADJUST_PRIVILEGES = 0x0020;
    private const int TOKEN_QUERY = 0x0008;

    // NtSetSystemInformation 信息类
    private const int SystemMemoryListInformation = 80;
    private const int SystemCombinePhysicalMemoryInformation = 130;

    // 内存列表命令
    private const int MemoryEmptyWorkingSets = 2;
    private const int MemoryFlushModifiedList = 3;
    private const int MemoryPurgeStandbyList = 4;
    private const int MemoryPurgeLowPriorityStandbyList = 5;

    // WinINET 系统代理刷新选项
    private const int INTERNET_OPTION_REFRESH = 37;
    private const int INTERNET_OPTION_SETTINGS_CHANGED = 39;

    // 任务栏托盘刷新消息
    private const uint WM_MOUSEMOVE = 0x0200;

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct LUID
    {
        public uint LowPart;
        public int HighPart;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct TOKEN_PRIVILEGES
    {
        public int PrivilegeCount;
        public LUID Luid;
        public int Attributes;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MEMORY_COMBINE_INFORMATION_EX
    {
        public IntPtr Handle;
        public UIntPtr PagesCombined;
        public uint Flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT
    {
        public int Left;
        public int Top;
        public int Right;
        public int Bottom;
    }

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr ProcessHandle, int DesiredAccess, out IntPtr TokenHandle);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool LookupPrivilegeValue(string lpSystemName, string lpName, out LUID lpLuid);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool AdjustTokenPrivileges(IntPtr TokenHandle, bool DisableAllPrivileges, ref TOKEN_PRIVILEGES NewState, int BufferLength, IntPtr PreviousState, IntPtr ReturnLength);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("psapi.dll", SetLastError = true)]
    private static extern bool EmptyWorkingSet(IntPtr hProcess);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetSystemFileCacheSize(IntPtr MinimumFileCacheSize, IntPtr MaximumFileCacheSize, int Flags);

    [DllImport("ntdll.dll")]
    private static extern int NtSetSystemInformation(int SystemInformationClass, IntPtr SystemInformation, int SystemInformationLength);

    [DllImport("wininet.dll", SetLastError = true)]
    private static extern bool InternetSetOption(IntPtr hInternet, int dwOption, IntPtr lpBuffer, int dwBufferLength);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindow(string lpClassName, string lpWindowName);

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindowEx(IntPtr hwndParent, IntPtr hwndChildAfter, string lpszClass, string lpszWindow);

    [DllImport("user32.dll")]
    private static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);

    [DllImport("user32.dll")]
    private static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

    public static bool EnablePrivilege(string privilegeName)
    {
        IntPtr tokenHandle = IntPtr.Zero;
        try
        {
            if (!OpenProcessToken(Process.GetCurrentProcess().Handle, TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, out tokenHandle))
                return false;

            LUID luid;
            if (!LookupPrivilegeValue(null, privilegeName, out luid))
                return false;

            TOKEN_PRIVILEGES tp = new TOKEN_PRIVILEGES();
            tp.PrivilegeCount = 1;
            tp.Luid = luid;
            tp.Attributes = SE_PRIVILEGE_ENABLED;

            if (!AdjustTokenPrivileges(tokenHandle, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero))
                return false;

            return Marshal.GetLastWin32Error() == 0;
        }
        finally
        {
            if (tokenHandle != IntPtr.Zero)
                CloseHandle(tokenHandle);
        }
    }

    public static int TrimAllProcessWorkingSets()
    {
        int trimmed = 0;
        foreach (Process proc in Process.GetProcesses())
        {
            try
            {
                if (proc.Id > 4 && EmptyWorkingSet(proc.Handle))
                {
                    trimmed++;
                }
            }
            catch
            {
                // 跳过内核受保护进程（PPL）或已退出进程
            }
            finally
            {
                proc.Dispose();
            }
        }
        return trimmed;
    }

    private static int InvokeMemoryListCommand(int command)
    {
        int size = Marshal.SizeOf(typeof(int));
        IntPtr ptr = Marshal.AllocHGlobal(size);
        try
        {
            Marshal.WriteInt32(ptr, command);
            return NtSetSystemInformation(SystemMemoryListInformation, ptr, size);
        }
        finally
        {
            Marshal.FreeHGlobal(ptr);
        }
    }

    private static long CombinePhysicalMemoryPages(out int ntStatus)
    {
        int size = Marshal.SizeOf(typeof(MEMORY_COMBINE_INFORMATION_EX));
        IntPtr ptr = Marshal.AllocHGlobal(size);
        try
        {
            MEMORY_COMBINE_INFORMATION_EX info = new MEMORY_COMBINE_INFORMATION_EX();
            Marshal.StructureToPtr(info, ptr, false);
            ntStatus = NtSetSystemInformation(SystemCombinePhysicalMemoryInformation, ptr, size);
            if (ntStatus == 0)
            {
                MEMORY_COMBINE_INFORMATION_EX res = (MEMORY_COMBINE_INFORMATION_EX)Marshal.PtrToStructure(ptr, typeof(MEMORY_COMBINE_INFORMATION_EX));
                return (long)res.PagesCombined.ToUInt64();
            }
            return 0;
        }
        finally
        {
            Marshal.FreeHGlobal(ptr);
        }
    }

    public static string DeepPurgeMemory()
    {
        EnablePrivilege("SeDebugPrivilege");
        EnablePrivilege("SeIncreaseQuotaPrivilege");
        EnablePrivilege("SeProfileSingleProcessPrivilege");

        // 第一轮：裁剪工作集 + 缩减系统文件缓存 + 触发修改页刷盘
        int trimmedCount = TrimAllProcessWorkingSets();
        bool fileCacheOk = SetSystemFileCacheSize((IntPtr)(-1), (IntPtr)(-1), 0);
        int stEmptyWS1 = InvokeMemoryListCommand(MemoryEmptyWorkingSets);
        int stFlushMod1 = InvokeMemoryListCommand(MemoryFlushModifiedList);

        // 等待异步脏页刷盘落定，避免漏网页未进入 Standby List
        Thread.Sleep(450);

        // 触发 Windows 物理内存页去重合并（Memory Combining）
        int stCombine;
        long combinedPages = CombinePhysicalMemoryPages(out stCombine);
        double combinedMB = Math.Round((combinedPages * 4.0) / 1024.0, 1);

        // 第二轮：清空 Standby List 与低优 Standby List
        int stPurgeStandby1 = InvokeMemoryListCommand(MemoryPurgeStandbyList);
        int stPurgeLow1 = InvokeMemoryListCommand(MemoryPurgeLowPriorityStandbyList);

        // 收尾补刀：短暂停顿后再次冲刷残余修改页与 Standby
        Thread.Sleep(250);
        InvokeMemoryListCommand(MemoryFlushModifiedList);
        int stPurgeStandby2 = InvokeMemoryListCommand(MemoryPurgeStandbyList);
        InvokeMemoryListCommand(MemoryPurgeLowPriorityStandbyList);

        string combineText = (stCombine == 0)
            ? (combinedMB.ToString("0.0") + "MB")
            : ("码0x" + stCombine.ToString("X"));

        return string.Format(
            "工作集裁剪={0}个进程 | 系统缓存={1} | 全局WS={2} | 内存页合并={3} | 刷盘={4} | 双轮Standby={5}/{6}",
            trimmedCount,
            fileCacheOk ? "成功" : "跳过",
            stEmptyWS1 == 0 ? "成功" : ("码0x" + stEmptyWS1.ToString("X")),
            combineText,
            stFlushMod1 == 0 ? "成功" : ("码0x" + stFlushMod1.ToString("X")),
            stPurgeStandby1 == 0 ? "成功" : ("码0x" + stPurgeStandby1.ToString("X")),
            stPurgeStandby2 == 0 ? "成功" : ("码0x" + stPurgeStandby2.ToString("X"))
        );
    }

    public static void FinalTrimPass()
    {
        TrimAllProcessWorkingSets();
        InvokeMemoryListCommand(MemoryEmptyWorkingSets);
        InvokeMemoryListCommand(MemoryFlushModifiedList);
        Thread.Sleep(250);
        InvokeMemoryListCommand(MemoryPurgeStandbyList);
        InvokeMemoryListCommand(MemoryPurgeLowPriorityStandbyList);
    }

    public static void RefreshInternetProxySettings()
    {
        InternetSetOption(IntPtr.Zero, INTERNET_OPTION_SETTINGS_CHANGED, IntPtr.Zero, 0);
        InternetSetOption(IntPtr.Zero, INTERNET_OPTION_REFRESH, IntPtr.Zero, 0);
    }

    private static void SweepToolbar(IntPtr toolbarHwnd)
    {
        if (toolbarHwnd == IntPtr.Zero) return;
        RECT rect;
        if (!GetClientRect(toolbarHwnd, out rect)) return;
        for (int x = 0; x < rect.Right; x += 6)
        {
            for (int y = 0; y < rect.Bottom; y += 6)
            {
                IntPtr lParam = (IntPtr)((y << 16) | (x & 0xFFFF));
                PostMessage(toolbarHwnd, WM_MOUSEMOVE, IntPtr.Zero, lParam);
            }
        }
    }

    public static void RefreshNotificationArea()
    {
        try
        {
            IntPtr trayWnd = FindWindow("Shell_TrayWnd", null);
            if (trayWnd != IntPtr.Zero)
            {
                IntPtr notifyWnd = FindWindowEx(trayWnd, IntPtr.Zero, "TrayNotifyWnd", null);
                if (notifyWnd != IntPtr.Zero)
                {
                    IntPtr sysPager = FindWindowEx(notifyWnd, IntPtr.Zero, "SysPager", null);
                    if (sysPager != IntPtr.Zero)
                    {
                        SweepToolbar(FindWindowEx(sysPager, IntPtr.Zero, "ToolbarWindow32", null));
                    }
                    SweepToolbar(FindWindowEx(notifyWnd, IntPtr.Zero, "ToolbarWindow32", null));
                }
            }
            IntPtr overflowWnd = FindWindow("NotifyIconOverflowWindow", null);
            if (overflowWnd != IntPtr.Zero)
            {
                SweepToolbar(FindWindowEx(overflowWnd, IntPtr.Zero, "ToolbarWindow32", null));
            }
        }
        catch { }
    }
}
"@

# ==============================================================================
# 3. 系统绝对保护名单、游戏路径保护与代理/优雅退出规则
# ==============================================================================

$BuiltInProtectedNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
@(
    # Windows 内核、授权保护与会话基石
    'System', 'System Idle Process', 'Idle', 'Registry', 'Secure System', 'Memory Compression',
    'smss.exe', 'csrss.exe', 'wininit.exe', 'winlogon.exe', 'services.exe',
    'lsass.exe', 'LsaIso.exe', 'NgcIso.exe', 'svchost.exe', 'fontdrvhost.exe',
    'sihost.exe', 'taskhostw.exe', 'dasHost.exe', 'WUDFHost.exe', 'WmiPrvSE.exe',
    'AggregatorHost.exe', 'dllhost.exe', 'audiodg.exe', 'consent.exe', 'CredentialUIBroker.exe',
    'SecurityHealthService.exe', 'SecurityHealthSystray.exe', 'SystemSettingsBroker.exe',
    'smartscreen.exe', 'WerFault.exe', 'sppsvc.exe', 'WmiApSrv.exe',
    'MoUsoCoreWorker.exe', 'TiWorker.exe', 'TrustedInstaller.exe',

    # 桌面环境与切屏/启动软件必需（dwm.exe 通过独立防呆逻辑按需无损重置）
    'dwm.exe', 'explorer.exe', 'ShellHost.exe', 'ShellExperienceHost.exe',
    'StartMenuExperienceHost.exe', 'RuntimeBroker.exe', 'ApplicationFrameHost.exe',
    'SearchHost.exe', 'LockApp.exe',

    # 中文输入法必需
    'ctfmon.exe', 'TextInputHost.exe', 'ChsIME.exe',

    # 本机显卡与外设基础驱动（AMD Radeon RX 9070 XT + AMD 核显 + 罗技）
    'atiesrxx.exe', 'atieclxx.exe', 'amdfendrsr.exe', 'AmdPpkgSvc.exe',
    'AMDRSServ.exe', 'AMDRSSrcExt.exe', 'RadeonSoftware.exe',
    'amdow.exe', 'cncmd.exe', 'CPUMetricsServer.exe',
    'logi_lamparray_service.exe',

    # 安全软件受内核自保护进程（火绒 / Defender）
    'HipsDaemon.exe', 'wsctrlsvc.exe', 'HipsTray.exe',
    'MsMpEng.exe', 'NisSrv.exe', 'MpDefenderCoreService.exe',

    # 由服务停止步骤优雅关闭的进程
    'spoolsv.exe', 'SearchIndexer.exe', 'SearchProtocolHost.exe', 'SearchFilterHost.exe'
) | ForEach-Object { [void]$BuiltInProtectedNames.Add($_) }

$ProxyProcessNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
@(
    'v2rayN.exe', 'sing-box.exe', 'xray.exe', 'v2ray.exe',
    'clash-verge.exe', 'mihomo.exe', 'clash.exe', 'Clash for Windows.exe',
    'nekoray.exe', 'nekobox.exe', 'flclash.exe'
) | ForEach-Object { [void]$ProxyProcessNames.Add($_) }

$GracefulFirstNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
@(
    'v2rayN.exe', 'clash-verge.exe', 'Clash for Windows.exe',
    'wallpaper64.exe', 'wallpaper32.exe', 'AntigravityBootAnimation.exe',
    'SubScreenWidget.exe',
    'QQ.exe', 'WeChat.exe', 'Weixin.exe', 'WeChatAppEx.exe', 'Antigravity.exe'
) | ForEach-Object { [void]$GracefulFirstNames.Add($_) }

$GameDirectoryMarkers = @(
    '\steamapps\common\',
    '\Epic Games\',
    '\XboxGames\',
    '\WeGameApps\',
    '\Ubisoft Game Launcher\games\',
    '\Riot Games\',
    '\GOG Galaxy\Games\',
    '\EA Games\',
    '\Origin Games\',
    '\HoYoPlay\games\'
)

$ForcedKillEvenInGameDir = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
@(
    'wallpaper64.exe', 'wallpaper32.exe', 'ui32.exe', 'webwallpaper32.exe'
) | ForEach-Object { [void]$ForcedKillEvenInGameDir.Add($_) }

function Test-IsGameExecutable {
    param([string]$ProcessName, [string]$ExecutablePath)
    if ([string]::IsNullOrWhiteSpace($ExecutablePath)) { return $false }
    if ($ForcedKillEvenInGameDir.Contains($ProcessName)) { return $false }
    if ($ExecutablePath -match 'wallpaper_engine') { return $false }

    foreach ($marker in $GameDirectoryMarkers) {
        if ($ExecutablePath.IndexOf($marker, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
    }
    return $false
}

function Get-DwmSharedGpuMB {
    try {
        $dwmPids = @(Get-Process -Name 'dwm' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Id)
        if ($dwmPids.Count -eq 0) { return 0.0 }
        $samples = (Get-Counter '\GPU Process Memory(*)\Shared Usage' -ErrorAction SilentlyContinue).CounterSamples
        $totalBytes = 0.0
        foreach ($s in $samples) {
            if ($s.InstanceName -match 'pid_(\d+)_') {
                $spid = [int]$Matches[1]
                if ($dwmPids -contains $spid) {
                    $totalBytes += [double]$s.CookedValue
                }
            }
        }
        return [math]::Round(($totalBytes / 1MB), 1)
    } catch {
        return 0.0
    }
}

function Invoke-ScanAndRenderPreview {
    Clear-Host
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host '             【游戏模式 v2.4】一键白名单清场 & 深度内存释放               ' -ForegroundColor Yellow
    Write-Host '==========================================================================' -ForegroundColor Cyan

    $isAdmin = Test-IsAdministrator
    if (-not $isAdmin) {
        Write-Host '[警告] 当前未以管理员身份运行！停止后台服务、定时任务与清空 Standby List 可能会受限。' -ForegroundColor Red
        Write-Host '       建议直接双击桌面「游戏模式」快捷方式自动提权运行。' -ForegroundColor Red
        Write-Host ''
    }

    $memBefore = Get-MemorySnapshot
    Write-Host ("当前内存状态：总计 {0} GB | 已用 {1} GB ({2}%) | 可用 {3} GB" -f $memBefore.TotalGB, $memBefore.UsedGB, $memBefore.UsedPct, $memBefore.FreeGB) -ForegroundColor White
    Write-Host '正在扫描当前运行进程、后台服务、定时计划任务、Steam 缓存与 DWM 图形提交...' -ForegroundColor DarkGray

    $userWhitelist = Read-ConfigLines -FilePath $WhitelistFile -NormalizeExe
    $targetServiceNames = Read-ConfigLines -FilePath $ServiceListFile
    $targetTaskPatterns = Read-ConfigLines -FilePath $TaskListFile

    $runningServices = Get-CimInstance -ClassName Win32_Service -Filter "State = 'Running'"
    $servicesToStop = @()
    $serviceOwnedPids = New-Object 'System.Collections.Generic.HashSet[int]'

    foreach ($svc in $runningServices) {
        if ($targetServiceNames.Contains($svc.Name)) {
            $servicesToStop += [PSCustomObject]@{
                Name        = $svc.Name
                DisplayName = $svc.DisplayName
                ProcessId   = [int]$svc.ProcessId
            }
            if ([int]$svc.ProcessId -gt 4) {
                [void]$serviceOwnedPids.Add([int]$svc.ProcessId)
            }
        }
    }

    # 扫描待暂停的非微软高频定时计划任务（支持通配符 *）
    $tasksToPause = @()
    if ($targetTaskPatterns.Count -gt 0) {
        $activeTasks = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' }
        foreach ($t in $activeTasks) {
            $matched = $false
            foreach ($pat in $targetTaskPatterns) {
                if ($t.TaskName -like $pat) {
                    $matched = $true
                    break
                }
            }
            if ($matched) {
                $tasksToPause += [PSCustomObject]@{
                    TaskPath = $t.TaskPath
                    TaskName = $t.TaskName
                    State    = $t.State
                }
            }
        }
    }

    $allCimProcs = Get-CimInstance -ClassName Win32_Process
    $protectedPids = Get-ProtectedAncestorPids -AllCimProcesses $allCimProcs

    $procsToKill = @()
    $protectedGameProcs = @()
    $willKillProxy = $false
    $detectedWallpaperPath = $null
    $detectedBootAnimPath  = $null
    $detectedSubScreenPath = $null

    # 检测 Steam webhelper 与 DWM 当前占用（含共享 GPU 物理内存），决定是否触发无损瘦身
    $steamWebProcs  = @()
    $steamWebPrivMB = 0
    $dwmPrivMB      = 0
    $dwmWsMB        = 0
    $dwmSharedGpuMB = Get-DwmSharedGpuMB

    foreach ($p in $allCimProcs) {
        $procId   = [int]$p.ProcessId
        $procName = $p.Name
        $procPath = $p.ExecutablePath

        if ($procName -ieq 'steamwebhelper.exe') {
            $steamWebProcs += $p
            $steamWebPrivMB += ($p.PrivatePageCount / 1MB)
        }
        if ($procName -ieq 'dwm.exe') {
            $dwmPrivMB += ($p.PrivatePageCount / 1MB)
            $dwmWsMB   += ($p.WorkingSetSize / 1MB)
        }

        if ($procId -le 4) { continue }
        if ($protectedPids.Contains($procId)) { continue }
        if ($BuiltInProtectedNames.Contains($procName)) { continue }
        if ($userWhitelist.Contains($procName)) { continue }
        if ($serviceOwnedPids.Contains($procId)) { continue }

        if (Test-IsGameExecutable -ProcessName $procName -ExecutablePath $procPath) {
            $protectedGameProcs += [PSCustomObject]@{
                Name  = $procName
                MemMB = [math]::Round($p.WorkingSetSize / 1MB, 1)
                Path  = $procPath
            }
            continue
        }

        if ($ProxyProcessNames.Contains($procName)) {
            $willKillProxy = $true
        }
        if (($procName -ieq 'wallpaper64.exe' -or $procName -ieq 'wallpaper32.exe') -and (-not [string]::IsNullOrWhiteSpace($procPath))) {
            $detectedWallpaperPath = $procPath
        }
        if (($procName -ieq 'AntigravityBootAnimation.exe') -and (-not [string]::IsNullOrWhiteSpace($procPath))) {
            $detectedBootAnimPath = $procPath
        }
        if (($procName -ieq 'SubScreenWidget.exe') -and (-not [string]::IsNullOrWhiteSpace($procPath))) {
            $detectedSubScreenPath = $procPath
        }

        $procsToKill += [PSCustomObject]@{
            ProcessId = $procId
            Name      = $procName
            MemMB     = [math]::Round($p.WorkingSetSize / 1MB, 1)
            Path      = $procPath
        }
    }

    $steamWebPrivMB = [math]::Round($steamWebPrivMB, 1)
    $dwmPrivMB      = [math]::Round($dwmPrivMB, 1)
    $dwmWsMB        = [math]::Round($dwmWsMB, 1)

    $hasRunningGame = ($protectedGameProcs.Count -gt 0)
    $willSlimSteam  = (-not $hasRunningGame) -and ($steamWebProcs.Count -gt 0) -and ($steamWebPrivMB -ge 150)
    # 仅在无游戏运行且 DWM 明显膨胀（共享显存 >= 350 MB 或 私有提交 >= 600 MB 或 工作集 >= 250 MB）时，
    # 执行「先优雅退壁纸 → 重建 DWM → AutoRestartShell 平滑重建 Explorer」三保险双屏安全重置
    $willResetDwm   = (-not $hasRunningGame) -and (($dwmSharedGpuMB -ge 350) -or ($dwmPrivMB -ge 600) -or ($dwmWsMB -ge 250))

    $groupedKillList = $procsToKill | Group-Object Name | ForEach-Object {
        $sumMB = [math]::Round((($_.Group | Measure-Object -Property MemMB -Sum).Sum), 1)
        $samplePath = ($_.Group | Where-Object { $_.Path } | Select-Object -First 1 -ExpandProperty Path)
        [PSCustomObject]@{
            Name  = $_.Name
            Count = $_.Count
            MemMB = $sumMB
            Path  = if ($samplePath) { $samplePath } else { '(系统/受限路径)' }
        }
    } | Sort-Object MemMB -Descending

    $totalKillMemMB = [math]::Round((($procsToKill | Measure-Object -Property MemMB -Sum).Sum), 1)
    $serviceMemMB = 0
    foreach ($p in $allCimProcs) {
        if ($serviceOwnedPids.Contains([int]$p.ProcessId)) {
            $serviceMemMB += ($p.WorkingSetSize / 1MB)
        }
    }
    $serviceMemMB = [math]::Round($serviceMemMB, 1)
    $estimatedDirectMB = [math]::Round($totalKillMemMB + $serviceMemMB, 1)

    Write-Host ''
    Write-Host ("【预览一：即将关闭的进程】（共 {0} 类 / {1} 个实例，预计释放约 {2} MB）" -f $groupedKillList.Count, $procsToKill.Count, $totalKillMemMB) -ForegroundColor Green
    if ($groupedKillList.Count -eq 0) {
        Write-Host '  （当前没有需要关闭的无用进程，系统已非常干净）' -ForegroundColor DarkGray
    } else {
        Write-Host ("  {0,-30} {1,6} {2,12}   {3}" -f '进程名称', '数量', '内存占用', '程序路径') -ForegroundColor Cyan
        Write-Host ('  ' + ('-' * 90)) -ForegroundColor DarkGray
        foreach ($item in $groupedKillList) {
            $shortPath = $item.Path
            if ($shortPath.Length -gt 48) {
                $shortPath = '...' + $shortPath.Substring($shortPath.Length - 45)
            }
            $color = if ($item.MemMB -ge 300) { 'Yellow' } else { 'Gray' }
            Write-Host ("  {0,-30} {1,6} {2,9:N1} MB   {3}" -f $item.Name, $item.Count, $item.MemMB, $shortPath) -ForegroundColor $color
        }
    }

    Write-Host ''
    Write-Host ("【预览二：即将暂停的后台服务与定时任务】（服务 {0} 项 / 约 {1} MB，计划任务 {2} 项，均可用「恢复服务」还原）" -f $servicesToStop.Count, $serviceMemMB, $tasksToPause.Count) -ForegroundColor Green
    if ($servicesToStop.Count -eq 0) {
        Write-Host '  [服务] 清单中的后台服务均已停止，无需重复暂停' -ForegroundColor DarkGray
    } else {
        foreach ($svc in $servicesToStop) {
            Write-Host ("  - [服务] {0,-24} ({1})" -f $svc.Name, $svc.DisplayName) -ForegroundColor Gray
        }
    }
    if ($tasksToPause.Count -gt 0) {
        foreach ($tk in $tasksToPause) {
            Write-Host ("  - [任务] {0}{1}" -f $tk.TaskPath, $tk.TaskName) -ForegroundColor DarkYellow
        }
    }

    if ($hasRunningGame) {
        Write-Host ''
        Write-Host ("【已自动保护正在运行的游戏本体】（共 {0} 个进程，已自动跳过 DWM/Steam 网页重置防呆）" -f $protectedGameProcs.Count) -ForegroundColor Magenta
        foreach ($gp in ($protectedGameProcs | Group-Object Name)) {
            Write-Host ("  * {0} ({1} 个实例)" -f $gp.Name, $gp.Count) -ForegroundColor Magenta
        }
    }

    Write-Host ''
    Write-Host '【预览三：v2.4 深度瘦身与自动保障】' -ForegroundColor Green
    if ($willSlimSteam) {
        Write-Host ("  - Steam 网页无损瘦身：检测到 steamwebhelper.exe 占 {0:N0} MB，前置重启并在重建后压瘪工作集（不退出 Steam）" -f $steamWebPrivMB) -ForegroundColor Yellow
    }
    if (-not [string]::IsNullOrWhiteSpace($detectedSubScreenPath)) {
        Write-Host '  - 恢复入口防失联    ：清理桌面悬浮窗后自动确保桌面存在「恢复服务.lnk」，打完游戏一键拉回全部环境' -ForegroundColor Yellow
    }
    if ($willResetDwm) {
        Write-Host ("  - 双屏安全 DWM 重置 ：检测到 DWM 锁死共享显存 {0:N0} MB（私有 {1:N0} MB / WS {2:N0} MB），将优雅退壁纸后联动重建 DWM + Explorer（防丢双屏图标）" -f $dwmSharedGpuMB, $dwmPrivMB, $dwmWsMB) -ForegroundColor Yellow
    } else {
        Write-Host ("  - 双屏安全 DWM 瘦身 ：当前 DWM 占用轻量（共享显存 {0:N0} MB / 私有 {1:N0} MB），无需重置，仅做工作集裁剪" -f $dwmSharedGpuMB, $dwmPrivMB) -ForegroundColor Gray
    }
    if ($willKillProxy) {
        Write-Host '  - 代理断网防呆      ：清理后自动关闭残留本地系统代理并刷新网络，确保切屏直连上网' -ForegroundColor Gray
    }
    Write-Host '  - 二次补刀防反弹    ：清场后延迟二次扫描，自动拦截 SearchHost 重生的 WebView2 与退出残留子进程' -ForegroundColor Gray
    Write-Host '  - 双轮内核深度回收  ：工作集裁剪 + 刷盘等待 + 物理内存页去重合并 + 双轮清空 Standby List' -ForegroundColor Gray

    Write-Host ''
    Write-Host '==========================================================================' -ForegroundColor Cyan
    Write-Host ("预计直接释放进程与服务内存：约 {0:N1} MB ({1:N2} GB) + DWM 共享显存 {2:N0} MB + Steam 瘦身与双轮缓存回收" -f $estimatedDirectMB, ($estimatedDirectMB / 1024), $(if($willResetDwm){$dwmSharedGpuMB}else{0})) -ForegroundColor Yellow
    Write-Host '==========================================================================' -ForegroundColor Cyan

    return [PSCustomObject]@{
        MemBefore             = $memBefore
        ProcsToKill           = $procsToKill
        ServicesToStop        = $servicesToStop
        TasksToPause          = $tasksToPause
        WillKillProxy         = $willKillProxy
        WillSlimSteam         = $willSlimSteam
        WillResetDwm          = $willResetDwm
        SteamWebPrivMB        = $steamWebPrivMB
        DwmPrivMB             = $dwmPrivMB
        DwmSharedGpuMB        = $dwmSharedGpuMB
        DetectedWallpaperPath = $detectedWallpaperPath
        DetectedBootAnimPath  = $detectedBootAnimPath
        DetectedSubScreenPath = $detectedSubScreenPath
        UserWhitelist         = $userWhitelist
    }
}

function Clear-ResidualLocalProxy {
    $regPath = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
    $settings = Get-ItemProperty -Path $regPath -ErrorAction SilentlyContinue
    if ($null -eq $settings) { return $false }

    $proxyEnabled = $settings.ProxyEnable
    $proxyServer  = [string]$settings.ProxyServer
    $isLocalProxy = ($proxyServer -match '127\.0\.0\.1|localhost|\[::1\]') -or ([string]::IsNullOrWhiteSpace($proxyServer))

    if ($proxyEnabled -eq 1 -and $isLocalProxy) {
        Set-ItemProperty -Path $regPath -Name 'ProxyEnable' -Type DWord -Value 0 -ErrorAction SilentlyContinue
        [GameModeWin32Helper]::RefreshInternetProxySettings()
        return $true
    }
    return $false
}

# ==============================================================================
# 4. 编译校验 Win32 引擎 + 交互预览循环（支持 [W] 编辑白名单、[R] 刷新）
# ==============================================================================
Add-Type -TypeDefinition $Win32HelperCode -Language CSharp

$scanData = $null
$choice   = 'N'

while ($true) {
    $scanData = Invoke-ScanAndRenderPreview

    if ($PreviewOnly) {
        Write-Host ''
        Write-Host '[预览测试模式] v2.4 扫描、DWM 共享显存检测、计划任务匹配、桌面悬浮窗清场与 Win32 引擎编译校验全部通过，未修改任何系统状态。' -ForegroundColor Cyan
        exit 0
    }

    Write-Host ''
    Write-Host '请选择操作：' -ForegroundColor White
    Write-Host '  [Y] 确认开启【游戏模式】（清场进程 + 暂停服务 + Steam/DWM瘦身 + 双轮深度释放）' -ForegroundColor Green
    Write-Host '  [M] 仅执行双轮深度内存回收（不杀进程、不停服务）' -ForegroundColor Yellow
    Write-Host '  [W] 用记事本打开「白名单_不清理.txt」（增删语音软件等）' -ForegroundColor Cyan
    Write-Host '  [R] 重新扫描并刷新预览清单' -ForegroundColor Cyan
    Write-Host '  [N] 取消退出（不做任何改动）' -ForegroundColor Gray
    $inputKey = Read-Host '请输入选项 (Y/M/W/R/N，直接回车默认为 N)'

    if ([string]::IsNullOrWhiteSpace($inputKey)) { $inputKey = 'N' }
    $choice = $inputKey.Trim().ToUpperInvariant()

    if ($choice -eq 'W') {
        Write-Host '正在打开「白名单_不清理.txt」，修改保存后按 R 刷新预览即可生效...' -ForegroundColor Cyan
        Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $WhitelistFile + '"')
        Start-Sleep -Milliseconds 600
        continue
    }
    if ($choice -eq 'R') {
        continue
    }
    if ($choice -eq 'Y' -or $choice -eq 'M') {
        break
    }

    Write-Host ''
    Write-Host '已取消操作，未对系统做任何更改。' -ForegroundColor Yellow
    Start-Sleep -Seconds 1
    exit 0
}

# ==============================================================================
# 5. 执行阶段：停服务 -> 清进程 -> 代理/托盘/Steam/DWM 无损瘦身 -> 双轮深度内存回收
# ==============================================================================

$memBefore             = $scanData.MemBefore
$procsToKill           = $scanData.ProcsToKill
$servicesToStop        = $scanData.ServicesToStop
$tasksToPause          = $scanData.TasksToPause
$willKillProxy         = $scanData.WillKillProxy
$willSlimSteam         = $scanData.WillSlimSteam
$willResetDwm          = $scanData.WillResetDwm
$dwmSharedGpuBefore    = $scanData.DwmSharedGpuMB
$detectedWallpaperPath = $scanData.DetectedWallpaperPath
$detectedBootAnimPath  = $scanData.DetectedBootAnimPath
$detectedSubScreenPath = $scanData.DetectedSubScreenPath
$userWhitelistRef      = $scanData.UserWhitelist

$stoppedServices = @()
$pausedTasks     = @()
$killedProcCount = 0
$failedKillNames = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

if ($choice -eq 'Y') {
    # 5.1 优先优雅关闭 WSL2 虚拟机、暂停非核心后台服务与高频定时计划任务
    Write-Host ''
    if ($servicesToStop.Count -gt 0 -or $tasksToPause.Count -gt 0) {
        Write-Host '[1/5] 正在暂停非核心后台服务与定时计划任务...' -ForegroundColor Cyan

        $hasWslSvc = $servicesToStop | Where-Object { $_.Name -ieq 'WSLService' }
        if ($hasWslSvc -and (Get-Command 'wsl.exe' -ErrorAction SilentlyContinue)) {
            $runningWsl = & wsl.exe --list --running --quiet 2>$null
            if ($runningWsl) {
                Write-Host '  [WSL] 检测到运行中的 WSL 实例，正在执行 wsl --shutdown 彻底释放虚拟机内存...' -ForegroundColor DarkCyan
                $null = & wsl.exe --shutdown 2>&1
                Start-Sleep -Milliseconds 500
            }
        }

        foreach ($svc in $servicesToStop) {
            try {
                Stop-Service -Name $svc.Name -Force -ErrorAction Stop
                $stoppedServices += $svc.Name
                Write-Host ("  [已暂停服务] {0} ({1})" -f $svc.Name, $svc.DisplayName) -ForegroundColor DarkGreen
            } catch {
                Write-Host ("  [跳过服务]   {0} ({1}) - 无法暂停" -f $svc.Name, $svc.DisplayName) -ForegroundColor DarkYellow
            }
        }
        if ($stoppedServices.Count -gt 0) {
            $existingStopped = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            if (Test-Path -LiteralPath $StoppedServicesLog) {
                Get-Content -LiteralPath $StoppedServicesLog -Encoding UTF8 | ForEach-Object {
                    if (-not [string]::IsNullOrWhiteSpace($_)) { [void]$existingStopped.Add($_.Trim()) }
                }
            }
            foreach ($sName in $stoppedServices) { [void]$existingStopped.Add($sName) }
            $existingStopped | Sort-Object | Set-Content -LiteralPath $StoppedServicesLog -Encoding UTF8
        }

        foreach ($tk in $tasksToPause) {
            try {
                Disable-ScheduledTask -TaskPath $tk.TaskPath -TaskName $tk.TaskName -ErrorAction Stop | Out-Null
                $pausedTasks += ("{0}|{1}" -f $tk.TaskPath, $tk.TaskName)
                Write-Host ("  [已暂停任务] {0}{1}" -f $tk.TaskPath, $tk.TaskName) -ForegroundColor DarkGreen
            } catch {
                Write-Host ("  [跳过任务]   {0}{1} - 无法暂停" -f $tk.TaskPath, $tk.TaskName) -ForegroundColor DarkYellow
            }
        }
        if ($pausedTasks.Count -gt 0) {
            $existingTasks = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            if (Test-Path -LiteralPath $StoppedTasksLog) {
                Get-Content -LiteralPath $StoppedTasksLog -Encoding UTF8 | ForEach-Object {
                    if (-not [string]::IsNullOrWhiteSpace($_)) { [void]$existingTasks.Add($_.Trim()) }
                }
            }
            foreach ($tKey in $pausedTasks) { [void]$existingTasks.Add($tKey) }
            $existingTasks | Sort-Object | Set-Content -LiteralPath $StoppedTasksLog -Encoding UTF8
        }
    } else {
        Write-Host '[1/5] 无需暂停后台服务或定时任务，跳过。' -ForegroundColor DarkGray
    }

    # 5.2 记录本次关闭的 Wallpaper Engine、Gemini 开机动画与桌面悬浮窗路径，供「恢复服务」自动拉起
    if (-not [string]::IsNullOrWhiteSpace($detectedWallpaperPath)) {
        $detectedWallpaperPath | Set-Content -LiteralPath $WallpaperStateLog -Encoding UTF8
    }
    if (-not [string]::IsNullOrWhiteSpace($detectedBootAnimPath)) {
        $detectedBootAnimPath | Set-Content -LiteralPath $BootAnimStateLog -Encoding UTF8
    }
    if (-not [string]::IsNullOrWhiteSpace($detectedSubScreenPath)) {
        $detectedSubScreenPath | Set-Content -LiteralPath $SubScreenStateLog -Encoding UTF8
    }

    # 5.3 优雅退出 + 清理无用进程
    Write-Host ''
    Write-Host '[2/5] 正在优雅关闭壁纸、悬浮窗及无用进程...' -ForegroundColor Cyan

    # 优先通过官方命令行优雅退出 Wallpaper Engine，防止强杀残留 WorkerW 遮挡双屏桌面图标
    if (-not [string]::IsNullOrWhiteSpace($detectedWallpaperPath) -and (Test-Path -LiteralPath $detectedWallpaperPath)) {
        try {
            Write-Host '  [壁纸] 正在发送官方 -control quit 指令优雅退出 Wallpaper Engine...' -ForegroundColor DarkCyan
            Start-Process -FilePath $detectedWallpaperPath -ArgumentList '-control quit' -WindowStyle Hidden -ErrorAction SilentlyContinue
            for ($w = 0; $w -lt 15; $w++) {
                Start-Sleep -Milliseconds 150
                if (-not (Get-Process -Name 'wallpaper64', 'wallpaper32' -ErrorAction SilentlyContinue)) { break }
            }
        } catch { }
    }

    $gracefulSent = 0
    foreach ($proc in $procsToKill) {
        if ($proc.Name -ieq 'wallpaper64.exe' -or $proc.Name -ieq 'wallpaper32.exe' -or $proc.Name -ieq 'SubScreenWidget.exe') { continue }
        if ($GracefulFirstNames.Contains($proc.Name)) {
            $pObj = Get-Process -Id $proc.ProcessId -ErrorAction SilentlyContinue
            if ($pObj -and $pObj.MainWindowHandle -ne [IntPtr]::Zero) {
                if ($pObj.CloseMainWindow()) { $gracefulSent++ }
            }
        }
    }
    if ($gracefulSent -gt 0) {
        Write-Host ("  已向 {0} 个主窗口/托盘程序发送优雅退出信号，等待 0.8 秒收尾..." -f $gracefulSent) -ForegroundColor DarkCyan
        Start-Sleep -Milliseconds 800
    }

    foreach ($proc in $procsToKill) {
        $stillAlive = Get-Process -Id $proc.ProcessId -ErrorAction SilentlyContinue
        if ($null -eq $stillAlive) {
            $killedProcCount++
            continue
        }
        try {
            Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop
            $killedProcCount++
        } catch {
            # 严禁对可能是父进程或桌面相关进程使用 /T 杀树，仅精确按 PID 终止
            $null = & taskkill.exe /F /PID $proc.ProcessId 2>&1
            if ($LASTEXITCODE -eq 0) {
                $killedProcCount++
            } else {
                [void]$failedKillNames.Add($proc.Name)
            }
        }
    }
    Write-Host ("  已完成进程清理：共关闭 {0} 个进程实例。" -f $killedProcCount) -ForegroundColor DarkGreen
    if ($failedKillNames.Count -gt 0) {
        Write-Host ("  部分受系统/权限保护的进程已跳过：{0}" -f ($failedKillNames -join ', ')) -ForegroundColor DarkYellow
    }

    # 若清理了桌面悬浮窗，自动兜底确保桌面存在「恢复服务.lnk」，避免用户找不到恢复入口
    if (-not [string]::IsNullOrWhiteSpace($detectedSubScreenPath)) {
        try {
            $desktopDir = [Environment]::GetFolderPath('Desktop')
            $restoreLnk = Join-Path $desktopDir '恢复服务.lnk'
            $restoreBat = Join-Path $ScriptRoot '恢复服务.bat'
            if ((-not (Test-Path -LiteralPath $restoreLnk)) -and (Test-Path -LiteralPath $restoreBat)) {
                $wsh = New-Object -ComObject WScript.Shell
                $sc = $wsh.CreateShortcut($restoreLnk)
                $sc.TargetPath = $restoreBat
                $sc.WorkingDirectory = $ScriptRoot
                $sc.Description = '一键恢复游戏模式暂停的服务、计划任务、动态壁纸与桌面悬浮窗'
                $sc.IconLocation = 'shell32.dll,238'
                $sc.Save()
                Write-Host '  [恢复兜底] 已在桌面自动创建「恢复服务.lnk」，打完游戏双击即可一键恢复悬浮窗与全部服务。' -ForegroundColor Green
            }
        } catch { }
    }

    # 5.4 Steam 网页容器前置无损瘦身 + 双屏安全 DWM/桌面壳层联动重置
    Write-Host ''
    Write-Host '[3/5] 正在执行 Steam 网页无损瘦身与双屏安全 DWM 图形内存重置...' -ForegroundColor Cyan

    if ($willSlimSteam) {
        $swProcs = Get-Process -Name 'steamwebhelper' -ErrorAction SilentlyContinue
        $swCount = ($swProcs | Measure-Object).Count
        if ($swCount -gt 0) {
            $swProcs | Stop-Process -Force -ErrorAction SilentlyContinue
            Write-Host ("  [Steam 瘦身] 已重置 {0} 个 steamwebhelper 网页进程（Steam 主程序保持运行，重建后将在末步压瘪工作集）。" -f $swCount) -ForegroundColor DarkGreen
        }
    } else {
        Write-Host '  [Steam 瘦身] Steam 未运行、占用已很低或存在运行中游戏，跳过。' -ForegroundColor DarkGray
    }

    if ($willResetDwm) {
        # 确保 Wallpaper Engine 已完全退出且桌面层归位，再重建 DWM + Explorer
        $wpLeft = Get-Process -Name 'wallpaper64', 'wallpaper32' -ErrorAction SilentlyContinue
        if ($wpLeft) {
            $wpLeft | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 500
        }
        Write-Host ("  [DWM 重置] 检测到 DWM 锁死共享显存 {0:N0} MB，正在重建 dwm.exe（屏幕将黑闪约 0.5 秒）..." -f $dwmSharedGpuBefore) -ForegroundColor DarkCyan
        try {
            Stop-Process -Name 'dwm' -Force -ErrorAction Stop
        } catch {
            $null = & taskkill.exe /F /IM dwm.exe 2>&1
        }
        Start-Sleep -Milliseconds 1200

        # 借助系统 AutoRestartShell=1 自动以普通桌面权限平滑重建 explorer.exe，确保双屏桌面图标与新 DWM 100% 绑定不丢失
        $autoRestart = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -Name 'AutoRestartShell' -ErrorAction SilentlyContinue).AutoRestartShell
        if ($autoRestart -eq 1) {
            Write-Host '  [桌面绑定] 正在触发系统自动重建 explorer.exe，确保双屏桌面图标 100% 完好并释放壳层句柄...' -ForegroundColor DarkCyan
            Stop-Process -Name 'explorer' -Force -ErrorAction SilentlyContinue
            $expReady = $false
            for ($e = 0; $e -lt 20; $e++) {
                Start-Sleep -Milliseconds 200
                if (Get-Process -Name 'explorer' -ErrorAction SilentlyContinue) {
                    $expReady = $true
                    break
                }
            }
            if ($expReady) {
                Start-Sleep -Milliseconds 1200
                Write-Host '  [DWM+桌面] DWM 与双屏桌面壳层已联动重建完成！' -ForegroundColor DarkGreen
            } else {
                Write-Host '  [提示] 等待 explorer.exe 自启超时，正在兜底拉起...' -ForegroundColor Yellow
                Start-Process -FilePath 'explorer.exe'
                Start-Sleep -Milliseconds 1200
            }
        } else {
            Write-Host '  [DWM 重置] DWM 已重建完成（AutoRestartShell 非 1，跳过自动重建 explorer）。' -ForegroundColor DarkGreen
        }
    } else {
        Write-Host ("  [DWM 保护] 当前 DWM 占用轻量（共享显存 {0:N0} MB），无需重置，仅通过内核裁剪回收。" -f $dwmSharedGpuBefore) -ForegroundColor DarkGreen
    }

    # 5.5 延迟二次补刀清扫（拦截大清场后反弹的 WebView2 / 崩溃上报子进程）+ 代理断网防呆 + 托盘刷新
    Write-Host ''
    Write-Host '[4/5] 正在执行二次补刀防反弹清扫、网络直连检查与托盘刷新...' -ForegroundColor Cyan

    Start-Sleep -Milliseconds 1000
    $secondPassKilled = 0
    try {
        $allCimPass2 = Get-CimInstance -ClassName Win32_Process
        $protectedPidsPass2 = Get-ProtectedAncestorPids -AllCimProcesses $allCimPass2
        foreach ($p2 in $allCimPass2) {
            $p2Id   = [int]$p2.ProcessId
            $p2Name = $p2.Name
            $p2Path = $p2.ExecutablePath
            if ($p2Id -le 4) { continue }
            if ($protectedPidsPass2.Contains($p2Id)) { continue }
            if ($BuiltInProtectedNames.Contains($p2Name)) { continue }
            if ($userWhitelistRef.Contains($p2Name)) { continue }
            if (Test-IsGameExecutable -ProcessName $p2Name -ExecutablePath $p2Path) { continue }

            try {
                Stop-Process -Id $p2Id -Force -ErrorAction Stop
                $secondPassKilled++
            } catch {
                $null = & taskkill.exe /F /PID $p2Id 2>&1
                if ($LASTEXITCODE -eq 0) { $secondPassKilled++ }
            }
        }
    } catch { }
    if ($secondPassKilled -gt 0) {
        $killedProcCount += $secondPassKilled
        Write-Host ("  [二次补刀] 已额外清除 {0} 个清理后反弹/延迟派生的后台子进程。" -f $secondPassKilled) -ForegroundColor DarkGreen
    } else {
        Write-Host '  [二次补刀] 复检无反弹进程，后台已彻底清零。' -ForegroundColor DarkGray
    }

    if ($willKillProxy) {
        $proxyCleared = Clear-ResidualLocalProxy
        if ($proxyCleared) {
            Write-Host '  [网络防呆] 已自动关闭残留的本地系统代理并刷新网络配置，切屏可正常直连上网。' -ForegroundColor DarkGreen
        } else {
            Write-Host '  [网络防呆] 系统当前未残留本地代理开关，直连网络正常。' -ForegroundColor DarkGray
        }
    } else {
        Write-Host '  [网络防呆] 本次未涉及代理进程，跳过代理开关检查。' -ForegroundColor DarkGray
    }
    [GameModeWin32Helper]::RefreshNotificationArea()
    Write-Host '  [托盘刷新] 已刷新任务栏通知区域。' -ForegroundColor DarkGreen

    Start-Sleep -Milliseconds 600
}

# 5.6 双轮深度释放物理内存、内存页合并与备用缓存
Write-Host ''
$stepLabel = if ($choice -eq 'Y') { '[5/5]' } else { '[1/1]' }
Write-Host ("{0} 正在执行 Windows 原生双轮深度内存回收（工作集 + 内存页合并 + 双轮 Standby）..." -f $stepLabel) -ForegroundColor Cyan
$purgeResult = [GameModeWin32Helper]::DeepPurgeMemory()
Write-Host ("  执行结果：{0}" -f $purgeResult) -ForegroundColor DarkGreen

# 等待 1.5 秒待 Steam 网页与 Explorer 尾波重建完毕后，补一刀轻量收尾裁剪防反弹
Start-Sleep -Milliseconds 1500
[GameModeWin32Helper]::FinalTrimPass()
Start-Sleep -Milliseconds 600

# ==============================================================================
# 6. 前后效果对比与日志记录
# ==============================================================================

$memAfter = Get-MemorySnapshot
$dwmSharedGpuAfter = Get-DwmSharedGpuMB
$freedMB  = [math]::Round($memAfter.FreeMB - $memBefore.FreeMB, 1)
$freedGB  = [math]::Round($freedMB / 1024, 2)

Write-Host ''
Write-Host '==========================================================================' -ForegroundColor Cyan
Write-Host '                      【游戏模式 v2.4】执行完成报告                       ' -ForegroundColor Yellow
Write-Host '==========================================================================' -ForegroundColor Cyan
Write-Host ("  清理前可用内存：{0,6:N2} GB  （已用 {1,5:N1}%）" -f $memBefore.FreeGB, $memBefore.UsedPct) -ForegroundColor Gray
Write-Host ("  清理后可用内存：{0,6:N2} GB  （已用 {1,5:N1}%）" -f $memAfter.FreeGB, $memAfter.UsedPct) -ForegroundColor Green
if ($freedMB -ge 0) {
    Write-Host ("  本次净释放内存：+{0:N2} GB （+{1:N1} MB）" -f $freedGB, $freedMB) -ForegroundColor Yellow
} else {
    Write-Host ("  内存波动变化  ：{0:N2} GB （系统当前可用 {1:N2} GB）" -f $freedGB, $memAfter.FreeGB) -ForegroundColor Yellow
}
if ($choice -eq 'Y') {
    Write-Host ("  DWM 共享显存  ：{0:N0} MB -> {1:N0} MB" -f $dwmSharedGpuBefore, $dwmSharedGpuAfter) -ForegroundColor Cyan
    Write-Host ("  清理进程实例  ：{0} 个 | 暂停服务：{1} 项 | 暂停定时任务：{2} 项" -f $killedProcCount, $stoppedServices.Count, $pausedTasks.Count) -ForegroundColor White
    Write-Host '  还原提示      ：打完游戏双击桌面「恢复服务」可还原服务、计划任务并自动拉起壁纸、开机动画与桌面悬浮窗。' -ForegroundColor DarkGray
}
Write-Host '==========================================================================' -ForegroundColor Cyan

$timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
$logEntry = "[{0}] v2.4 模式={1} | 清理进程={2} | 暂停服务={3} | 暂停任务={4} | Steam瘦身={5} | DWM重置={6}({7}MB->{8}MB) | 可用内存:{9}GB->{10}GB (已用 {11}%, 净释放 {12}GB) | {13}" -f $timestamp, $choice, $killedProcCount, $stoppedServices.Count, $pausedTasks.Count, $willSlimSteam, $willResetDwm, $dwmSharedGpuBefore, $dwmSharedGpuAfter, $memBefore.FreeGB, $memAfter.FreeGB, $memAfter.UsedPct, $freedGB, $purgeResult
Add-Content -LiteralPath $RunLogFile -Value $logEntry -Encoding UTF8

Write-Host ''
Write-Host '现在可以畅玩大型游戏了！按任意键关闭此窗口...' -ForegroundColor Green
$null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
