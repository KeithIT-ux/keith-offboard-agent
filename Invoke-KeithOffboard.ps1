<#
.SYNOPSIS
    KEITH People & Access Portal - Fail-Fast 9-Stage Live Offboarding Engine for KEITH-DC01.

.DESCRIPTION
    PowerShell 5.1 worker executing KEITH employee offboarding in ~3.5-4.5 minutes with
    <5s fail-fast error detection, single-cycle local ADSync watching, fast single-pass
    group cleanup (zero tenant-wide SharedMailbox crawl), fresh-token resilient Graph email
    delivery before cache refresh, and real-time structured 9-stage JSON + deterministic
    log output for the portal UI.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$EmployeeAlias,
    [string]$EmployeeDisplayName = '',
    [ValidateSet('ConvertToShared', 'DeleteMailbox', 'CancelScheduled')][string]$Action = 'ConvertToShared',
    [ValidateSet('Retain', 'Remove')][string]$M365BackupAction = 'Retain',
    [string]$ForwardToAlias = '',
    [string[]]$DelegateAliases = @(),
    [bool]$SetAutoReply = $false,
    [string]$ReplyContactAlias = '',
    [string]$ReplyContactName = '',
    [string]$ReplyContactTitle = '',
    [string]$ReplyContactEmail = '',
    [bool]$UseCustomAutoReply = $false,
    [string]$CustomAutoReply = '',
    [string]$AutoReplyHtmlPreview = '',
    [ValidateSet('Immediate', 'Scheduled')][string]$ExecutionMode = 'Immediate',
    [string]$ScheduledTime = '',
    [string]$SubmittedBy = 'IT@keithteam.com',
    [string]$JobId = '',
    [string]$JobStatusFile = '',
    [string]$JsonFile = '',
    [switch]$FromScheduledTask,
    [switch]$ForceResendDqEmail
)

$ErrorActionPreference = 'Stop'
$ConfirmPreference     = 'None'
$ProgressPreference    = 'SilentlyContinue'

try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch {}

# ==============================================================================
#  Constants & Configuration
# ==============================================================================

$script:LogDir                     = 'C:\PS\Logs'
$script:LocksDir                   = 'C:\PS\Logs\Locks'
$script:CertXmlPath                = 'C:\PS\KeithScriptCert.XML'
$script:OffboardLogPath            = 'C:\PS\KeithOffboardUserLog.txt'
$script:ExportUsersScript          = 'C:\PS\Export-KeithUsers.ps1'
$script:ExportOnboardOptionsScript = 'C:\PS\Export-KeithOnboardOptions.ps1'
$script:SelfScriptPath             = 'C:\PS\Invoke-KeithOffboard.ps1'

$script:DefaultTenantId            = '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21'
$script:DefaultClientId            = 'f08253c0-3d62-48bd-941d-dd11a5f21188'
$script:DefaultThumbprint          = '0E673ED21A53BA27FFC1691772AD84823E0F2E0C'
$script:DefaultOrgDomain           = 'keithteam.onmicrosoft.com'
$script:PrimaryDomain              = 'keithteam.com'

$script:DisabledUsersOu            = 'OU=Disabled Users,DC=kaai,DC=local'
$script:DuoUsersGroupName          = 'DUO Users'
$script:NoMfaGroupId               = '84a89bcb-0a34-43f8-abba-1bedd3429b7a'
$script:MailSender                 = 'IT@keithteam.com'
$script:DqRecipientEmail           = 'helpdesk@dynamicquest.com'

$script:OffboardDqCcEmails = @(
    'IT@keithteam.com'
    'denglish@keithteam.com'
    'amorales@keithteam.com'
    'nconnors@keithteam.com'
    'rmagee@keithteam.com'
    'jwerthaiser@keithteam.com'
)

$script:InternalItEmails = @(
    'IT@keithteam.com'
    'denglish@keithteam.com'
    'amorales@keithteam.com'
    'dbrown@keithteam.com'
)

$script:CrashAlertEmails = @(
    'IT@keithteam.com'
    'denglish@keithteam.com'
    'amorales@keithteam.com'
)

$script:ProtectedObjectIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
[void]$script:ProtectedObjectIds.Add('c8ac0ee3-c398-4166-bfbe-2eee576b6c7a')

$script:ProtectedAliases = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($pa in @(
    'kb4admin', 'knowbe4admin', 'constructionservices',
    'crew01', 'crew02', 'crew03', 'crew04', 'crew05', 'crew06', 'crew07', 'crew08',
    'crew09', 'crew10', 'crew11', 'crew12', 'crew13', 'crew14', 'crew15', 'crew16',
    'crew17', 'crew18', 'crew19', 'crew20', 'crew21', 'crew22', 'crew23', 'crew24',
    'dq.admin', 'keithdrones', 'keithfrontdeskpompano',
    'inspector1', 'inspector2', 'inspector3', 'inspector4', 'inspector5', 'inspector6',
    'it', 'marketing',
    'confmiamibeacha', 'orlandoconf', 'breakrooma', 'breakroomb',
    'confpompanobeacha', 'confpompanobeachb', 'confpompanobeachc',
    'proposals', 'keithscans', 'wpbconf', 'laipad', 'pcreports',
    'peeralerts', 'pompanobackroom', 'surveytrimble', 'keithengage', 'alexoffice',
    'administrator', 'admin', 'helpdesk'
)) { [void]$script:ProtectedAliases.Add($pa) }

$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

# ==============================================================================
#  Helper Utilities
# ==============================================================================

function ConvertTo-HtmlSafe {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Test-IsValidEmailAddress {
    param([AllowNull()][string]$Address)
    if ([string]::IsNullOrWhiteSpace($Address)) { return $false }
    return ($Address.Trim() -match '^[^@\s]+@[^@\s]+\.[^@\s]+$')
}

function ConvertTo-KeithEmailAddress {
    param([AllowNull()][string]$AliasOrEmail)
    if ([string]::IsNullOrWhiteSpace($AliasOrEmail)) { return '' }
    $v = $AliasOrEmail.Trim()
    if ($v.Contains('@')) { return $v }
    return "$v@$($script:PrimaryDomain)"
}

function ConvertTo-CleanSingleLine {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    return (($Text -replace '[\r\n]+', ' ') -replace '\s{2,}', ' ').Trim()
}

function Test-IsProtectedAccount {
    param(
        [AllowNull()][string]$Alias,
        [AllowNull()][string]$Email,
        [AllowNull()][string]$DisplayName,
        [AllowNull()][string]$ObjectId
    )
    $oid = if ($ObjectId) { $ObjectId.Trim().ToLowerInvariant() } else { '' }
    if ($oid -and $script:ProtectedObjectIds.Contains($oid)) { return $true }

    $candidates = @()
    if ($Alias) { $candidates += $Alias.Trim().ToLowerInvariant() }
    if ($Email -and $Email.Contains('@')) { $candidates += ($Email.Trim().ToLowerInvariant() -split '@')[0] }
    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        if ($script:ProtectedAliases.Contains($c)) { return $true }
        if ($c -match '^(crew|inspector)\d+$') { return $true }
        if ($c -match '^(svc[_-]|service[_-]|room[_-]|conf[_-]|truck\d+|vehicle\d+|noreply|scanner|copier)') { return $true }
    }
    if ($DisplayName) {
        if ($DisplayName -match '(?i)^knowbe4\b|knowbe4|\bkb4\b') { return $true }
        if ($DisplayName -match '(?i)^crew[\s_-]*0?\d{1,2}\b') { return $true }
        if ($DisplayName -match '(?i)\b(conference\s*room|board\s*room|huddle\s*room|conf[\s_-]+rm)\b') { return $true }
    }
    return $false
}

function Write-AtomicUtf8File {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Content
    )
    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $tmp = "$Path.tmp.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    [System.IO.File]::WriteAllText($tmp, $Content, $script:Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function ConvertTo-Base64Url {
    param([byte[]]$Bytes)
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-KeithCertConfig {
    $cfg = @{
        ClientId   = $script:DefaultClientId
        TenantId   = $script:DefaultTenantId
        Thumbprint = $script:DefaultThumbprint
        OrgDomain  = $script:DefaultOrgDomain
    }
    if (Test-Path -LiteralPath $script:CertXmlPath -PathType Leaf) {
        $xml = Import-Clixml -Path $script:CertXmlPath -ErrorAction Stop
        if ($xml.clientID)     { $cfg.ClientId   = ([string]$xml.clientID).Trim() }
        if ($xml.tenantID)     { $cfg.TenantId   = ([string]$xml.tenantID).Trim() }
        if ($xml.thumbprint)   { $cfg.Thumbprint = ([string]$xml.thumbprint).Trim().ToUpperInvariant() }
        if ($xml.organization) { $cfg.OrgDomain  = ([string]$xml.organization).Trim() }
    }
    return $cfg
}

function Get-KeithFreshGraphToken {
    <#
    .SYNOPSIS
        Acquires a fresh OAuth2 client-credentials token for Microsoft Graph directly from
        C:\PS\KeithScriptCert.XML using RS256 certificate assertion (never relies on an old session).
    #>
    $cfg = Get-KeithCertConfig
    $cert = Get-ChildItem -Path 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue |
        Where-Object { $_.HasPrivateKey -and $_.Thumbprint -ieq $cfg.Thumbprint } |
        Select-Object -First 1
    if (-not $cert) {
        throw "Missing certificate with private key matching thumbprint $($cfg.Thumbprint) in LocalMachine\My or CurrentUser\My."
    }

    $tokenUrl = "https://login.microsoftonline.com/$($cfg.TenantId)/oauth2/v2.0/token"
    $nowSec   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $x5t      = ConvertTo-Base64Url -Bytes ($cert.GetCertHash())

    $hdrJson = (@{ alg = 'RS256'; typ = 'JWT'; x5t = $x5t } | ConvertTo-Json -Compress)
    $payJson = (@{
        aud = $tokenUrl
        iss = $cfg.ClientId
        sub = $cfg.ClientId
        jti = [guid]::NewGuid().ToString()
        nbf = $nowSec - 60
        exp = $nowSec + 600
    } | ConvertTo-Json -Compress)

    $signingInput = "$(ConvertTo-Base64Url ([System.Text.Encoding]::UTF8.GetBytes($hdrJson))).$(ConvertTo-Base64Url ([System.Text.Encoding]::UTF8.GetBytes($payJson)))"
    $inputBytes   = [System.Text.Encoding]::UTF8.GetBytes($signingInput)

    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
    if ($null -eq $rsa) {
        throw "Certificate $($cfg.Thumbprint) does not expose an accessible RSA private key."
    }
    try {
        $sigBytes = $rsa.SignData($inputBytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    }
    finally {
        $rsa.Dispose()
    }

    $jwt = "$signingInput.$(ConvertTo-Base64Url $sigBytes)"
    $bodyStr = "client_id=$([uri]::EscapeDataString($cfg.ClientId))&scope=$([uri]::EscapeDataString('https://graph.microsoft.com/.default'))&client_assertion_type=$([uri]::EscapeDataString('urn:ietf:params:oauth:client-assertion-type:jwt-bearer'))&client_assertion=$([uri]::EscapeDataString($jwt))&grant_type=client_credentials"

    $resp = Invoke-WebRequest -Method POST -Uri $tokenUrl `
        -ContentType 'application/x-www-form-urlencoded' `
        -Body $bodyStr -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop
    $parsed = $resp.Content | ConvertFrom-Json
    if (-not $parsed -or [string]::IsNullOrWhiteSpace([string]$parsed.access_token)) {
        throw 'Entra token endpoint returned empty access_token.'
    }
    return [string]$parsed.access_token
}

function Send-KeithResilientMail {
    <#
    .SYNOPSIS
        Guaranteed, duplicate-safe Graph sendMail using a fresh RS256 OAuth2 token from
        C:\PS\KeithScriptCert.XML. Separates OAuth2 token acquisition retries (up to 3x)
        from POST /sendMail (-TimeoutSec 60).
        - Retries POST /sendMail ONLY on explicit HTTP 429/502/503 or pre-send DNS/TCP connect errors.
        - NEVER retries on read/operation timeout (WebExceptionStatus.Timeout / TaskCanceledException)
          to prevent duplicate email delivery when Graph may have already queued the message.
    #>
    param(
        [Parameter(Mandatory)][string[]]$ToAddresses,
        [string[]]$CcAddresses = @(),
        [Parameter(Mandatory)][string]$Subject,
        [Parameter(Mandatory)][string]$HtmlBody
    )

    $validTo = New-Object 'System.Collections.Generic.List[string]'
    $seen    = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($addr in $ToAddresses) {
        if (Test-IsValidEmailAddress -Address $addr) {
            $clean = $addr.Trim()
            if ($seen.Add($clean)) { $validTo.Add($clean) }
        }
    }
    if ($validTo.Count -eq 0) {
        return @{
            sent             = $false
            timedOut         = $false
            preDeliveryError = $true
            error            = 'No valid ToAddresses provided for Send-KeithResilientMail.'
            to               = @()
            cc               = @()
        }
    }

    $validCc = New-Object 'System.Collections.Generic.List[string]'
    foreach ($addr in $CcAddresses) {
        if (Test-IsValidEmailAddress -Address $addr) {
            $clean = $addr.Trim()
            if ($seen.Add($clean)) { $validCc.Add($clean) }
        }
    }

    $toRecipients = @($validTo | ForEach-Object { @{ emailAddress = @{ address = $_ } } })
    $ccRecipients = @($validCc | ForEach-Object { @{ emailAddress = @{ address = $_ } } })

    $mailObj = @{
        message = @{
            subject      = $Subject
            body         = @{
                contentType = 'HTML'
                content     = $HtmlBody
            }
            toRecipients = $toRecipients
            ccRecipients = $ccRecipients
        }
        saveToSentItems = $true
    }
    $mailBytes = [System.Text.Encoding]::UTF8.GetBytes(($mailObj | ConvertTo-Json -Depth 10))
    $uri       = "https://graph.microsoft.com/v1.0/users/$($script:MailSender)/sendMail"

    # Phase A: Acquire fresh OAuth2 token from login.microsoftonline.com (retrying token fetch up to 3x is 100% safe)
    $token = ''
    $tokErr = ''
    for ($tTry = 1; $tTry -le 3; $tTry++) {
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            $token = Get-KeithFreshGraphToken
            if (-not [string]::IsNullOrWhiteSpace($token)) { break }
        }
        catch {
            $tokErr = ConvertTo-CleanSingleLine $_.Exception.Message
            if ($tokErr -match '(?i)\b401\b|\b403\b|Unauthorized|Forbidden|Missing certificate|private key') {
                return @{
                    sent             = $false
                    timedOut         = $false
                    preDeliveryError = $true
                    error            = "OAuth2 token error: $tokErr"
                    to               = @($validTo.ToArray())
                    cc               = @($validCc.ToArray())
                }
            }
            if ($tTry -lt 3) { Start-Sleep -Seconds 4 }
        }
    }
    if ([string]::IsNullOrWhiteSpace($token)) {
        return @{
            sent             = $false
            timedOut         = $false
            preDeliveryError = $true
            error            = "Failed acquiring Graph OAuth2 token after 3 attempts: $tokErr"
            to               = @($validTo.ToArray())
            cc               = @($validCc.ToArray())
        }
    }

    # Phase B: POST /sendMail (-TimeoutSec 60). Retry ONLY on explicit 429/502/503 or pre-send DNS/TCP connect failure.
    # NEVER retry on WebExceptionStatus.Timeout or TaskCanceledException.
    $lastErr = ''
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $null = Invoke-RestMethod -Method POST -Uri $uri `
                -Headers @{ Authorization = "Bearer $token" } `
                -ContentType 'application/json; charset=utf-8' `
                -Body $mailBytes -TimeoutSec 60 -ErrorAction Stop
            return @{
                sent             = $true
                timedOut         = $false
                preDeliveryError = $false
                error            = $null
                to               = @($validTo.ToArray())
                cc               = @($validCc.ToArray())
            }
        }
        catch {
            $ex      = $_.Exception
            $lastErr = ConvertTo-CleanSingleLine $ex.Message

            # Inspect WebException status & HTTP status code
            $webEx = if ($ex -is [System.Net.WebException]) {
                $ex
            } elseif ($ex.InnerException -is [System.Net.WebException]) {
                $ex.InnerException
            } else {
                $null
            }

            $isTimeout = ($null -ne $webEx -and $webEx.Status -eq [System.Net.WebExceptionStatus]::Timeout) -or
                ($ex -is [System.Threading.Tasks.TaskCanceledException]) -or
                ($ex.InnerException -is [System.Threading.Tasks.TaskCanceledException]) -or
                ($lastErr -match '(?i)operation has timed out|request timed out|timed out')

            if ($isTimeout) {
                # DO NOT RETRY POST /sendMail on timeout: Graph may have already queued the message!
                return @{
                    sent             = $false
                    timedOut         = $true
                    preDeliveryError = $false
                    error            = "Graph sendMail timed out after 60s; retry suppressed to prevent duplicate email delivery ($lastErr)"
                    to               = @($validTo.ToArray())
                    cc               = @($validCc.ToArray())
                }
            }

            $httpCode = 0
            if ($null -ne $webEx -and $null -ne $webEx.Response) {
                try { $httpCode = [int]$webEx.Response.StatusCode } catch {}
            }

            $isPreSendConnectFail = ($null -ne $webEx) -and (
                $webEx.Status -eq [System.Net.WebExceptionStatus]::NameResolutionFailure -or
                $webEx.Status -eq [System.Net.WebExceptionStatus]::ConnectFailure -or
                $webEx.Status -eq [System.Net.WebExceptionStatus]::ProxyNameResolutionFailure -or
                $webEx.Status -eq [System.Net.WebExceptionStatus]::SecureChannelFailure -or
                $webEx.Status -eq [System.Net.WebExceptionStatus]::TrustFailure
            )

            if (($httpCode -in @(429, 502, 503)) -or $isPreSendConnectFail) {
                if ($attempt -lt 3) {
                    Start-Sleep -Seconds 4
                    continue
                }
                return @{
                    sent             = $false
                    timedOut         = $false
                    preDeliveryError = $true
                    error            = "Graph sendMail pre-delivery failure after 3 attempts (HTTP $httpCode): $lastErr"
                    to               = @($validTo.ToArray())
                    cc               = @($validCc.ToArray())
                }
            }

            # Explicit 4xx rejection from Graph = confirmed pre-delivery rejection (0 messages accepted)
            if ($httpCode -ge 400 -and $httpCode -lt 500) {
                return @{
                    sent             = $false
                    timedOut         = $false
                    preDeliveryError = $true
                    error            = "Graph sendMail rejected request (HTTP $httpCode): $lastErr"
                    to               = @($validTo.ToArray())
                    cc               = @($validCc.ToArray())
                }
            }

            # Ambiguous failure (e.g. ReceiveFailure / ConnectionClosed after send): DO NOT retry & DO NOT mark pre-delivery
            return @{
                sent             = $false
                timedOut         = $false
                preDeliveryError = $false
                error            = "Graph sendMail ambiguous error (retry suppressed): $lastErr"
                to               = @($validTo.ToArray())
                cc               = @($validCc.ToArray())
            }
        }
    }

    return @{
        sent             = $false
        timedOut         = $false
        preDeliveryError = $true
        error            = "Graph sendMail failed: $lastErr"
        to               = @($validTo.ToArray())
        cc               = @($validCc.ToArray())
    }
}

function Invoke-KeithTransientRetry {
    <#
    .SYNOPSIS
        Fail-fast retry helper: throws IMMEDIATELY on Attempt 1 (<2s) for permanent errors
        (401, 403, 404, Request_ResourceNotFound, invalid address, protected account, missing cert,
        stopped ADSync, etc.). Retries ONLY transient 429/503/504/timeout errors (Max=3, fixed 5s delay).
    #>
    param(
        [Parameter(Mandatory)][scriptblock]$Operation,
        [string]$Label = 'Operation',
        [int]$MaxAttempts = 3,
        [int]$DelaySeconds = 5
    )

    $permanentPattern = '(?i)\b401\b|\b403\b|\b404\b|Unauthorized|Forbidden|NotFound|Request_ResourceNotFound|Authorization_RequestDenied|Insufficient privileges|invalid.*address|protected account|missing cert|ADSync.*stopped|could not be found|does not exist|Cannot find an object|ManagementObjectNotFound'
    $transientPattern = '(?i)\b429\b|\b503\b|\b504\b|\b502\b|Too Many Requests|Service Unavailable|Gateway Timeout|timeout|timed out|temporarily unavailable|throttl|connection.*closed|transport connection|The underlying connection was closed|Transient'

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        try {
            return (& $Operation)
        }
        catch {
            $msg = ConvertTo-CleanSingleLine $_.Exception.Message
            if ($msg -match $permanentPattern) {
                throw
            }
            if (($attempt -lt $MaxAttempts) -and ($msg -match $transientPattern)) {
                Start-Sleep -Seconds $DelaySeconds
                continue
            }
            throw
        }
    }
}

# ==============================================================================
#  Live 9-Stage Job State Manager (Structured JSON + Deterministic Lines)
# ==============================================================================

if (-not (Test-Path -LiteralPath $script:LogDir)) {
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
}
if (-not (Test-Path -LiteralPath $script:LocksDir)) {
    New-Item -ItemType Directory -Path $script:LocksDir -Force | Out-Null
}

$CleanAlias = if ($EmployeeAlias.Contains('@')) { ($EmployeeAlias.Trim() -split '@')[0] } else { $EmployeeAlias.Trim() }
$TargetEmail = ConvertTo-KeithEmailAddress -AliasOrEmail $EmployeeAlias
if ([string]::IsNullOrWhiteSpace($EmployeeDisplayName)) { $EmployeeDisplayName = $CleanAlias }

if ([string]::IsNullOrWhiteSpace($JobId)) {
    $JobId = [guid]::NewGuid().ToString()
}
$SafeJobId = ($JobId -replace '[^a-zA-Z0-9\-]', '')
if ([string]::IsNullOrWhiteSpace($JobStatusFile)) {
    $JobStatusFile = Join-Path $script:LogDir "job-$SafeJobId.json"
}

$script:StartedAtIso   = (Get-Date).ToUniversalTime().ToString('o')
$script:LinesBuffer    = New-Object 'System.Collections.Generic.List[string]'
$script:HasWarnings    = $false
$script:CurrentStageN  = 1
$script:Steps = @(
    [ordered]@{ n = 1; key = 'guardrail_auth';    label = 'Guardrails & Pre-Flight Auth';        status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 2; key = 'ad_disable';        label = 'AD Disable, DUO & Token Revoke';      status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 3; key = 'entra_sync';        label = 'ADSync Watch & Cloud Restore';        status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 4; key = 'mailbox_action';    label = 'Shared Mailbox / Action';             status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 5; key = 'sessions_security'; label = 'Block Sign-In & Mobile Wipe';         status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 6; key = 'teams_phone';       label = 'Teams Phone & Voice Policy';          status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 7; key = 'groups_cleanup';    label = 'Security, M365 Groups & DLs';         status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 8; key = 'mail_routing';      label = 'Auto-Reply, Forwarding & Delegates';  status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 9;  key = 'it_data_hub';       label = 'IT Data Hub (Firebase) Move & Verify'; status = 'pending'; detail = 'Queued' }
    [ordered]@{ n = 10; key = 'licenses_dq';       label = 'GAL Hide, Licenses & DQ/IT Emails';    status = 'pending'; detail = 'Queued' }
)

$script:JobPayload = [ordered]@{
    jobId               = $SafeJobId
    employeeAlias       = $CleanAlias
    employeeDisplayName = $EmployeeDisplayName
    employeeEmail       = $TargetEmail
    action              = $Action
    m365BackupAction    = $M365BackupAction
    status              = 'running'
    state               = 'Running'
    currentStage        = 'Stage 1/10: Guardrails & Pre-Flight Auth'
    startedAt           = $script:StartedAtIso
    updatedAt           = $script:StartedAtIso
    completedAt         = $null
    dqEmailSent         = $false
    dqTicketText        = ''
    error               = $null
    steps               = $script:Steps
    lines               = @()
}

function Save-OffboardJobStatus {
    $script:JobPayload.updatedAt = (Get-Date).ToUniversalTime().ToString('o')
    $script:JobPayload.lines     = @($script:LinesBuffer.ToArray())
    $json = ConvertTo-Json -InputObject $script:JobPayload -Depth 12
    Write-AtomicUtf8File -Path $JobStatusFile -Content $json
}

function Set-OffboardStage {
    param(
        [Parameter(Mandatory)][ValidateRange(1, 10)][int]$StageNumber,
        [Parameter(Mandatory)][ValidateSet('running', 'completed', 'warning', 'skipped', 'failed')][string]$Status,
        [Parameter(Mandatory)][string]$Detail,
        [switch]$NoLogLine
    )
    $script:CurrentStageN = $StageNumber
    $cleanDetail = ConvertTo-CleanSingleLine $Detail
    $stepObj = $script:Steps[$StageNumber - 1]
    $stepObj.status = $Status
    $stepObj.detail = $cleanDetail

    if ($Status -eq 'warning') {
        $script:HasWarnings = $true
    }
    $script:JobPayload.currentStage = "Stage $StageNumber/10: $($stepObj.label) - $cleanDetail"

    if (-not $NoLogLine) {
        $ts = (Get-Date).ToString('HH:mm:ss')
        $tag = $Status.ToUpperInvariant()
        $script:LinesBuffer.Add("[$ts] [Stage $StageNumber/10] [$tag] $cleanDetail")
    }
    Save-OffboardJobStatus
}

function Add-StageLogLine {
    param(
        [Parameter(Mandatory)][ValidateRange(1, 10)][int]$StageNumber,
        [ValidateSet('RUNNING', 'COMPLETED', 'WARNING', 'SKIPPED', 'FAILED')][string]$Tag = 'RUNNING',
        [Parameter(Mandatory)][string]$Message
    )
    $ts = (Get-Date).ToString('HH:mm:ss')
    $cleanMsg = ConvertTo-CleanSingleLine $Message
    $script:LinesBuffer.Add("[$ts] [Stage $StageNumber/10] [$Tag] $cleanMsg")
    if ($Tag -eq 'WARNING') { $script:HasWarnings = $true }
    Save-OffboardJobStatus
}

function Invoke-KeithSafeDeltaSync {
    param([int]$StageNumber = 3)
    Import-Module ADSync -ErrorAction SilentlyContinue
    if (Get-Command Get-ADSyncConnectorRunStatus -ErrorAction SilentlyContinue) {
        $activeRuns = @(Get-ADSyncConnectorRunStatus -ErrorAction SilentlyContinue)
        if ($activeRuns.Count -gt 0) {
            Add-StageLogLine -StageNumber $StageNumber -Tag 'RUNNING' -Message 'Entra Connect sync cycle already active; monitoring current cycle until idle.'
            return 'AlreadyRunning'
        }
    }
    try {
        Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop | Out-Null
        Add-StageLogLine -StageNumber $StageNumber -Tag 'RUNNING' -Message 'Triggered local Entra Connect Delta Sync.'
        return 'Started'
    }
    catch {
        $msg = ConvertTo-CleanSingleLine $_.Exception.Message
        if ($msg -match '(?i)already\s+running|busy|connector.*running') {
            Add-StageLogLine -StageNumber $StageNumber -Tag 'RUNNING' -Message 'Entra Connect sync cycle already active; monitoring current cycle until idle.'
            return 'AlreadyRunning'
        }
        throw "Failed triggering Entra Connect Delta Sync: $msg"
    }
}

# ==============================================================================
#  HTML Report & Alert Builders (Strict ASCII / HTML Entities Only)
# ==============================================================================

function Build-CrashAlertEmailHtml {
    param(
        [string]$FailedStageLabel,
        [string]$ErrorMessage,
        [string[]]$LogLines
    )
    $empEsc   = ConvertTo-HtmlSafe "$EmployeeDisplayName ($TargetEmail)"
    $stageEsc = ConvertTo-HtmlSafe $FailedStageLabel
    $errEsc   = ConvertTo-HtmlSafe $ErrorMessage
    $jobEsc   = ConvertTo-HtmlSafe $SafeJobId
    $subEsc   = ConvertTo-HtmlSafe $SubmittedBy
    $tail     = if ($LogLines -and $LogLines.Count -gt 0) {
        $slice = if ($LogLines.Count -gt 25) { $LogLines[($LogLines.Count - 25)..($LogLines.Count - 1)] } else { $LogLines }
        ConvertTo-HtmlSafe ($slice -join "`r`n")
    } else { 'No log entries recorded.' }

    return @"
<!DOCTYPE html>
<html lang="en">
<head><meta charset="UTF-8" /><title>[KEITH Offboarding FAILED] $empEsc</title></head>
<body style="margin:0;padding:0;background-color:#F4F6F8;font-family:'Segoe UI',Arial,sans-serif;color:#111827;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="padding:20px 12px;">
    <tr><td align="center">
      <table role="presentation" width="660" cellspacing="0" cellpadding="0" style="max-width:660px;width:100%;background-color:#FFFFFF;border-radius:10px;overflow:hidden;border:1px solid #FCA5A5;">
        <tr>
          <td style="background-color:#991B1B;padding:18px 24px;color:#FFFFFF;">
            <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#FECACA;font-weight:700;">KEITH-DC01 FAIL-FAST OFFBOARDING ALERT</div>
            <h1 style="margin:6px 0 0 0;font-size:19px;">Offboarding Failed: $empEsc</h1>
            <div style="margin-top:4px;font-size:12px;color:#FEE2E2;">Job ID: $jobEsc &middot; Submitted By: $subEsc</div>
          </td>
        </tr>
        <tr>
          <td style="padding:20px 24px;">
            <div style="border-left:5px solid #DC2626;background-color:#FEF2F2;padding:12px 14px;border-radius:4px;margin-bottom:16px;font-size:13px;">
              <strong>Failed Stage:</strong> $stageEsc<br />
              <strong>Error:</strong> $errEsc
            </div>
            <div style="font-size:12px;font-weight:700;color:#4C4256;margin-bottom:6px;">Execution Log</div>
            <pre style="background-color:#1F1B24;color:#E5E7EB;padding:12px;border-radius:6px;font-family:Consolas,monospace;font-size:11px;white-space:pre-wrap;">$tail</pre>
          </td>
        </tr>
      </table>
    </td></tr>
  </table>
</body>
</html>
"@
}

function Build-DqOffboardingReportHtml {
    param(
        [string]$FinalState,
        [string]$Department,
        [string]$JobTitle,
        [string]$FreedPhone,
        [string[]]$FreedLicenses,
        [string[]]$RemovedGroups,
        [string]$ForwardSummary,
        [string]$DelegateSummary,
        [string]$AutoReplyAppliedHtml,
        [string]$DqTicketBlock = '',
        [bool]$IncludeTicketBlock = $false
    )
    $nameEsc   = ConvertTo-HtmlSafe $EmployeeDisplayName
    $emailEsc  = ConvertTo-HtmlSafe $TargetEmail
    $aliasEsc  = ConvertTo-HtmlSafe $CleanAlias
    $titleEsc  = ConvertTo-HtmlSafe $(if ($JobTitle) { $JobTitle } else { 'N/A' })
    $deptEsc   = ConvertTo-HtmlSafe $(if ($Department) { $Department } else { 'N/A' })
    $actEsc    = ConvertTo-HtmlSafe $(if ($Action -eq 'ConvertToShared') { 'Convert to Shared Mailbox' } else { 'Delete Mailbox' })
    $subEsc    = ConvertTo-HtmlSafe $SubmittedBy
    $jobEsc    = ConvertTo-HtmlSafe $SafeJobId
    $stateEsc  = ConvertTo-HtmlSafe $FinalState
    $phoneEsc  = ConvertTo-HtmlSafe $(if ($FreedPhone) { $FreedPhone } else { 'None assigned' })
    $licEsc    = ConvertTo-HtmlSafe $(if ($FreedLicenses -and $FreedLicenses.Count -gt 0) { $FreedLicenses -join ', ' } else { 'None' })
    $grpEsc    = ConvertTo-HtmlSafe $(if ($RemovedGroups -and $RemovedGroups.Count -gt 0) { $RemovedGroups -join ', ' } else { 'None' })
    $fwdEsc    = ConvertTo-HtmlSafe $(if ($ForwardSummary) { $ForwardSummary } else { 'None' })
    $delEsc    = ConvertTo-HtmlSafe $(if ($DelegateSummary) { $DelegateSummary } else { 'None' })
    $ticketEsc = ConvertTo-HtmlSafe $DqTicketBlock

    $backupInstruction = if ($M365BackupAction -eq 'Remove' -or $Action -eq 'DeleteMailbox') {
        "<strong style='color:#991B1B;'>REMOVE</strong> from Kaseya / Spanning M365 Cloud Backup policy (Delete Mailbox requested)."
    } else {
        "<strong style='color:#327864;'>RETAIN / ARCHIVE</strong> in Kaseya / Spanning M365 Cloud Backup policy (Shared Mailbox conversion)."
    }

    $stepRows = New-Object 'System.Collections.Generic.List[string]'
    foreach ($st in $script:Steps) {
        if (-not $IncludeTicketBlock -and $st.key -eq 'it_data_hub') { continue }
        $bg = switch ([string]$st.status) {
            'completed' { '#327864' }
            'warning'   { '#D97706' }
            'failed'    { '#991B1B' }
            'skipped'   { '#536E83' }
            default     { '#4C4256' }
        }
        $lbl = ConvertTo-HtmlSafe "$($st.n). $($st.label)"
        $res = ([string]$st.status).ToUpperInvariant()
        $det = ConvertTo-HtmlSafe ([string]$st.detail)
        $stepRows.Add("<tr><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;font-weight:700;color:#4C4256;'>$lbl</td><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;white-space:nowrap;'><span style='display:inline-block;padding:2px 8px;border-radius:10px;background-color:$bg;color:#FFFFFF;font-size:10px;font-weight:700;'>$res</span></td><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;color:#1F2937;'>$det</td></tr>")
    }

    $autoReplySection = ''
    if (-not [string]::IsNullOrWhiteSpace($AutoReplyAppliedHtml)) {
        $autoReplySection = @"
              <div style="margin-top:18px;border:1px solid #CBD5E1;border-radius:6px;overflow:hidden;">
                <div style="background-color:#536E83;color:#FFFFFF;padding:8px 12px;font-size:12px;font-weight:700;">Active Auto-Reply Message Preview</div>
                <div style="padding:12px 14px;background-color:#F8FAFC;font-size:13px;color:#1F2937;">$AutoReplyAppliedHtml</div>
              </div>
"@
    }

    $ticketBlockSection = ''
    if ($IncludeTicketBlock -and (-not [string]::IsNullOrWhiteSpace($DqTicketBlock))) {
        $ticketBlockSection = @"
              <div style="margin-top:18px;">
                <div style="font-size:12px;font-weight:700;color:#4C4256;margin-bottom:6px;">Copy-Paste DQ Ticket Output Log (Internal IT Only)</div>
                <pre style="margin:0;background-color:#1F1B24;color:#E5E7EB;padding:12px;border-radius:6px;font-family:Consolas,monospace;font-size:11px;white-space:pre-wrap;">$ticketEsc</pre>
              </div>
"@
    }

    return @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="color-scheme" content="light" />
<title>[KEITH Offboarding Completed] $nameEsc ($emailEsc)</title>
</head>
<body style="margin:0;padding:0;background-color:#F4F6F8;font-family:'Segoe UI',Arial,sans-serif;color:#111827;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color:#F4F6F8;padding:24px 12px;">
    <tr>
      <td align="center">
        <table role="presentation" width="700" cellspacing="0" cellpadding="0" style="max-width:700px;width:100%;background-color:#FFFFFF;border-radius:10px;overflow:hidden;border:1px solid #D1D5DB;">
          <tr>
            <td style="background-color:#4C4256;padding:20px 24px;">
              <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#A0DDCF;font-weight:700;">KEITH People &amp; Access Portal &mdash; Offboarding Report</div>
              <h1 style="margin:6px 0 0 0;font-size:20px;line-height:26px;color:#FFFFFF;font-weight:700;">Offboarding ${stateEsc}: $nameEsc</h1>
              <div style="margin-top:4px;font-size:12px;color:#E5E7EB;">Job ID: $jobEsc &middot; Executed By: $subEsc</div>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 24px;background-color:#FFFFFF;">
              <table role="presentation" width="100%" cellspacing="0" cellpadding="8" style="border-collapse:collapse;border:1px solid #CBD5E1;font-size:13px;margin-bottom:18px;">
                <tr><th colspan="2" align="left" style="background-color:#4C4256;color:#FFFFFF;padding:10px 12px;font-size:13px;">Employee &amp; Offboarding Summary</th></tr>
                <tr style="background-color:#F8FAFC;"><td width="34%" style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Employee Name</td><td style="border-bottom:1px solid #E2E8F0;">$nameEsc ($aliasEsc)</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">KEITH Email / UPN</td><td style="border-bottom:1px solid #E2E8F0;font-weight:700;">$emailEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Title &amp; Department</td><td style="border-bottom:1px solid #E2E8F0;">$titleEsc &middot; $deptEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Mailbox Action</td><td style="border-bottom:1px solid #E2E8F0;font-weight:700;">$actEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Freed M365 Licenses</td><td style="border-bottom:1px solid #E2E8F0;">$licEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Freed Teams Phone</td><td style="border-bottom:1px solid #E2E8F0;">$phoneEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Forwarding &amp; Delegates</td><td style="border-bottom:1px solid #E2E8F0;">Forward: $fwdEsc &middot; Delegates: $delEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;">Groups Removed</td><td>$grpEsc</td></tr>
              </table>

              <!-- Section 1: Action Required by Dynamic Quest -->
              <div style="border-left:6px solid #FC8473;background-color:#FFF7F5;padding:14px 16px;border-radius:4px;margin-bottom:18px;">
                <div style="font-size:14px;font-weight:700;color:#4C4256;margin-bottom:8px;">Section 1 &mdash; Action Required by Dynamic Quest</div>
                <ul style="margin:0;padding-left:18px;font-size:13px;line-height:20px;color:#1F2937;">
                  <li style="margin-bottom:6px;"><strong>KnowBe4 Security Awareness:</strong> Archive / remove user $emailEsc from active KnowBe4 campaigns.</li>
                  <li style="margin-bottom:6px;"><strong>INKY Email Protection:</strong> Verify offboarding sync and adjust INKY mailbox seat for $emailEsc.</li>
                  <li style="margin-bottom:6px;"><strong>Kaseya / Spanning M365 Cloud Backup:</strong> $backupInstruction</li>
                  <li style="margin-bottom:6px;"><strong>Duo MFA:</strong> User removed from AD group <em>DUO Users</em>; confirm Duo license reclamation after directory sync.</li>
                </ul>
              </div>

              <!-- Section 2: 9-Stage Verified KEITH-DC01 Output -->
              <div style="border-left:6px solid #327864;background-color:#F2F8F6;padding:14px 16px;border-radius:4px;">
                <div style="font-size:14px;font-weight:700;color:#327864;margin-bottom:8px;">Section 2 &mdash; Verified KEITH-DC01 9-Stage Output</div>
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-collapse:collapse;background-color:#FFFFFF;border:1px solid #CBD5E1;font-size:12px;">
                  <tr style="background-color:#4C4256;color:#FFFFFF;">
                    <th align="left" style="padding:7px 10px;">Stage</th>
                    <th align="left" style="padding:7px 10px;">Status</th>
                    <th align="left" style="padding:7px 10px;">Verified Detail</th>
                  </tr>
                  $($stepRows -join "`r`n")
                </table>
              </div>

              $autoReplySection
              $ticketBlockSection
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>
"@
}

# ==============================================================================
#  Main Execution Flow (9 Fast, Isolated Stages)
# ==============================================================================

$mgConnected            = $false
$exoConnected           = $false
$teamsConnected         = $false
$freedPhone             = ''
$freedLicenses          = New-Object 'System.Collections.Generic.List[string]'
$removedGroups          = New-Object 'System.Collections.Generic.List[string]'
$forwardSummary         = ''
$delegateSummary        = ''
$appliedReplyHtml       = ''
$userDept               = ''
$userTitle              = ''
$activeLockPath         = ''
$ownedActiveLock        = $false
$duplicateExecBlocked   = $false

try {
    # ==========================================================================
    #  STAGE 1: Guardrails & Pre-Flight Auth (<15s)
    # ==========================================================================
    Set-OffboardStage -StageNumber 1 -Status 'running' -Detail "Running guardrails & pre-flight checks for $CleanAlias ($Action)..."

    if ([string]::IsNullOrWhiteSpace($CleanAlias)) {
        throw 'EmployeeAlias is required.'
    }

    # 1a. Handle CancelScheduled immediately (no cloud auth required)
    if ($Action -eq 'CancelScheduled') {
        $safeAliasTask = ($CleanAlias -replace '[^a-zA-Z0-9_\-]', '')
        $tasks = @(Get-ScheduledTask -TaskName "KEITH_Offboard_$safeAliasTask*" -ErrorAction SilentlyContinue)
        $cancelledCount = 0
        foreach ($t in $tasks) {
            Unregister-ScheduledTask -TaskName $t.TaskName -Confirm:$false -ErrorAction Stop
            $cancelledCount++
        }
        $msg = if ($cancelledCount -gt 0) {
            "Cancelled $cancelledCount scheduled offboarding task(s) for $CleanAlias on KEITH-DC01."
        } else {
            "No active scheduled task matched KEITH_Offboard_$safeAliasTask on KEITH-DC01."
        }
        Set-OffboardStage -StageNumber 1 -Status 'completed' -Detail $msg
        for ($s = 2; $s -le 9; $s++) {
            Set-OffboardStage -StageNumber $s -Status 'skipped' -Detail 'CancelScheduled request completed.' -NoLogLine
        }
        $doneIso = (Get-Date).ToUniversalTime().ToString('o')
        # 9f. Close-Tab Hardening: Persist branded Offboarding receipt directly to C:\PS\Logs\submissions.json
    if ($Action -ne 'CancelScheduled') {
        try {
            $subsPath    = 'C:\PS\Logs\submissions.json'
            $mutex       = New-Object System.Threading.Mutex($false, 'Global\KeithPortalSubmissionsLedgerMutex')
            $hasLock     = $false
            try {
                $hasLock = $mutex.WaitOne(15000)
                $existingSubs = @()
                if (Test-Path -LiteralPath $subsPath -PathType Leaf) {
                    $rawSubs = [System.IO.File]::ReadAllText($subsPath, [System.Text.Encoding]::UTF8)
                    if (-not [string]::IsNullOrWhiteSpace($rawSubs)) {
                        $parsedSubs = $rawSubs | ConvertFrom-Json
                        $existingSubs = @($parsedSubs)
                    }
                }

                $execMap = @{
                    'denglish@keithteam.com'    = 'Doyle English'
                    'amorales@keithteam.com'    = 'Alexis Morales'
                    'dbrown@keithteam.com'      = "D'Angelo Brown"
                    'nconnors@keithteam.com'    = 'Nicole Connors'
                    'rmagee@keithteam.com'      = 'Rori Magee'
                    'jwerthaiser@keithteam.com' = 'Julia Werthaiser'
                    'ldintelman@keithteam.com'  = 'Liza Dintelman'
                    'jgargiulo@keithteam.com'   = 'Jessi Gargiulo'
                }
                $subEmailKey = ([string]$SubmittedBy).Trim().ToLowerInvariant()
                $execDisplay = if ($execMap.ContainsKey($subEmailKey)) { $execMap[$subEmailKey] } else { [string]$SubmittedBy }

                $delArr = @()
                if (-not [string]::IsNullOrWhiteSpace($delegateSummary)) {
                    $delArr = @($delegateSummary -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                }
                $fwdVal = if (-not [string]::IsNullOrWhiteSpace($ForwardToAlias)) { [string]$ForwardToAlias } else { '' }
                $syncVar = Get-Variable -Name 'syncLabel' -ErrorAction SilentlyContinue
                $locLabel = if ($syncVar -and [string]$syncVar.Value -match 'Cloud') { 'Cloud Only' } else { 'AD & Entra Hybrid' }
                $fbVar = Get-Variable -Name 'fbOffSummary' -ErrorAction SilentlyContinue
                $fbDetailStr = if ($fbVar -and $fbVar.Value) { [string]$fbVar.Value } else { 'Skipped / N/A' }
                $fbStatVar = Get-Variable -Name 'fbOffStatus' -ErrorAction SilentlyContinue
                $fbStatusStr = if ($fbStatVar -and $fbStatVar.Value) { [string]$fbStatVar.Value } else { 'completed' }

                $serverReceipt = [ordered]@{
                    handoffId            = $SafeJobId
                    jobId                = $SafeJobId
                    workflowType         = 'Offboarding'
                    isDryRun             = $false
                    createdAt            = $script:StartedAtIso
                    updatedAt            = $doneIso
                    completedAt          = $doneIso
                    submittedByName      = $execDisplay
                    submittedByEmail     = [string]$SubmittedBy
                    executedByName       = $execDisplay
                    executedByEmail      = [string]$SubmittedBy
                    status               = $finalState
                    employeeName         = [string]$EmployeeDisplayName
                    assignedEmail        = [string]$TargetEmail
                    title                = if ($userTitle) { [string]$userTitle } else { 'Employee' }
                    department           = if ($userDept) { [string]$userDept } else { 'KEITH' }
                    location             = $locLabel
                    dqEmailSent          = [bool]$dqSent
                    dqEmailHtml          = if ($dqExternalHtml) { [string]$dqExternalHtml } else { '' }
                    executionLog         = @($script:LinesBuffer.ToArray())
                    offboardAction       = [string]$Action
                    offboardBackupAction = [string]$M365BackupAction
                    offboardDelegates    = @($delArr)
                    offboardForwardTo    = $fwdVal
                    itDataHubStatus      = $fbStatusStr
                    itDataHubDetail      = $fbDetailStr
                }

                $filteredSubs = @($existingSubs | Where-Object {
                    if ($_.handoffId -eq $SafeJobId) { return $false }
                    if ($_.PSObject.Properties.Name -contains 'jobId' -and $_.jobId -eq $SafeJobId) { return $false }
                    return $true
                })
                $nextSubs = @($serverReceipt) + $filteredSubs
                $subsJson = ConvertTo-Json -InputObject $nextSubs -Depth 12
                Write-AtomicUtf8File -Path $subsPath -Content $subsJson
                Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message 'Persisted branded Offboarding receipt to C:\PS\Logs\submissions.json (Close-Tab Hardening).'
                try {
                    if (Test-Path -LiteralPath 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -PathType Leaf) {
                        Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File','C:\PS\Invoke-KeithAzureSqlSyncJob.ps1','-HandoffId',$SafeJobId,'-ReconcileFirebase') | Out-Null
                    }
                } catch {}
            }
            finally {
                if ($hasLock) { try { $mutex.ReleaseMutex() } catch {} }
                $mutex.Dispose()
            }
        }
        catch {
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Server-side Audit Ledger note: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }
    $script:JobPayload.status       = 'completed'
        $script:JobPayload.state        = 'Completed'
        $script:JobPayload.completedAt  = $doneIso
        $script:JobPayload.currentStage = $msg
        Save-OffboardJobStatus
        return
    }

    # 1b. Enforce full protected-account blocklist (fail fast <1s)
    if (Test-IsProtectedAccount -Alias $CleanAlias -Email $TargetEmail -DisplayName $EmployeeDisplayName) {
        throw "BLOCKED (protected account): '$CleanAlias' ($TargetEmail) is on the permanent KEITH protected-account blocklist and cannot be offboarded."
    }

    # 1c. Handle Scheduled ExecutionMode (register Windows Scheduled Task with -NonInteractive)
    if ($ExecutionMode -eq 'Scheduled' -and (-not $FromScheduledTask)) {
        if ([string]::IsNullOrWhiteSpace($ScheduledTime)) {
            throw 'ScheduledTime is required when ExecutionMode is Scheduled.'
        }
        $runAt = [DateTime]::Parse($ScheduledTime)
        if ($runAt -le (Get-Date)) {
            throw "ScheduledTime '$ScheduledTime' must be in the future."
        }

        $safeAliasTask = ($CleanAlias -replace '[^a-zA-Z0-9_\-]', '')
        $stamp = (Get-Date).ToString('yyyyMMddHHmmss')
        $persistedJson = Join-Path $script:LogDir "scheduled-offboard-$safeAliasTask-$stamp.json"
        if ($JsonFile -and (Test-Path -LiteralPath $JsonFile -PathType Leaf)) {
            Copy-Item -LiteralPath $JsonFile -Destination $persistedJson -Force
        }
        else {
            $schedObj = [ordered]@{
                employeeAlias        = $CleanAlias
                employeeDisplayName  = $EmployeeDisplayName
                action               = $Action
                m365BackupAction     = $M365BackupAction
                forwardToAlias       = $ForwardToAlias
                delegateAliases      = @($DelegateAliases)
                setAutoReply         = $SetAutoReply
                replyContactAlias    = $ReplyContactAlias
                replyContactName     = $ReplyContactName
                replyContactTitle    = $ReplyContactTitle
                replyContactEmail    = $ReplyContactEmail
                useCustomAutoReply   = $UseCustomAutoReply
                customAutoReply      = $CustomAutoReply
                autoReplyHtmlPreview = $AutoReplyHtmlPreview
                executionMode        = 'Immediate'
                scheduledTime        = ''
                submittedBy          = $SubmittedBy
            }
            Write-AtomicUtf8File -Path $persistedJson -Content ($schedObj | ConvertTo-Json -Depth 10)
        }

        $taskName = "KEITH_Offboard_${safeAliasTask}_$stamp"
        $scriptTarget = if (Test-Path -LiteralPath $script:SelfScriptPath -PathType Leaf) { $script:SelfScriptPath } else { $MyInvocation.MyCommand.Path }
        $delArg = if ($DelegateAliases -and $DelegateAliases.Count -gt 0) {
            ($DelegateAliases | ForEach-Object { "'$($_.Replace("'", "''"))'" }) -join ','
        } else { '' }
        $wrapperCmd = "& '$scriptTarget' -EmployeeAlias '$($CleanAlias.Replace("'", "''"))' -EmployeeDisplayName '$($EmployeeDisplayName.Replace("'", "''"))' -Action '$Action' -M365BackupAction '$M365BackupAction' -ForwardToAlias '$($ForwardToAlias.Replace("'", "''"))' -SetAutoReply:`$$SetAutoReply -SubmittedBy '$($SubmittedBy.Replace("'", "''"))' -JsonFile '$persistedJson' -FromScheduledTask"
        if ($delArg) { $wrapperCmd += " -DelegateAliases @($delArg)" }
        $encodedCmd = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($wrapperCmd))

        $taskAction    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -EncodedCommand $encodedCmd"
        $taskTrigger   = New-ScheduledTaskTrigger -Once -At $runAt
        $taskPrincipal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        $taskSettings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
        Register-ScheduledTask -TaskName $taskName -Action $taskAction -Trigger $taskTrigger -Principal $taskPrincipal -Settings $taskSettings -Force -ErrorAction Stop | Out-Null

        $schedDetail = "Scheduled Windows Task '$taskName' for $($runAt.ToString('yyyy-MM-dd HH:mm')) on KEITH-DC01."
        Set-OffboardStage -StageNumber 1 -Status 'completed' -Detail $schedDetail
        for ($s = 2; $s -le 9; $s++) {
            Set-OffboardStage -StageNumber $s -Status 'skipped' -Detail 'Deferred until scheduled execution time.' -NoLogLine
        }
        $doneIso = (Get-Date).ToUniversalTime().ToString('o')
        $script:JobPayload.status       = 'completed'
        $script:JobPayload.state        = 'Completed'
        $script:JobPayload.completedAt  = $doneIso
        $script:JobPayload.currentStage = $schedDetail
        Save-OffboardJobStatus
        return
    }

    # 1c-2. Per-Employee Active Execution Mutex (for immediate execution; skip CancelScheduled & deferred Scheduled)
    if ($Action -ne 'CancelScheduled') {
        $safeAliasLock  = ($CleanAlias.ToLowerInvariant() -replace '[^a-z0-9._\-]', '')
        $activeLockPath = Join-Path $script:LocksDir "active-offboard-$safeAliasLock.lock"
        $alreadyHeldBySelf = $false
        if (Test-Path -LiteralPath $activeLockPath -PathType Leaf) {
            try {
                $existingLock = ([System.IO.File]::ReadAllText($activeLockPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
                $lockPid      = if ($existingLock -and $existingLock.pid) { [int]$existingLock.pid } else { 0 }
                $lockJobId    = if ($existingLock -and $existingLock.jobId) { [string]$existingLock.jobId } else { 'unknown' }
                $lockAgeMin   = 999
                if ($existingLock -and $existingLock.startedAt) {
                    try {
                        $lockAgeMin = ([DateTimeOffset]::UtcNow - [DateTimeOffset]::Parse([string]$existingLock.startedAt)).TotalMinutes
                    } catch {}
                }
                if ($lockPid -eq $PID) {
                    $alreadyHeldBySelf = $true
                }
                elseif (($lockPid -gt 0) -and ($lockPid -ne $PID) -and ($lockAgeMin -lt 30)) {
                    $aliveProc = Get-Process -Id $lockPid -ErrorAction SilentlyContinue
                    if ($aliveProc -and ($aliveProc.ProcessName -match '(?i)^powershell')) {
                        $duplicateExecBlocked = $true
                        throw "Another offboarding job (PID $lockPid, Job $lockJobId) is already actively running for $TargetEmail. Duplicate execution blocked."
                    }
                }
            }
            catch {
                if ($duplicateExecBlocked -or $_.Exception.Message -match 'Duplicate execution blocked') { throw }
            }
        }
        if (-not $alreadyHeldBySelf) {
            $lockData = [ordered]@{
                pid       = $PID
                jobId     = $SafeJobId
                employee  = $TargetEmail
                startedAt = (Get-Date).ToString('o')
            }
            Write-AtomicUtf8File -Path $activeLockPath -Content (ConvertTo-Json -InputObject $lockData -Depth 5)
            $ownedActiveLock = $true
        }
    }

    # 1d. If invoked via Scheduled Task with JsonFile, hydrate rich HTML/auto-reply fields from JsonFile
    if ($FromScheduledTask -and $JsonFile -and (Test-Path -LiteralPath $JsonFile -PathType Leaf)) {
        try {
            $schedRaw = [System.IO.File]::ReadAllText($JsonFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($schedRaw.autoReplyHtmlPreview -and -not $AutoReplyHtmlPreview) { $AutoReplyHtmlPreview = [string]$schedRaw.autoReplyHtmlPreview }
            if ($schedRaw.customAutoReply -and -not $CustomAutoReply)           { $CustomAutoReply = [string]$schedRaw.customAutoReply }
            if ($null -ne $schedRaw.useCustomAutoReply)                         { $UseCustomAutoReply = [bool]$schedRaw.useCustomAutoReply }
        } catch {}
    }

    # 1e. Verify certificate & connect Graph, Exchange Online, Microsoft Teams (piped to | Out-Null)
    $certCfg = Get-KeithCertConfig
    $certObj = Get-ChildItem -Path 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue |
        Where-Object { $_.HasPrivateKey -and $_.Thumbprint -ieq $certCfg.Thumbprint } |
        Select-Object -First 1
    if (-not $certObj) {
        throw "Missing certificate $($certCfg.Thumbprint) with private key in LocalMachine\My or CurrentUser\My."
    }

    $mgParams = @{
        ClientId              = $certCfg.ClientId
        TenantId              = $certCfg.TenantId
        CertificateThumbprint = $certCfg.Thumbprint
        ErrorAction           = 'Stop'
    }
    $mgCmd = Get-Command Connect-MgGraph -ErrorAction Stop
    if ($mgCmd.Parameters.ContainsKey('NoWelcome')) { $mgParams['NoWelcome'] = $true }
    Connect-MgGraph @mgParams | Out-Null
    $mgConnected = $true

    try {
        Connect-ExchangeOnline -CertificateThumbprint $certCfg.Thumbprint -AppId $certCfg.ClientId -Organization $certCfg.OrgDomain -ShowBanner:$false -ErrorAction Stop | Out-Null
        $exoConnected = $true
    }
    catch {
        Connect-ExchangeOnline -CertificateThumbprint $certCfg.Thumbprint -AppId $certCfg.ClientId -Organization $script:PrimaryDomain -ShowBanner:$false -ErrorAction Stop | Out-Null
        $exoConnected = $true
    }

    try {
        Connect-MicrosoftTeams -CertificateThumbprint $certCfg.Thumbprint -ApplicationId $certCfg.ClientId -TenantId $certCfg.TenantId -ErrorAction Stop | Out-Null
        $teamsConnected = $true
    }
    catch {
        Add-StageLogLine -StageNumber 1 -Tag 'WARNING' -Message "Microsoft Teams connection warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
    }

    # 1f. Verify target user exists in AD and/or Entra up front (<2s fail-fast if missing)
    $adUser = $null
    if (Get-Command Get-ADUser -ErrorAction SilentlyContinue) {
        Import-Module ActiveDirectory -ErrorAction SilentlyContinue
        $safeA = $CleanAlias.Replace("'", "''")
        $safeE = $TargetEmail.Replace("'", "''")
        $adUser = Get-ADUser -Filter "SamAccountName -eq '$safeA' -or UserPrincipalName -eq '$safeE'" -Properties DisplayName, Department, Title, Mail, UserPrincipalName, Enabled, DistinguishedName -ErrorAction SilentlyContinue | Select-Object -First 1
    }

    $mgUser = $null
    try {
        $mgUser = Invoke-KeithTransientRetry -Label 'Get-MgUser' -Operation {
            Get-MgUser -UserId $TargetEmail -Property 'Id,DisplayName,UserPrincipalName,Mail,Department,JobTitle,OnPremisesSyncEnabled,AccountEnabled' -ErrorAction Stop
        }
    }
    catch {
        if (-not $adUser) {
            throw "Target user '$TargetEmail' ($CleanAlias) not found in Active Directory or Entra ID (404 NotFound)."
        }
    }

    if (-not $adUser -and -not $mgUser) {
        throw "Target user '$TargetEmail' ($CleanAlias) not found in Active Directory or Entra ID."
    }

    $aadId = if ($mgUser -and $mgUser.Id) { [string]$mgUser.Id } else { '' }
    if ($mgUser -and $mgUser.DisplayName) { $EmployeeDisplayName = [string]$mgUser.DisplayName }
    elseif ($adUser -and $adUser.DisplayName) { $EmployeeDisplayName = [string]$adUser.DisplayName }
    if ($mgUser -and $mgUser.UserPrincipalName) { $TargetEmail = [string]$mgUser.UserPrincipalName }
    if ($mgUser -and $mgUser.Department) { $userDept = [string]$mgUser.Department } elseif ($adUser -and $adUser.Department) { $userDept = [string]$adUser.Department }
    if ($mgUser -and $mgUser.JobTitle) { $userTitle = [string]$mgUser.JobTitle } elseif ($adUser -and $adUser.Title) { $userTitle = [string]$adUser.Title }

    $script:JobPayload.employeeDisplayName = $EmployeeDisplayName
    $script:JobPayload.employeeEmail       = $TargetEmail

    if (Test-IsProtectedAccount -Alias $CleanAlias -Email $TargetEmail -DisplayName $EmployeeDisplayName -ObjectId $aadId) {
        throw "BLOCKED (protected account): '$EmployeeDisplayName' ($TargetEmail / $aadId) is protected and cannot be offboarded."
    }

    $isDirSynced = ($null -ne $adUser) -or ($mgUser -and [bool]$mgUser.OnPremisesSyncEnabled)

    # 1g. Fail-fast ADSync service & scheduler verification before starting sync
    if ($isDirSynced) {
        $adSyncSvc = Get-Service -Name 'ADSync' -ErrorAction SilentlyContinue
        if (-not $adSyncSvc -or $adSyncSvc.Status -ne 'Running') {
            $svcState = if ($adSyncSvc) { [string]$adSyncSvc.Status } else { 'NotInstalled' }
            throw "ADSync service is stopped or unavailable (Status=$svcState). Fix Entra Connect before offboarding hybrid user '$CleanAlias'."
        }
        Import-Module ADSync -ErrorAction SilentlyContinue
        if (Get-Command Get-ADSyncScheduler -ErrorAction SilentlyContinue) {
            $sched = Get-ADSyncScheduler -ErrorAction Stop
            if (-not [bool]$sched.SyncCycleEnabled) {
                throw "ADSync scheduler has SyncCycleEnabled=False on KEITH-DC01. Re-enable Entra Connect sync scheduler before offboarding."
            }
        }
    }

    $syncLabel = if ($isDirSynced) { 'Hybrid AD+Entra (ADSync healthy)' } else { 'Cloud-Only Entra' }
    Set-OffboardStage -StageNumber 1 -Status 'completed' -Detail "Verified $EmployeeDisplayName ($TargetEmail) [$syncLabel]; Graph, EXO & Teams authenticated."

    # ==========================================================================
    #  STAGE 2: Immediate Lockout - Token Revocation, AD Disable & DUO Removal (<10s)
    # ==========================================================================
    Set-OffboardStage -StageNumber 2 -Status 'running' -Detail "Revoking M365 tokens & disabling account for $CleanAlias..."

    # Immediately kill active M365 refresh tokens FIRST (do not wait for Entra sync)
    if ($aadId) {
        Invoke-KeithTransientRetry -Label 'Revoke-MgUserSignInSession' -Operation {
            Revoke-MgUserSignInSession -UserId $aadId -ErrorAction Stop | Out-Null
        }
        Add-StageLogLine -StageNumber 2 -Tag 'RUNNING' -Message "Revoked active Entra ID sign-in sessions immediately (Id=$aadId)."
    }

    if ($isDirSynced -and $adUser) {
        Disable-ADAccount -Identity $adUser.DistinguishedName -ErrorAction Stop
        try {
            Remove-ADGroupMember -Identity $script:DuoUsersGroupName -Members $adUser.SamAccountName -Confirm:$false -ErrorAction Stop
            Add-StageLogLine -StageNumber 2 -Tag 'RUNNING' -Message "Removed '$($adUser.SamAccountName)' from AD group '$($script:DuoUsersGroupName)'."
        }
        catch {
            $duoErr = ConvertTo-CleanSingleLine $_.Exception.Message
            if ($duoErr -match '(?i)not a member|cannot find|does not exist') {
                Add-StageLogLine -StageNumber 2 -Tag 'RUNNING' -Message "User was not a member of '$($script:DuoUsersGroupName)'."
            }
            else {
                Add-StageLogLine -StageNumber 2 -Tag 'WARNING' -Message "DUO Users removal warning: $duoErr"
            }
        }

        if ($adUser.DistinguishedName -notlike "*$($script:DisabledUsersOu)") {
            Move-ADObject -Identity $adUser.DistinguishedName -TargetPath $script:DisabledUsersOu -ErrorAction Stop
        }
        $verifyAd = Get-ADUser -Identity $adUser.SamAccountName -Properties Enabled, DistinguishedName -ErrorAction Stop
        if ($verifyAd.Enabled -or ($verifyAd.DistinguishedName -notlike "*$($script:DisabledUsersOu)")) {
            throw "AD lockout verification failed: Enabled=$($verifyAd.Enabled), DN=$($verifyAd.DistinguishedName)."
        }
        Set-OffboardStage -StageNumber 2 -Status 'completed' -Detail "Tokens revoked; AD disabled, removed from DUO Users, and verified in $($script:DisabledUsersOu)."
    }
    else {
        if ($aadId) {
            Invoke-KeithTransientRetry -Label 'DisableCloudSignIn' -Operation {
                Update-MgUser -UserId $aadId -BodyParameter @{ accountEnabled = $false } -ErrorAction Stop
            }
        }
        Set-OffboardStage -StageNumber 2 -Status 'completed' -Detail 'Cloud-only user: M365 tokens revoked and Entra sign-in disabled immediately.'
    }

    # ==========================================================================
    #  STAGE 3: Smart Single-Cycle Local ADSync Watch & Cloud Restore (~2.5-3m)
    # ==========================================================================
    if (-not $isDirSynced) {
        Set-OffboardStage -StageNumber 3 -Status 'skipped' -Detail 'Cloud-only account; on-prem ADSync & cloud restore not required.'
    }
    elseif (-not $aadId) {
        Set-OffboardStage -StageNumber 3 -Status 'skipped' -Detail 'No Entra ID object linked; skipped cloud sync/restore.'
    }
    else {
        Set-OffboardStage -StageNumber 3 -Status 'running' -Detail 'Starting single-cycle local ADSync watch...'

        $syncSw             = [System.Diagnostics.Stopwatch]::StartNew()
        $maxSyncSeconds     = 300
        $initialSyncResult  = Invoke-KeithSafeDeltaSync -StageNumber 3
        $wasAlreadyMidCycle = ($initialSyncResult -eq 'AlreadyRunning')
        $followUpTriggered  = $false
        $sawActiveCycle     = $wasAlreadyMidCycle
        $idleChecks         = 0
        $isSoftDeleted      = $false

        while ($syncSw.Elapsed.TotalSeconds -lt $maxSyncSeconds) {
            # Check if Entra object is already in Deleted Items
            try {
                $delItem = Get-MgDirectoryDeletedItemAsUser -DirectoryObjectId $aadId -ErrorAction Stop
                if ($delItem -and $delItem.Id) {
                    $isSoftDeleted = $true
                    break
                }
            } catch {}

            $activeRuns = @()
            if (Get-Command Get-ADSyncConnectorRunStatus -ErrorAction SilentlyContinue) {
                $activeRuns = @(Get-ADSyncConnectorRunStatus -ErrorAction SilentlyContinue)
            }
            $elapsedSec = [int]$syncSw.Elapsed.TotalSeconds

            if ($activeRuns.Count -gt 0) {
                $sawActiveCycle = $true
                $idleChecks = 0
                $connNames = ($activeRuns | ForEach-Object { [string]$_.ConnectorName } | Where-Object { $_ }) -join ', '
                $detailMsg = if ($connNames) {
                    "Syncing AD disable to Entra ID (elapsed ${elapsedSec}s - ADSync active/exporting: $connNames)..."
                } else {
                    "Syncing AD disable to Entra ID (elapsed ${elapsedSec}s - ADSync active/exporting)..."
                }
                Set-OffboardStage -StageNumber 3 -Status 'running' -Detail $detailMsg
            }
            else {
                # ADSync is idle
                if ($sawActiveCycle) {
                    $idleChecks++
                    Set-OffboardStage -StageNumber 3 -Status 'running' -Detail "ADSync idle (elapsed ${elapsedSec}s) - checking Entra deleted-items indexing ($idleChecks/3)..."
                    if ($idleChecks -ge 3) {
                        if ($wasAlreadyMidCycle -and (-not $followUpTriggered)) {
                            $followUpTriggered  = $true
                            $wasAlreadyMidCycle = $false
                            $sawActiveCycle     = $false
                            $idleChecks         = 0
                            Add-StageLogLine -StageNumber 3 -Tag 'RUNNING' -Message 'Prior mid-cycle sync finished without soft-deleting user; triggering 1 post-move Delta Sync.'
                            $null = Invoke-KeithSafeDeltaSync -StageNumber 3
                        }
                        else {
                            break
                        }
                    }
                }
                else {
                    # Just triggered Delta; give ADSync up to 20s to register active run before treating as fast-idle
                    if ($elapsedSec -ge 20) { $sawActiveCycle = $true }
                    Set-OffboardStage -StageNumber 3 -Status 'running' -Detail "Syncing AD disable to Entra ID (elapsed ${elapsedSec}s - awaiting ADSync export)..."
                }
            }

            Start-Sleep -Seconds 10
        }

        if (-not $isSoftDeleted) {
            # One final direct check
            try {
                $delFinal = Get-MgDirectoryDeletedItemAsUser -DirectoryObjectId $aadId -ErrorAction Stop
                if ($delFinal -and $delFinal.Id) { $isSoftDeleted = $true }
            } catch {}
        }

        if (-not $isSoftDeleted) {
            throw "Entra ID object '$TargetEmail' ($aadId) was not soft-deleted after $([int]$syncSw.Elapsed.TotalSeconds)s and completed post-move Delta Sync. Confirm OU '$($script:DisabledUsersOu)' is excluded from Entra Connect sync scope."
        }

        $softDelSec = [int]$syncSw.Elapsed.TotalSeconds
        Add-StageLogLine -StageNumber 3 -Tag 'RUNNING' -Message "Confirmed Entra ID soft-delete after ${softDelSec}s."

        if ($Action -eq 'ConvertToShared') {
            Set-OffboardStage -StageNumber 3 -Status 'running' -Detail "Restoring cloud-only Entra account ($TargetEmail) from Deleted Items..."
            Invoke-KeithTransientRetry -Label 'Restore-MgDirectoryDeletedItem' -Operation {
                Restore-MgDirectoryDeletedItem -DirectoryObjectId $aadId -ErrorAction Stop | Out-Null
            }

            $restoredOk = $false
            for ($rTry = 1; $rTry -le 12; $rTry++) {
                try {
                    $chk = Get-MgUser -UserId $aadId -ErrorAction Stop
                    if ($chk -and $chk.Id) {
                        $restoredOk = $true
                        break
                    }
                } catch {}
                Set-OffboardStage -StageNumber 3 -Status 'running' -Detail "Waiting for restored cloud account availability (attempt $rTry/12)..."
                Start-Sleep -Seconds 5
            }

            if (-not $restoredOk) {
                throw "Restored Entra ID user '$TargetEmail' ($aadId) did not appear within 60s."
            }
            # DO NOT run a 3rd Delta Sync after restore
            Set-OffboardStage -StageNumber 3 -Status 'completed' -Detail "Synced AD move in ${softDelSec}s and restored cloud-only Entra account (no extra Delta Sync)."
        }
        else {
            Set-OffboardStage -StageNumber 3 -Status 'completed' -Detail "Synced AD move in ${softDelSec}s; user left soft-deleted for DeleteMailbox retention."
        }
    }

    # ==========================================================================
    #  STAGE 4: Shared Mailbox Conversion / Mailbox Action (<45s; 90s cap)
    # ==========================================================================
    if ($Action -eq 'ConvertToShared') {
        Set-OffboardStage -StageNumber 4 -Status 'running' -Detail "Converting $TargetEmail to Shared Mailbox..."
        $converted = $false
        $convErr   = ''
        for ($mTry = 1; $mTry -le 9; $mTry++) {
            try {
                Set-Mailbox -Identity $TargetEmail -Type Shared -Confirm:$false -ErrorAction Stop | Out-Null
                $mbxCheck = Get-Mailbox -Identity $TargetEmail -ErrorAction Stop
                if ($mbxCheck -and [string]$mbxCheck.RecipientTypeDetails -eq 'SharedMailbox') {
                    $converted = $true
                    break
                }
                $convErr = "RecipientTypeDetails is '$($mbxCheck.RecipientTypeDetails)' instead of SharedMailbox."
            }
            catch {
                $convErr = ConvertTo-CleanSingleLine $_.Exception.Message
                if ($convErr -match '(?i)\b401\b|\b403\b|Unauthorized|Forbidden') {
                    throw "Exchange Online authorization failure during Set-Mailbox: $convErr"
                }
            }
            if ($mTry -lt 9) {
                Set-OffboardStage -StageNumber 4 -Status 'running' -Detail "Waiting for Exchange mailbox re-hydration (attempt $mTry/9)..."
                Start-Sleep -Seconds 10
            }
        }
        if (-not $converted) {
            throw "Shared Mailbox conversion failed after 9 attempts (90s): $convErr"
        }
        Set-OffboardStage -StageNumber 4 -Status 'completed' -Detail "Verified RecipientTypeDetails = SharedMailbox for $TargetEmail."
    }
    else {
        Set-OffboardStage -StageNumber 4 -Status 'completed' -Detail "DeleteMailbox action: soft-deleted mailbox scheduled for automatic purge after retention."
    }

    # ==========================================================================
    #  STAGE 5: Block Cloud Sign-In & Mobile Wipe (<10s)
    # ==========================================================================
    if ($Action -eq 'ConvertToShared' -and $aadId) {
        Set-OffboardStage -StageNumber 5 -Status 'running' -Detail "Blocking cloud sign-in (post-restore) & removing mobile partnerships..."

        # CRITICAL: Restore-MgDirectoryDeletedItem re-enables cloud sign-in; explicitly block it now
        Invoke-KeithTransientRetry -Label 'BlockPostRestoreSignIn' -Operation {
            Update-MgUser -UserId $aadId -BodyParameter @{ accountEnabled = $false } -ErrorAction Stop
        }
        Invoke-KeithTransientRetry -Label 'ReRevokeSessions' -Operation {
            Revoke-MgUserSignInSession -UserId $aadId -ErrorAction Stop | Out-Null
        }

        $mobileRemoved = 0
        try {
            $devices = @(Get-MobileDevice -Mailbox $TargetEmail -ErrorAction SilentlyContinue)
            foreach ($dev in $devices) {
                if ($dev -and $dev.Guid) {
                    Remove-MobileDevice -Identity $dev.Guid -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
                    $mobileRemoved++
                }
            }
        }
        catch {
            Add-StageLogLine -StageNumber 5 -Tag 'WARNING' -Message "Mobile partnership cleanup note: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }

        Set-OffboardStage -StageNumber 5 -Status 'completed' -Detail "Cloud sign-in blocked (accountEnabled=False), sessions re-revoked, $mobileRemoved mobile device partnership(s) removed."
    }
    else {
        Set-OffboardStage -StageNumber 5 -Status 'skipped' -Detail 'Account remains soft-deleted; post-restore sign-in block not needed.'
    }

    # ==========================================================================
    #  STAGE 6: Teams Phone & Voice Policy Removal (<15s; single pass)
    # ==========================================================================
    if ($Action -eq 'DeleteMailbox') {
        Set-OffboardStage -StageNumber 6 -Status 'skipped' -Detail 'Soft-deleted account automatically releases Teams voice assignment.'
    }
    elseif (-not $teamsConnected) {
        Set-OffboardStage -StageNumber 6 -Status 'warning' -Detail 'Microsoft Teams connection unavailable; verify Teams phone manually.'
    }
    else {
        Set-OffboardStage -StageNumber 6 -Status 'running' -Detail "Checking Teams LineURI & Voice Routing Policy for $TargetEmail..."
        try {
            $csUser = Get-CsOnlineUser -Identity $TargetEmail -ErrorAction SilentlyContinue
            $lineUri = if ($csUser -and $csUser.LineURI) { ([string]$csUser.LineURI).Trim() } else { '' }
            if (-not [string]::IsNullOrWhiteSpace($lineUri)) {
                $freedPhone = ($lineUri -replace '^tel:', '').Trim()
                Remove-CsPhoneNumberAssignment -Identity $TargetEmail -RemoveAll -ErrorAction Stop | Out-Null
                try {
                    Grant-CsOnlineVoiceRoutingPolicy -Identity $TargetEmail -PolicyName $null -ErrorAction SilentlyContinue | Out-Null
                } catch {}
                Set-OffboardStage -StageNumber 6 -Status 'completed' -Detail "Unassigned Teams phone $freedPhone and cleared Voice Routing Policy."
            }
            else {
                try {
                    Grant-CsOnlineVoiceRoutingPolicy -Identity $TargetEmail -PolicyName $null -ErrorAction SilentlyContinue | Out-Null
                } catch {}
                Set-OffboardStage -StageNumber 6 -Status 'completed' -Detail 'No Teams phone number assigned; Voice Routing Policy cleared.'
            }
        }
        catch {
            Set-OffboardStage -StageNumber 6 -Status 'warning' -Detail "Teams voice cleanup warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }

    # ==========================================================================
    #  STAGE 7: Fast Single-Pass Security Groups, M365 Groups & DLs (<20s)
    # ==========================================================================
    if ($Action -eq 'DeleteMailbox') {
        Set-OffboardStage -StageNumber 7 -Status 'skipped' -Detail 'Account soft-deleted; cloud group memberships cleared automatically.'
    }
    else {
        Set-OffboardStage -StageNumber 7 -Status 'running' -Detail 'Removing No MFA, cloud Security Groups, M365 Groups & DLs (single pass)...'
        $grpWarnings = 0

        # 7a. Remove from No MFA + cloud-assigned Security Groups via Get-MgUserMemberOf
        if ($aadId) {
            try {
                $memberOf = @(Get-MgUserMemberOf -UserId $aadId -All -ErrorAction Stop)
                foreach ($m in $memberOf) {
                    $odataType = if ($m.AdditionalProperties -and $m.AdditionalProperties.ContainsKey('@odata.type')) { [string]$m.AdditionalProperties['@odata.type'] } else { '' }
                    if ($odataType -ne '#microsoft.graph.group') { continue }

                    $grpId   = [string]$m.Id
                    $grpName = if ($m.AdditionalProperties.ContainsKey('displayName')) { [string]$m.AdditionalProperties['displayName'] } else { $grpId }
                    $grpTypes = if ($m.AdditionalProperties.ContainsKey('groupTypes')) { @($m.AdditionalProperties['groupTypes']) } else { @() }
                    $mailEnabled = if ($m.AdditionalProperties.ContainsKey('mailEnabled')) { [bool]$m.AdditionalProperties['mailEnabled'] } else { $false }
                    $secEnabled  = if ($m.AdditionalProperties.ContainsKey('securityEnabled')) { [bool]$m.AdditionalProperties['securityEnabled'] } else { $false }

                    # Skip dynamic membership groups
                    if ($grpTypes -contains 'DynamicMembership') { continue }
                    # Handle No MFA explicitly + non-mail-enabled security groups here (Unified/DLs handled via Exchange below)
                    if (($grpId -ieq $script:NoMfaGroupId) -or ($secEnabled -and (-not $mailEnabled) -and ($grpTypes -notcontains 'Unified'))) {
                        try {
                            Invoke-MgGraphRequest -Method DELETE -Uri "https://graph.microsoft.com/v1.0/groups/$grpId/members/$aadId/`$ref" -ErrorAction Stop | Out-Null
                            $removedGroups.Add("SG - $grpName")
                            Add-StageLogLine -StageNumber 7 -Tag 'RUNNING' -Message "Removed SG - $grpName"
                        }
                        catch {
                            $gErr = ConvertTo-CleanSingleLine $_.Exception.Message
                            if ($gErr -notmatch '(?i)does not exist|NotFound|on-premises') {
                                $grpWarnings++
                                Add-StageLogLine -StageNumber 7 -Tag 'WARNING' -Message "SG removal warning ($grpName): $gErr"
                            }
                        }
                    }
                }
            }
            catch {
                $grpWarnings++
                Add-StageLogLine -StageNumber 7 -Tag 'WARNING' -Message "Cloud security group lookup warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
            }
        }

        # 7b. Fast Exchange server-side filter for M365 Groups (Owners + Members) & Distribution Lists
        #     (ZERO tenant-wide SharedMailbox crawl)
        try {
            $recObj = Get-Recipient -Identity $TargetEmail -ErrorAction Stop
            if ($recObj -and $recObj.DistinguishedName) {
                $escDn = ([string]$recObj.DistinguishedName).Replace("'", "''")
                $memberRecipients = @(Get-Recipient -ResultSize Unlimited -Filter "Members -eq '$escDn'" -ErrorAction Stop)
                foreach ($mr in $memberRecipients) {
                    $rType = [string]$mr.RecipientTypeDetails
                    $rName = if ($mr.DisplayName) { [string]$mr.DisplayName } else { [string]$mr.Name }
                    $rId   = if ($mr.PrimarySmtpAddress) { [string]$mr.PrimarySmtpAddress } else { [string]$mr.Identity }

                    if ($rType -eq 'GroupMailbox') {
                        try {
                            Remove-UnifiedGroupLinks -Identity $rId -LinkType Owners -Links $TargetEmail -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
                            Remove-UnifiedGroupLinks -Identity $rId -LinkType Members -Links $TargetEmail -Confirm:$false -ErrorAction Stop | Out-Null
                            $removedGroups.Add("M365 - $rName")
                            Add-StageLogLine -StageNumber 7 -Tag 'RUNNING' -Message "Removed M365 - $rName"
                        }
                        catch {
                            $uErr = ConvertTo-CleanSingleLine $_.Exception.Message
                            if ($uErr -notmatch '(?i)not a member|does not exist') {
                                $grpWarnings++
                                Add-StageLogLine -StageNumber 7 -Tag 'WARNING' -Message "M365 Group removal warning ($rName): $uErr"
                            }
                        }
                    }
                    elseif ($rType -in @('MailUniversalDistributionGroup', 'MailUniversalSecurityGroup')) {
                        try {
                            Remove-DistributionGroupMember -Identity $rId -Member $TargetEmail -BypassSecurityGroupManagerCheck -Confirm:$false -ErrorAction Stop | Out-Null
                            $removedGroups.Add("DL - $rName")
                            Add-StageLogLine -StageNumber 7 -Tag 'RUNNING' -Message "Removed DL - $rName"
                        }
                        catch {
                            $dErr = ConvertTo-CleanSingleLine $_.Exception.Message
                            if ($dErr -notmatch '(?i)not a member|does not exist|synced|on-premises') {
                                $grpWarnings++
                                Add-StageLogLine -StageNumber 7 -Tag 'WARNING' -Message "DL removal warning ($rName): $dErr"
                            }
                        }
                    }
                }
            }
        }
        catch {
            $grpWarnings++
            Add-StageLogLine -StageNumber 7 -Tag 'WARNING' -Message "Exchange single-pass group cleanup warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }

        if ($grpWarnings -gt 0) {
            Set-OffboardStage -StageNumber 7 -Status 'warning' -Detail "Removed $($removedGroups.Count) group/DL membership(s) with $grpWarnings warning(s)."
        }
        else {
            Set-OffboardStage -StageNumber 7 -Status 'completed' -Detail "Single-pass cleanup removed $($removedGroups.Count) group/DL membership(s)."
        }
    }

    # ==========================================================================
    #  STAGE 8: Auto-Reply, Forwarding & Delegation (<15s)
    # ==========================================================================
    if ($Action -eq 'DeleteMailbox') {
        Set-OffboardStage -StageNumber 8 -Status 'skipped' -Detail 'Not applicable for DeleteMailbox.'
    }
    else {
        $hasFwd  = -not [string]::IsNullOrWhiteSpace($ForwardToAlias)
        $hasDels = ($DelegateAliases -and $DelegateAliases.Count -gt 0)
        $hasOOF  = [bool]$SetAutoReply

        if (-not $hasFwd -and -not $hasDels -and -not $hasOOF) {
            Set-OffboardStage -StageNumber 8 -Status 'skipped' -Detail 'No auto-reply, forwarding, or mailbox delegates requested.'
        }
        else {
            Set-OffboardStage -StageNumber 8 -Status 'running' -Detail 'Validating targets & configuring Auto-Reply, Forwarding & Delegates...'
            $routeWarnings = 0
            $routeNotes = New-Object 'System.Collections.Generic.List[string]'

            # 8a. Forwarding (validate target mailbox in <2s first)
            if ($hasFwd) {
                $fwdEmail = ConvertTo-KeithEmailAddress -AliasOrEmail $ForwardToAlias
                $fwdTarget = $null
                try { $fwdTarget = Get-Recipient -Identity $fwdEmail -ErrorAction Stop } catch {}
                if (-not $fwdTarget) {
                    $routeWarnings++
                    $forwardSummary = "WARNING: '$fwdEmail' not found"
                    Add-StageLogLine -StageNumber 8 -Tag 'WARNING' -Message "Forwarding target '$fwdEmail' not found in Exchange Online (skipped)."
                }
                else {
                    try {
                        Set-Mailbox -Identity $TargetEmail -ForwardingSmtpAddress "smtp:$fwdEmail" -DeliverToMailboxAndForward $true -ErrorAction Stop | Out-Null
                        $forwardSummary = "$fwdEmail (DeliverToMailboxAndForward=True)"
                        $routeNotes.Add("Forward -> $fwdEmail")
                        Add-StageLogLine -StageNumber 8 -Tag 'RUNNING' -Message "Configured forwarding to $fwdEmail (DeliverToMailboxAndForward=True)."
                    }
                    catch {
                        $routeWarnings++
                        $forwardSummary = "WARNING: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
                        Add-StageLogLine -StageNumber 8 -Tag 'WARNING' -Message "Forwarding error ($fwdEmail): $(ConvertTo-CleanSingleLine $_.Exception.Message)"
                    }
                }
            }

            # 8b. Delegates (validate each mailbox in <2s first)
            if ($hasDels) {
                $appliedDels = New-Object 'System.Collections.Generic.List[string]'
                foreach ($delRaw in $DelegateAliases) {
                    if ([string]::IsNullOrWhiteSpace($delRaw)) { continue }
                    $delEmail = ConvertTo-KeithEmailAddress -AliasOrEmail $delRaw
                    $delTarget = $null
                    try { $delTarget = Get-Recipient -Identity $delEmail -ErrorAction Stop } catch {}
                    if (-not $delTarget) {
                        $routeWarnings++
                        Add-StageLogLine -StageNumber 8 -Tag 'WARNING' -Message "Delegate '$delEmail' not found in Exchange Online (skipped)."
                        continue
                    }
                    try {
                        Add-MailboxPermission -Identity $TargetEmail -User $delEmail -AccessRights FullAccess -InheritanceType All -AutoMapping:$true -Confirm:$false -ErrorAction Stop | Out-Null
                        Add-RecipientPermission -Identity $TargetEmail -Trustee $delEmail -AccessRights SendAs -Confirm:$false -ErrorAction Stop | Out-Null
                        $appliedDels.Add($delEmail)
                        Add-StageLogLine -StageNumber 8 -Tag 'RUNNING' -Message "Granted FullAccess (AutoMapping=True) + SendAs to $delEmail."
                    }
                    catch {
                        $dErr = ConvertTo-CleanSingleLine $_.Exception.Message
                        if ($dErr -match '(?i)already has the permission') {
                            $appliedDels.Add($delEmail)
                        }
                        else {
                            $routeWarnings++
                            Add-StageLogLine -StageNumber 8 -Tag 'WARNING' -Message "Delegate permission warning ($delEmail): $dErr"
                        }
                    }
                }
                if ($appliedDels.Count -gt 0) {
                    $delegateSummary = $appliedDels -join ', '
                    $routeNotes.Add("Delegates: $delegateSummary")
                }
            }

            # 8c. Auto-Reply
            if ($hasOOF) {
                $oofHtml = $AutoReplyHtmlPreview
                if ([string]::IsNullOrWhiteSpace($oofHtml)) {
                    if ($UseCustomAutoReply -and -not [string]::IsNullOrWhiteSpace($CustomAutoReply)) {
                        $oofHtml = "<p>$(ConvertTo-HtmlSafe $CustomAutoReply)</p>"
                    }
                    else {
                        $cName  = if ($ReplyContactName) { $ReplyContactName } else { 'KEITH Team' }
                        $cEmail = if ($ReplyContactEmail) { $ReplyContactEmail } elseif ($ReplyContactAlias) { ConvertTo-KeithEmailAddress $ReplyContactAlias } else { 'info@keithteam.com' }
                        $oofHtml = "<p>Thank you for your email. $(ConvertTo-HtmlSafe $EmployeeDisplayName) is no longer with KEITH. Please contact $(ConvertTo-HtmlSafe $cName) at <a href='mailto:$(ConvertTo-HtmlSafe $cEmail)'>$(ConvertTo-HtmlSafe $cEmail)</a> or call our main office at 954.788.3400 for assistance.</p>"
                    }
                }
                try {
                    Set-MailboxAutoReplyConfiguration -Identity $TargetEmail -AutoReplyState Enabled -InternalMessage $oofHtml -ExternalMessage $oofHtml -ExternalAudience All -ErrorAction Stop | Out-Null
                    $appliedReplyHtml = $oofHtml
                    $routeNotes.Add('Auto-Reply Enabled')
                    Add-StageLogLine -StageNumber 8 -Tag 'RUNNING' -Message 'Enabled Internal & External Auto-Reply.'
                }
                catch {
                    $routeWarnings++
                    Add-StageLogLine -StageNumber 8 -Tag 'WARNING' -Message "Auto-Reply warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
                }
            }

            $routeDetail = if ($routeNotes.Count -gt 0) { $routeNotes -join ' | ' } else { 'Routing completed with warnings.' }
            if ($routeWarnings -gt 0) {
                Set-OffboardStage -StageNumber 8 -Status 'warning' -Detail "$routeDetail ($routeWarnings warning(s))."
            }
            else {
                Set-OffboardStage -StageNumber 8 -Status 'completed' -Detail $routeDetail
            }
        }
    }

    # ==========================================================================
    #  STAGE 9: IT Data Hub (Firebase) Move & Verify (users -> terminated_users)
    # ==========================================================================
    $fbOffSummary = 'Skipped (Sync-KeithFirebaseDirectory.ps1 not found).'
    $fbSyncScript = 'C:\PS\Sync-KeithFirebaseDirectory.ps1'
    if ($Action -eq 'CancelScheduled') {
        Set-OffboardStage -StageNumber 9 -Status 'skipped' -Detail 'CancelScheduled request; IT Data Hub unchanged.'
    } elseif (Test-Path -LiteralPath $fbSyncScript -PathType Leaf) {
        Set-OffboardStage -StageNumber 9 -Status 'running' -Detail "Moving $TargetEmail from users -> terminated_users & verifying HTTP 404 delete..."
        try {
            $fbRes = & $fbSyncScript `
                -Action 'Offboard' `
                -Email ([string]$TargetEmail) `
                -DisplayName ([string]$EmployeeDisplayName)
            $fbOffSummary = if ($fbRes -and $fbRes.summary) { [string]$fbRes.summary }
                            elseif ($fbRes -and $fbRes.logs) { ($fbRes.logs -join ' ; ') }
                            else { "Moved $TargetEmail to terminated_users." }
            if ($fbRes -and $fbRes.skipped) {
                Set-OffboardStage -StageNumber 9 -Status 'skipped' -Detail $fbOffSummary
            } elseif ($fbRes -and $fbRes.verified) {
                Set-OffboardStage -StageNumber 9 -Status 'completed' -Detail $fbOffSummary
            } else {
                Set-OffboardStage -StageNumber 9 -Status 'warning' -Detail "Sync warning (non-blocking): $fbOffSummary"
            }
        }
        catch {
            $fbOffSummary = "Non-blocking sync warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
            Set-OffboardStage -StageNumber 9 -Status 'warning' -Detail $fbOffSummary
        }
    } else {
        Set-OffboardStage -StageNumber 9 -Status 'skipped' -Detail $fbOffSummary
    }
    # ==========================================================================
    #  STAGE 10: GAL Hide, Unassign Licenses, Guaranteed IT/DQ Emails & Cache Refresh
    # ==========================================================================
    Set-OffboardStage -StageNumber 10 -Status 'running' -Detail 'Hiding from GAL, stripping licenses & preparing Dynamic Quest report...'
    $stage9Warnings = 0

    # 9a. Hide from GAL & set Office = 'Disabled' (ConvertToShared)
    if ($Action -eq 'ConvertToShared') {
        try {
            Set-Mailbox -Identity $TargetEmail -HiddenFromAddressListsEnabled $true -ErrorAction Stop | Out-Null
            try { Set-User -Identity $TargetEmail -Office 'Disabled' -ErrorAction SilentlyContinue | Out-Null } catch {}
            if ($aadId) {
                try { Update-MgUser -UserId $aadId -OfficeLocation 'Disabled' -ErrorAction SilentlyContinue | Out-Null } catch {}
            }
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Hidden from GAL and Office updated to 'Disabled'."
        }
        catch {
            $stage9Warnings++
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "GAL hide/Office warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }

    # 9b. Strip all M365 licenses via Set-MgUserLicense (log exact freed SKU names)
    if ($aadId -and $Action -eq 'ConvertToShared') {
        try {
            $licDetails = @(Get-MgUserLicenseDetail -UserId $aadId -ErrorAction Stop)
            if ($licDetails.Count -gt 0) {
                $skuIdsToRemove = New-Object 'System.Collections.Generic.List[string]'
                foreach ($ld in $licDetails) {
                    if ($ld.SkuId) {
                        $skuIdsToRemove.Add([string]$ld.SkuId)
                        $skuLabel = if ($ld.SkuPartNumber) { [string]$ld.SkuPartNumber } else { [string]$ld.SkuId }
                        $freedLicenses.Add($skuLabel)
                    }
                }
                if ($skuIdsToRemove.Count -gt 0) {
                    Invoke-KeithTransientRetry -Label 'StripM365Licenses' -Operation {
                        Set-MgUserLicense -UserId $aadId -AddLicenses @() -RemoveLicenses @($skuIdsToRemove.ToArray()) -ErrorAction Stop | Out-Null
                    }
                    Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Unassigned M365 licenses: $($freedLicenses -join ', ')."
                }
            }
            else {
                Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message 'No M365 licenses assigned to strip.'
            }
        }
        catch {
            $stage9Warnings++
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "License removal warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }

    # 9c. Build & save audit files BEFORE sending emails
    $stampNow = (Get-Date).ToString('yyyyMMdd_HHmmss')
    $tsDisplay = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $finalStatePreview = if ($script:HasWarnings -or $stage9Warnings -gt 0) { 'CompletedWithWarnings' } else { 'Completed' }
    $stepSummaryLines = ($script:Steps | ForEach-Object { "  Stage $($_.n)/10 - $($_.label): [$($_.status)] $($_.detail)" }) -join "`r`n"

    $dqTicketBlock = @"
======================================================================
KEITH IT - DYNAMIC QUEST MSP OFFBOARDING HANDOFF LOG
======================================================================
Employee Name       : $EmployeeDisplayName
Email / UPN         : $TargetEmail
Alias               : $CleanAlias
Title / Department  : $(if ($userTitle) { $userTitle } else { 'N/A' }) / $(if ($userDept) { $userDept } else { 'N/A' })
Mailbox Action      : $Action
M365 Cloud Backup   : $M365BackupAction
Freed Licenses      : $(if ($freedLicenses.Count -gt 0) { $freedLicenses -join ', ' } else { 'None' })
Freed Teams Phone   : $(if ($freedPhone) { $freedPhone } else { 'None' })
Forwarding          : $(if ($forwardSummary) { $forwardSummary } else { 'None' })
Delegates           : $(if ($delegateSummary) { $delegateSummary } else { 'None' })
Groups Removed      : $(if ($removedGroups.Count -gt 0) { $removedGroups -join ', ' } else { 'None' })
IT Data Hub         : $(if ($fbOffSummary) { $fbOffSummary } else { 'Skipped / N/A' })
Executed By         : $SubmittedBy
Job ID              : $SafeJobId
Completed At        : $tsDisplay
======================================================================
10-STAGE VERIFIED OUTPUT:
$stepSummaryLines
======================================================================
"@

    $script:JobPayload.dqTicketText = $dqTicketBlock

    # Build clean external report (NO raw Copy-Paste ticket log) + internal IT report (WITH Copy-Paste ticket log)
    $reportParams = @{
        FinalState           = $finalStatePreview
        Department           = $userDept
        JobTitle             = $userTitle
        FreedPhone           = $freedPhone
        FreedLicenses        = @($freedLicenses.ToArray())
        RemovedGroups        = @($removedGroups.ToArray())
        ForwardSummary       = $forwardSummary
        DelegateSummary      = $delegateSummary
        AutoReplyAppliedHtml = $appliedReplyHtml
        DqTicketBlock        = $dqTicketBlock
    }
    $dqExternalHtml = Build-DqOffboardingReportHtml @reportParams -IncludeTicketBlock $false
    $itInternalHtml = Build-DqOffboardingReportHtml @reportParams -IncludeTicketBlock $true

    try {
        [System.IO.File]::AppendAllText($script:OffboardLogPath, "$dqTicketBlock`r`n`r`n", $script:Utf8NoBom)
        $dqTxtPath  = Join-Path $script:LogDir "DQ_TicketOutput_${CleanAlias}_${stampNow}.txt"
        $dqHtmlPath = Join-Path $script:LogDir "OffboardReport_${CleanAlias}_${stampNow}.html"
        Write-AtomicUtf8File -Path $dqTxtPath -Content $dqTicketBlock
        Write-AtomicUtf8File -Path $dqHtmlPath -Content $dqExternalHtml
        Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Saved audit log, $dqTxtPath, and $dqHtmlPath."
    }
    catch {
        $stage9Warnings++
        Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Audit artifact save warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
    }

    # 9d. Send GUARANTEED Emails via Send-KeithResilientMail BEFORE cache refresh
    #     Protected by Kernel-Atomic NTFS Single-Send Deduplication Gate (FileMode.CreateNew)
    $dqCcList = New-Object 'System.Collections.Generic.List[string]'
    foreach ($cc in $script:OffboardDqCcEmails) { $dqCcList.Add($cc) }
    if (Test-IsValidEmailAddress -Address $SubmittedBy) { $dqCcList.Add($SubmittedBy.Trim()) }

    $safeAliasDq   = ($CleanAlias.ToLowerInvariant() -replace '[^a-z0-9._\-]', '')
    $dqSentLock    = Join-Path $script:LocksDir "dq-offboard-sent-$safeAliasDq-$(Get-Date -Format 'yyyyMMdd').lock"
    $dqSent        = $false
    $dqClaimedHere = $false
    $dqAllowedSend = $false
    $claimedAtIso  = (Get-Date).ToString('o')

    if ($ForceResendDqEmail) {
        $dqAllowedSend = $true
        Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message 'ForceResendDqEmail switch enabled; bypassing daily DQ duplicate-send lock.'
    }
    else {
        try {
            $fs = [System.IO.File]::Open($dqSentLock, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
            try {
                $claimJson = ([ordered]@{
                    employee  = $TargetEmail
                    jobId     = $SafeJobId
                    pid       = $PID
                    claimedAt = $claimedAtIso
                    status    = 'sending'
                } | ConvertTo-Json -Depth 5)
                $claimBytes = $script:Utf8NoBom.GetBytes($claimJson)
                $fs.Write($claimBytes, 0, $claimBytes.Length)
                $fs.Flush()
            }
            finally {
                $fs.Dispose()
            }
            $dqClaimedHere = $true
            $dqAllowedSend = $true
        }
        catch [System.IO.IOException] {
            $existingJobId = 'unknown'
            $existingClaimed = 'earlier today'
            try {
                if (Test-Path -LiteralPath $dqSentLock -PathType Leaf) {
                    $existing = ([System.IO.File]::ReadAllText($dqSentLock, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
                    if ($existing.jobId)     { $existingJobId   = [string]$existing.jobId }
                    if ($existing.claimedAt) { $existingClaimed = [string]$existing.claimedAt }
                }
            } catch {}
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "[INFO] Duplicate-send guard blocked a second Dynamic Quest/HR email for $TargetEmail (already sent/claimed today by Job $existingJobId at $existingClaimed)."
            $dqSent = $true
        }
    }

    if ($dqAllowedSend) {
        try {
            $dqRes = Send-KeithResilientMail `
                -ToAddresses @($script:DqRecipientEmail) `
                -CcAddresses @($dqCcList.ToArray()) `
                -Subject "[KEITH Offboarding Completed] $EmployeeDisplayName ($TargetEmail) - Action Required: KnowBe4 / INKY / Cloud Backup" `
                -HtmlBody $dqExternalHtml

            if ($dqRes.sent) {
                $dqSent = $true
                $sentMeta = [ordered]@{
                    employee  = $TargetEmail
                    jobId     = $SafeJobId
                    pid       = $PID
                    claimedAt = $claimedAtIso
                    status    = 'sent'
                    sentAt    = (Get-Date).ToString('o')
                }
                try { Write-AtomicUtf8File -Path $dqSentLock -Content (ConvertTo-Json -InputObject $sentMeta -Depth 5) } catch {}
                Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Sent Dynamic Quest report to $($script:DqRecipientEmail) (CC: $($dqRes.cc -join ', '))."
            }
            elseif ($dqRes.timedOut) {
                $stage9Warnings++
                # Keep $dqSentLock intact so no duplicate email can be sent!
                Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message '[WARNING] Graph sendMail timed out after 60s; retry suppressed to prevent duplicate email delivery'
            }
            else {
                $stage9Warnings++
                Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Dynamic Quest email warning: $($dqRes.error)"
                # ONLY release $dqSentLock on confirmed pre-delivery failure (0 messages accepted by Graph)
                if ($dqClaimedHere -and [bool]$dqRes.preDeliveryError -and (Test-Path -LiteralPath $dqSentLock -PathType Leaf)) {
                    try { Remove-Item -LiteralPath $dqSentLock -Force -ErrorAction SilentlyContinue } catch {}
                }
            }
        }
        catch {
            $stage9Warnings++
            $dqErrMsg = ConvertTo-CleanSingleLine $_.Exception.Message
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Dynamic Quest email warning: $dqErrMsg"
            # Do NOT delete $dqSentLock unless confirmed pre-delivery error (never on timeout/ambiguous I/O)
            if ($dqClaimedHere -and ($dqErrMsg -match '(?i)OAuth2 token error|No valid ToAddresses|Missing certificate') -and (Test-Path -LiteralPath $dqSentLock -PathType Leaf)) {
                try { Remove-Item -LiteralPath $dqSentLock -Force -ErrorAction SilentlyContinue } catch {}
            }
        }
    }

    try {
        $itRes = Send-KeithResilientMail `
            -ToAddresses $script:InternalItEmails `
            -CcAddresses @() `
            -Subject "[KEITH Internal IT] Offboarding Summary - $EmployeeDisplayName ($TargetEmail)" `
            -HtmlBody $itInternalHtml
        if ($itRes.sent) {
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Sent internal IT offboarding summary to $($itRes.to -join ', ')."
        }
        elseif ($itRes.timedOut) {
            $stage9Warnings++
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message '[WARNING] Internal IT Graph sendMail timed out after 60s; retry suppressed to prevent duplicate email delivery'
        }
        else {
            $stage9Warnings++
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Internal IT summary email warning: $($itRes.error)"
        }
    }
    catch {
        $stage9Warnings++
        Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Internal IT summary email warning: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
    }

    $teamsHelperPath = 'C:\PS\Keith-LifecycleTeams.ps1'
    if ($Action -ne 'CancelScheduled' -and (Test-Path -LiteralPath $teamsHelperPath -PathType Leaf)) {
        try {
            . $teamsHelperPath
            $offFacts = @(
                @{ title = 'Employee';               value = "$EmployeeDisplayName ($TargetEmail)" }
                @{ title = 'Mailbox Action';         value = "$Action (Backup: $M365BackupAction)" }
                @{ title = 'Freed Licenses';         value = $(if ($freedLicenses.Count -gt 0) { $freedLicenses -join ', ' } else { 'None' }) }
                @{ title = 'Freed Teams Phone';      value = $(if ($freedPhone) { $freedPhone } else { 'None' }) }
                @{ title = 'IT Data Hub (Firebase)'; value = $(if ($fbOffSummary) { $fbOffSummary } else { 'Skipped / N/A' }) }
            )
            Send-KeithLifecycleTeamsCard `
                -Title "Offboarding Completed: $EmployeeDisplayName" `
                -Subtitle "Job $SafeJobId | Executed by $SubmittedBy" `
                -Color $(if ($script:HasWarnings -or $stage9Warnings -gt 0) { 'Warning' } else { 'Good' }) `
                -Facts $offFacts `
                -ActionUrl "https://keith-dc01:8765/?tab=it-history" `
                -ActionLabel "View Audit Ledger" | Out-Null
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message 'Posted Offboarding Verified Summary card to Teams channel.'
        }
        catch {
            Add-StageLogLine -StageNumber 10 -Tag 'WARNING' -Message "Teams card warning (non-blocking): $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }
    # Mark dqEmailSent immediately BEFORE cache refresh so IT sees email confirmation right away
    $script:JobPayload.dqEmailSent = $dqSent
    Set-OffboardStage -StageNumber 10 -Status 'running' -Detail "DQ & IT emails sent (dqEmailSent=$dqSent); refreshing local portal caches..." -NoLogLine

    # 9e. Refresh local portal caches AFTER emails are already sent
    if (Test-Path -LiteralPath $script:ExportUsersScript -PathType Leaf) {
        try {
            & $script:ExportUsersScript | Out-Null
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message 'Refreshed C:\PS\users.json via Export-KeithUsers.ps1.'
        }
        catch {
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Export-KeithUsers note: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }
    if (Test-Path -LiteralPath $script:ExportOnboardOptionsScript -PathType Leaf) {
        try {
            & $script:ExportOnboardOptionsScript | Out-Null
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message 'Refreshed C:\PS\onboard-options.json via Export-KeithOnboardOptions.ps1.'
        }
        catch {
            Add-StageLogLine -StageNumber 10 -Tag 'RUNNING' -Message "Export-KeithOnboardOptions note: $(ConvertTo-CleanSingleLine $_.Exception.Message)"
        }
    }

    $finalState = if ($script:HasWarnings -or $stage9Warnings -gt 0) { 'CompletedWithWarnings' } else { 'Completed' }
    $doneIso    = (Get-Date).ToUniversalTime().ToString('o')
    $licSummary = if ($freedLicenses.Count -gt 0) { "Licenses freed: $($freedLicenses -join ', ')" } else { 'No licenses to strip' }
    $stage9Msg  = "GAL hidden, $licSummary, DQ/IT emails sent=$dqSent, caches refreshed."

    if ($stage9Warnings -gt 0) {
        Set-OffboardStage -StageNumber 10 -Status 'warning' -Detail $stage9Msg
    }
    else {
        Set-OffboardStage -StageNumber 10 -Status 'completed' -Detail $stage9Msg
    }

    $script:JobPayload.status       = 'completed'
    $script:JobPayload.state        = $finalState
    $script:JobPayload.completedAt  = $doneIso
    $script:JobPayload.currentStage = if ($finalState -eq 'Completed') { 'Offboarding Completed' } else { 'Offboarding Completed with Warnings' }
    Save-OffboardJobStatus
}
catch {
    $errMsg    = ConvertTo-CleanSingleLine $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($errMsg)) { $errMsg = 'Offboarding failed with an unexpected error.' }
    $failIso   = (Get-Date).ToUniversalTime().ToString('o')
    $failStage = $script:Steps[$script:CurrentStageN - 1]
    $failLabel = "Stage $($failStage.n)/10 - $($failStage.label)"

    # 1. Immediately mark job failed atomically so UI turns red within 3 seconds
    $script:JobPayload.status      = 'failed'
    $script:JobPayload.state       = 'Failed'
    $script:JobPayload.error       = $errMsg
    $script:JobPayload.completedAt = $failIso
    Set-OffboardStage -StageNumber $script:CurrentStageN -Status 'failed' -Detail $errMsg

    # 2. Send immediate crash alert email via fresh-token Send-KeithResilientMail (skip if duplicate lockout)
    if (-not $duplicateExecBlocked) {
        try {
            $alertHtml = Build-CrashAlertEmailHtml `
                -FailedStageLabel $failLabel `
                -ErrorMessage $errMsg `
                -LogLines @($script:LinesBuffer.ToArray())

            $null = Send-KeithResilientMail `
                -ToAddresses $script:CrashAlertEmails `
                -CcAddresses @() `
                -Subject "[KEITH Offboarding FAILED] $EmployeeDisplayName ($CleanAlias)" `
                -HtmlBody $alertHtml
        } catch {}
    }

    throw
}
finally {
    if ($ownedActiveLock -and $activeLockPath -and (Test-Path -LiteralPath $activeLockPath -PathType Leaf)) {
        try {
            $curLock = ([System.IO.File]::ReadAllText($activeLockPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
            if ($curLock -and ([int]$curLock.pid -eq $PID)) {
                Remove-Item -LiteralPath $activeLockPath -Force -ErrorAction SilentlyContinue
            }
        } catch {}
    }
    if ($exoConnected)   { try { Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue | Out-Null } catch {} }
    if ($teamsConnected) { try { Disconnect-MicrosoftTeams -ErrorAction SilentlyContinue | Out-Null } catch {} }
    if ($mgConnected)    { try { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null } catch {} }
}
