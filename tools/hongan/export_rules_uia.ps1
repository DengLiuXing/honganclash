# 红岸加速器「进阶配置 → 附加规则」规则导出器（UI 语义树 + 滚轮）
# 用法：打开 App 到「附加规则」页并把列表滚到最顶部，然后：
#   pwsh -File .\export_rules_uia.ps1 -OutFile .\rules_516_hongan.txt
# 说明：Flutter 将每条规则暴露为 UIA Text 元素，值为完整规则行；逐屏滚动即可完整抓取。
param(
  [string]$OutFile = ".\rules_516_hongan.txt",
  [string]$WindowName = "红岸加速器",
  [int]$Notches = 2,
  [int]$MaxIter = 500,
  [int]$StopAfterIdle = 6,
  [int]$CursorX = 1150,
  [int]$CursorY = 700,
  [int]$ScrollTopNotches = 420
)

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type @"
using System;
using System.Runtime.InteropServices;
public class HonganUi {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr p);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool f);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, int data, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  public const uint WHEEL = 0x0800;
}
"@
[HonganUi]::SetProcessDPIAware() | Out-Null

$root = [System.Windows.Automation.AutomationElement]::RootElement
$clsCond = New-Object System.Windows.Automation.PropertyCondition(
  [System.Windows.Automation.AutomationElement]::ClassNameProperty, "FLUTTER_RUNNER_WIN32_WINDOW")

function Get-TargetWindow {
  $coll = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $clsCond)
  $found = $null
  for ($i = 0; $i -lt $coll.Count; $i++) {
    $el = $coll.Item($i)
    if ($el.Current.Name -like "*$WindowName*") { $found = $el }
  }
  return $found
}

$win = Get-TargetWindow
if (-not $win) { throw "找不到窗口：$WindowName（先启动 App 并打开「附加规则」页）" }

$hwnd = [IntPtr]$win.Current.NativeWindowHandle
$fg = [HonganUi]::GetForegroundWindow()
$ft = [HonganUi]::GetWindowThreadProcessId($fg, [IntPtr]::Zero)
$mt = [HonganUi]::GetCurrentThreadId()
[HonganUi]::AttachThreadInput($ft, $mt, $true) | Out-Null
[HonganUi]::BringWindowToTop($hwnd) | Out-Null
[HonganUi]::SetForegroundWindow($hwnd) | Out-Null
[HonganUi]::AttachThreadInput($ft, $mt, $false) | Out-Null
Start-Sleep -Milliseconds 400
[HonganUi]::SetCursorPos($CursorX, $CursorY) | Out-Null

# 先把列表滚回顶部（本脚本只向下抓）
if ($ScrollTopNotches -gt 0) {
  for ($i = 0; $i -lt $ScrollTopNotches; $i++) {
    [HonganUi]::mouse_event([HonganUi]::WHEEL, 0, 0, 120, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 20
  }
  Start-Sleep -Milliseconds 900
}

$rulePat = '^(DOMAIN|DOMAIN-SUFFIX|DOMAIN-KEYWORD|DOMAIN-REGEX|GEOSITE|GEOIP|IP-CIDR6?|SRC-IP-CIDR|SRC-PORT|DST-PORT|PROCESS-NAME|PROCESS-PATH|RULE-SET|MATCH|SUB-RULE|AND|OR|NOT|NETWORK|DSCP|UID|IN-TYPE|IN-USER|IN-NAME),'
$seen = New-Object System.Collections.Generic.List[string]
$set = New-Object 'System.Collections.Generic.HashSet[string]'
$idle = 0

for ($iter = 1; $iter -le $MaxIter; $iter++) {
  $win = Get-TargetWindow
  if (-not $win) { throw "窗口消失（iter=$iter）" }
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
  $new = 0
  for ($i = 0; $i -lt $all.Count; $i++) {
    $e = $all.Item($i)
    if ($e.Current.ControlType -eq [System.Windows.Automation.ControlType]::Text) {
      $n = $e.Current.Name
      if ($n -and $n -match $rulePat -and $set.Add($n)) {
        [void]$seen.Add($n)
        $new++
      }
    }
  }
  if ($new -eq 0) { $idle++ } else { $idle = 0 }
  if ($iter % 10 -eq 0) { "iter=$iter total=$($seen.Count) new=$new" }
  if ($idle -ge $StopAfterIdle) { break }
  for ($k = 0; $k -lt $Notches; $k++) {
    [HonganUi]::mouse_event([HonganUi]::WHEEL, 0, 0, -120, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 60
  }
  Start-Sleep -Milliseconds 320
}

$dir = Split-Path -Path $OutFile -Parent
if (-not $dir) { $dir = (Get-Location).Path }
$full = Join-Path (Resolve-Path -Path $dir).Path (Split-Path -Path $OutFile -Leaf)
[IO.File]::WriteAllLines($full, $seen, (New-Object System.Text.UTF8Encoding($false)))
"抓到 $($seen.Count) 条 → $OutFile"
"提示：起始位置若不是列表顶部，请先滚到顶再跑一次（本脚本只向下抓，不向上抓）。"
