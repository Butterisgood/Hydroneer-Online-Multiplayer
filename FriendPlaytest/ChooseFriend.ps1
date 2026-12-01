param([Parameter(Mandatory)][ValidateSet('host','join','share')][string]$Role,
      [Parameter(Mandatory)][int]$GamePid,
      [Parameter(Mandatory)][string]$Mailbox)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
Add-Type @'
using System;
using System.Windows.Forms;
public class HydroOwner : IWin32Window {
    public IntPtr Handle { get; private set; }
    public HydroOwner(IntPtr handle) { Handle=handle; }
}
'@ -ReferencedAssemblies System.Windows.Forms

function New-Window([string]$Title, [int]$Height) {
    $form = New-Object Windows.Forms.Form
    $form.Text = $Title
    $form.Font = [Drawing.SystemFonts]::MessageBoxFont
    $form.AutoScaleMode = 'Dpi'
    $form.StartPosition = 'CenterScreen'
    $form.ClientSize = New-Object Drawing.Size(540, $Height)
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    return $form
}

function New-Label($Parent, [string]$Text, [int]$Y, [int]$Height) {
    $label = New-Object Windows.Forms.Label
    $label.SetBounds(18, $Y, 504, $Height)
    $label.Text = $Text
    $Parent.Controls.Add($label)
    return $label
}

function New-Button($Parent, [string]$Text, [int]$X, [int]$Y, [int]$Width) {
    $button = New-Object Windows.Forms.Button
    $button.SetBounds($X, $Y, $Width, 30)
    $button.Text = $Text
    $Parent.Controls.Add($button)
    return $button
}

function Test-Invite([string]$Value) {
    return $Value -cmatch '\AHYDRO1-[A-Za-z0-9_-]{94}\z'
}

function New-JoinWindow {
    $form = New-Window 'Join Hydroneer' 237
    $null = New-Label $form 'Paste the invite code from your host.' 16 23
    $code = New-Object Windows.Forms.TextBox
    $code.SetBounds(18, 42, 504, 24)
    $code.AccessibleName = 'Invite code'
    $form.Controls.Add($code)
    $null = New-Label $form 'Local save label (optional)' 81 21
    $name = New-Object Windows.Forms.TextBox
    $name.SetBounds(18, 106, 270, 24)
    $name.MaxLength = 36
    $name.AccessibleName = 'Local save label'
    $form.Controls.Add($name)
    $hint = New-Label $form 'Leave this blank to let Hydroneer name your copy.' 136 38
    $submit = New-Button $form 'Join game' 300 187 106
    $cancel = New-Button $form 'Cancel' 416 187 106
    $cancel.DialogResult = 'Cancel'
    $form.AcceptButton = $submit
    $form.CancelButton = $cancel
    $form.ActiveControl = $code
    $view = @{Form=$form; Code=$code; Name=$name; Hint=$hint; Submit=$submit; Choice=$null}
    $submit.Tag = $view
    $submit.Add_Click({
        param($button,$eventArgs)
        $fields = $button.Tag
        $invite = $fields.Code.Text.Trim()
        $label = $fields.Name.Text.Trim()
        if (!(Test-Invite $invite)) {
            $fields.Hint.Text = 'Paste the complete invite, including HYDRO1-. Ask your host to click Copy invite.'
            $fields.Code.SelectAll()
            [void]$fields.Code.Focus()
            return
        }
        if ($label -cnotmatch '\A[A-Za-z0-9 _-]{0,36}\z') {
            $fields.Hint.Text = 'Use up to 36 letters, numbers, spaces, hyphens or underscores for the local save label.'
            [void]$fields.Name.Focus()
            return
        }
        $fields.Choice = @{invite=$invite; name=$label}
        $fields.Form.DialogResult = 'OK'
    })
    return $view
}

function Get-HostInterfaces {
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -eq 'Loopback') { continue }
        foreach ($addr in $nic.GetIPProperties().UnicastAddresses) {
            if ($addr.Address.AddressFamily -ne 'InterNetwork') { continue }
            $address = $addr.Address.ToString()
            if ($address -like '169.254.*') { continue }
            $vpn = "$($nic.Name) $($nic.Description)" -match 'Tailscale|Radmin|ZeroTier|WireGuard'
            [pscustomobject]@{Title="$($nic.Name)  -  $address"; Address=$address; Vpn=$vpn}
        }
    }
}

function Get-HostChoice($Owner) {
    $interfaces = @(Get-HostInterfaces | Sort-Object @{Expression={$_.Vpn};Descending=$true},Title)
    if (!$interfaces.Count) { throw 'No active LAN or VPN IPv4 address was found.' }
    if ($interfaces.Count -eq 1 -or @($interfaces | Where-Object Vpn).Count -eq 1) {
        return @{bind=$interfaces[0].Address}
    }
    $form = New-Window 'Host Hydroneer' 156
    try {
        $null = New-Label $form 'Choose the network you share with your friend. For a private VPN, select its adapter.' 16 35
        $box = New-Object Windows.Forms.ComboBox
        $box.SetBounds(18, 55, 504, 28)
        $box.DropDownStyle = 'DropDownList'
        $box.AccessibleName = 'Host network'
        foreach ($nic in $interfaces) { [void]$box.Items.Add($nic.Title) }
        $box.SelectedIndex = 0
        $form.Controls.Add($box)
        $ok = New-Button $form 'Host game' 300 108 106
        $ok.DialogResult = 'OK'
        $cancel = New-Button $form 'Cancel' 416 108 106
        $cancel.DialogResult = 'Cancel'
        $form.AcceptButton = $ok
        $form.CancelButton = $cancel
        if ($form.ShowDialog($Owner) -eq 'OK') { return @{bind=$interfaces[$box.SelectedIndex].Address} }
    } finally { $form.Dispose() }
}

function New-ShareWindow([string]$Invite, [scriptblock]$CopyText) {
    if (!(Test-Invite $Invite)) { throw 'The host has not produced a complete invite.' }
    $form = New-Window 'Hydroneer invite' 173
    $null = New-Label $form 'Send this code privately to your friend. They can paste it into Multiplayer > Join Game.' 16 35
    $code = New-Object Windows.Forms.TextBox
    $code.SetBounds(18, 54, 504, 24)
    $code.Text = $Invite
    $code.ReadOnly = $true
    $code.AccessibleName = 'Invite code'
    $form.Controls.Add($code)
    $notice = New-Label $form 'You can reopen this invite from the Windows notification area while hosting.' 88 28
    $copy = New-Button $form 'Copy invite' 284 125 110
    $done = New-Button $form 'Back to game' 404 125 118
    $form.AcceptButton = $copy
    $form.ActiveControl = $copy
    $view = @{Form=$form; Code=$code; Notice=$notice; Copy=$copy; Done=$done; CopyText=$CopyText; Ending=$false}
    $form.Tag = $view
    $copy.Tag = $view
    $copy.Add_Click({
        param($button,$eventArgs)
        $view = $button.Tag
        try {
            & $view.CopyText $view.Code.Text
            $view.Notice.Text = 'Copied. Paste the invite into a private message to your friend.'
        } catch {
            $view.Code.SelectAll()
            [void]$view.Code.Focus()
            $view.Notice.Text = 'Clipboard is busy. The code is selected. Press Ctrl+C to copy it.'
        }
    })
    $done.Add_Click({param($button,$eventArgs) $button.FindForm().Hide()})
    $form.Add_FormClosing({
        param($sender,$eventArgs)
        if (!$sender.Tag.Ending -and $eventArgs.CloseReason -eq 'UserClosing') {
            $eventArgs.Cancel = $true
            $sender.Hide()
        }
    })
    return $view
}

function Show-ShareWindow($Game, [string]$Folder) {
    $invite = [IO.File]::ReadAllText((Join-Path $Folder 'friend-share.txt')).Trim()
    $view = New-ShareWindow $invite {param($text) [Windows.Forms.Clipboard]::SetText($text)}
    $tray = New-Object Windows.Forms.NotifyIcon
    $tray.Text = 'Hydroneer multiplayer invite'
    $tray.Icon = [Drawing.SystemIcons]::Information
    $menu = New-Object Windows.Forms.ContextMenuStrip
    $show = $menu.Items.Add('Show Hydroneer invite')
    $show.Tag = $view
    $show.Add_Click({param($item,$eventArgs) $item.Tag.Form.Show(); [void]$item.Tag.Form.Activate()})
    $tray.ContextMenuStrip = $menu
    $tray.Tag = $view
    $tray.Add_MouseClick({
        param($icon,$eventArgs)
        if ($eventArgs.Button -eq 'Left') { $icon.Tag.Form.Show(); [void]$icon.Tag.Form.Activate() }
    })
    $tray.Visible = $true
    $timer = New-Object Windows.Forms.Timer
    $timer.Interval = 1200
    $timer.Tag = @{Game=$Game; View=$view; Status=(Join-Path $Folder 'friend-status.txt')}
    $timer.Add_Tick({
        param($sender,$eventArgs)
        $state = $sender.Tag
        $ended = $state.Game.HasExited
        if (!$ended -and [IO.File]::Exists($state.Status)) {
            try { $ended = [IO.File]::ReadAllText($state.Status) -match '^(ENDED|CANCELLED|ERROR) ' }
            catch [IO.IOException] { return }
        }
        if ($ended) {
            $sender.Stop()
            $state.View.Ending = $true
            $state.View.Form.Close()
        }
    })
    try {
        $timer.Start()
        # This window has no game-window owner, so the host can keep playing.
        [Windows.Forms.Application]::Run($view.Form)
    } finally {
        $tray.Visible = $false
        $tray.Dispose()
        $timer.Dispose()
        $menu.Dispose()
        $view.Form.Dispose()
    }
}

$game = Get-Process -Id $GamePid
if ($Role -eq 'share') {
    Show-ShareWindow $game $Mailbox
    exit 0
}
$owner = [HydroOwner]::new($game.MainWindowHandle)
if ($Role -eq 'host') {
    $choice = Get-HostChoice $owner
} else {
    $view = New-JoinWindow
    try {
        $choice = if ($view.Form.ShowDialog($owner) -eq 'OK') { $view.Choice }
    } finally { $view.Form.Dispose() }
}
if (!$choice) { exit 2 }
$file = Join-Path $Mailbox 'friend-choice.json'
[IO.File]::WriteAllText($file, ($choice | ConvertTo-Json -Compress))
