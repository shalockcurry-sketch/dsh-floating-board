<#
  DSH · 桌面悬浮看板 2.0
  ------------------------------------------------
  DSH 的本地插件看板：总览 / 对话 / 工作台 / 任务 / 插件
  无边框 / 始终置顶 / 可拖动 / 可折叠 / 三套主题
  数据来自 DSH 插件的 data.json；工作台只是其中一个模块
#>
param(
    [int]$Theme = -1,
    [switch]$AllowSecond,
    [switch]$NoRefresh,
    [string]$StateDir = '',
    [string]$DataFile = ''
)

$ErrorActionPreference = 'Stop'

# ── 启动日志 / 启动确认（ACK）────────────────────────────
$script:EarlyState = if ($StateDir) { $StateDir }
    elseif ($env:DSH_FLOATING_BOARD_STATE) { $env:DSH_FLOATING_BOARD_STATE }
    else { $PSScriptRoot }
$script:AckPath = if ($env:DSH_FLOATING_BOARD_ACK) { $env:DSH_FLOATING_BOARD_ACK }
    else { Join-Path $script:EarlyState 'board.ack.json' }
$script:LogPath = if ($env:DSH_FLOATING_BOARD_LOG) { $env:DSH_FLOATING_BOARD_LOG }
    else { Join-Path $script:EarlyState 'board.log' }
$script:ShowRequestPath = Join-Path $script:EarlyState 'show.request'
function Write-BoardLog([string]$message) {
    try {
        $dir = Split-Path -Parent $script:LogPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Path $dir -Force) }
        $line = "[{0}] {1}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $message
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    } catch { }
}
function Write-AckFile([bool]$ok, [string]$errorText = '', [int]$code = 0) {
    try {
        $obj = [ordered]@{
            ok = $ok
            pid = [System.Diagnostics.Process]::GetCurrentProcess().Id
            started_at = (Get-Date).ToString('o')
            log = $script:LogPath
        }
        if (-not $ok) { $obj.error = $errorText; $obj.exit_code = $code }
        $tmp = "$($script:AckPath).tmp"
        ($obj | ConvertTo-Json -Compress) | Set-Content -LiteralPath $tmp -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination $script:AckPath -Force
    } catch { }
}
trap {
    $msg = $_.Exception.Message
    $detail = "$($_.InvocationInfo.PositionMessage)"
    Write-BoardLog "FATAL: $msg`n$detail`n$($_.ScriptStackTrace)"
    Write-AckFile $false "启动失败：$msg" 1
    try {
        [Windows.MessageBox]::Show("看板启动失败：$msg`n`n日志：$($script:LogPath)", 'DSH 悬浮看板', 'OK', 'Error') | Out-Null
    } catch { }
    exit 1
}
Write-BoardLog "脚本启动 PID=$([System.Diagnostics.Process]::GetCurrentProcess().Id)"

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml
try { Add-Type -AssemblyName System.Windows.Forms } catch { }

Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class DshBoardNative {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
    [DllImport("user32.dll")]
    public static extern bool EnumWindows(EnumProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")]
    public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")]
    public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")]
    public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
    [DllImport("user32.dll")]
    public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll", EntryPoint = "GetAsyncKeyState")]
public static extern short GetAsyncKeyState(short vKey);

    public static IntPtr FindByTitle(string title) {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            StringBuilder sb = new StringBuilder(256);
            GetWindowText(h, sb, 256);
            if (sb.ToString() == title) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
}
'@
try { [void][DshBoardNative]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch { }

# ── 单实例 ──────────────────────────────────────────────
$script:Mutex = New-Object System.Threading.Mutex($false, 'Local\DSH.FloatingBoard.SingleInstance')
$hasHandle = $false
try {
    $hasHandle = $script:Mutex.WaitOne(0)
} catch [System.Threading.AbandonedMutexException] {
    # 上一个实例异常退出时 WaitOne 会抛 AbandonedMutexException，但互斥量已归当前进程所有。
    $hasHandle = $true
} catch {
    $hasHandle = $false
}
if (-not $hasHandle -and -not $AllowSecond) {
    # 通知已运行的实例展开并前置，而不是静默退出。
    try {
        Set-Content -LiteralPath (Join-Path $script:EarlyState 'show.request') -Value (Get-Date).ToString('o') -Encoding UTF8
    } catch { }
    $h = [DshBoardNative]::FindByTitle('DSH 悬浮看板')
    if ($h -ne [IntPtr]::Zero) {
        [void][DshBoardNative]::ShowWindow($h, 9)
        [void][DshBoardNative]::SetForegroundWindow($h)
    }
    exit 0
}

# ── 路径与状态 ──────────────────────────────────────────
$script:StateDir = if ($StateDir) { $StateDir }
    elseif ($env:DSH_FLOATING_BOARD_STATE) { $env:DSH_FLOATING_BOARD_STATE }
    else { $PSScriptRoot }
$script:DataPath = if ($DataFile) { $DataFile }
    elseif ($env:DSH_FLOATING_BOARD_DATA) { $env:DSH_FLOATING_BOARD_DATA }
    else { Join-Path $PSScriptRoot 'data.json' }
$script:LivePath = Join-Path (Split-Path -Parent $script:DataPath) 'live.json'
$script:ConfigPath = Join-Path $script:StateDir '配置.json'
$script:RuntimePath = Join-Path $script:StateDir 'runtime.json'
# 未配置工作台时保持空路径；所有调用点都必须先判断空串，避免 PS 5.1 对
# Test-Path -LiteralPath '' 抛 ParameterBindingValidationException。
$script:FallbackTools = if ($env:DSH_WORKBENCH) { Join-Path $env:DSH_WORKBENCH '05-工具' } else { '' }
$script:ToolDir = $script:FallbackTools
$script:DataScript = if ($script:ToolDir) { Join-Path $script:ToolDir '看板数据.py' } else { '' }
$script:BoardJson = if ($script:ToolDir) { Join-Path $script:ToolDir '看板数据.json' } else { '' }
$script:CheckinScript = if ($script:ToolDir) { Join-Path $script:ToolDir '打卡.py' } else { '' }
$script:CockpitPath = if ($script:ToolDir) { Join-Path $script:ToolDir '学习驾驶舱.html' } else { '' }
$script:Closing = $false
$script:Ready = $false
$script:NoRefresh = [bool]$NoRefresh
$script:Data = $null
$script:Live = $null
$script:LiveStamp = $null
$script:LiveCheckedAt = $null
$script:ConvSig = ''
$script:SelectedConversationId = ''
$script:Board = $null
$script:Tab = 'overview'
$script:Refreshing = $false
$script:RefreshProc = $null
$script:CheckingIn = $false
$script:CheckinProc = $null
$script:LastHover = Get-Date
$script:WeekFills = @()
$script:WeekLabels = @()

# Python 解释器：py 启动器 → PATH 中的 python → 常见安装位置
$script:PyExe = $null
$script:PyArgsPrefix = @()
$pyLauncher = Join-Path $env:SystemRoot 'py.exe'
if (Test-Path -LiteralPath $pyLauncher) {
    $script:PyExe = $pyLauncher
    $script:PyArgsPrefix = @('-3')
} else {
    foreach ($cmdName in @('python', 'python3')) {
        $cmd = Get-Command $cmdName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
            $script:PyExe = $cmd.Source
            break
        }
    }
    if (-not $script:PyExe) {
        foreach ($cand in @(
            (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python314\python.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python313\python.exe'),
            (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe')
        )) {
            if (Test-Path -LiteralPath $cand) { $script:PyExe = $cand; break }
        }
    }
}

$script:State = @{
    x = $null; y = $null; theme = 0; topMost = $true; collapsed = $true; tab = 'overview'
}
if (Test-Path -LiteralPath $script:ConfigPath) {
    try {
        $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($k in @('x','y','theme','topMost','collapsed','tab')) {
            if ($null -ne $raw.$k) { $script:State[$k] = $raw.$k }
        }
    } catch {
        Write-BoardLog "读取配置失败：$($_.Exception.Message)"
    }
}
if ($Theme -ge 0) { $script:State.theme = $Theme }
if (@('overview','conversations','workbench','tasks','plugins') -notcontains [string]$script:State.tab) { $script:State.tab = 'overview' }
$script:Tab = [string]$script:State.tab

# ── 主题 ────────────────────────────────────────────────
$script:Themes = @(
    [pscustomobject]@{
        Name='夜航'; CardA='#FB182436'; CardB='#FB0A1320'; Line='#33FFFFFF';
        Ink='#F2F6FA'; Muted='#A9BACB'; Faint='#8498AC'; Accent='#5CC8FF'; Accent2='#8FA8FF';
        Warn='#F4B26A'; Chip='#12FFFFFF'; Track='#12FFFFFF'; Hover='#1CFFFFFF'; Btn='#10FFFFFF';
        PrimaryFg='#06131F'; Shadow='#000000'; ShadowOpacity=0.55
    },
    [pscustomobject]@{
        Name='晨雾'; CardA='#FCFBF9F4'; CardB='#FCF0E8DC'; Line='#30000000';
        Ink='#2A3340'; Muted='#56646F'; Faint='#68747F'; Accent='#2F7E8C'; Accent2='#5B8C7A';
        Warn='#B5651D'; Chip='#B8FFFFFF'; Track='#0D000000'; Hover='#12000000'; Btn='#8CFFFFFF';
        PrimaryFg='#FFFFFF'; Shadow='#3A2C1E'; ShadowOpacity=0.28
    },
    [pscustomobject]@{
        Name='雾蓝'; CardA='#FB142542'; CardB='#FB091424'; Line='#33A9C4FF';
        Ink='#EEF3FF'; Muted='#AAB9D6'; Faint='#8497BA'; Accent='#9DBEFF'; Accent2='#6FE3D2';
        Warn='#FFC98A'; Chip='#12FFFFFF'; Track='#16FFFFFF'; Hover='#1AFFFFFF'; Btn='#12FFFFFF';
        PrimaryFg='#0A1424'; Shadow='#000000'; ShadowOpacity=0.5
    }
)
if ($script:State.theme -lt 0 -or $script:State.theme -ge $script:Themes.Count) { $script:State.theme = 0 }

$xamlText = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        x:Name="Root" Title="DSH 悬浮看板"
        Width="420" Height="580" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" Topmost="True" ShowInTaskbar="False"
        ShowActivated="False" ResizeMode="NoResize" WindowStartupLocation="Manual"
        FontFamily="Microsoft YaHei UI" UseLayoutRounding="True"
        SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="Grayscale" Opacity="1">
  <Window.Resources>
    <SolidColorBrush x:Key="Ink" Color="#F2F6FA"/>
    <SolidColorBrush x:Key="Muted" Color="#A9BACB"/>
    <SolidColorBrush x:Key="Faint" Color="#8498AC"/>
    <SolidColorBrush x:Key="Accent" Color="#5CC8FF"/>
    <SolidColorBrush x:Key="Accent2" Color="#8FA8FF"/>
    <SolidColorBrush x:Key="Warn" Color="#F4B26A"/>
    <SolidColorBrush x:Key="Line" Color="#33FFFFFF"/>
    <SolidColorBrush x:Key="ChipBg" Color="#12FFFFFF"/>
    <SolidColorBrush x:Key="Track" Color="#12FFFFFF"/>
    <SolidColorBrush x:Key="Hover" Color="#1CFFFFFF"/>
    <SolidColorBrush x:Key="BtnBg" Color="#10FFFFFF"/>
    <SolidColorBrush x:Key="PrimaryFg" Color="#06131F"/>

    <Style x:Key="IconBtn" TargetType="Button">
      <Setter Property="Width" Value="32"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Foreground" Value="{DynamicResource Muted}"/>
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="True"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bg" Property="Background" Value="{DynamicResource Hover}"/>
                <Setter Property="Foreground" Value="{DynamicResource Ink}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="GhostBtn" TargetType="Button">
      <Setter Property="Height" Value="32"/>
      <Setter Property="Padding" Value="8,0"/>
      <Setter Property="Background" Value="{DynamicResource BtnBg}"/>
      <Setter Property="Foreground" Value="{DynamicResource Ink}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="True"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="10" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bg" Property="Background" Value="{DynamicResource Hover}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryBtn" TargetType="Button">
      <Setter Property="Height" Value="32"/>
      <Setter Property="Padding" Value="8,0"/>
      <Setter Property="Background" Value="{DynamicResource Accent}"/>
      <Setter Property="Foreground" Value="{DynamicResource PrimaryFg}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="10"
                    Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bg" Property="Opacity" Value="0.86"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="TabBtn" TargetType="Button">
      <Setter Property="Height" Value="30"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource Muted}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Focusable" Value="True"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bg" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bg" Property="Background" Value="{DynamicResource Hover}"/>
                <Setter Property="Foreground" Value="{DynamicResource Ink}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid x:Name="RootGrid" Margin="22">
    <Border x:Name="Card" CornerRadius="20" BorderThickness="1"
            BorderBrush="{DynamicResource Line}" Background="#F7121E2E">
      <Border.Effect>
        <DropShadowEffect x:Name="CardShadow" BlurRadius="26" ShadowDepth="6"
                          Direction="270" Opacity="0.55" Color="#000000"/>
      </Border.Effect>

      <Grid>
        <!-- ═══ 完整看板 ═══ -->
        <Grid x:Name="FullPanel" Margin="16,13,16,11">
          <Grid.RowDefinitions>
            <RowDefinition Height="36"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>

          <!-- 标题 / 拖动区 -->
          <Grid x:Name="DragHeader" Grid.Row="0" Background="Transparent">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <Ellipse Width="8" Height="8" Fill="{DynamicResource Accent}"/>
              <TextBlock Text="DSH · 桌面看板" Margin="8,0,0,0" FontSize="11.5"
                         FontWeight="SemiBold" Foreground="{DynamicResource Ink}"
                         VerticalAlignment="Center" ToolTip="Ctrl+Alt+B 唤出/折叠 · Esc 收起"/>
            </StackPanel>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
              <Button x:Name="BtnPin" Style="{StaticResource IconBtn}" Content="&#xE718;" ToolTip="置顶" AutomationProperties.Name="切换置顶"/>
              <Button x:Name="BtnTheme" Style="{StaticResource IconBtn}" Content="&#xE790;" ToolTip="切换主题" AutomationProperties.Name="切换主题"/>
              <Button x:Name="BtnMini" Style="{StaticResource IconBtn}" Content="&#xE921;" ToolTip="收起到迷你条" AutomationProperties.Name="收起看板"/>
              <Button x:Name="BtnClose" Style="{StaticResource IconBtn}" Content="&#xE8BB;" ToolTip="退出（需确认）" Margin="12,0,0,0" AutomationProperties.Name="退出看板"/>
            </StackPanel>
          </Grid>

          <!-- 模块切换 -->
          <Border Grid.Row="1" Margin="0,9,0,0" Padding="2" CornerRadius="10"
                  Background="{DynamicResource ChipBg}" BorderBrush="{DynamicResource Line}" BorderThickness="1">
            <UniformGrid Columns="5" Height="32">
              <Button x:Name="TabOverview" Content="总览" Style="{StaticResource TabBtn}" Tag="overview" Margin="1,0"/>
              <Button x:Name="TabConversations" Content="对话" Style="{StaticResource TabBtn}" Tag="conversations" Margin="1,0"/>
              <Button x:Name="TabWorkbench" Content="工作台" Style="{StaticResource TabBtn}" Tag="workbench" Margin="1,0"/>
              <Button x:Name="TabTasks" Content="任务" Style="{StaticResource TabBtn}" Tag="tasks" Margin="1,0"/>
              <Button x:Name="TabPlugins" Content="插件" Style="{StaticResource TabBtn}" Tag="plugins" Margin="1,0"/>
            </UniformGrid>
          </Border>

          <!-- 内容 -->
          <Grid Grid.Row="2" Margin="0,10,0,0">
            <!-- 总览 -->
            <ScrollViewer x:Name="OverviewPanel" VerticalScrollBarVisibility="Auto"
                          HorizontalScrollBarVisibility="Disabled" Focusable="False">
              <StackPanel>
                <Border CornerRadius="14" Background="{DynamicResource ChipBg}"
                        BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="14,11">
                  <Grid>
                    <StackPanel>
                      <StackPanel Orientation="Horizontal">
                        <Ellipse x:Name="DshStatusDot" Width="7" Height="7" Fill="{DynamicResource Accent}" VerticalAlignment="Center"/>
                        <TextBlock x:Name="DshStatus" Text="DSH 运行中" Margin="7,0,0,0" FontSize="12"
                                   FontWeight="SemiBold" Foreground="{DynamicResource Ink}" VerticalAlignment="Center"/>
                      </StackPanel>
                      <TextBlock x:Name="DshMeta" Text="desktop · 正在同步" Margin="0,4,0,0"
                                 FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshUpdated" Text="数据 —" Margin="0,2,0,0"
                                 FontSize="10" Foreground="{DynamicResource Faint}"/>
                    </StackPanel>
                    <StackPanel HorizontalAlignment="Right" VerticalAlignment="Center">
                      <TextBlock x:Name="DshCost" Text="¥0.00" FontSize="24" FontWeight="Bold"
                                 FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                 Foreground="{DynamicResource Accent}" HorizontalAlignment="Right"/>
                      <TextBlock Text="今日用量" FontSize="10" Foreground="{DynamicResource Faint}"
                                 HorizontalAlignment="Right"/>
                    </StackPanel>
                  </Grid>
                </Border>

                <Border Margin="0,10,0,0" CornerRadius="12" Background="{DynamicResource ChipBg}"
                        BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="10,8">
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                      <TextBlock Text="今日会话" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshSessions" Text="0" FontSize="15" FontWeight="Bold"
                                 FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                 Foreground="{DynamicResource Accent}" Margin="0,2,0,0"/>
                    </StackPanel>
                    <Border Grid.Column="1" Width="1" Height="22" Background="{DynamicResource Line}" Margin="8,0"/>
                    <StackPanel Grid.Column="2" Margin="2,0,0,0">
                      <TextBlock Text="待办任务" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshTasks" Text="0" FontSize="15" FontWeight="Bold"
                                 FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                 Foreground="{DynamicResource Ink}" Margin="0,2,0,0"/>
                    </StackPanel>
                    <Border Grid.Column="3" Width="1" Height="22" Background="{DynamicResource Line}" Margin="8,0"/>
                    <StackPanel Grid.Column="4" Margin="2,0,0,0">
                      <TextBlock Text="已装插件" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshPlugins" Text="0" FontSize="15" FontWeight="Bold"
                                 FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                 Foreground="{DynamicResource Ink}" Margin="0,2,0,0"/>
                    </StackPanel>
                    <Border Grid.Column="5" Width="1" Height="22" Background="{DynamicResource Line}" Margin="8,0"/>
                    <StackPanel Grid.Column="6" Margin="2,0,0,0">
                      <TextBlock Text="工作台打卡" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshStreak" Text="—" FontSize="15" FontWeight="Bold"
                                 FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                 Foreground="{DynamicResource Accent2}" Margin="0,2,0,0"/>                    </StackPanel>
                  </Grid>
                </Border>

                <Grid Margin="0,12,0,0">
                  <TextBlock Text="最近活跃" FontSize="10" Foreground="{DynamicResource Muted}"/>
                  <TextBlock x:Name="RecentMeta" Text="" FontSize="10" Foreground="{DynamicResource Faint}"
                             HorizontalAlignment="Right"/>
                </Grid>
                <ItemsControl x:Name="RecentList" Margin="0,2,0,0">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <Grid Height="22">
                        <TextBlock Text="{Binding Name}" FontSize="10.5" Foreground="{DynamicResource Ink}"
                                   VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                        <TextBlock Text="{Binding Meta}" FontSize="10" Foreground="{DynamicResource Faint}"
                                   HorizontalAlignment="Right" VerticalAlignment="Center"/>
                      </Grid>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>

                <Border Margin="0,12,0,0" CornerRadius="12" Background="{DynamicResource ChipBg}"
                        BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="10,8">
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                      <TextBlock Text="近 7 天会话" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshWeekSessions" Text="0" FontSize="14" FontWeight="SemiBold"
                                 Foreground="{DynamicResource Ink}" Margin="0,2,0,0"/>
                    </StackPanel>
                    <StackPanel Grid.Column="1" Margin="10,0,0,0">
                      <TextBlock Text="任务完成" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshDoneTasks" Text="0" FontSize="14" FontWeight="SemiBold"
                                 Foreground="{DynamicResource Ink}" Margin="0,2,0,0"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2" Margin="10,0,0,0">
                      <TextBlock Text="DSH 余额" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <TextBlock x:Name="DshBalance" Text="—" FontSize="14" FontWeight="SemiBold"
                                 Foreground="{DynamicResource Accent2}" Margin="0,2,0,0"/>
                    </StackPanel>
                  </Grid>
                </Border>

                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Button x:Name="BtnOpenDsh" Grid.Column="0" Content="打开 DSH" Style="{StaticResource PrimaryBtn}"
                          Margin="0,0,4,0"/>
                  <Button x:Name="BtnOverviewRefresh" Grid.Column="1" Content="刷新" Style="{StaticResource GhostBtn}"
                          Margin="4,0,4,0"/>
                  <Button x:Name="BtnGoWorkbench" Grid.Column="2" Content="工作台 ›" Style="{StaticResource GhostBtn}"
                          Margin="4,0,0,0"/>
                </Grid>
              </StackPanel>
            </ScrollViewer>

            <!-- 对话 -->
            <ScrollViewer x:Name="ConversationsPanel" Visibility="Collapsed" VerticalScrollBarVisibility="Auto"
                          HorizontalScrollBarVisibility="Disabled" Focusable="False">
              <StackPanel>
                <Border CornerRadius="14" Background="{DynamicResource ChipBg}" BorderBrush="{DynamicResource Line}"
                        BorderThickness="1" Padding="14,11">
                  <Grid>
                    <StackPanel>
                      <StackPanel Orientation="Horizontal">
                        <Ellipse x:Name="ConvLiveDot" Width="7" Height="7" Fill="{DynamicResource Accent}"
                                 VerticalAlignment="Center"/>
                        <TextBlock x:Name="ConvTitle" Text="正在进行的对话" Margin="7,0,0,0" FontSize="12"
                                   FontWeight="SemiBold" Foreground="{DynamicResource Ink}" VerticalAlignment="Center"/>
                      </StackPanel>
                      <TextBlock x:Name="ConvMeta" Text="等待 DSH 对话" Margin="0,4,0,0"
                                 FontSize="10" Foreground="{DynamicResource Muted}"/>
                    </StackPanel>
                    <Border HorizontalAlignment="Right" VerticalAlignment="Center" Background="{DynamicResource Track}"
                            BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="10" Padding="9,3">
                      <TextBlock x:Name="ConvCount" Text="0" FontSize="11" FontWeight="SemiBold"
                                 Foreground="{DynamicResource Accent}"/>
                    </Border>
                  </Grid>
                </Border>

                <WrapPanel x:Name="ConversationTabs" Orientation="Horizontal" Margin="0,10,0,0"/>

                <Border x:Name="ConversationEmpty" Visibility="Collapsed" Margin="0,10,0,0" CornerRadius="12"
                        Background="{DynamicResource ChipBg}" BorderBrush="{DynamicResource Line}" BorderThickness="1"
                        Padding="16,18">
                  <StackPanel>
                    <TextBlock x:Name="ConvEmptyTitle" Text="现在没有进行中的对话" FontSize="11" FontWeight="SemiBold"
                               Foreground="{DynamicResource Ink}"/>
                    <TextBlock x:Name="ConvEmptyHint" Text="在 DSH 里发一条消息，这里会实时显示最近的对话。" FontSize="10"
                               Foreground="{DynamicResource Faint}" Margin="0,5,0,0" TextWrapping="Wrap"/>
                  </StackPanel>
                </Border>

                <Border x:Name="ConversationCard" Visibility="Collapsed" Margin="0,10,0,0" CornerRadius="12"
                        Background="{DynamicResource ChipBg}" BorderBrush="{DynamicResource Line}" BorderThickness="1"
                        Padding="12,10">
                  <StackPanel>
                    <Grid>
                      <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                        <Ellipse x:Name="ConvStatusDot" Width="6" Height="6" Fill="{DynamicResource Accent}"
                                 VerticalAlignment="Center"/>
                        <TextBlock x:Name="ConvWorkspace" Text="DSH" Margin="6,0,0,0" FontSize="10"
                                   Foreground="{DynamicResource Muted}" VerticalAlignment="Center"/>
                      </StackPanel>
                      <TextBlock x:Name="ConvUpdated" Text="" FontSize="10" Foreground="{DynamicResource Faint}"
                                 HorizontalAlignment="Right" VerticalAlignment="Center"/>
                    </Grid>
                    <TextBlock x:Name="ConvSessionTitle" Text="" FontSize="12.5" FontWeight="SemiBold"
                               Foreground="{DynamicResource Ink}" Margin="0,3,0,0" TextWrapping="Wrap"
                               TextTrimming="CharacterEllipsis"/>
                    <StackPanel x:Name="ConversationMessages" Margin="0,8,0,0"/>
                    <TextBlock x:Name="ConvHint" Text="最近消息 · 每 3 秒同步" FontSize="10"
                               Foreground="{DynamicResource Faint}" Margin="0,7,0,0"/>
                  </StackPanel>
                </Border>

                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Button x:Name="BtnConvOpenDsh" Grid.Column="0" Content="打开 DSH" Style="{StaticResource PrimaryBtn}"
                          Margin="0,0,4,0"/>
                  <Button x:Name="BtnConvRefresh" Grid.Column="1" Content="刷新" Style="{StaticResource GhostBtn}"
                          Margin="4,0,0,0"/>
                </Grid>
              </StackPanel>
            </ScrollViewer>

            <!-- 工作台 -->
            <ScrollViewer x:Name="WorkbenchPanel" Visibility="Collapsed" VerticalScrollBarVisibility="Auto"
                          HorizontalScrollBarVisibility="Disabled" Focusable="False">
              <StackPanel>
                <Grid Margin="0,0,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <StackPanel>
                    <TextBlock Text="距初试" FontSize="10" Foreground="{DynamicResource Muted}"/>
                    <StackPanel Orientation="Horizontal" Margin="0,0,0,0">
                      <TextBlock x:Name="ExamDays" Text="—" FontSize="40" FontWeight="Bold"
                                 FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                 Foreground="{DynamicResource Ink}" LineStackingStrategy="BlockLineHeight" LineHeight="46"/>
                      <TextBlock x:Name="ExamUnit" Text="天" FontSize="12" Foreground="{DynamicResource Muted}"
                                 VerticalAlignment="Bottom" Margin="5,0,0,7"/>
                    </StackPanel>
                    <TextBlock x:Name="ExamDate" Text="2028-12-23" FontSize="10"
                               Foreground="{DynamicResource Faint}" Margin="1,0,0,0"/>
                  </StackPanel>
                  <StackPanel Grid.Column="1" VerticalAlignment="Bottom" HorizontalAlignment="Right" Margin="0,0,0,5">
                    <Border Background="{DynamicResource ChipBg}" CornerRadius="9" Padding="9,4"
                            HorizontalAlignment="Right" BorderBrush="{DynamicResource Line}" BorderThickness="1">
                      <TextBlock x:Name="PhasePill" Text="P0 · 地基" FontSize="10"
                                 Foreground="{DynamicResource Accent}"/>
                    </Border>
                    <TextBlock x:Name="PhaseDay" Text="第 33 / 92 天" FontSize="10"
                               Foreground="{DynamicResource Muted}" HorizontalAlignment="Right" Margin="0,5,0,0"/>
                    <TextBlock x:Name="PhaseNext" Text="下一阶段 · 60 天后" FontSize="10"
                               Foreground="{DynamicResource Faint}" HorizontalAlignment="Right" Margin="0,2,0,0"/>
                  </StackPanel>
                </Grid>

                <Grid Margin="0,9,0,0">
                  <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                  </Grid.RowDefinitions>
                  <Grid Grid.Row="0">
                    <TextBlock Text="阶段进度" FontSize="10" Foreground="{DynamicResource Muted}"/>
                    <TextBlock x:Name="PhasePct" Text="36%" FontSize="10" Foreground="{DynamicResource Accent}"
                               HorizontalAlignment="Right"/>
                  </Grid>
                  <Border x:Name="PhaseTrack" Grid.Row="1" Height="5" Background="{DynamicResource Track}"
                          CornerRadius="3" Margin="0,6,0,0">
                    <Border x:Name="PhaseFill" HorizontalAlignment="Left" Width="0"
                            Background="{DynamicResource Accent}" CornerRadius="3"/>
                  </Border>
                </Grid>

                <Border Margin="0,11,0,0" CornerRadius="12" Background="{DynamicResource ChipBg}"
                        BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="10,8">
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/>
                      <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0">
                      <TextBlock Text="今日专注" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <StackPanel Orientation="Horizontal" Margin="0,2,0,0">
                        <TextBlock x:Name="StatToday" Text="0" FontSize="15" FontWeight="Bold"
                                   FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                   Foreground="{DynamicResource Accent}"/>
                        <TextBlock x:Name="StatTodayUnit" Text="/ 60 min" FontSize="10"
                                   Foreground="{DynamicResource Faint}" VerticalAlignment="Bottom" Margin="2,0,0,2"/>
                      </StackPanel>
                    </StackPanel>
                    <Border Grid.Column="1" Width="1" Height="22" Background="{DynamicResource Line}" Margin="8,0"/>
                    <StackPanel Grid.Column="2" Margin="2,0,0,0">
                      <TextBlock Text="连续打卡" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <StackPanel Orientation="Horizontal" Margin="0,2,0,0">
                        <TextBlock x:Name="StatStreak" Text="0" FontSize="15" FontWeight="Bold"
                                   FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                   Foreground="{DynamicResource Accent2}"/>
                        <TextBlock Text="天" FontSize="10" Foreground="{DynamicResource Faint}"
                                   VerticalAlignment="Bottom" Margin="2,0,0,2"/>
                      </StackPanel>
                    </StackPanel>
                    <Border Grid.Column="3" Width="1" Height="22" Background="{DynamicResource Line}" Margin="8,0"/>
                    <StackPanel Grid.Column="4" Margin="2,0,0,0">
                      <TextBlock Text="到期复习" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <StackPanel Orientation="Horizontal" Margin="0,2,0,0">
                        <TextBlock x:Name="StatReview" Text="0" FontSize="15" FontWeight="Bold"
                                   FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                   Foreground="{DynamicResource Ink}"/>
                        <TextBlock Text="项" FontSize="10" Foreground="{DynamicResource Faint}"
                                   VerticalAlignment="Bottom" Margin="2,0,0,2"/>
                      </StackPanel>
                    </StackPanel>
                    <Border Grid.Column="5" Width="1" Height="22" Background="{DynamicResource Line}" Margin="8,0"/>
                    <StackPanel Grid.Column="6" Margin="2,0,0,0">
                      <TextBlock Text="错题重做" FontSize="10" Foreground="{DynamicResource Muted}"/>
                      <StackPanel Orientation="Horizontal" Margin="0,2,0,0">
                        <TextBlock x:Name="StatWrong" Text="0" FontSize="15" FontWeight="Bold"
                                   FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                                   Foreground="{DynamicResource Ink}"/>
                        <TextBlock Text="道" FontSize="10" Foreground="{DynamicResource Faint}"
                                   VerticalAlignment="Bottom" Margin="2,0,0,2"/>
                      </StackPanel>
                    </StackPanel>
                  </Grid>
                </Border>

                <Grid Margin="0,11,0,0">
                  <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                  </Grid.RowDefinitions>
                  <Grid>
                    <TextBlock Text="近 7 天" FontSize="10" Foreground="{DynamicResource Muted}"/>
                    <TextBlock x:Name="WeekTotal" Text="近 7 天 · 还没有记录" FontSize="10"
                               Foreground="{DynamicResource Faint}" HorizontalAlignment="Right"/>
                  </Grid>
                  <Grid x:Name="WeekBars" Grid.Row="1" Height="38" Margin="0,5,0,0">
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="*"/>
                    </Grid.ColumnDefinitions>
                  </Grid>
                  <Border Grid.Row="1" Height="1" VerticalAlignment="Bottom" Background="{DynamicResource Line}"
                          Opacity="0.5" Margin="0,0,0,11"/>
                  <TextBlock x:Name="WeekEmpty" Grid.Row="1" Height="38" Text="还没有打卡记录 · 点「＋ 30 min」开始"
                             FontSize="10" Foreground="{DynamicResource Faint}" VerticalAlignment="Center"
                             Visibility="Collapsed"/>
                </Grid>

                <Border Margin="0,11,0,0" CornerRadius="12" Background="{DynamicResource ChipBg}"
                        BorderBrush="{DynamicResource Line}" BorderThickness="1" Padding="10,8">
                  <Grid>
                    <Grid.ColumnDefinitions>
                      <ColumnDefinition Width="*"/>
                      <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel>
                      <StackPanel Orientation="Horizontal">
                        <TextBlock Text="薄弱点" FontSize="10" Foreground="{DynamicResource Accent}"/>
                        <TextBlock x:Name="WeakRank" Text="TOP 1" FontSize="10" Foreground="{DynamicResource Faint}"
                                   Margin="6,0,0,0" VerticalAlignment="Center"/>
                      </StackPanel>
                      <TextBlock x:Name="WeakName" Text="—" FontSize="12" FontWeight="SemiBold"
                                 Foreground="{DynamicResource Ink}" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
                      <TextBlock x:Name="WeakAction" Text="" FontSize="10" Foreground="{DynamicResource Muted}"
                                 Margin="0,1,0,0" TextTrimming="CharacterEllipsis"/>
                    </StackPanel>
                    <Button x:Name="BtnWeak" Grid.Column="1" Content="去学 ›" Style="{StaticResource GhostBtn}"
                            Height="27" Padding="8,0" FontSize="10" VerticalAlignment="Center" Margin="8,0,0,0"/>
                  </Grid>
                </Border>

                <Grid Margin="0,11,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Button x:Name="BtnCheckin" Grid.Column="0" Content="＋ 30 min" Style="{StaticResource PrimaryBtn}"
                          Margin="0,0,4,0" ToolTip="记 30 分钟学习到「综合」"/>
                  <Button x:Name="BtnOpen" Grid.Column="1" Content="打开驾驶舱" Style="{StaticResource GhostBtn}"
                          Margin="4,0,4,0"/>
                  <Button x:Name="BtnRefresh" Grid.Column="2" Content="刷新" Style="{StaticResource GhostBtn}"
                          Margin="4,0,0,0"/>
                </Grid>
              </StackPanel>
            </ScrollViewer>

            <!-- 任务 -->
            <ScrollViewer x:Name="TasksPanel" Visibility="Collapsed" VerticalScrollBarVisibility="Auto"
                          HorizontalScrollBarVisibility="Disabled" Focusable="False">
              <StackPanel>
                <Border CornerRadius="14" Background="{DynamicResource ChipBg}" BorderBrush="{DynamicResource Line}"
                        BorderThickness="1" Padding="14,11">
                  <Grid>
                    <StackPanel>
                      <TextBlock Text="DSH 任务" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource Ink}"/>
                      <TextBlock x:Name="TaskSummary" Text="0 待办 · 0 已完成" FontSize="10"
                                 Foreground="{DynamicResource Muted}" Margin="0,4,0,0"/>
                    </StackPanel>
                    <TextBlock x:Name="TaskCount" Text="0" FontSize="28" FontWeight="Bold"
                               FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                               Foreground="{DynamicResource Accent}" HorizontalAlignment="Right"
                               VerticalAlignment="Center"/>
                  </Grid>
                </Border>
                <TextBlock Text="最近任务" FontSize="10" Foreground="{DynamicResource Muted}" Margin="0,12,0,0"/>
                <ItemsControl x:Name="TaskList" Margin="0,2,0,0">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <Grid Height="23">
                        <TextBlock Text="{Binding Name}" FontSize="10.5" Foreground="{DynamicResource Ink}"
                                   VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,64,0"/>
                        <TextBlock Text="{Binding Meta}" FontSize="10" Foreground="{DynamicResource Faint}"
                                   HorizontalAlignment="Right" VerticalAlignment="Center"/>
                      </Grid>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>
                <TextBlock x:Name="TaskEmpty" Text="任务板是空的 · 在 DSH 里新建任务后会显示在这里"
                           FontSize="10" Foreground="{DynamicResource Faint}" Margin="0,8,0,0" TextWrapping="Wrap"/>
                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Button x:Name="BtnTasksRefresh" Grid.Column="0" Content="刷新" Style="{StaticResource PrimaryBtn}"
                          Margin="0,0,4,0"/>
                  <Button x:Name="BtnTasksOpenDsh" Grid.Column="1" Content="打开 DSH" Style="{StaticResource GhostBtn}"
                          Margin="4,0,0,0"/>
                </Grid>
              </StackPanel>
            </ScrollViewer>

            <!-- 插件 -->
            <ScrollViewer x:Name="PluginsPanel" Visibility="Collapsed" VerticalScrollBarVisibility="Auto"
                          HorizontalScrollBarVisibility="Disabled" Focusable="False">
              <StackPanel>
                <Border CornerRadius="14" Background="{DynamicResource ChipBg}" BorderBrush="{DynamicResource Line}"
                        BorderThickness="1" Padding="14,11">
                  <Grid>
                    <StackPanel>
                      <TextBlock Text="DSH 插件" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource Ink}"/>
                      <TextBlock x:Name="PluginSummary" Text="0 个 · 本地 0" FontSize="10"
                                 Foreground="{DynamicResource Muted}" Margin="0,4,0,0"/>
                    </StackPanel>
                    <TextBlock x:Name="PluginCount" Text="0" FontSize="28" FontWeight="Bold"
                               FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                               Foreground="{DynamicResource Accent}" HorizontalAlignment="Right"
                               VerticalAlignment="Center"/>
                  </Grid>
                </Border>
                <TextBlock x:Name="PluginListLabel" Text="已安装" FontSize="10" Foreground="{DynamicResource Muted}" Margin="0,12,0,0"/>
                <ItemsControl x:Name="PluginList" Margin="0,2,0,0">
                  <ItemsControl.ItemTemplate>
                    <DataTemplate>
                      <Grid Height="23">
                        <TextBlock Text="{Binding Name}" FontSize="10.5" Foreground="{DynamicResource Ink}"
                                   VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,48,0"
                                   ToolTip="{Binding Name}"/>
                        <TextBlock Text="{Binding Meta}" FontSize="10" Foreground="{DynamicResource Faint}"
                                   HorizontalAlignment="Right" VerticalAlignment="Center"/>
                      </Grid>
                    </DataTemplate>
                  </ItemsControl.ItemTemplate>
                </ItemsControl>
                <TextBlock x:Name="PluginEmpty" Text="暂无插件" FontSize="10" Foreground="{DynamicResource Faint}"
                           Margin="0,8,0,0" TextWrapping="Wrap" Visibility="Collapsed"/>
                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <Button x:Name="BtnPluginsRefresh" Grid.Column="0" Content="刷新" Style="{StaticResource PrimaryBtn}"
                          Margin="0,0,4,0"/>
                  <Button x:Name="BtnPluginsOpenDsh" Grid.Column="1" Content="打开 DSH" Style="{StaticResource GhostBtn}"
                          Margin="4,0,0,0"/>
                </Grid>
              </StackPanel>
            </ScrollViewer>
          </Grid>

          <!-- 页脚 -->
          <Grid Grid.Row="3" Margin="0,8,0,0">
            <TextBlock x:Name="FooterText" Text="正在读取 DSH 数据……" FontSize="10"
                       Foreground="{DynamicResource Faint}"/>
            <TextBlock x:Name="ToastText" Text="" FontSize="10" Foreground="{DynamicResource Accent}"
                       HorizontalAlignment="Right"/>
          </Grid>
        </Grid>

        <!-- ═══ 迷你条 ═══ -->
        <Grid x:Name="MiniPanel" Margin="16,0" Visibility="Collapsed">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <Ellipse Width="8" Height="8" Fill="{DynamicResource Accent}"/>
            <TextBlock Text="DSH" Margin="7,0,0,0" FontSize="10" Foreground="{DynamicResource Muted}"
                       VerticalAlignment="Center"/>
          </StackPanel>
          <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="14,0,0,0">
            <TextBlock x:Name="MiniValue" Text="—" FontSize="20" FontWeight="Bold"
                       FontFamily="Segoe UI Variable Display, Microsoft YaHei UI"
                       Foreground="{DynamicResource Ink}"/>
            <TextBlock x:Name="MiniUnit" Text="" FontSize="10" Foreground="{DynamicResource Muted}"
                       VerticalAlignment="Bottom" Margin="2,0,0,3"/>
            <TextBlock x:Name="MiniExtra" Text="" FontSize="10" Foreground="{DynamicResource Accent}"
                       VerticalAlignment="Center" Margin="13,0,0,0"/>
          </StackPanel>
          <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
            <Button x:Name="BtnExpand" Style="{StaticResource IconBtn}" Content="&#xE70D;" ToolTip="展开看板" AutomationProperties.Name="展开看板"/>
            <Button x:Name="BtnMiniClose" Style="{StaticResource IconBtn}" Content="&#xE8BB;" ToolTip="退出（需确认）" Margin="12,0,0,0" AutomationProperties.Name="退出看板"/>
          </StackPanel>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

$xml = New-Object System.Xml.XmlDocument
$xml.LoadXml($xamlText)
$reader = New-Object System.Xml.XmlNodeReader($xml)
$script:Window = [Windows.Markup.XamlReader]::Load($reader)

$iconPath = Join-Path $PSScriptRoot '看板图标.ico'
if (Test-Path -LiteralPath $iconPath) {
    try {
        $script:Window.Icon = [Windows.Media.Imaging.BitmapFrame]::Create((New-Object System.Uri($iconPath)))
    } catch { }
}

$script:E = @{}
foreach ($name in @(
    'Card','FullPanel','MiniPanel','DragHeader','DshStatusDot','DshStatus','DshMeta','DshUpdated','DshCost',
    'OverviewPanel','ConversationsPanel','WorkbenchPanel','TasksPanel','PluginsPanel',
    'DshSessions','DshTasks','DshPlugins','DshStreak','DshWeekSessions','DshDoneTasks','DshBalance',
    'RecentMeta','RecentList',
    'ConvLiveDot','ConvTitle','ConvMeta','ConvCount','ConversationTabs','ConversationEmpty',
    'ConversationCard','ConvStatusDot','ConvWorkspace','ConvUpdated','ConvSessionTitle',
    'ConversationMessages','ConvHint','ConvEmptyTitle','ConvEmptyHint','BtnConvOpenDsh','BtnConvRefresh',
    'ExamDays','ExamUnit','ExamDate','PhasePill','PhaseDay','PhaseNext','PhasePct','PhaseTrack','PhaseFill',
    'StatToday','StatTodayUnit','StatStreak','StatReview','StatWrong','WeekBars','WeekTotal','WeekEmpty',
    'WeakRank','WeakName','WeakAction','BtnWeak','BtnCheckin','BtnOpen','BtnRefresh',
    'TaskSummary','TaskCount','TaskList','TaskEmpty','PluginSummary','PluginCount','PluginListLabel','PluginList','PluginEmpty',
    'FooterText','ToastText','MiniValue','MiniUnit','MiniExtra',
    'BtnPin','BtnTheme','BtnMini','BtnClose','BtnExpand','BtnMiniClose',
    'BtnOpenDsh','BtnOverviewRefresh','BtnGoWorkbench','BtnTasksRefresh','BtnTasksOpenDsh',
    'BtnPluginsRefresh','BtnPluginsOpenDsh','TabOverview','TabConversations','TabWorkbench','TabTasks','TabPlugins'
)) {
    $script:E[$name] = $script:Window.FindName($name)
}

$script:TabButtons = @{
    overview = $script:E.TabOverview
    conversations = $script:E.TabConversations
    workbench = $script:E.TabWorkbench
    tasks = $script:E.TabTasks
    plugins = $script:E.TabPlugins
}

function New-Brush([string]$hex) {
    $c = [Windows.Media.ColorConverter]::ConvertFromString($hex)
    return [Windows.Media.SolidColorBrush]::new($c)
}

function Get-RelativeTime([string]$iso) {
    if (-not $iso) { return '—' }
    try {
        $dt = [datetime]$iso
        $span = (Get-Date) - $dt
        if ($span.TotalMinutes -lt 1) { return '刚刚' }
        if ($span.TotalMinutes -lt 60) { return "$([int]$span.TotalMinutes) 分钟前" }
        if ($span.TotalHours -lt 24) { return "$([int]$span.TotalHours) 小时前" }
        if ($span.TotalDays -lt 7) { return "$([int]$span.TotalDays) 天前" }
        return $dt.ToString('MM-dd')
    } catch { return '—' }
}

function Format-Cost($value) {
    if ($null -eq $value) { return '—' }
    try { return ('¥' + ([double]$value).ToString('0.00')) } catch { return '—' }
}

function Test-DshOnline {
    return ($null -ne $script:Data -and $null -ne $script:Data.dsh -and [bool]$script:Data.dsh.online)
}

function Get-DataAgeMinutes {
    if ($null -eq $script:Data -or -not $script:Data.generated_at) { return $null }
    try {
        $age = (Get-Date) - [datetime]$script:Data.generated_at
        return [int][math]::Floor([math]::Max(0, $age.TotalMinutes))
    } catch { return $null }
}

function Test-DataFresh {
    if ($null -eq $script:Data -or -not $script:Data.generated_at) { return $false }
    try {
        $age = (Get-Date) - [datetime]$script:Data.generated_at
        # The host publishes every 15 seconds. Allow two missed cycles before
        # calling the snapshot stale, so a busy UI thread does not cause flicker.
        return $age.TotalSeconds -le 45
    } catch { return $false }
}

function Get-DataAgeText {
    $mins = Get-DataAgeMinutes
    if ($null -eq $mins) { return '未知时间' }
    if ($mins -lt 1) { return '刚刚' }
    if ($mins -lt 60) { return "$mins 分钟前" }
    return "$([int]($mins / 60)) 小时前"
}

function Update-DataMood {
    if ($null -eq $script:E.Card) { return }
    $online = Test-DshOnline
    $fresh = Test-DataFresh
    $script:E.Card.Opacity = if ($null -ne $script:Data -and $online -and $fresh) { 1.0 } else { 0.86 }
}

function Get-WindowWorkArea {
    try {
        $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:Window)
        if ($helper.Handle -ne [IntPtr]::Zero) {
            $screen = [Windows.Forms.Screen]::FromHandle($helper.Handle)
            $wa = $screen.WorkingArea
            $src = [Windows.PresentationSource]::FromVisual($script:Window)
            if ($null -ne $src -and $null -ne $src.CompositionTarget) {
                $m = $src.CompositionTarget.TransformFromDevice
                $p1 = $m.Transform((New-Object Windows.Point($wa.Left, $wa.Top)))
                $p2 = $m.Transform((New-Object Windows.Point($wa.Right, $wa.Bottom)))
                return [pscustomobject]@{ Left = $p1.X; Top = $p1.Y; Right = $p2.X; Bottom = $p2.Y; Width = $p2.X - $p1.X; Height = $p2.Y - $p1.Y }
            }
        }
    } catch { }
    $wa = [Windows.SystemParameters]::WorkArea
    return [pscustomobject]@{ Left = $wa.Left; Top = $wa.Top; Right = $wa.Right; Bottom = $wa.Bottom; Width = $wa.Width; Height = $wa.Height }
}

function Update-TabVisuals {
    $res = $script:Window.Resources
    foreach ($key in $script:TabButtons.Keys) {
        $btn = $script:TabButtons[$key]
        if ($null -eq $btn) { continue }
        if ($key -eq $script:Tab) {
            $btn.Background = $res['Accent']
            $btn.Foreground = $res['PrimaryFg']
        } else {
            $btn.Background = [Windows.Media.Brushes]::Transparent
            $btn.Foreground = $res['Muted']
        }
    }
}

function Get-BoardHeight {
    if ($script:Tab -eq 'tasks') {
        $n = 0
        if ($null -ne $script:E.TaskList -and $null -ne $script:E.TaskList.ItemsSource) { $n = @($script:E.TaskList.ItemsSource).Count }
        return [math]::Min(560, [math]::Max(404, 366 + $n * 38))
    }
    if ($script:Tab -eq 'conversations') { return 596 }
    if ($script:Tab -eq 'plugins') {
        $n = 0
        if ($null -ne $script:E.PluginList -and $null -ne $script:E.PluginList.ItemsSource) { $n = @($script:E.PluginList.ItemsSource).Count }
        return [math]::Min(560, [math]::Max(340, 300 + $n * 34))
    }
    if ($script:Tab -eq 'workbench') { return 600 }
    return 548
}

function Set-Tab([string]$id) {
    if (@('overview','conversations','workbench','tasks','plugins') -notcontains $id) { return }
    $oldBottom = $script:Window.Top + $script:Window.Height
    $script:Tab = $id
    $script:State.tab = $id
    $script:E.OverviewPanel.Visibility = if ($id -eq 'overview') { 'Visible' } else { 'Collapsed' }
    $script:E.ConversationsPanel.Visibility = if ($id -eq 'conversations') { 'Visible' } else { 'Collapsed' }
    $script:E.WorkbenchPanel.Visibility = if ($id -eq 'workbench') { 'Visible' } else { 'Collapsed' }
    $script:E.TasksPanel.Visibility = if ($id -eq 'tasks') { 'Visible' } else { 'Collapsed' }
    $script:E.PluginsPanel.Visibility = if ($id -eq 'plugins') { 'Visible' } else { 'Collapsed' }
    if (-not [bool]$script:State.collapsed) {
        $script:Window.Height = (Get-BoardHeight)
        # 保持底边不动，切页只改变高度、不产生位置跳动。
        $script:Window.Top = $oldBottom - $script:Window.Height
        Keep-OnScreen
    }
    if ($id -eq 'workbench') { Update-PhaseBar }
    if ($id -eq 'conversations') { Update-ConversationsUI }
    Update-TabVisuals
    Update-Mini
    Update-Footer
    if ($script:Ready) { Save-State }
}

function Build-WeekBars {
    $script:E.WeekBars.Children.Clear()
    $script:WeekFills = @()
    $script:WeekLabels = @()
    for ($i = 0; $i -lt 7; $i++) {
        $col = New-Object Windows.Controls.Grid
        $col.Margin = New-Object Windows.Thickness(2, 0, 2, 0)
        $r1 = New-Object Windows.Controls.RowDefinition
        $r1.Height = New-Object Windows.GridLength(25)
        $r2 = New-Object Windows.Controls.RowDefinition
        $r2.Height = [Windows.GridLength]::Auto
        [void]$col.RowDefinitions.Add($r1)
        [void]$col.RowDefinitions.Add($r2)

        $track = New-Object Windows.Controls.Border
        $track.Width = 9
        $track.Height = 25
        $track.HorizontalAlignment = 'Center'
        $track.VerticalAlignment = 'Bottom'
        $track.CornerRadius = New-Object Windows.CornerRadius(5)
        $track.Background = [Windows.Media.Brushes]::Transparent

        $fill = New-Object Windows.Controls.Border
        $fill.Width = 9
        $fill.Height = 3
        $fill.VerticalAlignment = 'Bottom'
        $fill.CornerRadius = New-Object Windows.CornerRadius(5)
        $fill.Background = $script:Window.Resources['Accent']
        $track.Child = $fill
        [Windows.Controls.Grid]::SetRow($track, 0)
        [void]$col.Children.Add($track)

        $lab = New-Object Windows.Controls.TextBlock
        $lab.FontSize = 10
        $lab.Foreground = $script:Window.Resources['Faint']
        $lab.HorizontalAlignment = 'Center'
        $lab.Margin = New-Object Windows.Thickness(0, 3, 0, 0)
        [Windows.Controls.Grid]::SetRow($lab, 1)
        [void]$col.Children.Add($lab)

        [Windows.Controls.Grid]::SetColumn($col, $i)
        [void]$script:E.WeekBars.Children.Add($col)
        $script:WeekFills += $fill
        $script:WeekLabels += $lab
    }
}

function Apply-Theme([int]$idx) {
    if ($idx -lt 0 -or $idx -ge $script:Themes.Count) { $idx = 0 }
    $t = $script:Themes[$idx]
    $res = $script:Window.Resources
    $res['Ink'] = New-Brush $t.Ink
    $res['Muted'] = New-Brush $t.Muted
    $res['Faint'] = New-Brush $t.Faint
    $res['Accent'] = New-Brush $t.Accent
    $res['Accent2'] = New-Brush $t.Accent2
    $res['Warn'] = New-Brush $t.Warn
    $res['Line'] = New-Brush $t.Line
    $res['ChipBg'] = New-Brush $t.Chip
    $res['Track'] = New-Brush $t.Track
    $res['Hover'] = New-Brush $t.Hover
    $res['BtnBg'] = New-Brush $t.Btn
    $res['PrimaryFg'] = New-Brush $t.PrimaryFg

    $g = New-Object Windows.Media.LinearGradientBrush
    $g.StartPoint = [Windows.Point]::new(0, 0)
    $g.EndPoint = [Windows.Point]::new(1, 1)
    $g.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString($t.CardA), 0))
    $g.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString($t.CardB), 1))
    $script:E.Card.Background = $g

    $shadow = $script:E.Card.Effect
    if ($null -ne $shadow) {
        $shadow.Color = [Windows.Media.ColorConverter]::ConvertFromString($t.Shadow)
        $shadow.Opacity = [double]$t.ShadowOpacity
    }

    $script:State.theme = $idx
    $script:E.BtnTheme.ToolTip = "主题：$($t.Name)（点击切换）"
    Update-TabVisuals
    # 主题色变了：强制下一次对话页用新画刷重建
    $script:ConvSig = ''
    Update-ConversationsUI
    if ($script:WeekFills.Count -gt 0) {
        Build-WeekBars
        if ($null -ne $script:Board) { Update-WeekChart }
    }
    # 统计数字的 Foreground 是切换时按资源抓取的画刷，主题变了要立即重算，避免沿用旧主题颜色
    if ($null -ne $script:Board) { Update-WorkbenchUI }
    Update-Mini
    Update-PinVisual
    if ($script:Ready) { Save-State }
}

function Save-State {
    if (-not $script:Ready) { return }
    try {
        $obj = [ordered]@{
            x = [math]::Round($script:Window.Left, 1)
            y = [math]::Round($script:Window.Top, 1)
            theme = [int]$script:State.theme
            topMost = [bool]$script:State.topMost
            collapsed = [bool]$script:State.collapsed
            tab = [string]$script:State.tab
        }
        $tmp = "$($script:ConfigPath).tmp"
        ($obj | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $tmp -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination $script:ConfigPath -Force
    } catch { }
}

function Update-PinVisual {
    if ($script:State.topMost) {
        $script:E.BtnPin.Foreground = $script:Window.Resources['Accent']
        $script:E.BtnPin.ToolTip = '已置顶（点击取消）'
    } else {
        $script:E.BtnPin.Foreground = $script:Window.Resources['Muted']
        $script:E.BtnPin.ToolTip = '置顶'
    }
}

function Show-Toast([string]$text, [int]$ms = 2600) {
    if ($null -eq $script:E.ToastText) { return }
    $script:E.ToastText.Text = $text
    $script:ToastTimer.Stop()
    $script:ToastTimer.Interval = [TimeSpan]::FromMilliseconds($ms)
    $script:ToastTimer.Start()
}

function Update-PhaseBar {
    if ($null -eq $script:Board -or $null -eq $script:Board.phase) {
        $script:E.PhaseFill.Width = 0
        return
    }
    $w = $script:E.PhaseTrack.ActualWidth
    if ($w -le 0) { return }
    $pct = [double]$script:Board.phase.pct
    $script:E.PhaseFill.Width = [math]::Max(0, [math]::Min($w, $w * $pct / 100))
}

function Update-WeekChart {
    if ($null -eq $script:Board) { return }
    $goal = [double]$script:Board.checkin.goal
    if ($goal -le 0) { $goal = 60 }

    $all = New-Object System.Collections.ArrayList
    foreach ($w in @($script:Board.checkin.weeks)) {
        foreach ($d in @($w)) { [void]$all.Add($d) }
    }
    $today = (Get-Date).Date
    $past = @()
    foreach ($d in $all) {
        if ([int]$d.level -eq -1) { continue }
        try {
            $dt = [datetime]::ParseExact([string]$d.date, 'yyyy-MM-dd', $null)
            if ($dt -le $today) { $past += [pscustomobject]@{ date = $dt; minutes = [double]$d.minutes } }
        } catch { }
    }
    $past = @($past | Sort-Object date | Select-Object -Last 7)
    $total = 0
    $weekChars = '日一二三四五六'
    for ($i = 0; $i -lt 7; $i++) {
        $fill = $script:WeekFills[$i]
        $lab = $script:WeekLabels[$i]
        if ($i -lt $past.Count) {
            $item = $past[$i]
            $mins = [double]$item.minutes
            $total += $mins
            $h = 3.0
            if ($mins -gt 0) {
                $h = [math]::Max(4, [math]::Min(25, 25 * $mins / $goal))
            }
            $fill.Height = $h
            $lab.Text = [string]$weekChars[[int]$item.date.DayOfWeek]
        } else {
            $fill.Height = 3
            $lab.Text = ''
        }
    }
    for ($i = 0; $i -lt 7; $i++) {
        if ($i -ge $past.Count) {
            $script:WeekFills[$i].Opacity = 0.22
        } elseif ($total -le 0) {
            $script:WeekFills[$i].Opacity = 0.4
        } elseif ($i -eq $past.Count - 1) {
            $script:WeekFills[$i].Opacity = 1.0
        } else {
            $script:WeekFills[$i].Opacity = 0.55
        }
    }
    if ($total -le 0) {
        $script:E.WeekBars.Visibility = 'Collapsed'
        $script:E.WeekEmpty.Visibility = 'Visible'
        $script:E.WeekEmpty.Text = '还没有打卡记录 · 点「＋ 30 min」开始'
        $script:E.WeekTotal.Text = '0 min'
    } else {
        $script:E.WeekBars.Visibility = 'Visible'
        $script:E.WeekEmpty.Visibility = 'Collapsed'
        $script:E.WeekTotal.Text = "近 7 天 · $([int][math]::Round($total)) min"
    }
}

function Update-WorkbenchUI {
    $d = $script:Board
    if ($null -eq $d) {
        $wbConfigured = $true
        if ($null -ne $script:Data -and $null -ne $script:Data.workbench -and $null -ne $script:Data.workbench.configured) {
            $wbConfigured = [bool]$script:Data.workbench.configured
        }
        $hint = '在插件配置里设置 workbenchRoot'
        if ($null -eq $script:Data) {
            $script:E.ExamDays.Text = '—'
            $script:E.ExamDate.Text = '未连接 · 等待 DSH 数据'
            $script:E.PhasePill.Text = 'DSH 未连接'
            $script:E.PhaseDay.Text = '打开 DSH 后会自动恢复'
            $hint = '打开 DSH 或 /deskboard 后自动重试'
        } elseif (-not $wbConfigured) {
            $script:E.ExamDays.Text = '—'
            $script:E.ExamDate.Text = '未配置工作台（可选模块）'
            $script:E.PhasePill.Text = '工作台未配置'
            $script:E.PhaseDay.Text = '总览 / 对话 / 任务 / 插件仍可使用'
            $hint = '在插件配置里设置 workbenchRoot 后刷新'
        } else {
            $script:E.ExamDays.Text = '—'
            $script:E.ExamDate.Text = '已配置但暂无数据'
            $script:E.PhasePill.Text = '工作台无数据'
            $script:E.PhaseDay.Text = '运行一次看板数据脚本或点「刷新」'
            $hint = '检查 workbenchRoot/05-工具/看板数据.json'
        }
        $script:E.ExamDays.FontSize = 16
        $script:E.ExamUnit.Visibility = 'Collapsed'
        $script:E.PhaseNext.Text = ''
        $script:E.PhasePct.Text = '--%'
        $script:E.StatToday.Text = '—'
        $script:E.StatTodayUnit.Text = ''
        $script:E.StatStreak.Text = '—'
        $script:E.StatReview.Text = '—'
        $script:E.StatWrong.Text = '—'
        $script:E.WeakName.Text = '暂无工作台数据'
        $script:E.WeakRank.Text = 'TOP 1'
        $script:E.WeakAction.Text = $hint
        $script:E.BtnCheckin.IsEnabled = $false
        $script:E.BtnOpen.IsEnabled = $false
        $script:E.BtnWeak.IsEnabled = $false
        $script:E.WeekBars.Visibility = 'Collapsed'
        $script:E.WeekEmpty.Visibility = 'Visible'
        $script:E.WeekEmpty.Text = $hint
        $script:E.WeekTotal.Text = ''
        return
    }

    $script:E.BtnCheckin.IsEnabled = $true
    $script:E.BtnOpen.IsEnabled = $true

    if ($null -ne $d.exam) {
        $days = [int]$d.exam.days
        $script:E.ExamDays.Text = [string]$days
        $script:E.ExamDays.FontSize = 40
        $script:E.ExamUnit.Visibility = 'Visible'
        $examDateText = [string]$d.exam.date
        try {
            $ed = [datetime]::ParseExact($examDateText, 'yyyy-MM-dd', $null)
            $wk = '日一二三四五六'[[int]$ed.DayOfWeek]
            $script:E.ExamDate.Text = "$examDateText · 周$wk"
        } catch {
            $script:E.ExamDate.Text = $examDateText
        }
    } else {
        $script:E.ExamDays.Text = '未设置'
        $script:E.ExamDays.FontSize = 16
        $script:E.ExamUnit.Visibility = 'Collapsed'
        $script:E.ExamDate.Text = '未设置初试日期'
    }

    if ($null -ne $d.phase) {
        $p = $d.phase
        $script:E.PhasePill.Text = "$($p.id) · $($p.name)"
        $script:E.PhaseDay.Text = "第 $($p.day) / $($p.total) 天"
        if ($null -ne $p.next) {
            $script:E.PhaseNext.Text = "下一阶段 $($p.next.name) · $($p.next.in_days) 天后"
        } else {
            $script:E.PhaseNext.Text = '最后阶段'
        }
        $script:E.PhasePct.Text = "$($p.pct)%"
    } else {
        $script:E.PhasePill.Text = '阶段未知'
        $script:E.PhaseDay.Text = '——'
        $script:E.PhaseNext.Text = ''
        $script:E.PhasePct.Text = '--%'
    }
    Update-PhaseBar

    $todayMin = [int]$d.checkin.today_minutes
    $goal = [int]$d.checkin.goal
    $script:E.StatToday.Text = [string]$todayMin
    $script:E.StatTodayUnit.Text = "/ $goal min"
    $script:E.StatToday.ToolTip = if ($d.checkin.done_today) { '今天已打卡' } else { '今天还没打卡' }
    $script:E.StatStreak.Text = [string][int]$d.checkin.streak
    $reviewDue = [int]$d.review.due
    $wrongDue = [int]$d.wrong.due
    $script:E.StatReview.Text = [string]$reviewDue
    $script:E.StatWrong.Text = [string]$wrongDue
    $res = $script:Window.Resources
    if ($reviewDue -gt 0) { $script:E.StatReview.Foreground = $res['Warn'] } else { $script:E.StatReview.Foreground = $res['Ink'] }
    if ($wrongDue -gt 0) { $script:E.StatWrong.Foreground = $res['Warn'] } else { $script:E.StatWrong.Foreground = $res['Ink'] }

    $top = @()
    if ($null -ne $d.weak_points -and $null -ne $d.weak_points.top) { $top = @($d.weak_points.top) }
    if ($top.Count -gt 0) {
        $w = $top[0]
        $script:E.WeakName.Text = [string]$w.name
        $script:E.WeakRank.Text = "TOP 1 · $($w.score) 分"
        $script:E.WeakAction.Text = "$($w.status) · $($w.action)"
        $script:E.BtnWeak.IsEnabled = $true
    } else {
        $script:E.WeakName.Text = '暂无薄弱点数据'
        $script:E.WeakRank.Text = 'TOP 1'
        $script:E.WeakAction.Text = '先做一次诊断，或完成一条学习记录'
        $script:E.BtnWeak.IsEnabled = $false
    }
    Update-WeekChart
}

function Update-OverviewUI {
    $o = $null
    if ($null -ne $script:Data -and $null -ne $script:Data.overview) { $o = $script:Data.overview }
    if ($null -eq $o) {
        $script:E.DshStatus.Text = 'DSH 数据未连接'
        $script:E.DshStatusDot.Fill = $script:Window.Resources['Faint']
        $script:E.DshMeta.Text = '等待插件宿主或独立模式'
        $script:E.DshUpdated.Text = '数据 —'
        $script:E.DshCost.Text = '—'
        $script:E.DshSessions.Text = '—'
        $script:E.DshTasks.Text = '—'
        $script:E.DshPlugins.Text = '—'
        $script:E.DshStreak.Text = if ($null -ne $script:Board) { "$([int]$script:Board.checkin.streak) 天" } else { '—' }
        $script:E.DshWeekSessions.Text = '—'
        $script:E.DshDoneTasks.Text = '—'
        $script:E.DshBalance.Text = '—'
        $script:E.RecentMeta.Text = ''
        $script:E.RecentList.ItemsSource = @()
        return
    }

    $online = Test-DshOnline
    $fresh = Test-DataFresh
    $ageText = Get-DataAgeText
    if ($online -and $fresh) {
        $script:E.DshStatus.Text = 'DSH 运行中'
        $script:E.DshStatusDot.Fill = $script:Window.Resources['Accent']
    } elseif ($online) {
        $script:E.DshStatus.Text = "DSH 数据已过期 · 数据为 $ageText"
        $script:E.DshStatusDot.Fill = $script:Window.Resources['Warn']
    } else {
        $script:E.DshStatus.Text = "DSH 离线 · 数据为 $ageText"
        $script:E.DshStatusDot.Fill = $script:Window.Resources['Faint']
    }
    Update-DataMood
    $profile = if ($script:Data.dsh -and $script:Data.dsh.profile) { $script:Data.dsh.profile } else { 'desktop' }
    $script:E.DshMeta.Text = if ($online -and $fresh) { "$profile · 共 $($o.sessions_total) 个会话" } else { "$profile · 以下为 $ageText 的最后快照" }
    $script:E.DshCost.Text = Format-Cost $o.usage_today
    if (-not ($online -and $fresh)) {
        $script:E.DshCost.ToolTip = "旧数据（$ageText），不是当前实时用量"
    } else {
        $script:E.DshCost.ToolTip = '今日用量'
    }
    $script:E.DshSessions.Text = [string]$o.sessions_today
    $script:E.DshTasks.Text = [string]$o.tasks_open
    $script:E.DshPlugins.Text = [string]$o.plugins_total
    if ($null -ne $script:Board -and $null -ne $script:Board.checkin) {
        $script:E.DshStreak.Text = "$([int]$script:Board.checkin.streak) 天"
    } else {
        $script:E.DshStreak.Text = '—'
    }
    $script:E.DshWeekSessions.Text = [string]$o.sessions_week
    $script:E.DshDoneTasks.Text = [string]$o.tasks_done
    $balanceText = Format-Cost $o.balance
    $balanceHint = ''
    if ($o.balance_updated_at) {
        try {
            $bt = [datetime]$o.balance_updated_at
            $balanceHint = "余额更新于 $($bt.ToString('MM-dd HH:mm'))"
            if (((Get-Date) - $bt).TotalHours -gt 24 -and $null -ne $o.balance) {
                $balanceText = "$balanceText · $($bt.ToString('MM-dd'))"
            }
        } catch { }
    }
    if (-not ($online -and $fresh)) { $balanceHint = "$balanceHint（旧数据）".Trim() }
    $script:E.DshBalance.Text = $balanceText
    $script:E.DshBalance.ToolTip = $balanceHint
    try {
        $gen = [datetime]$script:Data.generated_at
        $script:E.DshUpdated.Text = if ($online -and $fresh) { "数据 $($gen.ToString('HH:mm:ss')) · 15 秒同步" } else { "最后数据 $($gen.ToString('HH:mm:ss')) · $ageText" }
    } catch {
        $script:E.DshUpdated.Text = '数据已载入'
    }

    $ws = @()
    if ($null -ne $o.workspaces) { $ws = @($o.workspaces) }
    $wsTotal = if ($null -ne $o.workspaces_total) { [int]$o.workspaces_total } else { $ws.Count }
    $items = @()
    foreach ($w in ($ws | Select-Object -First 3)) {
        $items += [pscustomobject]@{
            Name = [string]$w.name
            Meta = "$([int]$w.sessions) 个会话 · $(Get-RelativeTime ([string]$w.last))"
        }
    }
    $script:E.RecentList.ItemsSource = $items
    if ($wsTotal -eq 0) {
        $script:E.RecentMeta.Text = if ($online -and $fresh) { '暂无会话记录' } else { '旧快照中没有会话记录' }
    } elseif ($wsTotal -gt 3) {
        $script:E.RecentMeta.Text = "共 $wsTotal 个工作区 · 显示前 3"
    } else {
        $script:E.RecentMeta.Text = ''
    }
}

function Get-OneLineText([string]$text, [int]$max = 160) {
    $s = ([string]$text -replace '\s+', ' ').Trim()
    if ($s.Length -gt $max) { return $s.Substring(0, $max).TrimEnd() + '…' }
    return $s
}

function Update-ConversationsUI {
    if ($null -eq $script:E.ConvTitle) { return }
    $conv = $null
    if ($null -ne $script:Live -and $null -ne $script:Live.items) {
        $conv = $script:Live
    } elseif ($null -ne $script:Data -and $null -ne $script:Data.conversations) {
        $conv = $script:Data.conversations
    }

    $res = $script:Window.Resources
    $items = @()
    if ($null -ne $conv) { $items = @($conv.items) }
    $mode = if ($null -ne $conv -and $conv.mode) { [string]$conv.mode } elseif ($items.Count -gt 0) { 'active' } else { 'empty' }
    $activeCount = if ($null -ne $conv -and $null -ne $conv.active_count) { [int]$conv.active_count } else { 0 }
    if ($items.Count -eq 0) { $mode = 'empty' }

    $ids = @($items | ForEach-Object { [string]$_.id })
    if ($items.Count -eq 0) {
        $script:SelectedConversationId = ''
    } elseif (-not $script:SelectedConversationId -or $ids -notcontains [string]$script:SelectedConversationId) {
        $script:SelectedConversationId = [string]$items[0].id
    }

    # 内容（含相对时间文案）没变时不重建控件，避免每 3 秒无谓刷新和闪烁。
    $sigParts = @($mode, [string]$activeCount, [string]$script:SelectedConversationId)
    foreach ($item in $items) {
        $sigParts += [string]$item.id
        $sigParts += [string]$item.status
        $sigParts += [string]$item.status_label
        $sigParts += [string]$item.updated_at
        $sigParts += (Get-RelativeTime ([string]$item.updated_at))
        $sigParts += [string]$item.title
        $sigParts += [string]$item.workspace
        foreach ($m in @($item.messages)) {
            if ($null -eq $m) { continue }
            $sigParts += ([string]$m.role + '|' + [string]$m.time + '|' + [string]$m.text)
        }
    }
    $sig = $sigParts -join [char]31
    if ($sig -eq $script:ConvSig) { return }
    $script:ConvSig = $sig

    $online = Test-DshOnline
    $dataFresh = Test-DataFresh
    $liveFresh = $false
    $liveAgeText = '未知时间'
    if ($null -ne $conv -and $conv.generated_at) {
        try {
            $liveAge = (Get-Date) - [datetime]$conv.generated_at
            $liveFresh = $liveAge.TotalSeconds -le 45
            $lm = [int][math]::Floor([math]::Max(0, $liveAge.TotalMinutes))
            $liveAgeText = if ($lm -lt 1) { '刚刚' } elseif ($lm -lt 60) { "$lm 分钟前" } else { "$([int]($lm / 60)) 小时前" }
        } catch { }
    }
    $staleNow = ($null -eq $script:Data) -or (-not $online) -or (-not $dataFresh) -or (-not $liveFresh)

    if ($items.Count -eq 0) {
        $script:E.ConversationTabs.Children.Clear()
        $script:E.ConversationMessages.Children.Clear()
        $script:E.ConversationEmpty.Visibility = 'Visible'
        $script:E.ConversationTabs.Visibility = 'Collapsed'
        $script:E.ConversationCard.Visibility = 'Collapsed'
        $script:E.ConvHint.Text = ''
        if ($null -eq $script:Data) {
            $script:E.ConvTitle.Text = '未连接 DSH'
            $script:E.ConvMeta.Text = '打开 DSH 后会自动读取对话'
            $script:E.ConvEmptyTitle.Text = '未连接 DSH'
            $script:E.ConvEmptyHint.Text = '打开 DSH 或 /deskboard 后会自动恢复；也可以点下方「刷新」。'
            $script:E.ConvLiveDot.Fill = $res['Faint']
        } elseif (-not $online) {
            $script:E.ConvTitle.Text = "DSH 离线 · 数据为 $liveAgeText"
            $script:E.ConvMeta.Text = '以下为最后快照，不是实时状态'
            $script:E.ConvEmptyTitle.Text = "DSH 离线 · 数据为 $liveAgeText"
            $script:E.ConvEmptyHint.Text = '关闭 DSH 后不会再有新对话；重开 DSH 会自动恢复。'
            $script:E.ConvLiveDot.Fill = $res['Faint']
        } elseif (-not $liveFresh) {
            $script:E.ConvTitle.Text = "实时数据已过期 · $liveAgeText"
            $script:E.ConvMeta.Text = '等待 DSH 宿主恢复刷新'
            $script:E.ConvEmptyTitle.Text = "实时数据已过期 · $liveAgeText"
            $script:E.ConvEmptyHint.Text = '检查 DSH 是否仍在运行；也可以点「刷新」重读。'
            $script:E.ConvLiveDot.Fill = $res['Warn']
        } elseif ($mode -eq 'active') {
            $script:E.ConvTitle.Text = '正在进行的对话'
            $script:E.ConvMeta.Text = "$activeCount 个活跃 · 每 3 秒同步"
            $script:E.ConvEmptyTitle.Text = '有活跃对话但内容为空'
            $script:E.ConvEmptyHint.Text = '对话刚创建或正在写入，几秒后会自动刷新。'
            $script:E.ConvLiveDot.Fill = $res['Accent']
        } else {
            $script:E.ConvTitle.Text = '最近对话'
            $script:E.ConvMeta.Text = '暂无活跃对话'
            $script:E.ConvEmptyTitle.Text = '现在没有进行中的对话'
            $script:E.ConvEmptyHint.Text = '在 DSH 里发一条消息，这里会实时显示最近的对话。'
            $script:E.ConvLiveDot.Fill = $res['Faint']
        }
        $script:E.ConvCount.Text = if ($mode -eq 'active' -and $online -and $liveFresh) { [string]$activeCount } else { '0' }
        return
    }

    if ($mode -eq 'active') {
        $script:E.ConvTitle.Text = '正在进行的对话'
        $script:E.ConvMeta.Text = "$activeCount 个活跃 · 每 3 秒同步" + $(if ($staleNow) { " · 旧数据 $liveAgeText" } else { '' })
        $script:E.ConvLiveDot.Fill = if ($staleNow) { $res['Warn'] } else { $res['Accent'] }
    } elseif ($mode -eq 'recent') {
        $script:E.ConvTitle.Text = '最近对话'
        $script:E.ConvMeta.Text = "暂无活跃 · 显示最近 $($items.Count) 个" + $(if ($staleNow) { " · 旧数据 $liveAgeText" } else { '' })
        $script:E.ConvLiveDot.Fill = $res['Faint']
    } else {
        $script:E.ConvTitle.Text = '正在进行的对话'
        $script:E.ConvMeta.Text = '等待 DSH 对话'
        $script:E.ConvLiveDot.Fill = $res['Faint']
    }
    $script:E.ConvCount.Text = if ($mode -eq 'active') { [string]$activeCount } elseif ($items.Count -gt 0) { [string]$items.Count } else { '0' }
    $script:E.ConvCount.Foreground = if ($mode -eq 'active') { $res['Accent'] } else { $res['Muted'] }

    $script:E.ConversationTabs.Children.Clear()
    $script:E.ConversationMessages.Children.Clear()
    $script:E.ConversationEmpty.Visibility = if ($items.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    $script:E.ConversationTabs.Visibility = if ($items.Count -gt 0) { 'Visible' } else { 'Collapsed' }

    foreach ($item in $items) {
        $id = [string]$item.id
        $selected = $id -eq [string]$script:SelectedConversationId
        $btn = New-Object Windows.Controls.Button
        $btn.Style = $res['TabBtn']
        $btn.Height = 27
        $btn.Padding = New-Object Windows.Thickness(8, 0, 8, 0)
        $btn.Margin = New-Object Windows.Thickness(0, 0, 6, 0)
        $btn.Tag = $id
        $btn.ToolTip = [string]$item.title
        if ($selected) {
            $btn.Background = $res['Accent']
        } else {
            $btn.Background = $res['ChipBg']
        }

        $chip = New-Object Windows.Controls.StackPanel
        $chip.Orientation = 'Horizontal'
        $dot = New-Object Windows.Shapes.Ellipse
        $dot.Width = 6
        $dot.Height = 6
        $dot.VerticalAlignment = 'Center'
        $dot.Margin = New-Object Windows.Thickness(0, 0, 5, 0)
        if ([string]$item.status -eq 'running') {
            $dot.Fill = $res['Accent']
        } elseif ([string]$item.status -eq 'interrupted') {
            $dot.Fill = $res['Warn']
        } elseif ([string]$item.status -eq 'just') {
            $dot.Fill = $res['Warn']
        } elseif ([string]$item.status -eq 'live') {
            $dot.Fill = $res['Accent']
            $dot.Opacity = 0.55
        } else {
            $dot.Fill = $res['Faint']
        }
        $label = New-Object Windows.Controls.TextBlock
        $label.Text = Get-OneLineText ([string]$item.title) 7
        $label.FontSize = 10
        $label.VerticalAlignment = 'Center'
        $label.Foreground = if ($selected) { $res['PrimaryFg'] } else { $res['Ink'] }
        [void]$chip.Children.Add($dot)
        [void]$chip.Children.Add($label)
        $btn.Content = $chip
        $btn.Add_Click({
            param($sender, $eventArgs)
            $script:SelectedConversationId = [string]$sender.Tag
            Update-ConversationsUI
        })
        [void]$script:E.ConversationTabs.Children.Add($btn)
    }

    $selectedItem = $items | Where-Object { [string]$_.id -eq [string]$script:SelectedConversationId } | Select-Object -First 1
    if ($null -eq $selectedItem) { $selectedItem = $items[0] }
    $script:E.ConversationCard.Visibility = 'Visible'
    $script:E.ConvWorkspace.Text = if ($selectedItem.workspace) { [string]$selectedItem.workspace } else { 'DSH' }
    $script:E.ConvSessionTitle.Text = Get-OneLineText ([string]$selectedItem.title) 34
    $script:E.ConvSessionTitle.ToolTip = [string]$selectedItem.title
    $script:E.ConvStatusDot.Fill = if ([string]$selectedItem.status -eq 'running') { $res['Accent'] } elseif ([string]$selectedItem.status -eq 'interrupted') { $res['Warn'] } elseif ([string]$selectedItem.status -eq 'just') { $res['Warn'] } elseif ([string]$selectedItem.status -eq 'live') { $res['Accent'] } else { $res['Muted'] }
    $script:E.ConvStatusDot.Opacity = if ([string]$selectedItem.status -eq 'live') { 0.55 } else { 1.0 }
    $updated = if ([string]$selectedItem.status -in @('running','just','interrupted')) {
        [string]$selectedItem.status_label
    } else {
        Get-RelativeTime ([string]$selectedItem.updated_at)
    }
    $msgs = @($selectedItem.messages)
    $script:E.ConvUpdated.Text = "$updated · 共 $($msgs.Count) 条"
    $script:E.ConvHint.Text = if ($staleNow) { "旧数据 · $liveAgeText" } elseif ($msgs.Count -ge 3) { '最近 3 条 · 每 3 秒同步' } else { '每 3 秒同步' }

    if ($msgs.Count -eq 0) {
        $empty = New-Object Windows.Controls.TextBlock
        $empty.Text = '这条会话还没有可显示的消息。'
        $empty.FontSize = 10
        $empty.Foreground = $res['Faint']
        $empty.Margin = New-Object Windows.Thickness(0, 4, 0, 4)
        [void]$script:E.ConversationMessages.Children.Add($empty)
        return
    }

    $take = [Math]::Min(3, $msgs.Count)
    $start = $msgs.Count - $take
    for ($i = $start; $i -lt $msgs.Count; $i++) {
        $m = $msgs[$i]
        $isUser = ([string]$m.role -eq 'user')
        $row = New-Object Windows.Controls.Border
        $row.CornerRadius = New-Object Windows.CornerRadius(8)
        $row.Padding = New-Object Windows.Thickness(7, 5, 7, 5)
        $row.Margin = New-Object Windows.Thickness(0, 1, 0, 1)
        $row.Background = if ($isUser) { $res['Track'] } else { [Windows.Media.Brushes]::Transparent }

        $grid = New-Object Windows.Controls.Grid
        $c0 = New-Object Windows.Controls.ColumnDefinition
        $c0.Width = New-Object Windows.GridLength(26)
        $c1 = New-Object Windows.Controls.ColumnDefinition
        $c1.Width = New-Object Windows.GridLength(1, [Windows.GridUnitType]::Star)
        $c2 = New-Object Windows.Controls.ColumnDefinition
        $c2.Width = [Windows.GridLength]::Auto
        [void]$grid.ColumnDefinitions.Add($c0)
        [void]$grid.ColumnDefinitions.Add($c1)
        [void]$grid.ColumnDefinitions.Add($c2)

        $role = New-Object Windows.Controls.TextBlock
        $role.Text = if ($isUser) { '你' } else { 'DSH' }
        $role.FontSize = 10
        $role.FontWeight = 'SemiBold'
        $role.Foreground = if ($isUser) { $res['Accent'] } else { $res['Accent2'] }
        $role.VerticalAlignment = 'Top'
        $role.Margin = New-Object Windows.Thickness(0, 1, 0, 0)
        [Windows.Controls.Grid]::SetColumn($role, 0)
        [void]$grid.Children.Add($role)

        $text = New-Object Windows.Controls.TextBlock
        $text.Text = Get-OneLineText ([string]$m.text) 90
        $text.FontSize = 10.2
        $text.LineHeight = 14
        $text.TextWrapping = 'Wrap'
        $text.Foreground = $res['Ink']
        $text.Margin = New-Object Windows.Thickness(0, 0, 7, 0)
        [Windows.Controls.Grid]::SetColumn($text, 1)
        [void]$grid.Children.Add($text)

        $time = New-Object Windows.Controls.TextBlock
        $time.Text = if ($m.time) { [string]$m.time } else { '' }
        $time.FontSize = 10
        $time.Foreground = $res['Faint']
        $time.VerticalAlignment = 'Top'
        $time.Margin = New-Object Windows.Thickness(2, 1, 0, 0)
        [Windows.Controls.Grid]::SetColumn($time, 2)
        [void]$grid.Children.Add($time)

        $row.Child = $grid
        [void]$script:E.ConversationMessages.Children.Add($row)
    }
}

function Update-TasksUI {
    $t = $null
    if ($null -ne $script:Data -and $null -ne $script:Data.tasks) { $t = $script:Data.tasks }
    $online = Test-DshOnline
    $fresh = Test-DataFresh
    if ($null -eq $t) {
        $script:E.TaskSummary.Text = if ($null -eq $script:Data) { '未连接 · 等待 DSH 数据' } else { '任务模块暂无数据' }
        $script:E.TaskCount.Text = '—'
        $script:E.TaskList.ItemsSource = @()
        $script:E.TaskEmpty.Text = if ($null -eq $script:Data) { '打开 DSH 或 /deskboard 后会自动读取任务。' } else { '点「刷新」重读任务账本。' }
        $script:E.TaskEmpty.Visibility = 'Visible'
        return
    }
    $suffix = if (-not ($online -and $fresh)) { " · 旧数据 $(Get-DataAgeText)" } else { '' }
    $closed = 0
    if ($null -ne $t.closed) { $closed = [int]$t.closed }
    $script:E.TaskSummary.Text = "$([int]$t.open) 待办 · $([int]$t.done) 已完成" + $(if ($closed -gt 0) { " · $closed 已关闭" } else { '' }) + $suffix
    $script:E.TaskCount.Text = [string][int]$t.open
    $items = @()
    if ($null -ne $t.items) { $items = @($t.items) }
    $script:E.TaskList.ItemsSource = $items
    if ($items.Count -eq 0) {
        $script:E.TaskEmpty.Visibility = 'Visible'
        if ([int]$t.total -eq 0) {
            $script:E.TaskEmpty.Text = '暂无任务 · 在 DSH 里新建任务后会显示在这里。'
        } else {
            $script:E.TaskEmpty.Text = "账本共有 $([int]$t.total) 条任务，但当前没有可展示项。"
        }
    } else {
        $script:E.TaskEmpty.Visibility = 'Collapsed'
    }
}

function Update-PluginsUI {
    $p = $null
    if ($null -ne $script:Data -and $null -ne $script:Data.plugins) { $p = $script:Data.plugins }
    $online = Test-DshOnline
    $fresh = Test-DataFresh
    if ($null -eq $p) {
        $script:E.PluginSummary.Text = if ($null -eq $script:Data) { '未连接 · 等待 DSH 数据' } else { '插件模块暂无数据' }
        $script:E.PluginCount.Text = '—'
        $script:E.PluginListLabel.Text = '已安装'
        $script:E.PluginList.ItemsSource = @()
        $script:E.PluginEmpty.Visibility = 'Visible'
        $script:E.PluginEmpty.Text = if ($null -eq $script:Data) { '打开 DSH 或 /deskboard 后会自动读取插件列表。' } else { '点「刷新」重读 profile 依赖。' }
        return
    }
    $suffix = if (-not ($online -and $fresh)) { " · 旧数据 $(Get-DataAgeText)" } else { '' }
    $script:E.PluginSummary.Text = "$([int]$p.total) 个 · 本地 $([int]$p.local) · 配置 $([int]$p.enabled) 项$suffix"
    $script:E.PluginCount.Text = [string][int]$p.total
    $items = @()
    if ($null -ne $p.items) { $items = @($p.items) }
    $script:E.PluginList.ItemsSource = $items
    if ($items.Count -eq 0) {
        $script:E.PluginListLabel.Text = if ([int]$p.total -eq 0) { '暂无已安装插件' } else { "已安装 $([int]$p.total) 个" }
        $script:E.PluginEmpty.Visibility = 'Visible'
        $script:E.PluginEmpty.Text = if ([int]$p.total -eq 0) { '当前 profile 没有声明任何插件依赖。' } else { '插件列表加载失败，点「刷新」重试。' }
    } else {
        $script:E.PluginListLabel.Text = if ([int]$p.total -gt $items.Count) { "已安装 $([int]$p.total) 个 · 显示前 $($items.Count)（本地优先）" } else { "已安装 · 全部 $($items.Count) 个" }
        $script:E.PluginEmpty.Visibility = 'Collapsed'
    }
}

function Update-Mini {
    if ($null -eq $script:E.MiniValue) { return }
    # 迷你条不再随当前页变化，固定回答“现在有没有活跃对话、今天专注/待办如何”。
    $conv = if ($null -ne $script:Live) { $script:Live } elseif ($null -ne $script:Data) { $script:Data.conversations } else { $null }
    $online = Test-DshOnline
    $fresh = Test-DataFresh
    $count = 0
    $mode = 'empty'
    if ($null -ne $conv) {
        $mode = [string]$conv.mode
        if ($mode -eq 'active') { $count = [int]$conv.active_count } else { $count = @($conv.items).Count }
    }
    $script:E.MiniValue.Text = [string]$count
    $script:E.MiniUnit.Text = if ($mode -eq 'active') { '活跃' } else { '对话' }
    $focusText = if ($null -ne $script:Board -and $null -ne $script:Board.checkin) { "专注$([int]$script:Board.checkin.today_minutes)/$([int]$script:Board.checkin.goal)" } else { '专注—' }
    $todo = if ($null -ne $script:Data -and $null -ne $script:Data.tasks) { [int]$script:Data.tasks.open } else { $null }
    $todoText = if ($null -ne $todo) { "待办$todo" } else { '待办—' }
    $ageShort = Get-DataAgeText
    $ageShort = $ageShort -replace ' 分钟前','分' -replace ' 小时前','时' -replace '刚刚','0分'
    if ($null -eq $script:Data) {
        $script:E.MiniExtra.Text = 'DSH未连接'
    } elseif (-not $online) {
        $script:E.MiniExtra.Text = "离线$ageShort · $todoText"
    } elseif (-not $fresh) {
        $script:E.MiniExtra.Text = "过期$ageShort · $todoText"
    } else {
        $script:E.MiniExtra.Text = "$focusText · $todoText"
    }
    $script:E.MiniExtra.ToolTip = $script:E.MiniExtra.Text
    $script:E.MiniValue.ToolTip = "活跃对话/最近对话：$count（$mode）"
}

function Update-Footer {
    if ($null -ne $script:Data) {
        try {
            $gen = [datetime]$script:Data.generated_at
            $fresh = Test-DataFresh
            $online = Test-DshOnline
            $ageText = Get-DataAgeText
            $text = if ($online -and $fresh) { "DSH 数据 $($gen.ToString('HH:mm')) · 15s 同步" } else { "DSH 离线/过期 · 数据为 $ageText" }
            if ($script:Tab -eq 'conversations' -and $null -ne $script:Live) {
                try {
                    $lg = if ($script:Live.generated_at) { [datetime]$script:Live.generated_at } else { $gen }
                    $liveFresh = ((Get-Date) - $lg).TotalSeconds -le 45 -and $online
                    # 页脚只显示数据时间，而不是本窗口读取文件的时间。
                    $text = if ($liveFresh) { "实时对话数据 $($lg.ToString('HH:mm:ss')) · 3s 同步" } else { "实时对话最后数据 $($lg.ToString('HH:mm:ss')) · $(Get-DataAgeText)" }
                } catch { }
            }
            if ($script:Tab -eq 'workbench' -and $null -ne $script:Board) {
                try {
                    $wg = [datetime]$script:Board.generated_at
                    $dshText = if ($online -and $fresh) { "DSH 数据 $($gen.ToString('HH:mm'))" } else { 'DSH 离线/过期' }
                    $text = "工作台 $($wg.ToString('HH:mm')) · $dshText"
                } catch { }
            }
            $script:E.FooterText.Text = $text
        } catch {
            $script:E.FooterText.Text = 'DSH 数据已载入'
        }
        Update-DataMood
    } elseif ($null -ne $script:Board) {
        try {
            $wg = [datetime]$script:Board.generated_at
            $script:E.FooterText.Text = "独立模式 · 工作台数据 $($wg.ToString('HH:mm'))"
        } catch {
            $script:E.FooterText.Text = '独立模式 · 工作台数据已载入'
        }
    } else {
        $script:E.FooterText.Text = '未连接 DSH 数据 · 打开 DSH 后自动恢复'
    }
}

function Read-WorkbenchData {
    if ([string]::IsNullOrWhiteSpace($script:BoardJson) -or -not (Test-Path -LiteralPath $script:BoardJson)) {
        $script:Board = $null
        return
    }
    try {
        $text = Get-Content -LiteralPath $script:BoardJson -Raw -Encoding UTF8
        $script:Board = $text | ConvertFrom-Json
    } catch {
        $script:Board = $null
    }
}

function Read-LiveData {
    $script:LiveCheckedAt = Get-Date
    if (-not (Test-Path -LiteralPath $script:LivePath)) { return }
    try {
        $stamp = (Get-Item -LiteralPath $script:LivePath).LastWriteTimeUtc.Ticks
        if ($script:LiveStamp -eq $stamp -and $null -ne $script:Live) { return }
        $text = Get-Content -LiteralPath $script:LivePath -Raw -Encoding UTF8
        $obj = $text | ConvertFrom-Json
        if ($null -ne $obj) {
            $script:Live = $obj
            $script:LiveStamp = $stamp
        }
    } catch { }
}

function Set-ToolPathsFromToolsDir([string]$toolsDir) {
    if ([string]::IsNullOrWhiteSpace($toolsDir)) { return $false }
    $script:ToolDir = $toolsDir
    $script:DataScript = Join-Path $toolsDir '看板数据.py'
    $script:BoardJson = Join-Path $toolsDir '看板数据.json'
    $script:CheckinScript = Join-Path $toolsDir '打卡.py'
    $script:CockpitPath = Join-Path $toolsDir '学习驾驶舱.html'
    return $true
}

function Read-AllData {
    $script:Data = $null
    if (Test-Path -LiteralPath $script:DataPath) {
        try {
            $script:Data = Get-Content -LiteralPath $script:DataPath -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            $script:Data = $null
            Write-BoardLog "读取 data.json 失败：$($_.Exception.Message)"
        }
    }

    # 私有运行配置只保存在本机，不进入 data.json / status；未配置时保持空路径。
    $haveTools = $false
    if (Test-Path -LiteralPath $script:RuntimePath) {
        try {
            $rt = Get-Content -LiteralPath $script:RuntimePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($rt -and $rt.tools_dir) { $haveTools = Set-ToolPathsFromToolsDir ([string]$rt.tools_dir) }
            elseif ($rt -and $rt.data_script) {
                $script:DataScript = [string]$rt.data_script
                $script:BoardJson = [string]$rt.board_json
                $script:CheckinScript = [string]$rt.checkin_script
                $script:CockpitPath = [string]$rt.cockpit
                $script:ToolDir = Split-Path -Parent $script:BoardJson
                $haveTools = -not [string]::IsNullOrWhiteSpace($script:BoardJson)
            }
        } catch {
            Write-BoardLog "读取 runtime.json 失败：$($_.Exception.Message)"
        }
    }
    if (-not $haveTools -and $null -ne $script:Data -and $null -ne $script:Data.workbench -and $script:Data.workbench.tools_dir) {
        $haveTools = Set-ToolPathsFromToolsDir ([string]$script:Data.workbench.tools_dir)
    }

    if ($null -ne $script:Data -and $null -ne $script:Data.workbench) {
        $wb = $script:Data.workbench
        if ($wb.available -and $null -ne $wb.data) {
            $script:Board = $wb.data
        } else {
            $script:Board = $null
        }
    } elseif ($null -eq $script:Board) {
        Read-WorkbenchData
    }

    Read-LiveData
    Update-OverviewUI
    Update-ConversationsUI
    Update-TasksUI
    Update-PluginsUI
    Update-WorkbenchUI
    Update-Mini
    Update-Footer
}

function New-PythonPsi([string[]]$pythonArgs) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:PyExe
    $all = @($script:PyArgsPrefix) + $pythonArgs
    $psi.Arguments = ($all | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' }) -join ' '
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
    $psi.WorkingDirectory = $script:ToolDir
    return $psi
}

function Start-WorkbenchRefresh {
    if ($script:Refreshing -or $script:Closing) { return $false }
    if ([string]::IsNullOrWhiteSpace($script:DataScript) -or [string]::IsNullOrWhiteSpace($script:ToolDir)) {
        Show-Toast '工作台未配置（可选模块）'
        return $false
    }
    if (-not (Test-Path -LiteralPath $script:DataScript)) {
        Show-Toast '找不到 看板数据.py · 请检查工作台配置'
        return $false
    }
    if (-not $script:PyExe) { Show-Toast '未找到 Python，无法刷新'; return $false }
    $script:Refreshing = $true
    $script:E.BtnRefresh.IsEnabled = $false
    try {
        $script:RefreshProc = [System.Diagnostics.Process]::Start((New-PythonPsi @($script:DataScript, '--out', $script:BoardJson, '--quiet')))
    } catch {
        $script:Refreshing = $false
        $script:E.BtnRefresh.IsEnabled = $true
        Show-Toast '启动数据脚本失败'
        return $false
    }
    $script:RefreshDeadline = (Get-Date).AddSeconds(25)
    $script:RefreshTimer.Start()
    Write-BoardLog '开始刷新工作台数据'
    return $true
}

function Open-Cockpit {
    if ([string]::IsNullOrWhiteSpace($script:CockpitPath)) {
        Show-Toast '工作台未配置（可选模块）'
    } elseif (Test-Path -LiteralPath $script:CockpitPath) {
        Start-Process -FilePath $script:CockpitPath
    } else {
        Show-Toast '找不到 学习驾驶舱.html'
    }
}

function Open-Dsh {
    try {
        $selfId = [System.Diagnostics.Process]::GetCurrentProcess().Id
        $p = Get-Process -ErrorAction SilentlyContinue | Where-Object {
            $_.Id -ne $selfId -and $_.MainWindowHandle -ne 0 -and
            ($_.ProcessName -like '*DeepSeek*' -or $_.MainWindowTitle -like '*DeepSeek*' -or $_.MainWindowTitle -like '*DSH*')
        } | Select-Object -First 1
        if ($null -ne $p) {
            [void][DshBoardNative]::ShowWindow($p.MainWindowHandle, 9)
            [void][DshBoardNative]::SetForegroundWindow($p.MainWindowHandle)
        } else {
            Show-Toast '没有找到 DSH 主窗口'
        }
    } catch {
        Show-Toast '打开 DSH 失败'
    }
}

function Keep-OnScreen {
    $wa = Get-WindowWorkArea
    $minLeft = $wa.Left + 8
    $maxLeft = $wa.Right - $script:Window.Width - 8
    if ($maxLeft -lt $minLeft) { $maxLeft = $minLeft }
    $script:Window.Left = [math]::Min([math]::Max($script:Window.Left, $minLeft), $maxLeft)
    $minTop = $wa.Top + 8
    $maxTop = $wa.Bottom - $script:Window.Height - 8
    if ($maxTop -lt $minTop) { $maxTop = $minTop }
    $script:Window.Top = [math]::Min([math]::Max($script:Window.Top, $minTop), $maxTop)
}

function Set-Collapsed([bool]$value) {
    $script:State.collapsed = $value
    $wa = Get-WindowWorkArea
    $right = $script:Window.Left + $script:Window.Width
    if ($value) {
        $script:E.FullPanel.Visibility = 'Collapsed'
        $script:E.MiniPanel.Visibility = 'Visible'
        $script:Window.Width = 364
        $script:Window.Height = 132
    } else {
        $script:E.MiniPanel.Visibility = 'Collapsed'
        $script:E.FullPanel.Visibility = 'Visible'
        $script:Window.Width = 420
        $script:Window.Height = (Get-BoardHeight)
    }
    # 以右边缘为锚点，避免折叠/展开时横向跳动；再按当前显示器工作区钳制。
    $script:Window.Left = $right - $script:Window.Width
    if ($script:Window.Top + $script:Window.Height -gt $wa.Bottom) {
        $script:Window.Top = [math]::Max($wa.Top + 8, $wa.Bottom - $script:Window.Height - 8)
    }
    Keep-OnScreen
    if ($script:Ready) { Save-State }
}

# ── 事件 ────────────────────────────────────────────────
$script:ToastTimer = New-Object Windows.Threading.DispatcherTimer
$script:ToastTimer.Add_Tick({
    $script:E.ToastText.Text = ''
    $script:ToastTimer.Stop()
})

$script:RefreshTimer = New-Object Windows.Threading.DispatcherTimer
$script:RefreshTimer.Interval = [TimeSpan]::FromMilliseconds(320)
$script:RefreshTimer.Add_Tick({
    $p = $script:RefreshProc
    if ($null -eq $p) { $script:RefreshTimer.Stop(); return }
    $done = $false
    $code = -1
    try {
        if ($p.HasExited) { $done = $true; $code = $p.ExitCode }
    } catch { $done = $true }
    if (-not $done -and (Get-Date) -gt $script:RefreshDeadline) {
        try { $p.Kill() } catch { }
        $done = $true
        $code = 124
    }
    if ($done) {
        try { $p.Dispose() } catch { }
        $script:RefreshProc = $null
        $script:Refreshing = $false
        $script:RefreshTimer.Stop()
        $script:E.BtnRefresh.IsEnabled = $true
        if ($code -eq 0) {
            Read-WorkbenchData
            Update-WorkbenchUI
            Update-OverviewUI
            Update-Mini
            Update-Footer
            $tstamp = (Get-Date).ToString('HH:mm')
            if ($null -ne $script:Board -and $script:Board.generated_at) {
                try { $tstamp = ([datetime]$script:Board.generated_at).ToString('HH:mm') } catch { }
            }
            Show-Toast "工作台数据已刷新 · $tstamp"
            Write-BoardLog "工作台刷新成功 $tstamp"
        } else {
            Show-Toast "刷新失败（退出码 $code），沿用上次数据"
            Write-BoardLog "工作台刷新失败 code=$code"
        }
    }
})

$script:CheckinTimer = New-Object Windows.Threading.DispatcherTimer
$script:CheckinTimer.Interval = [TimeSpan]::FromMilliseconds(300)
$script:CheckinTimer.Add_Tick({
    $p = $script:CheckinProc
    if ($null -eq $p) { $script:CheckinTimer.Stop(); return }
    $done = $false
    $code = -1
    try {
        if ($p.HasExited) { $done = $true; $code = $p.ExitCode }
    } catch { $done = $true }
    if (-not $done -and (Get-Date) -gt $script:CheckinDeadline) {
        try { $p.Kill() } catch { }
        $done = $true
        $code = 124
    }
    if (-not $done) { return }
    try { $p.Dispose() } catch { }
    $script:CheckinProc = $null
    $script:CheckingIn = $false
    $script:CheckinTimer.Stop()
    $script:E.BtnCheckin.IsEnabled = $true
    if ($code -eq 0) {
        Show-Toast '已记录 30 分钟，正在刷新工作台'
        Write-BoardLog '打卡成功：30 分钟 / 综合'
        [void](Start-WorkbenchRefresh)
    } elseif ($code -eq 124) {
        Show-Toast '打卡超时，请重试'
        Write-BoardLog '打卡超时'
    } else {
        Show-Toast "打卡失败（退出码 $code），请重试"
        Write-BoardLog "打卡失败 code=$code"
    }
})

$script:DataTimer = New-Object Windows.Threading.DispatcherTimer
$script:DataTimer.Interval = [TimeSpan]::FromSeconds(15)
$script:DataTimer.Add_Tick({
    if ($script:Closing) { return }
    Read-AllData
})

$script:LiveTimer = New-Object Windows.Threading.DispatcherTimer
$script:LiveTimer.Interval = [TimeSpan]::FromSeconds(3)
$script:LiveTimer.Add_Tick({
    if ($script:Closing) { return }
    if (Test-Path -LiteralPath $script:ShowRequestPath) {
        try { Remove-Item -LiteralPath $script:ShowRequestPath -Force } catch { }
        Set-Collapsed $false
        try { $script:Window.Activate() | Out-Null } catch { }
        Show-Toast '看板已在运行，已展开并前置'
        Write-BoardLog '收到二次启动请求：展开并前置'
    }
    $before = $script:LiveStamp
    Read-LiveData
    if ($script:LiveStamp -ne $before) {
        Update-ConversationsUI
        Update-Mini
    }
    if ($script:Tab -eq 'conversations') {
        Update-Footer
    }
})

$script:AutoTimer = New-Object Windows.Threading.DispatcherTimer
$script:AutoTimer.Interval = [TimeSpan]::FromMinutes(5)
$script:AutoTimer.Add_Tick({
    if ($script:Closing) { return }
    # 未配置工作台时保持安静，不反复弹“找不到 看板数据.py”。
    if ([string]::IsNullOrWhiteSpace($script:DataScript) -or [string]::IsNullOrWhiteSpace($script:ToolDir)) { return }
    if ($null -eq $script:Board -or [string]$script:Board.date -ne (Get-Date).ToString('yyyy-MM-dd')) {
        [void](Start-WorkbenchRefresh)
    }
})

$script:IdleTimer = New-Object Windows.Threading.DispatcherTimer
$script:IdleTimer.Interval = [TimeSpan]::FromSeconds(5)
$script:IdleTimer.Add_Tick({
    if ($script:Closing) { return }
    $idle = ((Get-Date) - $script:LastHover).TotalSeconds
    if ($idle -gt 30) {
        $script:Window.Opacity = 0.86
    } else {
        $script:Window.Opacity = 1.0
    }
})

$script:HotkeyTimer = New-Object Windows.Threading.DispatcherTimer
$script:HotkeyTimer.Interval = [TimeSpan]::FromMilliseconds(80)
$script:HotkeyDown = $false
$script:HotkeyTimer.Add_Tick({
    if ($script:Closing) { return }
    try {
        $ctrl = ([DshBoardNative]::GetAsyncKeyState(0x11) -band 0x8000) -ne 0
        $alt = ([DshBoardNative]::GetAsyncKeyState(0x12) -band 0x8000) -ne 0
        $b = ([DshBoardNative]::GetAsyncKeyState(0x42) -band 0x8000) -ne 0
        $down = $ctrl -and $alt -and $b -and -not $script:Closing
        if ($down -and -not $script:HotkeyDown) { Invoke-BoardHotkey }
        $script:HotkeyDown = $down
    } catch { }
})

$script:E.BtnClose.Add_Click({ Request-Close })
$script:E.BtnMiniClose.Add_Click({ Request-Close })
$script:E.BtnMini.Add_Click({ Set-Collapsed $true })
$script:E.BtnExpand.Add_Click({ Set-Collapsed $false })
$script:E.BtnPin.Add_Click({
    $script:State.topMost = -not [bool]$script:State.topMost
    $script:Window.Topmost = [bool]$script:State.topMost
    Update-PinVisual
    Save-State
    if ($script:State.topMost) { Show-Toast '已置顶' } else { Show-Toast '已取消置顶' }
})
$script:E.BtnTheme.Add_Click({
    $idx = ([int]$script:State.theme + 1) % $script:Themes.Count
    Apply-Theme $idx
    Show-Toast "主题 · $($script:Themes[$idx].Name)"
})
$script:E.TabOverview.Add_Click({ Set-Tab 'overview' })
$script:E.TabConversations.Add_Click({ Set-Tab 'conversations' })
$script:E.TabWorkbench.Add_Click({ Set-Tab 'workbench' })
$script:E.TabTasks.Add_Click({ Set-Tab 'tasks' })
$script:E.TabPlugins.Add_Click({ Set-Tab 'plugins' })
function Get-DataRefreshToast {
    if ($null -eq $script:Data) { return '未找到 DSH 数据 · 打开 DSH 后自动恢复' }
    $online = Test-DshOnline
    $fresh = Test-DataFresh
    $ageText = Get-DataAgeText
    if ($online -and $fresh) {
        try { return "已重读 · 数据 $(([datetime]$script:Data.generated_at).ToString('HH:mm')) · 同步中" } catch { return '已重读 · 同步中' }
    }
    if (-not $online) { return "DSH 离线 · 数据为 $ageText" }
    return "数据已过期 · $ageText"
}

function Start-Checkin {
    if ($script:CheckingIn -or $script:Closing) { return }
    if (-not $script:PyExe) { Show-Toast '未找到 Python'; return }
    if ([string]::IsNullOrWhiteSpace($script:CheckinScript) -or -not (Test-Path -LiteralPath $script:CheckinScript)) {
        Show-Toast '找不到 打卡.py · 请检查工作台配置'
        return
    }
    $answer = [Windows.MessageBox]::Show($script:Window, "确认记录 30 分钟「综合」科目专注？`n`n记录后会刷新工作台数据。", '确认打卡', 'YesNo', 'Question')
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { return }
    $script:CheckingIn = $true
    $script:E.BtnCheckin.IsEnabled = $false
    try {
        $psi = New-PythonPsi @($script:CheckinScript, 'done', '--min', '30', '--tasks', '1', '--subject', '综合')
        $script:CheckinProc = [System.Diagnostics.Process]::Start($psi)
        $script:CheckinDeadline = (Get-Date).AddSeconds(20)
        $script:CheckinTimer.Start()
        Show-Toast '正在记录 30 分钟打卡…'
    } catch {
        $script:CheckingIn = $false
        $script:E.BtnCheckin.IsEnabled = $true
        Show-Toast '打卡失败，请检查脚本'
        Write-BoardLog "打卡启动失败：$($_.Exception.Message)"
    }
}

$script:E.BtnOverviewRefresh.Add_Click({ Read-AllData; Show-Toast (Get-DataRefreshToast) })
$script:E.BtnTasksRefresh.Add_Click({ Read-AllData; Show-Toast (Get-DataRefreshToast) })
$script:E.BtnPluginsRefresh.Add_Click({ Read-AllData; Show-Toast (Get-DataRefreshToast) })
$script:E.BtnConvRefresh.Add_Click({
    Read-LiveData
    $script:ConvSig = ''
    Update-ConversationsUI
    Update-Footer
    $conv = if ($null -ne $script:Live) { $script:Live } else { $null }
    if ($null -eq $conv -or $null -eq $script:Data) {
        Show-Toast '未找到实时对话数据'
    } elseif (-not (Test-DshOnline)) {
        Show-Toast "DSH 离线 · 数据为 $(Get-DataAgeText)"
    } else {
        $fresh = $false
        $stamp = '—'
        try {
            $lg = [datetime]$conv.generated_at
            $fresh = ((Get-Date) - $lg).TotalSeconds -le 45
            $stamp = $lg.ToString('HH:mm:ss')
        } catch { }
        Show-Toast $(if ($fresh) { "实时对话已刷新 · $stamp" } else { "实时对话已过期 · $(Get-DataAgeText)" })
    }
})
$script:E.BtnGoWorkbench.Add_Click({ Set-Tab 'workbench' })
$script:E.BtnOpenDsh.Add_Click({ Open-Dsh })
$script:E.BtnTasksOpenDsh.Add_Click({ Open-Dsh })
$script:E.BtnPluginsOpenDsh.Add_Click({ Open-Dsh })
$script:E.BtnConvOpenDsh.Add_Click({ Open-Dsh })
$script:E.BtnRefresh.Add_Click({
    if (Start-WorkbenchRefresh) { Show-Toast '正在刷新工作台…' }
})
$script:E.BtnOpen.Add_Click({ Open-Cockpit })
$script:E.BtnWeak.Add_Click({ Open-Cockpit })
$script:E.BtnCheckin.Add_Click({ Start-Checkin })

function Get-ParentSafe($d) {
    try {
        if ($d -is [Windows.Media.Visual] -or $d -is [Windows.Media.Media3D.Visual3D]) {
            return [Windows.Media.VisualTreeHelper]::GetParent($d)
        }
        if ($d -is [Windows.ContentElement]) {
            return [Windows.ContentOperations]::GetParent($d)
        }
    } catch { }
    return $null
}

function Test-ButtonAncestor($dep) {
    $d = $dep
    while ($null -ne $d) {
        if ($d -is [Windows.Controls.Button]) { return $true }
        $d = Get-ParentSafe $d
    }
    return $false
}

function Test-VisualInside($child, $parent) {
    $d = $child
    while ($null -ne $d) {
        if ([object]::ReferenceEquals($d, $parent)) { return $true }
        $d = Get-ParentSafe $d
    }
    return $false
}

$script:E.PhaseTrack.Add_SizeChanged({
    if (-not $script:Closing) { Update-PhaseBar }
})

$script:E.Card.Add_PreviewMouseLeftButtonDown({
    param($sender, $e)
    if ($script:Closing) { return }
    if ($e.ChangedButton -ne [Windows.Input.MouseButton]::Left) { return }
    $src = $e.OriginalSource
    if (Test-ButtonAncestor $src) { return }
    $inHeader = Test-VisualInside $src $script:E.DragHeader
    $inMini = Test-VisualInside $src $script:E.MiniPanel
    # 仅标题栏和迷你条本体可拖动；滚动条、正文、列表都不再抢鼠标。
    if (-not $inHeader -and -not $inMini) { return }
    $script:LastHover = Get-Date
    if ($e.ClickCount -eq 2) {
        if ($inHeader) { Set-Collapsed (-not [bool]$script:State.collapsed) }
        else { Set-Collapsed $false }
        $e.Handled = $true
        return
    }
    try { $script:Window.DragMove() } catch { }
    Keep-OnScreen
    Save-State
})

$script:Window.Add_MouseEnter({
    $script:LastHover = Get-Date
    $script:Window.Opacity = 1.0
})
$script:Window.Add_MouseLeave({
    $script:LastHover = Get-Date
})
$script:Window.Add_KeyDown({
    param($sender, $e)
    if ($e.Key -eq [Windows.Input.Key]::Escape) {
        if (-not [bool]$script:State.collapsed) {
            Set-Collapsed $true
            $e.Handled = $true
        }
    }
})

function Invoke-BoardHotkey {
    if ($script:Closing) { return }
    try {
        if ($script:Window.WindowState -eq [Windows.WindowState]::Minimized) {
            $script:Window.WindowState = [Windows.WindowState]::Normal
        }
        if (-not $script:Window.IsVisible) { $script:Window.Show() }
        if ($script:Window.IsActive -and -not [bool]$script:State.collapsed) {
            Set-Collapsed $true
            return
        }
        if ([bool]$script:State.collapsed) { Set-Collapsed $false }
        $script:Window.Topmost = [bool]$script:State.topMost
        $hwnd = $script:HotkeyHwnd
        if ($null -ne $hwnd -and $hwnd -ne [IntPtr]::Zero) {
            if ([bool]$script:State.topMost) {
                [void][DshBoardNative]::SetWindowPos($hwnd, [IntPtr](-1), 0, 0, 0, 0, 0x0001 -bor 0x0002 -bor 0x0010)
            }
            [void][DshBoardNative]::ShowWindow($hwnd, 9)
            [void][DshBoardNative]::SetForegroundWindow($hwnd)
        }
        $script:Window.Activate()
        $script:LastHover = Get-Date
    } catch { Write-BoardLog "快捷键唤出失败：$($_.Exception.Message)" }
}

$script:Window.Add_SourceInitialized({
    $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:Window)
    $hwnd = $helper.Handle
    $script:HotkeyHwnd = $hwnd
    $ex = [DshBoardNative]::GetWindowLong($hwnd, -20)
    $ex = ($ex -bor 0x80) -band (-bnot 0x40000)
    [void][DshBoardNative]::SetWindowLong($hwnd, -20, $ex)
})

$script:Window.Add_Loaded({
    $script:Ready = $true
    try { Remove-Item -LiteralPath $script:ShowRequestPath -Force -ErrorAction SilentlyContinue } catch { }
    if ([bool]$script:State.topMost) {
        # A plugin-launched window is created from a hidden wscript process, so
        # WPF's Topmost=True can still land underneath an already-topmost DSH
        # window. Re-assert topmost without stealing focus from the user.
        try {
            $helper = New-Object System.Windows.Interop.WindowInteropHelper($script:Window)
            [void][DshBoardNative]::SetWindowPos($helper.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x0001 -bor 0x0002 -bor 0x0010)
        } catch { }
    }
    Update-PhaseBar
    Update-PinVisual
    $script:DataTimer.Start()
    $script:LiveTimer.Start()
    $script:AutoTimer.Start()
    $script:IdleTimer.Start()
    $script:HotkeyTimer.Start()
    $script:LastHover = Get-Date
    if (-not $script:NoRefresh -and -not [string]::IsNullOrWhiteSpace($script:DataScript) -and (Test-Path -LiteralPath $script:DataScript) -and -not [string]::IsNullOrWhiteSpace($script:BoardJson) -and ($null -eq $script:Board -or [string]$script:Board.date -ne (Get-Date).ToString('yyyy-MM-dd'))) {
        [void](Start-WorkbenchRefresh)
    }
    Write-AckFile $true
    Write-BoardLog "窗口已加载，状态：collapsed=$([bool]$script:State.collapsed) tab=$($script:Tab)"
})

$script:Window.Add_Closing({
    $script:Closing = $true
    Write-BoardLog '窗口关闭'
    Save-State
    try { $script:AutoTimer.Stop() } catch { }
    try { $script:DataTimer.Stop() } catch { }
    try { $script:LiveTimer.Stop() } catch { }
    try { $script:ToastTimer.Stop() } catch { }
    try { $script:RefreshTimer.Stop() } catch { }
    try { $script:CheckinTimer.Stop() } catch { }
    try { $script:IdleTimer.Stop() } catch { }
    try { $script:HotkeyTimer.Stop() } catch { }
    if ($null -ne $script:RefreshProc) {
        try { if (-not $script:RefreshProc.HasExited) { $script:RefreshProc.Kill() } } catch { }
    }
    if ($null -ne $script:CheckinProc) {
        try { if (-not $script:CheckinProc.HasExited) { $script:CheckinProc.Kill() } } catch { }
    }
    try { Remove-Item -LiteralPath $script:AckPath -Force -ErrorAction SilentlyContinue } catch { }
    try { $script:Mutex.ReleaseMutex() } catch { }
})

function Request-Close {
    if ($script:Closing) { return }
    $answer = [Windows.MessageBox]::Show($script:Window, "确定退出悬浮看板？`n`n只想暂时收起可以用标题栏的「收起」或按 Esc。", '退出看板', 'YesNo', 'Question')
    if ($answer -eq [Windows.MessageBoxResult]::Yes) { Close-Board }
}

function Close-Board {
    if ($script:Closing) { return }
    $script:Closing = $true
    Save-State
    try { $script:Window.Close() } catch { }
}

# ── 初始化外观与数据 ────────────────────────────────────
Apply-Theme ([int]$script:State.theme)
Build-WeekBars
Update-TabVisuals

$wa = [Windows.SystemParameters]::WorkArea
$win = $script:Window
if ($null -ne $script:State.x -and $null -ne $script:State.y) {
    $win.Left = [double]$script:State.x
    $win.Top = [double]$script:State.y
} else {
    $win.Left = $wa.Right - $win.Width - 30
    $win.Top = $wa.Top + [math]::Max(40, ($wa.Height - $win.Height) * 0.55)
}
Keep-OnScreen

Read-AllData
Set-Tab $script:Tab
if ([bool]$script:State.collapsed) { Set-Collapsed $true } else { $script:Window.Height = (Get-BoardHeight) }
Update-PinVisual
$script:Window.Topmost = [bool]$script:State.topMost

$script:Window.ShowDialog() | Out-Null

try { $script:Mutex.ReleaseMutex() } catch { }
try { $script:Mutex.Dispose() } catch { }
