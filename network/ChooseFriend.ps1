param([Parameter(Mandatory)][ValidateSet('radmin','lan')][string]$Mode)

$ErrorActionPreference = 'Stop'
$addresses = foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
    if ($nic.OperationalStatus -ne 'Up' -or $nic.NetworkInterfaceType -eq 'Loopback') { continue }
    $name = "$($nic.Name) $($nic.Description)"
    $isRadmin = $name -match 'Radmin|Famatech'
    if ($Mode -eq 'radmin' -and !$isRadmin) { continue }
    if ($Mode -eq 'lan' -and ($isRadmin -or $name -match 'VPN|Tunnel|Tailscale|ZeroTier|WireGuard|Hyper-V|VMware|VirtualBox|WSL|Virtual Ethernet')) { continue }
    $ip = $nic.GetIPProperties()
    $gateway = @($ip.GatewayAddresses | Where-Object {
        $_.Address.AddressFamily -eq 'InterNetwork' -and ![Net.IPAddress]::Any.Equals($_.Address)
    }).Count -gt 0
    foreach ($addr in $ip.UnicastAddresses) {
        if ($addr.Address.AddressFamily -ne 'InterNetwork' -or $addr.Address.ToString() -like '169.254.*') { continue }
        if ($addr.DuplicateAddressDetectionState -in 'Duplicate','Invalid','Tentative') { continue }
        [pscustomobject]@{Address=$addr.Address.ToString(); Gateway=$gateway; Index=$ip.GetIPv4Properties().Index}
    }
}
$selected = $addresses | Sort-Object @{Expression='Gateway';Descending=$true},Index,Address | Select-Object -First 1
if (!$selected) { exit 1 }
$selected.Address
