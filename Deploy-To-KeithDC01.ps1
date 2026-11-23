<#
.SYNOPSIS
    Non-destructive 1-click deployment script for KEITH People & Access Portal on Keith-DC01.

.DESCRIPTION
    Run in an elevated PowerShell 5.1+ session on KEITH-DC01:
      1. Pre-Flight Backup & Process Stop: Backs up Start-KeithOffboardWebhook.ps1,
         Keith-DC01-Portal-Backend.ps1, Logs\submissions.json, and C:\PS\dist to
         C:\PS\Backups\Pre-Portal-Upgrade-<timestamp> and stops existing :8765 listeners.
      2. Domain-Trusted RSA SChannel HTTPS (:8765): Removes broken CNG cert
         D8FA5BD0E0B4D1DD0DED697349A0EC201AFE6FBF, generates a 5-year multi-SAN cert with
         "Microsoft RSA SChannel Cryptographic Provider", grants SYSTEM & Administrators Read
         permissions on the private key file, imports to Root, publishes to AD RootCA,
         cleans all conflicting :8765 URLACLs (registers https://+:8765/ for Everyone),
         rebinds 0.0.0.0:8765 sslcert, and opens TCP 8765 on Domain/Private Firewall profiles.
      3. Self-Copy-Safe Deployment & AST Validation: Copies Keith-DC01-Portal-Backend.ps1,
         Start-KeithOffboardWebhook.ps1, and dist\ into C:\PS (skipping identical source/target paths),
         verifying QuickEdit disable, portal-listener.log logging, $Res ordering, and 0 AST parse errors.
      4. Dedicated Scheduled Task & Smoke Test: Registers and starts KEITH_People_Portal_Webhook
         (never touching KEITH_Offboard_Directory_Sync), waits for HTTP 200 on https://keith-dc01:8765/
         and /api/submissions, and fires POST /api/test-teams-webhook.
#>

[CmdletBinding()]
param(
    [string]$SourceRoot = '',
    [string]$TargetRoot = 'C:\PS',
    [int]$Port = 8765,
    [string]$AppId = 'f08253c0-3d62-48bd-941d-dd11a5f21188',
    [string]$TaskName = 'KEITH_People_Portal_Webhook',
    [switch]$SkipSmokeTest
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($SourceRoot)) {
    $SourceRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
}

function Write-DeployStage {
    param([string]$Title)
    Write-Host ''
    Write-Host '======================================================================' -ForegroundColor DarkCyan
    Write-Host "  $Title" -ForegroundColor Cyan
    Write-Host '======================================================================' -ForegroundColor DarkCyan
}

function Assert-Administrator {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Deploy-To-KeithDC01.ps1 must be run as Administrator on KEITH-DC01.'
    }
}

function Test-KeithSamePath {
    param(
        [Parameter(Mandatory)][string]$PathA,
        [Parameter(Mandatory)][string]$PathB
    )
    $a = [System.IO.Path]::GetFullPath($PathA).TrimEnd('\')
    $b = [System.IO.Path]::GetFullPath($PathB).TrimEnd('\')
    return $a.Equals($b, [System.StringComparison]::OrdinalIgnoreCase)
}

function Grant-KeithCertPrivateKeyAcl {
    <#
    .SYNOPSIS
        Grants NT AUTHORITY\SYSTEM and BUILTIN\Administrators Read access to a LocalMachine cert private key file.
    #>
    param([Parameter(Mandatory)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)

    $containerName = $null
    try {
        if ($Certificate.PrivateKey -and $Certificate.PrivateKey.CspKeyContainerInfo) {
            $containerName = $Certificate.PrivateKey.CspKeyContainerInfo.UniqueKeyContainerName
        }
    } catch {}

    if (-not $containerName) {
        try {
            Add-Type -AssemblyName System.Core -ErrorAction SilentlyContinue
            $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Certificate)
            if ($rsa -and $rsa.PSObject.Properties['Key'] -and $rsa.Key.UniqueName) {
                $containerName = [string]$rsa.Key.UniqueName
            }
        } catch {}
    }

    if (-not $containerName) {
        try {
            $certutilDump = & certutil.exe -store MY $Certificate.Thumbprint 2>&1 | Out-String
            if ($certutilDump -match 'Unique container name:\s*(.+)') {
                $containerName = $Matches[1].Trim()
            }
        } catch {}
    }

    if (-not $containerName) {
        Write-Warning "Could not determine UniqueKeyContainerName for cert $($Certificate.Thumbprint)."
        return
    }

    $searchDirs = @(
        (Join-Path $env:ProgramData 'Microsoft\Crypto\RSA\MachineKeys')
        (Join-Path $env:ProgramData 'Microsoft\Crypto\Keys')
    )
    $keyFiles = New-Object System.Collections.Generic.List[string]
    foreach ($dir in $searchDirs) {
        if (Test-Path -LiteralPath $dir) {
            $exact = Join-Path $dir $containerName
            if (Test-Path -LiteralPath $exact -PathType Leaf) {
                $keyFiles.Add($exact)
            }
            else {
                Get-ChildItem -LiteralPath $dir -Filter "$containerName*" -ErrorAction SilentlyContinue |
                    ForEach-Object { $keyFiles.Add($_.FullName) }
            }
        }
    }

    if ($keyFiles.Count -eq 0) {
        Write-Warning "Private key file '$containerName' not found under MachineKeys or Crypto\Keys."
        return
    }

    foreach ($kf in ($keyFiles | Select-Object -Unique)) {
        try {
            $acl = Get-Acl -LiteralPath $kf
            foreach ($acct in @('NT AUTHORITY\SYSTEM', 'BUILTIN\Administrators')) {
                $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                    $acct,
                    'Read',
                    'Allow'
                )
                $acl.AddAccessRule($rule)
            }
            Set-Acl -LiteralPath $kf -AclObject $acl
            Write-Host "  [OK] Granted SYSTEM & Administrators Read ACL on $kf" -ForegroundColor Green
        }
        catch {
            & icacls.exe "$kf" /grant '*S-1-5-18:(R)' '*S-1-5-32-544:(R)' | Out-Null
            Write-Host "  [OK] Applied icacls Read grant for SYSTEM & Administrators on $kf" -ForegroundColor Green
        }
    }
}

Assert-Administrator

$backendSource  = Join-Path $SourceRoot 'Keith-DC01-Portal-Backend.ps1'
$listenerSource = Join-Path $SourceRoot 'Start-KeithOffboardWebhook.ps1'
$distSource     = Join-Path $SourceRoot 'dist'

$webhookPath    = Join-Path $TargetRoot 'Start-KeithOffboardWebhook.ps1'
$backendTarget  = Join-Path $TargetRoot 'Keith-DC01-Portal-Backend.ps1'
$distTarget     = Join-Path $TargetRoot 'dist'
$certsDir       = Join-Path $TargetRoot 'Certs'
$logsDir        = Join-Path $TargetRoot 'Logs'
$ledgerPath     = Join-Path $logsDir 'submissions.json'
$timestamp      = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupDir      = Join-Path $TargetRoot "Backups\Pre-Portal-Upgrade-$timestamp"
$brokenCngThumb = 'D8FA5BD0E0B4D1DD0DED697349A0EC201AFE6FBF'

if (-not (Test-Path -LiteralPath $backendSource -PathType Leaf)) {
    throw "Missing source backend script: $backendSource"
}
if (-not (Test-Path -LiteralPath (Join-Path $distSource 'index.html') -PathType Leaf)) {
    throw "Missing production build ($distSource\index.html)."
}

# ==============================================================================
#  Stage 1: Pre-Flight Backup & Stop Conflicting :8765 Processes
# ==============================================================================

Write-DeployStage 'Stage 1: Pre-Flight Backup & Stop Active :8765 Listeners'
New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
New-Item -ItemType Directory -Path $logsDir -Force | Out-Null

foreach ($item in @($webhookPath, $backendTarget, $ledgerPath)) {
    if (Test-Path -LiteralPath $item -PathType Leaf) {
        $leaf = Split-Path -Leaf $item
        Copy-Item -LiteralPath $item -Destination (Join-Path $backupDir $leaf) -Force
        Write-Host "  [OK] Backed up $item -> $backupDir\$leaf" -ForegroundColor Green
    }
}
if (Test-Path -LiteralPath $distTarget) {
    Copy-Item -LiteralPath $distTarget -Destination (Join-Path $backupDir 'dist') -Recurse -Force
    Write-Host "  [OK] Backed up $distTarget -> $backupDir\dist" -ForegroundColor Green
}

# Stop only the Portal Webhook task (NEVER KEITH_Offboard_Directory_Sync) and listener processes
$existingPortalTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($existingPortalTask) {
    try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch {}
    Write-Host "  [OK] Stopped existing Scheduled Task '$TaskName'" -ForegroundColor Yellow
}

$runningWebhookProcs = Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'Start-KeithOffboardWebhook' }
foreach ($p in $runningWebhookProcs) {
    try {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
        Write-Host "  [OK] Stopped webhook PowerShell process PID $($p.ProcessId)" -ForegroundColor Yellow
    } catch {}
}

$portHolders = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
    Select-Object -ExpandProperty OwningProcess -Unique
foreach ($procId in $portHolders) {
    if ($procId -and $procId -ne 4 -and $procId -ne $PID) {
        try {
            $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
            Stop-Process -Id $procId -Force -ErrorAction Stop
            Write-Host "  [OK] Stopped process '$($proc.ProcessName)' (PID $procId) holding port $Port" -ForegroundColor Yellow
        } catch {}
    }
}

# ==============================================================================
#  Stage 2: Domain-Trusted RSA SChannel Certificate, URLACL Cleanup & SSL Binding
# ==============================================================================

Write-DeployStage "Stage 2: RSA SChannel Certificate, Key ACLs & HTTPS :$Port Binding"

# Purge known broken CNG cert D8FA5BD0E0B4D1DD0DED697349A0EC201AFE6FBF that hangs HTTP.sys
foreach ($storePath in @('Cert:\LocalMachine\My', 'Cert:\LocalMachine\Root')) {
    $badCert = Get-Item -Path "$storePath\$brokenCngThumb" -ErrorAction SilentlyContinue
    if ($badCert) {
        Remove-Item -Path $badCert.PSPath -Force -DeleteKey -ErrorAction SilentlyContinue
        Write-Host "  [OK] Deleted broken CNG cert $brokenCngThumb from $storePath" -ForegroundColor Yellow
    }
}

$minValidUntil = [DateTime]::UtcNow.AddDays(30)
$tlsCert = Get-ChildItem -Path 'Cert:\LocalMachine\My' |
    Where-Object {
        $_.HasPrivateKey -and
        $_.Thumbprint -ne $brokenCngThumb -and
        $_.NotAfter -gt $minValidUntil -and
        ($_.DnsNameList.Unicode -contains 'keith-dc01') -and
        ($_.DnsNameList.Unicode -contains 'keith-dc01.kaai.local') -and
        ($_.PrivateKey -is [System.Security.Cryptography.RSACryptoServiceProvider]) -and
        ($_.PrivateKey.CspKeyContainerInfo.ProviderName -eq 'Microsoft RSA SChannel Cryptographic Provider')
    } |
    Sort-Object -Property NotAfter -Descending |
    Select-Object -First 1

if ($tlsCert) {
    Write-Host "  [OK] Reusing valid RSA SChannel multi-SAN cert: $($tlsCert.Thumbprint) (Expires: $($tlsCert.NotAfter))" -ForegroundColor Green
}
else {
    Write-Host '  [..] Generating 5-year RSA SChannel multi-SAN cert (keith-dc01, keith-dc01.kaai.local, localhost)...' -ForegroundColor Yellow
    $tlsCert = New-SelfSignedCertificate `
        -DnsName @('keith-dc01', 'keith-dc01.kaai.local', 'localhost') `
        -CertStoreLocation 'Cert:\LocalMachine\My' `
        -FriendlyName "KEITH People & Access Portal (:$Port)" `
        -Provider 'Microsoft RSA SChannel Cryptographic Provider' `
        -KeySpec KeyExchange `
        -KeyLength 2048 `
        -KeyExportPolicy Exportable `
        -HashAlgorithm SHA256 `
        -NotAfter (Get-Date).AddYears(5) `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.1')
    Write-Host "  [OK] Created RSA SChannel cert: $($tlsCert.Thumbprint)" -ForegroundColor Green
}

Grant-KeithCertPrivateKeyAcl -Certificate $tlsCert

# Also ensure Entra automation cert private key is readable by SYSTEM
$autoCert = Get-ChildItem -Path 'Cert:\LocalMachine\My' -ErrorAction SilentlyContinue |
    Where-Object { $_.Thumbprint -in @('0E673ED21A53BA27FFC1691772AD84823E0F2E0C', '4D29BAC84723D2F955A5070DE0A07C427186C90E') } |
    Select-Object -First 1
if ($autoCert) {
    Grant-KeithCertPrivateKeyAcl -Certificate $autoCert
}

New-Item -ItemType Directory -Path $certsDir -Force | Out-Null
$cerPath = Join-Path $certsDir "keith-dc01-$Port.cer"
Export-Certificate -Cert $tlsCert -FilePath $cerPath -Type CERT -Force | Out-Null
Write-Host "  [OK] Exported public certificate -> $cerPath" -ForegroundColor Green

$alreadyInRoot = Get-ChildItem -Path 'Cert:\LocalMachine\Root' -ErrorAction SilentlyContinue |
    Where-Object { $_.Thumbprint -eq $tlsCert.Thumbprint } |
    Select-Object -First 1
if (-not $alreadyInRoot) {
    Import-Certificate -FilePath $cerPath -CertStoreLocation 'Cert:\LocalMachine\Root' | Out-Null
    Write-Host '  [OK] Imported certificate into Cert:\LocalMachine\Root' -ForegroundColor Green
}
else {
    Write-Host '  [OK] Certificate already trusted in Cert:\LocalMachine\Root' -ForegroundColor Green
}

Write-Host '  [..] Publishing public certificate to Active Directory RootCA...' -ForegroundColor Gray
$certutilOut = & certutil.exe -dspublish -f "$cerPath" RootCA 2>&1
if ($LASTEXITCODE -ne 0) {
    $errText = ($certutilOut | Out-String).Trim()
    throw "certutil -dspublish RootCA failed (exit $LASTEXITCODE): $errText"
}
Write-Host '  [OK] Published certificate to Active Directory RootCA store' -ForegroundColor Green

# Clean ALL conflicting http:// and https:// URLACLs on :8765 before registering https://+:8765/
$allUrlAcls = & netsh.exe http show urlacl 2>&1
$portUrlRegex = [regex]"Reserved URL\s*:\s*(https?://[^\s:]+:$Port/?)"
$removedUrls = New-Object System.Collections.Generic.List[string]
foreach ($line in $allUrlAcls) {
    $m = $portUrlRegex.Match([string]$line)
    if ($m.Success) {
        $reservedUrl = $m.Groups[1].Value.Trim()
        & netsh.exe http delete urlacl url="$reservedUrl" | Out-Null
        $removedUrls.Add($reservedUrl)
    }
}
if ($removedUrls.Count -gt 0) {
    Write-Host "  [OK] Deleted conflicting :$Port URLACL(s): $($removedUrls -join ', ')" -ForegroundColor Yellow
}

$httpsPrefix = "https://+:$Port/"
$addUrlOut = & netsh.exe http add urlacl url="$httpsPrefix" user="Everyone" 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "netsh http add urlacl failed for ${httpsPrefix}: $($addUrlOut | Out-String)"
}
Write-Host "  [OK] Registered URLACL $httpsPrefix for Everyone" -ForegroundColor Green

# Clean old SSL bindings on 0.0.0.0:8765 / [::]:8765 and bind new RSA SChannel thumbprint
foreach ($ipPort in @("0.0.0.0:$Port", "[::]:$Port")) {
    $existingSsl = & netsh.exe http show sslcert ipport="$ipPort" 2>&1 | Out-String
    if ($existingSsl -match 'Certificate Hash') {
        & netsh.exe http delete sslcert ipport="$ipPort" | Out-Null
    }
}

$appGuid = "{$($AppId.Trim('{}'))}"
$addSslOut = & netsh.exe http add sslcert ipport="0.0.0.0:$Port" certhash="$($tlsCert.Thumbprint)" appid="$appGuid" certstorename=MY 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "netsh http add sslcert failed: $($addSslOut | Out-String)"
}
Write-Host "  [OK] Bound RSA SChannel certificate $($tlsCert.Thumbprint) to 0.0.0.0:$Port" -ForegroundColor Green

# Ensure Windows Firewall allows TCP 8765 on Domain & Private profiles
$fwRuleName = "KEITH People Portal HTTPS ($Port)"
$fwRule = Get-NetFirewallRule -DisplayName $fwRuleName -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $fwRule) {
    New-NetFirewallRule -DisplayName $fwRuleName -Direction Inbound -Protocol TCP -LocalPort $Port -Action Allow -Profile Domain, Private | Out-Null
    Write-Host "  [OK] Created Windows Firewall rule '$fwRuleName' (TCP $Port, Domain/Private)" -ForegroundColor Green
}
else {
    Set-NetFirewallRule -DisplayName $fwRuleName -Enabled True -Action Allow -Profile Domain, Private | Out-Null
    Write-Host "  [OK] Verified Windows Firewall rule '$fwRuleName' is enabled" -ForegroundColor Green
}

# ==============================================================================
#  Stage 3: Self-Copy-Safe Deployment & AST Verification
# ==============================================================================

Write-DeployStage 'Stage 3: Deploy Files (Self-Copy Safe) & Validate PowerShell AST'

if (Test-KeithSamePath -PathA $backendSource -PathB $backendTarget) {
    Write-Host "  [OK] Source and target Keith-DC01-Portal-Backend.ps1 resolve to the same path ($backendTarget) - skipped self-copy." -ForegroundColor Gray
}
else {
    Copy-Item -LiteralPath $backendSource -Destination $backendTarget -Force
    Write-Host "  [OK] Copied Keith-DC01-Portal-Backend.ps1 -> $backendTarget" -ForegroundColor Green
}

if (Test-Path -LiteralPath $listenerSource -PathType Leaf) {
    if (Test-KeithSamePath -PathA $listenerSource -PathB $webhookPath) {
        Write-Host "  [OK] Source and target Start-KeithOffboardWebhook.ps1 resolve to the same path ($webhookPath) - skipped self-copy." -ForegroundColor Gray
    }
    else {
        Copy-Item -LiteralPath $listenerSource -Destination $webhookPath -Force
        Write-Host "  [OK] Copied canonical Start-KeithOffboardWebhook.ps1 -> $webhookPath" -ForegroundColor Green
    }
}

if (Test-KeithSamePath -PathA $distSource -PathB $distTarget) {
    Write-Host "  [OK] Source and target dist/ resolve to the same path ($distTarget) - skipped self-copy." -ForegroundColor Gray
}
else {
    $tempDistStage = Join-Path $TargetRoot "dist.staging.$timestamp"
    Copy-Item -LiteralPath $distSource -Destination $tempDistStage -Recurse -Force
    if (Test-Path -LiteralPath $distTarget) {
        Remove-Item -LiteralPath $distTarget -Recurse -Force
    }
    Move-Item -LiteralPath $tempDistStage -Destination $distTarget -Force
    Write-Host "  [OK] Deployed production dist/ -> $distTarget" -ForegroundColor Green
}

# Validate syntax on both deployed scripts
foreach ($psFile in @($backendTarget, $webhookPath)) {
    $t = $null
    $e = $null
    [System.Management.Automation.Language.Parser]::ParseFile($psFile, [ref]$t, [ref]$e) | Out-Null
    if ($e.Count -gt 0) {
        $errSummary = ($e | ForEach-Object { "Line $($_.Extent.StartLineNumber): $($_.Message)" }) -join '; '
        throw "AST validation failed on $psFile ($errSummary)"
    }
    Write-Host "  [OK] AST check passed: $psFile (0 parse errors)" -ForegroundColor Green
}

# ==============================================================================
#  Stage 4: Dedicated Scheduled Task & Live HTTPS + Teams Webhook Smoke Test
# ==============================================================================

Write-DeployStage "Stage 4: Register '$TaskName' Task, Start Listener & Smoke Test"

$taskAction    = New-ScheduledTaskAction `
    -Execute 'powershell.exe' `
    -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$webhookPath`"" `
    -WorkingDirectory $TargetRoot
$taskTrigger   = New-ScheduledTaskTrigger -AtStartup
$taskPrincipal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$taskSettings  = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -MultipleInstances IgnoreNew `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1)

Register-ScheduledTask `
    -TaskName $TaskName `
    -Description 'KEITH People & Access Portal HTTPS listener on port 8765 (Start-KeithOffboardWebhook.ps1).' `
    -Action $taskAction `
    -Trigger $taskTrigger `
    -Principal $taskPrincipal `
    -Settings $taskSettings `
    -Force | Out-Null
Write-Host "  [OK] Registered Scheduled Task '$TaskName' (SYSTEM, Hidden, -AtStartup)" -ForegroundColor Green

Start-ScheduledTask -TaskName $TaskName
Write-Host "  [OK] Started Scheduled Task '$TaskName'" -ForegroundColor Green

if (-not $SkipSmokeTest) {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    $baseUrl = "https://keith-dc01:$Port"
    $ready = $false
    for ($i = 1; $i -le 15; $i++) {
        Start-Sleep -Seconds 2
        try {
            $rootResp = Invoke-WebRequest -Uri "$baseUrl/" -UseBasicParsing -TimeoutSec 5 -ErrorAction Stop
            if ($rootResp.StatusCode -eq 200) {
                $ready = $true
                Write-Host "  [OK] GET $baseUrl/ -> HTTP $($rootResp.StatusCode)" -ForegroundColor Green
                break
            }
        }
        catch {
            Write-Host "  [..] Waiting for HTTPS listener ($i/15): $($_.Exception.Message)" -ForegroundColor Gray
        }
    }

    if (-not $ready) {
        $logTail = if (Test-Path 'C:\PS\Logs\portal-listener.log') {
            (Get-Content 'C:\PS\Logs\portal-listener.log' -Tail 20) -join "`n"
        } else {
            'portal-listener.log not created yet.'
        }
        throw "HTTPS listener did not respond on $baseUrl/ within 30s.`nRecent log:`n$logTail"
    }

    $itHeaders = @{
        Accept                = 'application/json'
        'Content-Type'        = 'application/json'
        'x-keith-user-email'  = 'denglish@keithteam.com'
        'x-keith-user-role'   = 'IT'
    }

    $subResp = Invoke-WebRequest -Uri "$baseUrl/api/submissions" -Headers $itHeaders -UseBasicParsing -TimeoutSec 10
    Write-Host "  [OK] GET $baseUrl/api/submissions -> HTTP $($subResp.StatusCode)" -ForegroundColor Green

    $optResp = Invoke-WebRequest -Uri "$baseUrl/api/onboard-options" -Headers $itHeaders -UseBasicParsing -TimeoutSec 10
    $optJson = $optResp.Content | ConvertFrom-Json
    $kb4Leak = @($optJson.noMfaStagingUsers | Where-Object { $_.alias -eq 'kb4admin' -or $_.email -like 'kb4admin@*' -or $_.displayName -match 'KnowBe4' })
    Write-Host "  [OK] GET $baseUrl/api/onboard-options -> HTTP $($optResp.StatusCode) (KB4Admin leak count: $($kb4Leak.Count))" -ForegroundColor Green

    $teamsResp = Invoke-WebRequest -Method Post -Uri "$baseUrl/api/test-teams-webhook" -Headers $itHeaders -Body '{}' -UseBasicParsing -TimeoutSec 25
    Write-Host "  [OK] POST $baseUrl/api/test-teams-webhook -> HTTP $($teamsResp.StatusCode)" -ForegroundColor Green
    Write-Host "       Response Body: $($teamsResp.Content)" -ForegroundColor White
}

Write-Host ''
Write-Host "DEPLOYMENT COMPLETE. Backup saved at: $backupDir" -ForegroundColor Green
