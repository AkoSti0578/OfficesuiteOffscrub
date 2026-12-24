<#
.SYNOPSIS
    The window the user sees. Runs in the user's own session, without any special rights.
.DESCRIPTION
    Reads dialog.json next to this script and answers only with an exit code:
    10 start, 11 postpone, 12 countdown finished, 13 no answer. SYSTEM decides what an answer is worth.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('Prompt', 'Final', 'Restart', 'Progress')] [string] $Mode,
    [string] $DataPath,
    # Builds the window, lets it draw itself and closes it again. Used by the automated tests.
    [switch] $SelfTest
)

$ErrorActionPreference = 'Stop'
$env:PSModulePath = Join-Path $PSHOME 'Modules'
# Not as a default value: with -File, Windows PowerShell 5.1 fills in the parameters before it knows $PSScriptRoot.
if (-not $DataPath) { $DataPath = Join-Path $PSScriptRoot 'dialog.json' }
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$script:answer = 13
$script:closeWhenDrawn = [bool]$SelfTest

function Read-DialogData {
    # Share everything, so SYSTEM can replace the file while this window reads it.
    $stream = New-Object IO.FileStream($DataPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite, Delete')
    try { (New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8)).ReadToEnd() | ConvertFrom-Json }
    finally { $stream.Dispose() }
}

# ShowActivated is off: whoever is typing must not start the migration with the Enter key by accident.
# <xaml>
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="580" SizeToContent="Height" WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="15" Foreground="#2B1A36" UseLayoutRounding="True"
        TextOptions.TextFormattingMode="Display" ShowActivated="False">
  <Window.Resources>
    <Style x:Key="ButtonBase" TargetType="Button">
      <Setter Property="Padding" Value="22,10"/>
      <Setter Property="MinWidth" Value="130"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Ring" CornerRadius="9" BorderThickness="2" BorderBrush="Transparent" Padding="2">
              <Border x:Name="Body" CornerRadius="6" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" Padding="{TemplateBinding Padding}">
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
              </Border>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Body" Property="Opacity" Value="0.88"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Body" Property="Opacity" Value="0.75"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Ring" Property="BorderBrush" Value="#8A4FAB"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Body" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource ButtonBase}">
      <Setter Property="Background" Value="#6F2C91"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="BorderThickness" Value="0"/>
    </Style>
    <Style x:Key="Secondary" TargetType="Button" BasedOn="{StaticResource ButtonBase}">
      <Setter Property="Background" Value="White"/>
      <Setter Property="Foreground" Value="#6F2C91"/>
      <Setter Property="BorderBrush" Value="#6F2C91"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
  </Window.Resources>
  <Border Margin="18" CornerRadius="12" Background="White">
    <Border.Effect><DropShadowEffect BlurRadius="24" ShadowDepth="4" Opacity="0.28" Color="#2B1A36"/></Border.Effect>
    <Grid>
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <Border x:Name="Header" Background="#6F2C91" CornerRadius="12,12,0,0" Padding="28,20,28,18">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel>
            <TextBlock x:Name="Customer" Foreground="#E6D8EF" FontSize="13"/>
            <TextBlock x:Name="Heading" Foreground="White" FontSize="24" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,2,0,0"/>
            <Border Background="#F3E04F" Height="4" Width="48" CornerRadius="2" HorizontalAlignment="Left" Margin="0,12,0,0"/>
          </StackPanel>
          <Border x:Name="LogoFrame" Grid.Column="1" Background="White" CornerRadius="8" Padding="10,8" VerticalAlignment="Top" Margin="16,0,0,0" Visibility="Collapsed">
            <Image x:Name="Logo" MaxHeight="40" MaxWidth="130" Stretch="Uniform"/>
          </Border>
        </Grid>
      </Border>
      <StackPanel Grid.Row="1" Margin="28,22,28,20">
        <TextBlock x:Name="Body" TextWrapping="Wrap" LineHeight="23"/>
        <Border x:Name="CountdownCard" Background="#F3EDF7" CornerRadius="8" Padding="18,12" Margin="0,18,0,0" Visibility="Collapsed">
          <DockPanel>
            <TextBlock x:Name="Countdown" DockPanel.Dock="Right" FontSize="32" FontWeight="SemiBold" Foreground="#6F2C91" VerticalAlignment="Center" Margin="18,0,0,0"/>
            <TextBlock x:Name="CountdownText" TextWrapping="Wrap" VerticalAlignment="Center"/>
          </DockPanel>
        </Border>
        <Border x:Name="AppsCard" Background="#F3EDF7" CornerRadius="8" Padding="18,14" Margin="0,14,0,0" Visibility="Collapsed">
          <StackPanel>
            <TextBlock x:Name="AppsTitle" FontWeight="SemiBold" TextWrapping="Wrap"/>
            <TextBlock x:Name="Apps" TextWrapping="Wrap" Margin="0,4,0,0" Foreground="#6F2C91" FontWeight="SemiBold"/>
          </StackPanel>
        </Border>
        <StackPanel x:Name="ProgressCard" Margin="0,18,0,0" Visibility="Collapsed">
          <TextBlock x:Name="ProgressText" TextWrapping="Wrap" FontWeight="SemiBold" Foreground="#6F2C91"/>
          <ProgressBar x:Name="Bar" Height="6" Margin="0,10,0,0" IsIndeterminate="True" Foreground="#6F2C91" Background="#E6D8EF" BorderThickness="0"/>
        </StackPanel>
        <TextBlock x:Name="Support" TextWrapping="Wrap" Foreground="#6B6B6B" FontSize="13" Margin="0,16,0,0" Visibility="Collapsed"/>
        <WrapPanel x:Name="Buttons" HorizontalAlignment="Right" Margin="0,18,-4,0">
          <Button x:Name="Later" Style="{StaticResource Secondary}" Visibility="Collapsed"/>
          <Button x:Name="CloseApps" Style="{StaticResource Secondary}" Content="_Sluit ze voor mij" Margin="6,0,0,0" Visibility="Collapsed"/>
          <Button x:Name="Go" Style="{StaticResource Primary}" IsDefault="True" Margin="6,0,0,0"/>
        </WrapPanel>
      </StackPanel>
      <Border Grid.Row="2" Background="#F2F2F2" CornerRadius="0,0,12,12" Padding="28,10">
        <DockPanel>
          <TextBlock x:Name="Company" DockPanel.Dock="Right" Foreground="#6F2C91" FontWeight="SemiBold" FontSize="12"/>
          <TextBlock x:Name="Slogan" Foreground="#6B6B6B" FontSize="12"/>
        </DockPanel>
      </Border>
    </Grid>
  </Border>
</Window>
'@
# </xaml>

$data = Read-DialogData
$window = [Windows.Markup.XamlReader]::Parse($xaml)
$ui = @{}
foreach ($name in 'Header', 'Customer', 'Heading', 'LogoFrame', 'Logo', 'Body', 'CountdownCard', 'Countdown', 'CountdownText', 'AppsCard', 'AppsTitle', 'Apps', 'ProgressCard',
    'ProgressText', 'Bar', 'Support', 'Buttons', 'Later', 'CloseApps', 'Go', 'Company', 'Slogan') { $ui[$name] = $window.FindName($name) }

$visible = [Windows.Visibility]::Visible
$hidden = [Windows.Visibility]::Collapsed

function Get-OpenApp {
    # Only programs in this user's own session; the names come from the package.
    $session = (Get-Process -Id $PID).SessionId
    @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session -and @($data.processes) -contains $_.ProcessName })
}

function Get-AppName([object[]] $Processes) {
    $names = foreach ($process in $Processes) {
        $known = $data.apps | Where-Object { $_.process -eq $process.ProcessName } | Select-Object -First 1
        if ($known) { $known.name } else { $process.ProcessName }
    }
    @($names | Sort-Object -Unique) -join ', '
}

function Close-Dialog([int] $Code) {
    $script:answer = $Code
    $script:mayClose = $true
    $window.Close()
}

function Show-OpenApp {
    $open = Get-OpenApp
    if ($open.Count -eq 0) {
        $ui.AppsCard.Visibility = $hidden
        $ui.CloseApps.Visibility = $hidden
        return $false
    }
    $ui.Apps.Text = Get-AppName $open
    $ui.AppsCard.Visibility = $visible
    $ui.CloseApps.Visibility = $visible
    $true
}

$window.Title = [string]$data.title
$ui.Customer.Text = [string]$data.customer
$ui.Heading.Text = [string]$data.title
$ui.Body.Text = [string]$data.text
$ui.Company.Text = [string]$data.company
$ui.Slogan.Text = [string]$data.slogan
if ($data.support) { $ui.Support.Text = [string]$data.support; $ui.Support.Visibility = $visible }

$logoPath = Join-Path (Split-Path $DataPath -Parent) 'logo.png'
if (Test-Path -LiteralPath $logoPath) {
    $image = New-Object Windows.Media.Imaging.BitmapImage
    $image.BeginInit()
    $image.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $image.UriSource = New-Object Uri($logoPath)
    $image.EndInit()
    $ui.Logo.Source = $image
    $ui.LogoFrame.Visibility = $visible
}

$script:mayClose = $Mode -in 'Prompt', 'Progress'
$script:closing = $false
$script:finishedAt = $null
$ends = $null
$dutch = [Globalization.CultureInfo]::GetCultureInfo('nl-NL')

switch ($Mode) {
    'Prompt' {
        $window.Topmost = $true
        $ui.Go.Content = '_Nu beginnen'
        if ($data.canPostpone) {
            $ui.Later.Visibility = $visible
            $ui.Later.IsCancel = $true
            $ui.Later.Content = if ($data.countsDeferrals) { "_Later (nog $($data.left) keer)" } else { '_Nu niet' }
        }
        if ($data.deadline) {
            $ui.CountdownCard.Visibility = $visible
            $ui.CountdownText.Text = 'U kiest zelf wanneer het uitkomt, tot uiterlijk ' + ([DateTime]$data.deadline).ToString("dddd d MMMM 'om' HH:mm", $dutch) + ' uur.'
        }
    }
    'Final' {
        $window.Topmost = $true
        $ui.Go.Content = '_Nu beginnen'
        $ui.CountdownCard.Visibility = $visible
        $ui.CountdownText.Text = 'Sla uw werk op. Daarna worden de Office-programma''s gesloten.'
        $ends = [DateTime]::UtcNow.AddMinutes([int]$data.countdownMinutes)
    }
    'Restart' {
        $window.Topmost = $true
        $ui.Heading.Text = 'De computer start opnieuw op'
        $ui.Body.Text = if ($data.resumes) { 'Dit hoort bij het vernieuwen van Office. Sla uw werk op. Na het opstarten gaat het installeren vanzelf verder.' }
        else { 'Office is vernieuwd. Sla uw werk op; na het opstarten is alles klaar voor gebruik.' }
        $ui.Go.Content = '_Nu herstarten'
        $ui.CountdownCard.Visibility = $visible
        $ui.CountdownText.Text = 'Automatisch opnieuw opstarten over:'
        $ends = [DateTime]::UtcNow.AddMinutes([int]$data.countdownMinutes)
    }
    'Progress' {
        $window.WindowStartupLocation = 'Manual'
        $ui.Body.Text = 'U kunt blijven werken in andere programma''s. Laat Word, Excel en Outlook nog even dicht en zet de computer niet uit.'
        $ui.ProgressCard.Visibility = $visible
        $ui.ProgressText.Text = [string]$data.message
        $ui.Go.Content = '_Verkleinen'
        $window.Add_Loaded({
                $area = [Windows.SystemParameters]::WorkArea
                $window.Left = $area.Right - $window.ActualWidth
                $window.Top = $area.Bottom - $window.ActualHeight
            })
    }
}

$ui.Go.Add_Click({
        if ($Mode -eq 'Restart') { Close-Dialog 10; return }
        if ($Mode -eq 'Progress') {
            if ($script:finishedAt) { Close-Dialog 10 } else { $window.WindowState = 'Minimized' }
            return
        }
        if (-not (Show-OpenApp)) { Close-Dialog 10; return }
        # Consent is given; now wait until the user has saved and closed everything.
        $script:closing = $true
        $ui.Go.Visibility = $hidden
        $ui.AppsTitle.Text = 'Sla uw werk op en sluit nog:'
        if ($Mode -eq 'Prompt') { $ui.Body.Text = 'Het vernieuwen begint vanzelf zodra deze programma''s dicht zijn.' }
    })
$ui.Later.Add_Click({ Close-Dialog 11 })
$ui.CloseApps.Add_Click({
        # A normal close: every program still asks whether to save changes.
        foreach ($process in Get-OpenApp) { $null = $process.CloseMainWindow() }
    })
$ui.Header.Add_MouseLeftButtonDown({ $window.DragMove() })
$window.Add_Closing({ param($source, $e) $null = $source; if (-not $script:mayClose) { $e.Cancel = $true } })

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(1)
$script:ticks = 0
$timer.Add_Tick({
        $script:ticks++
        if ($Mode -eq 'Progress') {
            if ($script:ticks % 2 -eq 0) {
                try { $fresh = Read-DialogData } catch { return }
                $ui.ProgressText.Text = [string]$fresh.message
                if ($fresh.finished -and -not $script:finishedAt) {
                    $script:finishedAt = [DateTime]::UtcNow
                    $ui.Bar.IsIndeterminate = $false
                    $ui.Bar.Value = 100
                    $ui.Body.Text = 'Bedankt voor uw geduld.'
                    $ui.Go.Content = '_Sluiten'
                    $window.WindowState = 'Normal'
                }
                # Nobody closes it, or the migration stopped long ago.
                if ($script:finishedAt -and ([DateTime]::UtcNow - $script:finishedAt).TotalMinutes -gt 30) { Close-Dialog 10 }
                if (([DateTime]::UtcNow - ([DateTime]$fresh.updatedUtc).ToUniversalTime()).TotalHours -gt 4) { Close-Dialog 13 }
            }
            return
        }
        if ($ends) {
            $left = $ends - [DateTime]::UtcNow
            if ($left -le [TimeSpan]::Zero) { Close-Dialog 12; return }
            $ui.Countdown.Text = '{0}:{1:00}' -f [math]::Floor($left.TotalMinutes), $left.Seconds
        }
        if ($Mode -ne 'Restart' -and ($script:closing -or $Mode -eq 'Final')) {
            if (-not $script:closing) { $ui.AppsTitle.Text = 'Nog open:' }
            $open = Show-OpenApp
            if ($script:closing -and -not $open) { Close-Dialog 10 }
        }
    })

$window.Add_ContentRendered({
        if ($script:closeWhenDrawn) { Close-Dialog 10 }
    })
$timer.Start()
$null = $window.ShowDialog()
$timer.Stop()
exit $script:answer
