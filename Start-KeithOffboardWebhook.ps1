<#
.SYNOPSIS
    KEITH People & Access Portal - HTTPS Listener on KEITH-DC01 (:8765)

.DESCRIPTION
    Serves the KEITH People & Access Portal SPA (C:\PS\dist) and dispatches all portal
    + legacy Offboarding/Onboarding API routes over domain-trusted HTTPS (https://+:8765/).
#>

$ErrorActionPreference = 'Continue'
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch {}
$LogDir     = 'C:\PS\Logs'
$LogFile    = Join-Path $LogDir 'portal-listener.log'
$StatusFile = 'C:\PS\WebhookStatus.txt'
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }

if (-not (Test-Path -LiteralPath $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir -Force -ErrorAction SilentlyContinue | Out-Null
}

function Write-KeithListenerLog {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
    $line = "[$ts] [PID $PID] [$Level] $Message"
    try {
        [System.IO.File]::AppendAllText($LogFile, "$line`r`n", [System.Text.UTF8Encoding]::new($false))
    } catch {}
    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        default { Write-Host $line -ForegroundColor Gray }
    }
}

function Disable-KeithConsoleQuickEdit {
    <#
    .SYNOPSIS
        Clears ENABLE_QUICK_EDIT_MODE (0x0040) on stdin so clicking a console window never freezes the listener.
    #>
    try {
        if (-not ([System.Management.Automation.PSTypeName]'KeithNative.ConsoleHelper').Type) {
            Add-Type -Namespace 'KeithNative' -Name 'ConsoleHelper' -MemberDefinition @'
                [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
                public static extern System.IntPtr GetStdHandle(int nStdHandle);

                [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
                public static extern bool GetConsoleMode(System.IntPtr hConsoleHandle, out uint lpMode);

                [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
                public static extern bool SetConsoleMode(System.IntPtr hConsoleHandle, uint dwMode);
'@ -ErrorAction Stop
        }
        $stdinHandle = [KeithNative.ConsoleHelper]::GetStdHandle(-10)
        if ($stdinHandle -eq [IntPtr]::Zero -or $stdinHandle -eq [IntPtr](-1)) {
            return 'NoConsoleAttached'
        }
        [uint32]$mode = 0
        if (-not [KeithNative.ConsoleHelper]::GetConsoleMode($stdinHandle, [ref]$mode)) {
            return 'GetConsoleModeSkipped'
        }
        # Clear ENABLE_QUICK_EDIT_MODE (0x0040) and set ENABLE_EXTENDED_FLAGS (0x0080)
        [uint32]$newMode = ($mode -band (-bnot [uint32]0x0040)) -bor [uint32]0x0080
        if ([KeithNative.ConsoleHelper]::SetConsoleMode($stdinHandle, $newMode)) {
            return "Disabled (0x$($mode.ToString('X')) -> 0x$($newMode.ToString('X')))"
        }
        return 'SetConsoleModeFailed'
    }
    catch {
        return "Skipped ($($_.Exception.Message))"
    }
}

$quickEditState = Disable-KeithConsoleQuickEdit
Write-KeithListenerLog "Starting KEITH People & Access Portal HTTPS Listener (QuickEdit=$quickEditState)..."

# Dot-source backend module BEFORE opening HttpListener so startup stays deterministic
$BackendScript = Join-Path $ScriptRoot 'Keith-DC01-Portal-Backend.ps1'
if (-not (Test-Path -LiteralPath $BackendScript -PathType Leaf)) {
    Write-KeithListenerLog "Missing required backend script: $BackendScript" -Level 'ERROR'
    throw "Missing required backend script: $BackendScript"
}
. $BackendScript
$BackendLastWriteUtc = (Get-Item -LiteralPath $BackendScript).LastWriteTimeUtc
Write-KeithListenerLog "Loaded backend module: $BackendScript"

$Listener = New-Object System.Net.HttpListener
$Listener.Prefixes.Add('https://+:8765/')
$Listener.Start()

'Listening on port 8765 (HTTPS)' | Set-Content -LiteralPath $StatusFile -Encoding UTF8
Write-KeithListenerLog 'HttpListener started on https://+:8765/ - entering GetContext() accept loop immediately.'

try {
    while ($Listener.IsListening) {
        $Ctx = $null
        $Req = $null
        $Res = $null
        try {
            $Ctx = $Listener.GetContext()
            $Req = $Ctx.Request
            $Res = $Ctx.Response
            $Pth = $Req.Url.AbsolutePath

            try {
                $currentBackendWrite = (Get-Item -LiteralPath $BackendScript -ErrorAction Stop).LastWriteTimeUtc
                if ($currentBackendWrite -ne $BackendLastWriteUtc) {
                    . $BackendScript
                    $BackendLastWriteUtc = $currentBackendWrite
                    Write-KeithListenerLog "Reloaded updated Keith-DC01-Portal-Backend.ps1 ($($BackendLastWriteUtc.ToString('o')))"
                }
            }
            catch {
                Write-KeithListenerLog "Backend hot-reload check failed: $($_.Exception.Message)" -Level 'WARN'
            }

            Write-KeithListenerLog "$($Req.HttpMethod) $($Req.Url.PathAndQuery) [From $($Req.RemoteEndPoint)]"

            # 1. Dispatch new Portal & OAuth2 Teams Webhook routes (with $Res initialized)
            if (Invoke-KeithPortalApiRoute -Request $Req -Response $Res) {
                continue
            }

            # Standard CORS headers for legacy endpoints
            $Res.Headers['Access-Control-Allow-Origin']  = '*'
            $Res.Headers['Access-Control-Allow-Methods'] = 'GET, POST, PATCH, DELETE, OPTIONS'
            $Res.Headers['Access-Control-Allow-Headers'] = 'Content-Type, Accept, x-keith-user-email, x-keith-user-role'

            if ($Req.HttpMethod -eq 'OPTIONS') {
                $Res.StatusCode = 204
                $Res.Close()
                continue
            }

            # 2. Legacy Directory Users Route
            if ($Req.HttpMethod -eq 'GET' -and $Pth -match '^/(api/)?users/?$') {
                if ($Req.QueryString['refresh'] -eq '1' -or -not (Test-Path 'C:\PS\users.json')) {
                    Write-KeithListenerLog 'Refreshing C:\PS\users.json via Export-KeithUsers.ps1...'
                    & 'C:\PS\Export-KeithUsers.ps1' | Out-Null
                }
                $B = [System.IO.File]::ReadAllBytes('C:\PS\users.json')
                $Res.ContentType     = 'application/json; charset=utf-8'
                $Res.StatusCode      = 200
                $Res.Headers['Cache-Control'] = 'no-store'
                $Res.ContentLength64 = $B.Length
                $Res.OutputStream.Write($B, 0, $B.Length)
                $Res.Close()
                continue
            }

            # 3. Live Onboard Options Route (with permanent KB4Admin + non-human No-MFA filter)
            if ($Req.HttpMethod -eq 'GET' -and $Pth -match '^/(api/)?onboard-options/?$') {
                if ($Req.QueryString['refresh'] -eq '1' -or -not (Test-Path 'C:\PS\onboard-options.json')) {
                    Write-KeithListenerLog 'Refreshing C:\PS\onboard-options.json via Export-KeithOnboardOptions.ps1...'
                    & 'C:\PS\Export-KeithOnboardOptions.ps1' | Out-Null
                }
                $rawOptions = [System.IO.File]::ReadAllText('C:\PS\onboard-options.json', [System.Text.Encoding]::UTF8)
                try {
                    $parsedOptions = $rawOptions | ConvertFrom-Json
                    if ($null -ne $parsedOptions.noMfaStagingUsers) {
                        $filteredStaging = Get-KeithFilteredNoMfaStagingUsers -Members @($parsedOptions.noMfaStagingUsers)
                        $parsedOptions.noMfaStagingUsers = [object[]]@($filteredStaging)
                        $rawOptions = $parsedOptions | ConvertTo-Json -Depth 10
                    }
                }
                catch {
                    Write-KeithListenerLog "onboard-options No-MFA post-filter warning: $($_.Exception.Message)" -Level 'WARN'
                }
                $B = [System.Text.Encoding]::UTF8.GetBytes($rawOptions)
                $Res.ContentType     = 'application/json; charset=utf-8'
                $Res.StatusCode      = 200
                $Res.Headers['Cache-Control'] = 'no-store'
                $Res.ContentLength64 = $B.Length
                $Res.OutputStream.Write($B, 0, $B.Length)
                $Res.Close()
                continue
            }

            # 4. Async Offboard Dispatch Route
            if ($Req.HttpMethod -eq 'POST' -and $Pth -match '^/(api/)?offboard/?$') {
                $Rdr = New-Object System.IO.StreamReader($Req.InputStream, [System.Text.Encoding]::UTF8)
                $Raw = $Rdr.ReadToEnd()
                $Rdr.Close()
                $Id  = [guid]::NewGuid().ToString()
                $Obj = $Raw | ConvertFrom-Json
                $Emp = $Obj.employeeAlias
                $Act = if ($Obj.action) { $Obj.action } else { 'ConvertToShared' }
                $Tmp = "C:\PS\OffboardQueue_$Id.json"
                [System.IO.File]::WriteAllText($Tmp, $Raw, [System.Text.UTF8Encoding]::new($false))
                $Arg = "-NoProfile -ExecutionPolicy Bypass -File C:\PS\Run-OffboardJob.ps1 -JsonFile `"$Tmp`" -JobId `"$Id`""
                Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $Arg
                Write-KeithListenerLog "Dispatched Offboard Job $Id ($Act) for $Emp"

                $Out = @{
                    status  = 'Dispatched'
                    jobId   = $Id
                    message = "Keith-DC01 accepted $Act for $Emp (Job $Id)"
                } | ConvertTo-Json -Compress
                $Buf = [System.Text.Encoding]::UTF8.GetBytes($Out)
                $Res.ContentType     = 'application/json; charset=utf-8'
                $Res.StatusCode      = 202
                $Res.ContentLength64 = $Buf.Length
                $Res.OutputStream.Write($Buf, 0, $Buf.Length)
                $Res.Close()
                continue
            }

            # 5. Async Legacy Onboard Dispatch Route
            if ($Req.HttpMethod -eq 'POST' -and $Pth -match '^/(api/)?onboard/?$') {
                $Rdr = New-Object System.IO.StreamReader($Req.InputStream, [System.Text.Encoding]::UTF8)
                $Raw = $Rdr.ReadToEnd()
                $Rdr.Close()
                $Id  = [guid]::NewGuid().ToString()
                $Obj = $Raw | ConvertFrom-Json
                $Emp = if ($Obj.emailAlias) { $Obj.emailAlias } else { $Obj.email }
                $Op  = if ($Obj.operation) { $Obj.operation } else { 'OnboardUser' }
                $Tmp = "C:\PS\OnboardQueue_$Id.json"
                [System.IO.File]::WriteAllText($Tmp, $Raw, [System.Text.UTF8Encoding]::new($false))
                $Arg = "-NoProfile -ExecutionPolicy Bypass -File C:\PS\Run-OnboardJob.ps1 -JsonFile `"$Tmp`""
                Start-Process powershell.exe -WindowStyle Hidden -ArgumentList $Arg
                Write-KeithListenerLog "Dispatched Onboard Job $Id ($Op) for $Emp"

                $Out = @{
                    status  = 'Dispatched'
                    jobId   = $Id
                    message = "Keith-DC01 accepted $Op for $Emp (Job $Id)"
                } | ConvertTo-Json -Compress
                $Buf = [System.Text.Encoding]::UTF8.GetBytes($Out)
                $Res.ContentType     = 'application/json; charset=utf-8'
                $Res.StatusCode      = 202
                $Res.ContentLength64 = $Buf.Length
                $Res.OutputStream.Write($Buf, 0, $Buf.Length)
                $Res.Close()
                continue
            }

            # 6. Job Status Polling Route
            if ($Req.HttpMethod -eq 'GET' -and $Pth -match '^/(api/)?job-status/?$') {
                $jid = ($Req.QueryString['jobId'] -replace '[^a-zA-Z0-9\-]', '')
                $sf  = "C:\PS\Logs\job-$jid.json"
                if ($jid -and (Test-Path -LiteralPath $sf)) {
                    $B = [System.IO.File]::ReadAllBytes($sf)
                }
                else {
                    $WaitObj = @{ jobId = $jid; status = 'queued'; lines = @(); error = $null } | ConvertTo-Json -Compress
                    $B = [System.Text.Encoding]::UTF8.GetBytes($WaitObj)
                }
                $Res.ContentType     = 'application/json; charset=utf-8'
                $Res.StatusCode      = 200
                $Res.Headers['Cache-Control'] = 'no-store'
                $Res.ContentLength64 = $B.Length
                $Res.OutputStream.Write($B, 0, $B.Length)
                $Res.Close()
                continue
            }

            # 7. Static SPA Files (C:\PS\dist)
            if (Invoke-KeithPortalStaticFileRoute -Request $Req -Response $Res) {
                continue
            }

            if ($Req.HttpMethod -eq 'GET') {
                Write-KeithHttpJsonResponse -Response $Res -BodyObject @{ error = "Not found: $Pth" } -StatusCode 404
                continue
            }

            Write-KeithHttpJsonResponse -Response $Res -BodyObject @{ error = "Method $($Req.HttpMethod) not allowed on $Pth" } -StatusCode 405
        }
        catch {
            $errMsg = $_.Exception.Message
            Write-KeithListenerLog "Request handling exception on $($Req.Url.AbsolutePath): $errMsg" -Level 'ERROR'
            if ($Res) {
                try {
                    if ($Res.OutputStream.CanWrite) {
                        $errBytes = [System.Text.Encoding]::UTF8.GetBytes((@{ error = $errMsg } | ConvertTo-Json -Compress))
                        $Res.StatusCode = 500
                        $Res.ContentType = 'application/json; charset=utf-8'
                        $Res.ContentLength64 = $errBytes.Length
                        $Res.OutputStream.Write($errBytes, 0, $errBytes.Length)
                        $Res.Close()
                    }
                }
                catch {
                    try { $Res.Abort() } catch {}
                }
            }
        }
    }
}
finally {
    Write-KeithListenerLog 'Stopping KEITH Portal HTTPS Listener.' -Level 'WARN'
    try { $Listener.Stop() } catch {}
    try { $Listener.Close() } catch {}
}
