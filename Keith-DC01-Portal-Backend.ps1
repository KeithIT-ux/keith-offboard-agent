<#
.SYNOPSIS
    KEITH People & Access Portal - Backend Route Handlers & Helpers for Keith-DC01 (:8765)

.DESCRIPTION
    Modular PowerShell HTTP route handlers and automation helpers designed to be dot-sourced into
    C:\PS\Start-KeithOffboardWebhook.ps1 on Keith-DC01 (or run standalone with -Listen for testing).

    Implements:
      - GET  /api/check-alias           (Rule 1: jdoe -> Rule 2: johnd AD/Entra/EXO collision detection)
      - GET  /api/validate-alias        (Parity alias to /api/check-alias)
      - GET  /api/submissions           (Role-filtered ledger from C:\PS\Logs\submissions.json; HR redacted)
      - POST /api/submissions           (Records IT Offboarding entries into C:\PS\Logs\submissions.json)
      - POST /api/onboard/hr-submit     (Saves HR Part 1 handoff -> Emails IT@keithteam.com -> Teams @mention card)
      - PATCH /api/onboard/hr-edit      (Updates SentForIT HR handoff prior to IT Part 2 completion)
      - POST /api/onboard/it-complete   (Executes Dry-Run or Live AD/Entra/M365 provisioning + DQ HTML email)
      - Get-KeithFilteredNoMfaStagingUsers (Filters No MFA group 84a89bcb-0a34-43f8-abba-1bedd3429b7a,
                                            permanently excluding KB4Admin, KnowBe4, Crew 01-24, Rooms, Service accts)

.NOTES
    All colors strictly adhere to official KEITH Pantone hex tokens:
      Primary Green : #327864
      Primary Grey  : #4C4256
      KEITH Coral   : #FC8473
      KEITH Blue    : #536E83
      Turquoise     : #A0DDCF

    SECURITY & PRIVACY RULES:
      1. Onboarding Completion emails to Dynamic Quest (helpdesk@dynamicquest.com) CC ONLY internal IT
         (IT@keithteam.com, denglish@keithteam.com, amorales@keithteam.com, dbrown@keithteam.com). Never HR.
      2. HR users (nconnors, jwerthaiser, rmagee) never see Offboarding records, Dry-Run simulations,
         temp passwords, Teams phone numbers, target OUs, or raw technical logs in /api/submissions.
      3. KB4Admin (kb4admin@keithteam.com / KnowBe4) is permanently excluded from No-MFA staging lists.
#>

[CmdletBinding()]
param(
    [switch]$Listen,
    [int]$Port = 8765,
    [string]$SubmissionsPath = 'C:\PS\Logs\submissions.json',
    [string]$PortalBaseUrl = 'https://keith-dc01:8765',
    [string]$TeamsWebhookUrl = '',
    [string]$TenantId = '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21',
    [string]$ClientId = 'f08253c0-3d62-48bd-941d-dd11a5f21188',
    [string]$DistPath = 'C:\PS\dist'
)

$ErrorActionPreference = 'Stop'

# Force TLS 1.2+ and lift .NET 4.x's 2-connection-per-host cap so async Graph/Teams calls never starve sockets
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    [System.Net.ServicePointManager]::DefaultConnectionLimit = 32
    [System.Net.ServicePointManager]::Expect100Continue = $false
} catch {}

# ==============================================================================
#  Portal Constants & Allowlists
# ==============================================================================

$script:DefaultTeamsWebhookUrl = 'https://default0be9ed4346404eb0a1c9df1d79ec0b.21.environment.api.powerplatform.com:443/powerautomate/automations/direct/cu/02/workflows/85e786c9fcf94aac9efd33d6a473a983/triggers/manual/paths/invoke?api-version=1'
$script:ResolvedTeamsWebhookUrl = if (-not [string]::IsNullOrWhiteSpace($TeamsWebhookUrl)) {
    $TeamsWebhookUrl.Trim()
} elseif (-not [string]::IsNullOrWhiteSpace($env:TEAMS_ONBOARDING_WEBHOOK_URL)) {
    $env:TEAMS_ONBOARDING_WEBHOOK_URL.Trim()
} else {
    $script:DefaultTeamsWebhookUrl
}

$script:KeithConfig = @{
    TenantId             = $TenantId
    ClientId             = $ClientId
    Domain               = 'keithteam.com'
    SubmissionsPath      = $SubmissionsPath
    DistPath             = $DistPath
    PortalBaseUrl        = 'https://keith-dc01:8765'
    NoMfaGroupId         = '84a89bcb-0a34-43f8-abba-1bedd3429b7a'
    StandardUsersOu      = 'OU=Users (Sync),OU=KAAI,DC=kaai,DC=local'
    Kb4ExclusionUsersOu  = 'OU=KB4 Exclusions,OU=Users (Sync),OU=KAAI,DC=kaai,DC=local'
    DuoUsersGroupName    = 'DUO Users'
    DefaultMailSender           = 'IT@keithteam.com'
    DqRecipientEmail            = 'helpdesk@dynamicquest.com'
    TeamsWebhookUrl             = $script:ResolvedTeamsWebhookUrl
    FlowScope                   = 'https://service.flow.microsoft.com//.default'
    GraphScope                  = 'https://graph.microsoft.com/.default'
    CalendarOptionalLeadersPath = 'C:\PS\calendar-optional-leaders.json'
    ProtectedOfficePhonesPath   = 'C:\PS\protected-office-phones.json'
    OnboardOptionsPath          = 'C:\PS\onboard-options.json'
    ListenerLogPath             = 'C:\PS\Logs\portal-listener.log'
    DirectoryCachePath          = 'C:\PS\directory-cache.json'
    CertThumbprints      = @(
        '0E673ED21A53BA27FFC1691772AD84823E0F2E0C'
        '4D29BAC84723D2F955A5070DE0A07C427186C90E'
    )
    HrAllowlist          = @(
        'nconnors@keithteam.com'
        'jwerthaiser@keithteam.com'
        'rmagee@keithteam.com'
    )
    ItAllowlist          = @(
        'denglish@keithteam.com'
        'amorales@keithteam.com'
        'dbrown@keithteam.com'
        'it@keithteam.com'
    )
    OnboardItCcEmails    = @(
        'IT@keithteam.com'
        'denglish@keithteam.com'
        'amorales@keithteam.com'
        'dbrown@keithteam.com'
    )
    OffboardDqCcEmails   = @(
        'IT@keithteam.com'
        'denglish@keithteam.com'
        'amorales@keithteam.com'
        'nconnors@keithteam.com'
        'rmagee@keithteam.com'
        'jwerthaiser@keithteam.com'
    )
    Palette              = @{
        Green     = '#327864'
        Grey      = '#4C4256'
        Coral     = '#FC8473'
        Blue      = '#536E83'
        Turquoise = '#A0DDCF'
        Canvas    = '#F8FAFC'
    }
}

$script:LedgerMutexName = 'Global\KeithPortalSubmissionsLedgerMutex'
$script:KeithTokenCache = @{}
$script:KeithBgNotificationHandles = New-Object 'System.Collections.Generic.List[object]'
$script:KeithBgRunspacePool = $null
$script:KeithDirCacheState = @{ loadedAt = [DateTimeOffset]::MinValue; emails = $null }

function Write-KeithBackendLog {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $logPath = $script:KeithConfig.ListenerLogPath
    if ([string]::IsNullOrWhiteSpace($logPath)) { return }
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
    $line = "[$ts] [PID $PID] [$Level] $Message"
    try {
        $dir = Split-Path -Path $logPath -Parent
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force -ErrorAction SilentlyContinue | Out-Null
        }
        [System.IO.File]::AppendAllText($logPath, "$line`r`n", [System.Text.UTF8Encoding]::new($false))
    } catch {}
}

function Get-KeithCachedDirectoryEmails {
    $cachePath = $script:KeithConfig.DirectoryCachePath
    if ([string]::IsNullOrWhiteSpace($cachePath) -or -not (Test-Path -LiteralPath $cachePath -PathType Leaf)) {
        return $null
    }
    $now = [DateTimeOffset]::UtcNow
    if ($null -ne $script:KeithDirCacheState.emails -and ($now - $script:KeithDirCacheState.loadedAt).TotalMinutes -lt 5) {
        return $script:KeithDirCacheState.emails
    }
    $map = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    try {
        $raw = [System.IO.File]::ReadAllText($cachePath, [System.Text.Encoding]::UTF8)
        if (-not [string]::IsNullOrWhiteSpace($raw)) {
            $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
            $items = if ($parsed -is [System.Array]) { $parsed } elseif ($parsed.users) { @($parsed.users) } elseif ($parsed.value) { @($parsed.value) } else { @() }
            foreach ($u in $items) {
                if ($null -eq $u) { continue }
                $dn = Get-KeithFirstString @($u.displayName, $u.DisplayName, $u.name, $u.mail)
                foreach ($cand in @($u.mail, $u.userPrincipalName, $u.email)) {
                    $em = ([string]$cand).Trim().ToLowerInvariant()
                    if ($em -and -not $map.ContainsKey($em)) { $map[$em] = $dn }
                }
                if ($u.alias) {
                    $alEm = "$([string]$u.alias).Trim().ToLowerInvariant()@$($script:KeithConfig.Domain)"
                    if (-not $map.ContainsKey($alEm)) { $map[$alEm] = $dn }
                }
            }
        }
    } catch {}
    $script:KeithDirCacheState.loadedAt = $now
    $script:KeithDirCacheState.emails   = $map
    return $map
}

$script:DefaultCalendarRequiredAttendees = @(
    [ordered]@{ email = 'IT@keithteam.com';          name = 'KEITH IT';        source = 'DefaultRequired' }
    [ordered]@{ email = 'denglish@keithteam.com';    name = 'Doyle English';   source = 'DefaultRequired' }
    [ordered]@{ email = 'amorales@keithteam.com';    name = 'Alexis Morales';  source = 'DefaultRequired' }
    [ordered]@{ email = 'nconnors@keithteam.com';    name = 'Nicole Connors';  source = 'DefaultRequired' }
    [ordered]@{ email = 'rmagee@keithteam.com';      name = 'Rori Magee';      source = 'DefaultRequired' }
    [ordered]@{ email = 'jwerthaiser@keithteam.com'; name = 'Julia Werthaiser'; source = 'DefaultRequired' }
    [ordered]@{ email = 'ldintelman@keithteam.com';  name = 'Liza Dintelman';  source = 'DefaultRequired' }
)

$script:DefaultCalendarOptionalLeaders = @(
    [ordered]@{ email = 'alazowick@keithteam.com';     name = 'Alex Lazowick';         title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'bmerritt@keithteam.com';      name = 'Bryan Merritt';         title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'DKeith@keithteam.com';        name = 'Dodie Keith-Lazowick';  title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'Elizabeth@KEITHteam.com';     name = 'Elizabeth Underwood';   title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'gchavarria@keithteam.com';    name = 'Greg Chavarria';        title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'ltreviranus@keithteam.com';   name = 'Lori Treviranus';       title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'mmeyers@keithteam.com';       name = 'Michael H. Meyers';     title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'MVonderMeulen@keithteam.com'; name = 'Michael Vonder Meulen'; title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'pweinberg@keithteam.com';     name = 'Paul Weinberg';         title = 'Leadership'; source = 'Baseline' }
    [ordered]@{ email = 'vherrera@keithteam.com';      name = 'Victor H. Herrera';     title = 'Leadership'; source = 'Baseline' }
)

function ConvertTo-KeithBase64Url {
    param([Parameter(Mandatory)][byte[]]$Bytes)
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-KeithOAuth2ClientCredentialsToken {
    <#
    .SYNOPSIS
        Acquires an Entra ID OAuth2 client_credentials token with scope-aware credential routing:
          - Microsoft Graph (*graph.microsoft.com*): Uses Keith Onboarding-Offboarding Script
            (f08253c0-3d62-48bd-941d-dd11a5f21188) X.509 machine certificate (0E673ED21A53BA27FFC1691772AD84823E0F2E0C /
            C:\PS\KeithScriptCert.XML) via managed RSACertificateExtensions::GetRSAPrivateKey RS256 JWT assertion.
            Never uses webhook-secret.txt, CspParameters(24), or Microsoft.Identity.Client reflection.
          - Power Automate (*service.flow.microsoft.com*): Prioritizes C:\PS\webhook-secret.txt (SecretFileJSON),
            which is proven to return HTTP 202 for Teams webhook notifications.
    #>
    param(
        [string]$Scope = $script:KeithConfig.FlowScope,
        [string]$TenantId = $script:KeithConfig.TenantId,
        [string]$ClientId = $script:KeithConfig.ClientId
    )

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch {}

    if ($script:KeithTokenCache.ContainsKey($Scope)) {
        $cached = $script:KeithTokenCache[$Scope]
        if ($cached.expiresAt -gt ([DateTimeOffset]::UtcNow.AddMinutes(5))) {
            return $cached
        }
    }

    $isGraphScope  = ($Scope -like '*graph.microsoft.com*')
    $tokenUrl      = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/token"
    $attemptErrors = New-Object System.Collections.Generic.List[string]

    # Helper scriptblock: Managed RSACertificateExtensions X.509 JWT client assertion (zero CspParameters / MSAL reflection)
    $tryCertAssertion = {
        param([string]$TargetClientId, [string]$TargetTenantId, [string]$TargetScope)

        $certCid = if (-not [string]::IsNullOrWhiteSpace($TargetClientId)) { $TargetClientId.Trim() } else { 'f08253c0-3d62-48bd-941d-dd11a5f21188' }
        $certTid = if (-not [string]::IsNullOrWhiteSpace($TargetTenantId)) { $TargetTenantId.Trim() } else { '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21' }

        $certThumbList = New-Object System.Collections.Generic.List[string]
        foreach ($tp in $script:KeithConfig.CertThumbprints) {
            $tpClean = ([string]$tp).Trim().ToUpperInvariant()
            if ($tpClean -and -not $certThumbList.Contains($tpClean)) { $certThumbList.Add($tpClean) }
        }

        $certXmlPath = 'C:\PS\KeithScriptCert.XML'
        if (Test-Path -LiteralPath $certXmlPath -PathType Leaf) {
            try {
                $xmlCfg = Import-Clixml -Path $certXmlPath -ErrorAction Stop
                if ($xmlCfg.thumbprint) {
                    $xmlTp = ([string]$xmlCfg.thumbprint).Trim().ToUpperInvariant()
                    if ($xmlTp) {
                        if ($certThumbList.Contains($xmlTp)) { [void]$certThumbList.Remove($xmlTp) }
                        $certThumbList.Insert(0, $xmlTp)
                    }
                }
                if ($xmlCfg.clientID -and -not [string]::IsNullOrWhiteSpace([string]$xmlCfg.clientID)) {
                    $certCid = ([string]$xmlCfg.clientID).Trim()
                }
                if ($xmlCfg.tenantID -and -not [string]::IsNullOrWhiteSpace([string]$xmlCfg.tenantID)) {
                    $certTid = ([string]$xmlCfg.tenantID).Trim()
                }
            }
            catch {
                $attemptErrors.Add("KeithScriptCert.XML: $($_.Exception.Message)")
            }
        }

        $certTokenUrl = "https://login.microsoftonline.com/$certTid/oauth2/v2.0/token"

        # Prefer LocalMachine\My exact thumbprint order (0E673ED21A53BA27FFC1691772AD84823E0F2E0C first), then subject fallback
        $allCerts = @(Get-ChildItem -Path 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue | Where-Object { $_.HasPrivateKey })
        $cert = $null
        foreach ($wantTp in $certThumbList) {
            $cert = $allCerts | Where-Object { $_.Thumbprint -ieq $wantTp } | Select-Object -First 1
            if ($cert) { break }
        }
        if (-not $cert) {
            $cert = $allCerts | Where-Object { $_.Subject -match 'KEITH-DC01-Offboard|Keith Onboarding' } | Select-Object -First 1
        }

        if (-not $cert) {
            $attemptErrors.Add("No cert matching [$($certThumbList -join ', ')] with HasPrivateKey=True in LocalMachine\My or CurrentUser\My.")
            return $null
        }

        $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        $x5t = ConvertTo-KeithBase64Url -Bytes ($cert.GetCertHash())
        $hdrJson = (@{ alg = 'RS256'; typ = 'JWT'; x5t = $x5t } | ConvertTo-Json -Compress)
        $payJson = (@{
            aud = $certTokenUrl
            iss = $certCid
            sub = $certCid
            jti = [guid]::NewGuid().ToString()
            nbf = $nowSec - 60
            exp = $nowSec + 600
        } | ConvertTo-Json -Compress)

        $signingInput = "$(ConvertTo-KeithBase64Url ([System.Text.Encoding]::UTF8.GetBytes($hdrJson))).$(ConvertTo-KeithBase64Url ([System.Text.Encoding]::UTF8.GetBytes($payJson)))"
        $inputBytes = [System.Text.Encoding]::UTF8.GetBytes($signingInput)
        $sigBytes = $null

        try {
            Add-Type -AssemblyName System.Core -ErrorAction SilentlyContinue
            $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
            if ($rsa) {
                $sigBytes = $rsa.SignData($inputBytes, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
            }
            else {
                $attemptErrors.Add("Cert-CNG($($cert.Thumbprint)): GetRSAPrivateKey returned null.")
            }
        }
        catch {
            $attemptErrors.Add("Cert-CNG($($cert.Thumbprint)): $($_.Exception.Message)")
        }

        if ($sigBytes) {
            try {
                $jwt = "$signingInput.$(ConvertTo-KeithBase64Url $sigBytes)"
                $resp = Invoke-RestMethod -Method POST -Uri $certTokenUrl -Body @{
                    client_id             = $certCid
                    scope                 = $TargetScope
                    grant_type            = 'client_credentials'
                    client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
                    client_assertion      = $jwt
                } -TimeoutSec 10 -ErrorAction Stop

                $entry = @{
                    accessToken = [string]$resp.access_token
                    expiresAt   = [DateTimeOffset]::UtcNow.AddSeconds([int]($resp.expires_in))
                    source      = "Certificate:$($cert.Thumbprint)"
                    clientId    = $certCid
                }
                $script:KeithTokenCache[$TargetScope] = $entry
                return $entry
            }
            catch {
                $attemptErrors.Add("CertJWT-TokenPost($certCid): $($_.Exception.Message)")
            }
        }
        return $null
    }

    # ROUTE A: Microsoft Graph (*graph.microsoft.com*) -> Keith Onboarding-Offboarding Script Certificate FIRST (NEVER webhook-secret.txt)
    if ($isGraphScope) {
        $certEntry = & $tryCertAssertion $ClientId $TenantId $Scope
        if ($certEntry) { return $certEntry }
        throw "Unable to acquire Microsoft Graph OAuth2 certificate token for scope '$Scope': $($attemptErrors -join ' | ')"
    }

    # ROUTE B: Power Automate (*service.flow.microsoft.com*) -> Strategy 1: ACL-locked C:\PS\webhook-secret.txt (proven HTTP 202)
    $rawSecretContent = $null
    $secretFile = 'C:\PS\webhook-secret.txt'
    if (Test-Path -LiteralPath $secretFile -PathType Leaf) {
        try {
            $rawSecretContent = (Get-Content -LiteralPath $secretFile -Raw -Encoding UTF8 -ErrorAction Stop).Trim()
        }
        catch {
            $attemptErrors.Add("ReadSecretFile: $($_.Exception.Message)")
        }
    }
    if ([string]::IsNullOrWhiteSpace($rawSecretContent)) {
        $rawSecretContent = @($env:ENTRA_CLIENT_SECRET, $env:M365_CLIENT_SECRET, $env:AZURE_CLIENT_SECRET) |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            Select-Object -First 1
    }

    $secretTargets = New-Object System.Collections.Generic.List[object]
    if (-not [string]::IsNullOrWhiteSpace($rawSecretContent)) {
        if ($rawSecretContent.StartsWith('{')) {
            try {
                $sj = $rawSecretContent | ConvertFrom-Json -ErrorAction Stop
                $sCid = if ($sj.clientId) { [string]$sj.clientId } else { $ClientId }
                $sTid = if ($sj.tenantId) { [string]$sj.tenantId } else { $TenantId }
                $sVal = if ($sj.clientSecret) { [string]$sj.clientSecret } else { [string]$sj.secret }
                if ($sVal) {
                    $secretTargets.Add([pscustomobject]@{ ClientId = $sCid.Trim(); TenantId = $sTid.Trim(); Secret = $sVal.Trim(); Label = 'SecretFileJSON' })
                }
            }
            catch {
                $attemptErrors.Add("ParseSecretJSON: $($_.Exception.Message)")
            }
        }
        elseif ($rawSecretContent -match '^([0-9a-fA-F-]{36}):(.+)$') {
            $secretTargets.Add([pscustomobject]@{ ClientId = $Matches[1].Trim(); TenantId = $TenantId; Secret = $Matches[2].Trim(); Label = 'SecretFilePair' })
        }
        else {
            if (-not [string]::IsNullOrWhiteSpace($env:M365_CLIENT_ID)) {
                $secretTargets.Add([pscustomobject]@{ ClientId = $env:M365_CLIENT_ID.Trim(); TenantId = $TenantId; Secret = $rawSecretContent; Label = 'EnvClientSecret' })
            }
            else {
                $secretTargets.Add([pscustomobject]@{ ClientId = $ClientId; TenantId = $TenantId; Secret = $rawSecretContent; Label = 'RawSecretPrimary' })
                $secretTargets.Add([pscustomobject]@{ ClientId = '81efb7bc-8df1-432e-838e-5b544033c944'; TenantId = $TenantId; Secret = $rawSecretContent; Label = 'RawSecretKV' })
            }
        }
    }

    foreach ($st in $secretTargets) {
        try {
            $tUrl = "https://login.microsoftonline.com/$($st.TenantId)/oauth2/v2.0/token"
            $resp = Invoke-RestMethod -Method POST -Uri $tUrl -Body @{
                client_id     = $st.ClientId
                client_secret = $st.Secret
                scope         = $Scope
                grant_type    = 'client_credentials'
            } -TimeoutSec 10 -ErrorAction Stop

            $entry = @{
                accessToken = [string]$resp.access_token
                expiresAt   = [DateTimeOffset]::UtcNow.AddSeconds([int]($resp.expires_in))
                source      = $st.Label
            }
            $script:KeithTokenCache[$Scope] = $entry
            return $entry
        }
        catch {
            $attemptErrors.Add("$($st.Label)($($st.ClientId)): $($_.Exception.Message)")
        }
    }

    # Strategy 2 (Fallback for non-Graph scopes): X.509 Certificate Assertion
    $certEntryFallback = & $tryCertAssertion $ClientId $TenantId $Scope
    if ($certEntryFallback) { return $certEntryFallback }

    # Strategy 3 (Workstation dev fallback): Azure Key Vault via az CLI
    if (Get-Command az -ErrorAction SilentlyContinue) {
        try {
            $kvCid = (az keyvault secret show --vault-name keith-procurement-kv --name m365-client-id --query value -o tsv 2>$null)
            $kvSec = (az keyvault secret show --vault-name keith-procurement-kv --name m365-client-secret --query value -o tsv 2>$null)
            if (-not [string]::IsNullOrWhiteSpace($kvCid) -and -not [string]::IsNullOrWhiteSpace($kvSec)) {
                $resp = Invoke-RestMethod -Method POST -Uri $tokenUrl -Body @{
                    client_id     = $kvCid.Trim()
                    client_secret = $kvSec.Trim()
                    scope         = $Scope
                    grant_type    = 'client_credentials'
                } -TimeoutSec 10 -ErrorAction Stop

                $entry = @{
                    accessToken = [string]$resp.access_token
                    expiresAt   = [DateTimeOffset]::UtcNow.AddSeconds([int]($resp.expires_in))
                    source      = 'AzureKeyVault'
                }
                $script:KeithTokenCache[$Scope] = $entry
                return $entry
            }
        }
        catch {
            $attemptErrors.Add("AzureKeyVault: $($_.Exception.Message)")
        }
    }

    throw "Unable to acquire OAuth2 token for scope '$Scope': $($attemptErrors -join ' | ')"
}

# ==============================================================================
#  String, Role & Exclusion Helpers
# ==============================================================================

function ConvertTo-KeithHtmlEncoded {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Get-KeithFirstString {
    <#
    .SYNOPSIS
        Windows PowerShell 5.1-safe fallback helper replacing the PS 7 null-coalescing operator.
    #>
    param([object[]]$Values)
    foreach ($val in $Values) {
        if ($null -ne $val) {
            $s = [string]$val
            if (-not [string]::IsNullOrWhiteSpace($s)) { return $s }
        }
    }
    return ''
}

function ConvertTo-KeithSanitizedAliasToken {
    <#
    .SYNOPSIS
        Strips spaces, apostrophes, hyphens, and non-alphanumeric characters for AD/Email aliases.
    #>
    param([AllowNull()][string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    return ([regex]::Replace($Value, '[^a-zA-Z0-9]', '')).ToLowerInvariant()
}

function Get-KeithRequestedMobileEquipment {
    <#
    .SYNOPSIS
        Returns non-"Not Applicable" mobile hardware items requested in hrData.otherEquipment.
    #>
    param([AllowNull()]$HrData)

    $items = New-Object System.Collections.Generic.List[string]
    if (-not $HrData -or -not $HrData.otherEquipment) { return ,([string[]]@()) }
    $otherText = if ($HrData.otherEquipmentText) { ([string]$HrData.otherEquipmentText).Trim() } else { '' }
    foreach ($raw in @($HrData.otherEquipment)) {
        if ($null -eq $raw) { continue }
        $label = ([string]$raw).Trim()
        if ([string]::IsNullOrWhiteSpace($label) -or $label -ieq 'Not Applicable') { continue }
        if ($label -ieq 'Other' -and $otherText) {
            $items.Add("Other ($otherText)")
        } else {
            $items.Add($label)
        }
    }
    return ,([string[]]$items.ToArray())
}

function ConvertTo-KeithSanitizedMobileDevices {
    <#
    .SYNOPSIS
        Sanitizes IT-entered mobile/cellular device asset records before persisting to submissions.json.
    #>
    param([AllowNull()][object[]]$Devices)

    $allowedTypes = @('Phone', 'Tablet', 'Hot Spot', 'Other')
    $list = New-Object 'System.Collections.Generic.List[object]'
    if (-not $Devices) { return ,([object[]]@()) }

    foreach ($d in @($Devices)) {
        if ($null -eq $d) { continue }
        $rawType = Get-KeithFirstString @($d.deviceType, 'Other')
        $cleanType = if ($allowedTypes -contains $rawType) { $rawType } else { 'Other' }
        $list.Add([ordered]@{
            deviceType   = $cleanType
            phoneNumber  = (Get-KeithFirstString @($d.phoneNumber)).Trim()
            simNumber    = (Get-KeithFirstString @($d.simNumber)).Trim()
            imei         = (Get-KeithFirstString @($d.imei)).Trim()
            manufacturer = (Get-KeithFirstString @($d.manufacturer)).Trim()
            model        = (Get-KeithFirstString @($d.model)).Trim()
        })
    }
    return ,([object[]]$list.ToArray())
}

function Get-KeithPortalRole {
    <#
    .SYNOPSIS
        Resolves the strict server-side role ('IT', 'HR', or 'Unauthorized') from caller email headers.
    #>
    param(
        [AllowNull()][string]$CallerEmail,
        [AllowNull()][string]$RequestedRole
    )

    $email = if ($CallerEmail) { $CallerEmail.Trim().ToLowerInvariant() } else { '' }
    if ($email) {
        if ($script:KeithConfig.ItAllowlist -contains $email) { return 'IT' }
        if ($script:KeithConfig.HrAllowlist -contains $email) { return 'HR' }
        return 'Unauthorized'
    }

    # Internal loopback callers (e.g., scheduled tasks without user email header)
    if ($RequestedRole -and $RequestedRole.Trim().ToUpperInvariant() -eq 'HR') {
        return 'HR'
    }
    return 'IT'
}

$script:ProtectedNoMfaObjectIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
[void]$script:ProtectedNoMfaObjectIds.Add('c8ac0ee3-c398-4166-bfbe-2eee576b6c7a') # KnowBe4 Admin

$script:ProtectedNoMfaAliases = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($a in @(
    'kb4admin', 'knowbe4admin', 'constructionservices',
    'crew01', 'crew02', 'crew03', 'crew04', 'crew05', 'crew06',
    'crew07', 'crew08', 'crew09', 'crew10', 'crew11', 'crew12',
    'crew13', 'crew14', 'crew15', 'crew16', 'crew17', 'crew18',
    'crew19', 'crew20', 'crew21', 'crew22', 'crew23', 'crew24',
    'dq.admin', 'keithdrones', 'keithfrontdeskpompano',
    'inspector1', 'inspector2', 'inspector3', 'inspector4', 'inspector5', 'inspector6',
    'it', 'marketing',
    'confmiamibeacha', 'orlandoconf', 'breakrooma', 'breakroomb',
    'confpompanobeacha', 'confpompanobeachb', 'confpompanobeachc',
    'proposals', 'keithscans', 'wpbconf', 'laipad', 'pcreports',
    'peeralerts', 'pompanobackroom', 'surveytrimble', 'keithengage', 'alexoffice'
)) { [void]$script:ProtectedNoMfaAliases.Add($a) }

function Test-KeithNoMfaHumanExclusion {
    <#
    .SYNOPSIS
        Returns $true if an account MUST be excluded from human directories / No-MFA staging UI.
        Uses exact-match alias equality against the full permanent No-MFA non-human alias set
        (never substring-matching short aliases like 'it' or 'marketing'), plus Entra Object ID,
        ^crew\d+$, ^inspector\d+$, ^KnowBe4\b, and room/vehicle/service rules.
    #>
    param(
        [AllowNull()][string]$EmailOrUpn,
        [AllowNull()][string]$Alias,
        [AllowNull()][string]$DisplayName,
        [AllowNull()][string]$UserId
    )

    $email = if ($EmailOrUpn) { $EmailOrUpn.Trim().ToLowerInvariant() } else { '' }
    $emailAlias = if ($email) { (($email -split '@')[0]).Trim().ToLowerInvariant() } else { '' }
    $sam   = if ($Alias) { $Alias.Trim().ToLowerInvariant() } else { '' }
    $name  = if ($DisplayName) { $DisplayName.Trim() } else { '' }
    $uid   = if ($UserId) { $UserId.Trim().ToLowerInvariant() } else { '' }

    # 1. Exact Entra Object ID exclusion (KnowBe4 Admin)
    if ($uid -and $script:ProtectedNoMfaObjectIds.Contains($uid)) { return $true }

    # 2. Exact alias equality against full protected No-MFA alias set + ^crew\d+$ / ^inspector\d+$
    foreach ($cand in @($emailAlias, $sam)) {
        if ([string]::IsNullOrWhiteSpace($cand)) { continue }
        if ($script:ProtectedNoMfaAliases.Contains($cand)) { return $true }
        if ($cand -match '^(crew|inspector)\d+$') { return $true }
        if ($cand -match '^(svc[_-]|service[_-]|room[_-]|conf[_-]|truck\d+|vehicle\d+|noreply|scanner|copier)') { return $true }
    }

    # 3. DisplayName rules (^KnowBe4\b, Crew, Room, Vehicle, Service Account)
    if ($name -match '(?i)^knowbe4\b|knowbe4|\bkb4\b') { return $true }
    if ($name -match '(?i)^crew[\s_-]*0?\d{1,2}\b') { return $true }
    if ($name -match '(?i)\b(conference\s*room|board\s*room|huddle\s*room|conf[\s_-]+rm)\b') { return $true }
    if ($name -match '(?i)^(svc\b|service\s+account|vehicle\s+|truck\s+\d+)') { return $true }

    return $false
}

$script:DefaultProtectedOfficePhones = @(
    '9544432847'
    '9547511838'
    '9547883400'
    '3056675474'
    '7724053959'
    '5614690992'
)

function ConvertTo-KeithUsPhone10 {
    param([AllowNull()][string]$Phone)
    if ([string]::IsNullOrWhiteSpace($Phone)) { return '' }
    $digits = [regex]::Replace($Phone, '\D', '')
    if ($digits.Length -eq 11 -and $digits.StartsWith('1')) {
        return $digits.Substring(1)
    }
    if ($digits.Length -eq 10) {
        return $digits
    }
    return ''
}

function Get-KeithProtectedOfficePhones {
    <#
    .SYNOPSIS
        Returns a case-insensitive HashSet of normalized 10-digit protected KEITH main office numbers.
        Auto-creates C:\PS\protected-office-phones.json if missing and always merges the 6 hardcoded office numbers.
    #>
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($d in $script:DefaultProtectedOfficePhones) {
        $n = ConvertTo-KeithUsPhone10 -Phone $d
        if ($n) { [void]$set.Add($n) }
    }

    $cfgPath = $script:KeithConfig.ProtectedOfficePhonesPath
    if (-not [string]::IsNullOrWhiteSpace($cfgPath)) {
        if (-not (Test-Path -LiteralPath $cfgPath -PathType Leaf)) {
            try {
                $parent = Split-Path -Path $cfgPath -Parent
                if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force -ErrorAction SilentlyContinue | Out-Null
                }
                $seedObj = @(
                    [ordered]@{ digits = '9544432847'; e164 = '+19544432847'; label = 'KEITH Protected Office Line' }
                    [ordered]@{ digits = '9547511838'; e164 = '+19547511838'; label = 'KEITH Protected Office Line' }
                    [ordered]@{ digits = '9547883400'; e164 = '+19547883400'; label = 'KEITH Protected Office Line' }
                    [ordered]@{ digits = '3056675474'; e164 = '+13056675474'; label = 'KEITH Protected Office Line' }
                    [ordered]@{ digits = '7724053959'; e164 = '+17724053959'; label = 'KEITH Protected Office Line' }
                    [ordered]@{ digits = '5614690992'; e164 = '+15614690992'; label = 'KEITH Protected Office Line' }
                )
                $seedJson = ConvertTo-Json -InputObject $seedObj -Depth 4
                [System.IO.File]::WriteAllText($cfgPath, $seedJson, [System.Text.UTF8Encoding]::new($false))
            }
            catch {
                Write-Warning "Could not auto-create $($cfgPath): $($_.Exception.Message)"
            }
        }
        if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
            try {
                $raw = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8)
                if (-not [string]::IsNullOrWhiteSpace($raw)) {
                    $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
                    foreach ($item in @($parsed)) {
                        if ($null -eq $item) { continue }
                        $val = if ($item -is [string]) { $item } else { Get-KeithFirstString @($item.digits, $item.e164, $item.telephoneNumber, $item.phone) }
                        $n = ConvertTo-KeithUsPhone10 -Phone $val
                        if ($n) { [void]$set.Add($n) }
                    }
                }
            } catch {}
        }
    }
    return $set
}

function Test-KeithIsProtectedOfficePhone {
    param([AllowNull()][string]$Phone)
    $d10 = ConvertTo-KeithUsPhone10 -Phone $Phone
    if (-not $d10) { return $false }
    $protected = Get-KeithProtectedOfficePhones
    return $protected.Contains($d10)
}

function Get-KeithFilteredUnassignedTeamsPhones {
    <#
    .SYNOPSIS
        Strictly filters Teams Operator Connect phone lists for /api/onboard-options:
          - Unassigned only (PstnAssignmentStatus -eq 'Unassigned', not in assigned list)
          - UserAssignment capable only (excludes VoiceApplicationAssignment / Auto Attendant / Call Queue / Conference)
          - Strips all 6 protected KEITH main office numbers (normalized 10-digit match)
          - Normalizes malformed +XXXXXXXXXX -> +1XXXXXXXXXX & (XXX) XXX-XXXX and deduplicates by 10-digit US number
    #>
    param(
        [AllowNull()][object[]]$UnassignedPhones,
        [AllowNull()][object[]]$AssignedPhones = @()
    )

    $protectedSet = Get-KeithProtectedOfficePhones
    $assignedSet  = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ap in @($AssignedPhones)) {
        if ($null -eq $ap) { continue }
        $rawA = if ($ap -is [string]) { $ap } else { Get-KeithFirstString @($ap.telephoneNumber, $ap.TelephoneNumber, $ap.number, $ap.phone) }
        $dA = ConvertTo-KeithUsPhone10 -Phone $rawA
        if ($dA) { [void]$assignedSet.Add($dA) }
    }

    $dedupMap = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in @($UnassignedPhones)) {
        if ($null -eq $p) { continue }
        $rawTel = if ($p -is [string]) { $p } else { Get-KeithFirstString @($p.telephoneNumber, $p.TelephoneNumber, $p.number, $p.phone) }
        $d10 = ConvertTo-KeithUsPhone10 -Phone $rawTel
        if (-not $d10) { continue }

        # 1. Permanently exclude protected KEITH office lines & anything already assigned
        if ($protectedSet.Contains($d10)) { continue }
        if ($assignedSet.Contains($d10)) { continue }

        if ($p -isnot [string]) {
            # 2. Enforce strictly Unassigned status
            $status = Get-KeithFirstString @($p.pstnAssignmentStatus, $p.PstnAssignmentStatus, $p.assignmentStatus, $p.AssignmentStatus)
            if ($status -and ($status -ine 'Unassigned')) { continue }
            $targetId = Get-KeithFirstString @($p.assignedPstnTargetId, $p.AssignedPstnTargetId, $p.assignedTo, $p.assignedEmail)
            if ($targetId) { continue }

            # 3. Enforce UserAssignment capability (exclude Voice Apps / Auto Attendants / Call Queues / Conference)
            $capsRaw = if ($null -ne $p.capabilities) { $p.capabilities } elseif ($null -ne $p.Capabilities) { $p.Capabilities } else { $null }
            if ($null -ne $capsRaw) {
                $capsArr = @($capsRaw | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
                if ($capsArr.Count -gt 0) {
                    $capsJoined = $capsArr -join ','
                    if ($capsJoined -notmatch '(?i)\bUserAssignment\b') { continue }
                }
            }

            $metaText = @(
                [string]$p.numberType,
                [string]$p.NumberType,
                [string]$p.assignmentCategory,
                [string]$p.usage,
                [string]$p.label,
                [string]$p.description
            ) -join ' '
            if ($metaText -match '(?i)VoiceApplication|Auto\s*Attendant|Call\s*Queue|Conference|Main\s*Line|Office\s*Main|Reception') {
                continue
            }
        }

        $e164      = "+1$d10"
        $formatted = "($($d10.Substring(0,3))) $($d10.Substring(3,3))-$($d10.Substring(6,4))"
        $city      = if ($p -isnot [string]) { Get-KeithFirstString @($p.city, $p.City, $p.location, 'Florida') } else { 'Florida' }
        $state     = if ($p -isnot [string]) { Get-KeithFirstString @($p.state, $p.State, 'FL') } else { 'FL' }

        if ($dedupMap.ContainsKey($d10)) {
            # Prefer an entry with a specific city over generic 'Florida'
            $existing = $dedupMap[$d10]
            if ($existing.city -ieq 'Florida' -and $city -ine 'Florida') {
                $dedupMap[$d10] = [ordered]@{
                    telephoneNumber = $e164
                    formatted       = $formatted
                    city            = $city
                    state           = $state
                }
            }
        }
        else {
            $dedupMap[$d10] = [ordered]@{
                telephoneNumber = $e164
                formatted       = $formatted
                city            = $city
                state           = $state
            }
        }
    }

    $sorted = @($dedupMap.Values | Sort-Object { $_.telephoneNumber })
    return ,([object[]]$sorted)
}

$script:KeithDisabledAdSamCache   = $null
$script:KeithDisabledAdSamCacheAt = [DateTimeOffset]::MinValue

function Get-KeithCachedDisabledAdSet {
    <#
    .SYNOPSIS
        600-second (10-minute) in-memory TTL cache of disabled on-prem AD accounts
        using fast native .NET LDAP [adsisearcher] (<100ms, zero AD module / ADWS overhead),
        with Get-ADUser as a silent fallback only if [adsisearcher] throws.
    #>
    $nowUtc = [DateTimeOffset]::UtcNow
    if ($null -ne $script:KeithDisabledAdSamCache -and (($nowUtc - $script:KeithDisabledAdSamCacheAt).TotalSeconds -lt 600)) {
        return $script:KeithDisabledAdSamCache
    }

    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $ldapOk = $false

    try {
        $searcher = New-Object System.DirectoryServices.DirectorySearcher
        $searcher.Filter   = '(&(objectCategory=person)(objectClass=user)(userAccountControl:1.2.840.113556.1.4.803:=2))'
        $searcher.PageSize = 1000
        [void]$searcher.PropertiesToLoad.Add('samaccountname')
        [void]$searcher.PropertiesToLoad.Add('userprincipalname')
        [void]$searcher.PropertiesToLoad.Add('mail')

        $results = $null
        try {
            $results = $searcher.FindAll()
            foreach ($r in $results) {
                $props = $r.Properties
                if ($props['samaccountname'] -and $props['samaccountname'].Count -gt 0) {
                    $samVal = ([string]$props['samaccountname'][0]).Trim().ToLowerInvariant()
                    if ($samVal) { [void]$set.Add($samVal) }
                }
                if ($props['userprincipalname'] -and $props['userprincipalname'].Count -gt 0) {
                    $upnVal = ([string]$props['userprincipalname'][0]).Trim().ToLowerInvariant()
                    if ($upnVal) {
                        [void]$set.Add($upnVal)
                        if ($upnVal.Contains('@')) {
                            $upnPrefix = ($upnVal -split '@')[0].Trim()
                            if ($upnPrefix) { [void]$set.Add($upnPrefix) }
                        }
                    }
                }
                if ($props['mail'] -and $props['mail'].Count -gt 0) {
                    $mailVal = ([string]$props['mail'][0]).Trim().ToLowerInvariant()
                    if ($mailVal) { [void]$set.Add($mailVal) }
                }
            }
            $ldapOk = $true
        }
        finally {
            if ($null -ne $results) { try { $results.Dispose() } catch {} }
            try { $searcher.Dispose() } catch {}
        }
    }
    catch {
        $ldapOk = $false
    }

    # Silent fallback to Get-ADUser ONLY if native [adsisearcher] failed
    if (-not $ldapOk -and (Get-Command Get-ADUser -ErrorAction SilentlyContinue)) {
        try {
            $disabledAd = @(Get-ADUser -Filter { Enabled -eq $false } -Properties mail, UserPrincipalName, SamAccountName -ErrorAction Stop)
            foreach ($du in $disabledAd) {
                if ($du.mail)              { [void]$set.Add(([string]$du.mail).Trim().ToLowerInvariant()) }
                if ($du.UserPrincipalName) {
                    $uLow = ([string]$du.UserPrincipalName).Trim().ToLowerInvariant()
                    [void]$set.Add($uLow)
                    if ($uLow.Contains('@')) { [void]$set.Add(($uLow -split '@')[0].Trim()) }
                }
                if ($du.SamAccountName)    { [void]$set.Add(([string]$du.SamAccountName).Trim().ToLowerInvariant()) }
            }
        } catch {}
    }

    $script:KeithDisabledAdSamCache   = $set
    $script:KeithDisabledAdSamCacheAt = $nowUtc
    return $set
}

function Get-KeithFilteredNoMfaStagingUsers {
    <#
    .SYNOPSIS
        Filters raw Entra ID members of No-MFA Group (84a89bcb-0a34-43f8-abba-1bedd3429b7a),
        permanently removing KB4Admin, all permanent non-human/Crew/Inspector/room/service accounts,
        AND disabled/offboarded accounts (via 60s cached AD lookup) before returning /api/onboard-options
        or /api/no-mfa/members.
    #>
    param([AllowNull()][object[]]$Members)

    if (-not $Members) { return ,([object[]]@()) }

    $disabledAdSet = Get-KeithCachedDisabledAdSet

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($member in $Members) {
        if ($null -eq $member) { continue }
        # Exclude explicitly disabled accounts in Entra/JSON
        if ($null -ne $member.accountEnabled -and -not [bool]$member.accountEnabled) { continue }
        if ($null -ne $member.enabled -and -not [bool]$member.enabled) { continue }

        $uid   = Get-KeithFirstString @($member.id, $member.userId)
        $upn   = Get-KeithFirstString @($member.userPrincipalName, $member.mail, $member.email)
        $alias = Get-KeithFirstString @($member.alias, (($upn -split '@')[0]))
        $disp  = Get-KeithFirstString @($member.displayName, $member.name)

        if ($disabledAdSet.Count -gt 0) {
            if (($upn -and $disabledAdSet.Contains($upn.Trim())) -or ($alias -and $disabledAdSet.Contains($alias.Trim()))) {
                continue
            }
        }

        if (Test-KeithNoMfaHumanExclusion -EmailOrUpn $upn -Alias $alias -DisplayName $disp -UserId $uid) {
            continue
        }
        $results.Add($member)
    }
    return ,([object[]]$results.ToArray())
}

function Get-KeithLiveNoMfaGroupMembers {
    <#
    .SYNOPSIS
        Queries live Entra ID group 84a89bcb-0a34-43f8-abba-1bedd3429b7a directly via Microsoft Graph REST
        using the Keith Onboarding-Offboarding Script certificate token (<500ms).
        Returns both rawMembers (for strict post-removal ID verification) and filteredMembers.
    #>
    $tok = Get-KeithGraphTokenInfo
    if (-not $tok.ok -or [string]::IsNullOrWhiteSpace([string]$tok.accessToken)) {
        throw "Unable to acquire Microsoft Graph token for No MFA sync: $(Get-KeithFirstString @($tok.error, 'Token unavailable'))"
    }

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch {}

    $groupId = $script:KeithConfig.NoMfaGroupId
    $nextUrl = "https://graph.microsoft.com/v1.0/groups/$groupId/members/microsoft.graph.user?`$select=id,displayName,userPrincipalName,mail,accountEnabled,jobTitle,department&`$top=999"
    $headers = @{ Authorization = "Bearer $($tok.accessToken)"; Accept = 'application/json' }

    $rawList = New-Object 'System.Collections.Generic.List[object]'
    while (-not [string]::IsNullOrWhiteSpace($nextUrl)) {
        $resp = Invoke-WebRequest -Method GET -Uri $nextUrl -Headers $headers -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        $parsed = $resp.Content | ConvertFrom-Json -ErrorAction Stop
        if ($parsed -and $null -ne $parsed.value) {
            foreach ($m in @($parsed.value)) {
                if ($null -eq $m) { continue }
                $upn   = Get-KeithFirstString @($m.userPrincipalName, $m.mail)
                $mail  = Get-KeithFirstString @($m.mail, $m.userPrincipalName)
                $email = Get-KeithFirstString @($mail, $upn)
                $alias = if ($email -and $email.Contains('@')) { ($email -split '@')[0] } else { '' }
                $rawList.Add([ordered]@{
                    id                = [string]$m.id
                    displayName       = Get-KeithFirstString @($m.displayName, $email)
                    userPrincipalName = $upn
                    mail              = $mail
                    email             = $email
                    alias             = $alias
                    title             = Get-KeithFirstString @($m.jobTitle)
                    department        = Get-KeithFirstString @($m.department)
                    accountEnabled    = if ($null -ne $m.accountEnabled) { [bool]$m.accountEnabled } else { $true }
                })
            }
        }
        $nlProp = $parsed.PSObject.Properties['@odata.nextLink']
        $nextUrl = if ($nlProp -and $nlProp.Value) { [string]$nlProp.Value } else { $null }
    }

    $rawArr      = $rawList.ToArray()
    $filteredArr = Get-KeithFilteredNoMfaStagingUsers -Members $rawArr
    return [ordered]@{
        rawMembers      = @($rawArr)
        filteredMembers = @($filteredArr)
        refreshedAt     = (Get-Date).ToUniversalTime().ToString('o')
    }
}

function Update-KeithOnboardOptionsNoMfaCache {
    <#
    .SYNOPSIS
        Atomically updates noMfaStagingUsers and refreshedAt in C:\PS\onboard-options.json
        while preserving all license, phone, group, and department fields.
    #>
    param(
        [AllowNull()][object[]]$NoMfaStagingUsers = @(),
        [string]$RefreshedAt = (Get-Date).ToUniversalTime().ToString('o'),
        [string]$Path = $script:KeithConfig.OnboardOptionsPath
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $false
    }

    $mutex = New-Object System.Threading.Mutex($false, 'Global\KeithPortalOnboardOptionsMutex')
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(5000) }
        catch [System.Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) { return $false }

        $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $false }
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
        $obj | Add-Member -NotePropertyName noMfaStagingUsers -NotePropertyValue ([object[]]@($NoMfaStagingUsers)) -Force
        $obj | Add-Member -NotePropertyName refreshedAt       -NotePropertyValue $RefreshedAt                      -Force

        $outJson = $obj | ConvertTo-Json -Depth 12
        $tmpPath = "$Path.tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
        [System.IO.File]::WriteAllText($tmpPath, $outJson, [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmpPath -Destination $Path -Force
        return $true
    }
    catch {
        Write-KeithBackendLog "Update-KeithOnboardOptionsNoMfaCache warning: $($_.Exception.Message)" -Level 'WARN'
        return $false
    }
    finally {
        if ($acquired) { try { $mutex.ReleaseMutex() } catch {} }
        $mutex.Dispose()
    }
}

function Get-KeithHttpErrorDetail {
    param([Parameter(Mandatory)]$ErrorRecord)
    $statusCode = 0
    $detail = $ErrorRecord.Exception.Message
    if ($ErrorRecord.Exception.Response) {
        try { $statusCode = [int]$ErrorRecord.Exception.Response.StatusCode } catch {}
        try {
            $sr = New-Object System.IO.StreamReader($ErrorRecord.Exception.Response.GetResponseStream())
            $respText = $sr.ReadToEnd()
            $sr.Dispose()
            if (-not [string]::IsNullOrWhiteSpace($respText)) {
                $detail = "HTTP $($statusCode): $respText"
                try {
                    $ej = $respText | ConvertFrom-Json -ErrorAction Stop
                    if ($ej.error -and $ej.error.message) {
                        $detail = "HTTP $statusCode ($($ej.error.code)): $($ej.error.message)"
                    }
                } catch {}
            }
        } catch {}
    }
    return @{ statusCode = $statusCode; message = $detail }
}

function ConvertTo-KeithNormalizedLicensePools {
    <#
    .SYNOPSIS
        Normalizes M365 license pools from onboard-options.json (supporting both pre-grouped
        objects and raw Graph subscribedSkus arrays) for:
          - Business Standard (O365_BUSINESS_PREMIUM / SMB_BUSINESS_PREMIUM)
          - Teams Phone Standard (MCOEV / TEAMS_PHONE_STANDARD / MCOTEAMS_ESSENTIALS)
          - Business Basic (O365_BUSINESS_ESSENTIALS / SMB_BUSINESS_ESSENTIALS)
    #>
    param([AllowNull()]$RawLicenses)

    if ($null -eq $RawLicenses) { return $null }

    $extractPool = {
        param($obj, [string]$defaultSku, [string]$defaultName)
        if ($null -eq $obj) { return $null }
        $sku  = Get-KeithFirstString @($obj.skuPartNumber, $obj.SkuPartNumber, $defaultSku)
        $name = Get-KeithFirstString @($obj.displayName, $obj.DisplayName, $defaultName)

        $totalVal = $null
        if ($null -ne $obj.total) { $totalVal = [int]$obj.total }
        elseif ($null -ne $obj.enabled) { $totalVal = [int]$obj.enabled }
        elseif ($null -ne $obj.prepaidUnits -and $null -ne $obj.prepaidUnits.enabled) { $totalVal = [int]$obj.prepaidUnits.enabled }

        $assignedVal = $null
        if ($null -ne $obj.assigned) { $assignedVal = [int]$obj.assigned }
        elseif ($null -ne $obj.consumed) { $assignedVal = [int]$obj.consumed }
        elseif ($null -ne $obj.consumedUnits) { $assignedVal = [int]$obj.consumedUnits }

        $availVal = $null
        if ($null -ne $obj.available) { $availVal = [int]$obj.available }
        elseif ($null -ne $totalVal -and $null -ne $assignedVal) { $availVal = [Math]::Max(0, $totalVal - $assignedVal) }

        if ($null -eq $availVal) { return $null }
        return [ordered]@{
            skuPartNumber = $sku
            displayName   = $name
            total         = if ($null -ne $totalVal) { $totalVal } else { $availVal }
            assigned      = if ($null -ne $assignedVal) { $assignedVal } else { 0 }
            available     = [Math]::Max(0, $availVal)
        }
    }

    $bsRaw = $null; $tpRaw = $null; $bbRaw = $null
    if ($RawLicenses -is [System.Array]) {
        foreach ($s in $RawLicenses) {
            if ($null -eq $s) { continue }
            $part = (Get-KeithFirstString @($s.skuPartNumber, $s.SkuPartNumber)).ToUpperInvariant()
            if ($part -in @('O365_BUSINESS_PREMIUM', 'SMB_BUSINESS_PREMIUM')) { $bsRaw = $s }
            elseif ($part -in @('MCOEV', 'TEAMS_PHONE_STANDARD', 'MCOTEAMS_ESSENTIALS')) { $tpRaw = $s }
            elseif ($part -in @('O365_BUSINESS_ESSENTIALS', 'SMB_BUSINESS_ESSENTIALS')) { $bbRaw = $s }
        }
    }
    else {
        $bsRaw = $RawLicenses.businessStandard
        $tpRaw = $RawLicenses.teamsPhone
        $bbRaw = $RawLicenses.businessBasic
        if (-not $bsRaw -and $RawLicenses.O365_BUSINESS_PREMIUM) { $bsRaw = $RawLicenses.O365_BUSINESS_PREMIUM }
        if (-not $bsRaw -and $RawLicenses.SMB_BUSINESS_PREMIUM)  { $bsRaw = $RawLicenses.SMB_BUSINESS_PREMIUM }
        if (-not $tpRaw -and $RawLicenses.MCOEV)                 { $tpRaw = $RawLicenses.MCOEV }
        if (-not $bbRaw -and $RawLicenses.O365_BUSINESS_ESSENTIALS) { $bbRaw = $RawLicenses.O365_BUSINESS_ESSENTIALS }
        if (-not $bbRaw -and $RawLicenses.SMB_BUSINESS_ESSENTIALS)  { $bbRaw = $RawLicenses.SMB_BUSINESS_ESSENTIALS }
    }

    $bs = & $extractPool $bsRaw 'O365_BUSINESS_PREMIUM' 'Microsoft 365 Business Standard'
    $tp = & $extractPool $tpRaw 'MCOEV' 'Microsoft Teams Phone Standard'
    $bb = & $extractPool $bbRaw 'O365_BUSINESS_ESSENTIALS' 'Microsoft 365 Business Basic'

    if ($null -eq $bs -and $null -eq $tp -and $null -eq $bb) { return $RawLicenses }

    $bsAvail = if ($bs) { [int]$bs.available } else { 0 }
    $tpAvail = if ($tp) { [int]$tp.available } else { 0 }
    $bbAvail = if ($bb) { [int]$bb.available } else { 0 }
    $stdPhoneAvail = [Math]::Min($bsAvail, $tpAvail)

    return [ordered]@{
        businessStandard = if ($bs) { $bs } else { [ordered]@{ skuPartNumber = 'O365_BUSINESS_PREMIUM'; displayName = 'Microsoft 365 Business Standard'; total = 0; assigned = 0; available = 0 } }
        teamsPhone       = if ($tp) { $tp } else { [ordered]@{ skuPartNumber = 'MCOEV'; displayName = 'Microsoft Teams Phone Standard'; total = 0; assigned = 0; available = 0 } }
        businessBasic    = if ($bb) { $bb } else { [ordered]@{ skuPartNumber = 'O365_BUSINESS_ESSENTIALS'; displayName = 'Microsoft 365 Business Basic'; total = 0; assigned = 0; available = 0 } }
        bundles          = [ordered]@{
            StandardAndPhone = [ordered]@{ available = $stdPhoneAvail; outOfStock = ($stdPhoneAvail -le 0) }
            BusinessStandard = [ordered]@{ available = $bsAvail;       outOfStock = ($bsAvail -le 0) }
            BusinessBasic    = [ordered]@{ available = $bbAvail;       outOfStock = ($bbAvail -le 0) }
        }
    }
}

# ==============================================================================
#  Submissions Ledger Storage (C:\PS\Logs\submissions.json) & HR Redaction
# ==============================================================================

function Read-KeithSubmissionsLedger {
    param([string]$Path = $script:KeithConfig.SubmissionsPath)

    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        Set-Content -LiteralPath $Path -Value '[]' -Encoding UTF8
        return @()
    }

    $raw = ''
    $mutex = New-Object System.Threading.Mutex($false, $script:LedgerMutexName)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(5000)
        }
        catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
        }
    }
    catch {
        Write-Warning "Failed reading $($Path): $($_.Exception.Message)"
        return @()
    }
    finally {
        if ($acquired) { try { $mutex.ReleaseMutex() } catch {} }
        $mutex.Dispose()
    }

    if ([string]::IsNullOrWhiteSpace($raw)) { return @() }

    try {
        $parsed = $raw | ConvertFrom-Json
        if ($null -eq $parsed) { return @() }
        if ($parsed -is [System.Array]) {
            return @($parsed | Where-Object { $null -ne $_ -and $_ -isnot [System.Array] })
        }
        return @($parsed)
    }
    catch {
        Write-Warning "Failed to parse $($Path): $($_.Exception.Message)"
        return @()
    }
}

function Write-KeithSubmissionsLedger {
    param(
        [AllowNull()][object[]]$Records,
        [string]$Path = $script:KeithConfig.SubmissionsPath
    )

    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }

    $list = if ($Records) { @($Records) } else { @() }
    $json = ConvertTo-Json -InputObject $list -Depth 14
    if ($list.Count -eq 1 -and -not $json.TrimStart().StartsWith('[')) {
        $json = "[$json]"
    }

    $mutex = New-Object System.Threading.Mutex($false, $script:LedgerMutexName)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(5000)
        }
        catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Timed out after 5000ms acquiring submissions ledger mutex ($($script:LedgerMutexName))."
        }
        $tmpPath = "$Path.tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
        [System.IO.File]::WriteAllText($tmpPath, $json, [System.Text.UTF8Encoding]::new($false))
        Move-Item -LiteralPath $tmpPath -Destination $Path -Force
    }
    finally {
        if ($acquired) { try { $mutex.ReleaseMutex() } catch {} }
        $mutex.Dispose()
    }

    try {
        if ($Path -like '*submissions.json' -and (Test-Path -LiteralPath 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -PathType Leaf)) {
            Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File','C:\PS\Invoke-KeithAzureSqlSyncJob.ps1','-ScanLedger','-ReconcileFirebase') | Out-Null
        }
    } catch {}
}

function ConvertTo-KeithHrRedactedRecord {
    <#
    .SYNOPSIS
        Redacts IT-only secrets/logs/Dry-Run artifacts when returning submissions to HR callers.
    #>
    param([Parameter(Mandatory)]$Record)

    $resolvedEmail = Get-KeithFirstString @($Record.assignedEmail, $Record.proposedEmail)
    $empType       = Get-KeithFirstString @($Record.employmentType, $(if ($Record.hrData) { $Record.hrData.employmentType } else { $null }), 'Full-Time')
    $orientMode    = Get-KeithFirstString @($Record.orientationMode, $(if ($Record.hrData) { $Record.hrData.orientationMode } else { $null }), 'In-Person')
    $transNotes    = Get-KeithFirstString @($Record.transitionNotes, $(if ($Record.hrData) { $Record.hrData.transitionNotes } else { $null }))
    $collisionNote = Get-KeithFirstString @($Record.emailCollisionNote, $(if ($Record.hrData) { $Record.hrData.emailCollisionNote } else { $null }))
    $isPrimaryAvail = if ($null -ne $Record.isPrimaryEmailAvailable) {
        [bool]$Record.isPrimaryEmailAvailable
    } elseif ($Record.hrData -and $null -ne $Record.hrData.isPrimaryEmailAvailable) {
        [bool]$Record.hrData.isPrimaryEmailAvailable
    } else {
        $true
    }
    $historyArr = if ($null -ne $Record.startDateHistory) { @($Record.startDateHistory) } else { @() }

    return [ordered]@{
        handoffId                = [string]$Record.handoffId
        workflowType             = 'Onboarding'
        isDryRun                 = $false
        createdAt                = [string]$Record.createdAt
        updatedAt                = [string]$Record.updatedAt
        completedAt              = if ($Record.completedAt) { [string]$Record.completedAt } else { $null }
        submittedByName          = [string]$Record.submittedByName
        submittedByEmail         = [string]$Record.submittedByEmail
        executedByName           = if ($Record.executedByName) { [string]$Record.executedByName } else { $null }
        status                   = [string]$Record.status
        employeeName             = [string]$Record.employeeName
        proposedEmail            = $resolvedEmail
        assignedEmail            = $resolvedEmail
        emailCollisionNote       = $collisionNote
        isPrimaryEmailAvailable  = $isPrimaryAvail
        employmentType           = $empType
        orientationMode          = $orientMode
        transitionNotes          = $transNotes
        title                    = [string]$Record.title
        department               = [string]$Record.department
        location                 = [string]$Record.location
        startDate                = [string]$Record.startDate
        previousStartDate        = if ($Record.previousStartDate) { [string]$Record.previousStartDate } else { $null }
        startDateHistory         = $historyArr
        calendarEventId          = if ($Record.calendarEventId) { [string]$Record.calendarEventId } else { $null }
        calendarStart            = if ($Record.calendarStart) { [string]$Record.calendarStart } else { $null }
        calendarEnd              = if ($Record.calendarEnd) { [string]$Record.calendarEnd } else { $null }
        calendarStatus           = if ($Record.calendarStatus) { [string]$Record.calendarStatus } else { $null }
        calendarRescheduleStatus = if ($Record.calendarRescheduleStatus) { [string]$Record.calendarRescheduleStatus } else { $null }
        hrData                   = $Record.hrData
        # Stripped for HR privacy: tempPassword, teamsPhoneNumber, targetOu, executionLog, dqEmailHtml
    }
}

function Get-KeithFilteredSubmissions {
    param(
        [ValidateSet('HR', 'IT')][string]$Role,
        [string]$Path = $script:KeithConfig.SubmissionsPath
    )

    $all = @(
        Read-KeithSubmissionsLedger -Path $Path |
            Where-Object { $null -ne $_ -and $_ -isnot [System.Array] } |
            Sort-Object -Property @{ Expression = { $_.updatedAt }; Descending = $true },
                                  @{ Expression = { $_.createdAt }; Descending = $true }
    )

    if ($Role -eq 'HR') {
        $hrVisible = New-Object 'System.Collections.Generic.List[object]'
        foreach ($rec in $all) {
            if ([string]$rec.workflowType -eq 'Onboarding' -and -not [bool]$rec.isDryRun) {
                $hrVisible.Add((ConvertTo-KeithHrRedactedRecord -Record $rec))
            }
        }
        return ,([object[]]$hrVisible.ToArray())
    }

    $flatIt = New-Object 'System.Collections.Generic.List[object]'
    foreach ($rec in $all) { $flatIt.Add($rec) }
    return ,([object[]]$flatIt.ToArray())
}

# ==============================================================================
# ==============================================================================
#  IT-Only Active Directory Network Drive Access Manager (\\KEITH-FS01 / GPO)
# ==============================================================================

function Get-KeithDriveAccessAllowlist {
    return @(
        [ordered]@{
            id = 'drive-a'; letter = 'A:'; label = 'FLLAirport'
            path = '\\KEITH-FS01\FLLAirport'; adGroup = '07 WORK AUTHORIZATIONS Users'
            ntfsRights = 'Modify'; sensitivity = 'standard'; approvalRequired = $false
            approvalNote = ''; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-i'; letter = 'I:'; label = 'Accounting Data'
            path = '\\KEITH-FS01\Accounting'; adGroup = 'Accounting Users'
            ntfsRights = 'Modify'; sensitivity = 'sensitive'; approvalRequired = $true
            approvalNote = 'Accounting / Finance approval required before granting.'; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-j'; letter = 'J:'; label = 'Accounts Payable'
            path = '\\KEITH-FS01\AccountsPayable'; adGroup = 'Accounts Payable'
            ntfsRights = 'Modify'; sensitivity = 'sensitive'; approvalRequired = $true
            approvalNote = 'Accounting / AP approval required before granting.'; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-r'; letter = 'R:'; label = 'Corporate Documents'
            path = '\\KEITH-FS01\KEITH Corporate Documents'; adGroup = 'KEITH Corporate Documents'
            ntfsRights = 'Modify'; sensitivity = 'corporate'; approvalRequired = $false
            approvalNote = ''; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-u'; letter = 'U:'; label = 'Home Folder'
            path = '\\KEITH-FS01\Users\%Logonuser%'; adGroup = 'Home Folder Users'
            ntfsRights = 'Per-User Folder'; sensitivity = 'standard'; approvalRequired = $false
            approvalNote = ''; legacy = $false
            note = 'Maps \\KEITH-FS01\Users\<username>. Ensure the user subfolder exists under \Users\.'
        },
        [ordered]@{
            id = 'drive-v'; letter = 'V:'; label = 'Executive Team'
            path = '\\KEITH-FS01\Private'; adGroup = 'Executive Team (Private Data Users)'
            ntfsRights = 'Modify'; sensitivity = 'restricted'; approvalRequired = $true
            approvalNote = 'STRICT: Access must be approved by Alex L or Dodie only.'; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-x'; letter = 'X:'; label = 'Human Resources'
            path = '\\KEITH-FS01\KEITH Employee Files'; adGroup = 'KEITH Employee Files Users'
            ntfsRights = 'Modify'; sensitivity = 'restricted'; approvalRequired = $true
            approvalNote = 'STRICT: HR leadership approval required (Employee Files).'; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-y'; letter = 'Y:'; label = 'Finance'
            path = '\\KEITH-FS01\Finance'; adGroup = 'Finance Users'
            ntfsRights = 'Modify'; sensitivity = 'sensitive'; approvalRequired = $true
            approvalNote = 'Finance leadership approval required before granting.'; legacy = $false; note = ''
        },
        [ordered]@{
            id = 'drive-w-ro'; letter = 'W:'; label = '06 Invoicing (Read-Only)'
            path = '\\KEITH-FS01\06INVOICING'; adGroup = '06 INVOICING Users RO'
            ntfsRights = 'Read-Only'; sensitivity = 'standard'; approvalRequired = $false
            approvalNote = ''; legacy = $true; note = 'Legacy share (0 active members).'
        },
        [ordered]@{
            id = 'drive-w-rw'; letter = 'W:'; label = '06 Invoicing (Read/Write)'
            path = '\\KEITH-FS01\06INVOICING'; adGroup = '06 INVOICING Users R-W'
            ntfsRights = 'Modify'; sensitivity = 'standard'; approvalRequired = $false
            approvalNote = ''; legacy = $true; note = 'Legacy share (0 active members).'
        }
    )
}

function Get-KeithStandardGpoDrives {
    return @(
        [ordered]@{ letter = 'H:'; label = '14-15-DFS';         path = '\\kaai.local\Data\14' },
        [ordered]@{ letter = 'K:'; label = '13-DFS';            path = '\\kaai.local\Data\13' },
        [ordered]@{ letter = 'L:'; label = 'Administration';    path = '\\KEITH-FS01\Administration' },
        [ordered]@{ letter = 'M:'; label = '07';                path = '\\keith-fs01\07' },
        [ordered]@{ letter = 'N:'; label = 'Misc Projects-DFS'; path = '\\kaai.local\Data\MiscProjects' },
        [ordered]@{ letter = 'O:'; label = '08';                path = '\\keith-fs01\08' },
        [ordered]@{ letter = 'P:'; label = '09';                path = '\\keith-fs01\09' },
        [ordered]@{ letter = 'Q:'; label = '10-DFS';            path = '\\kaai.local\data\10' },
        [ordered]@{ letter = 'S:'; label = '11-DFS';            path = '\\kaai.local\Data\11' },
        [ordered]@{ letter = 'T:'; label = '12-DFS';            path = '\\kaai.local\Data\12' }
    )
}

function Get-KeithDriveAccessCatalog {
    Import-Module ActiveDirectory -ErrorAction Stop
    $allowlist = Get-KeithDriveAccessAllowlist

    $adUserByDn = @{}
    Get-ADUser -Filter * -Properties DisplayName, Mail, UserPrincipalName, Title, Department, Enabled -ErrorAction Stop |
        ForEach-Object { $adUserByDn[$_.DistinguishedName.ToLowerInvariant()] = $_ }

    $outDrives = New-Object 'System.Collections.Generic.List[object]'
    foreach ($spec in $allowlist) {
        $membersOut = New-Object 'System.Collections.Generic.List[object]'
        try {
            $grp = Get-ADGroup -Identity $spec.adGroup -Properties Members -ErrorAction Stop
            foreach ($mDn in @($grp.Members)) {
                $u = $adUserByDn[$mDn.ToLowerInvariant()]
                if ($u) {
                    $em = Get-KeithFirstString @($u.Mail, $u.UserPrincipalName)
                    $membersOut.Add([ordered]@{
                        samAccountName = [string]$u.SamAccountName
                        displayName    = Get-KeithFirstString @($u.DisplayName, $u.Name, $u.SamAccountName)
                        email          = [string]$em
                        department     = [string]$u.Department
                        title          = [string]$u.Title
                        enabled        = [bool]$u.Enabled
                    })
                }
            }
        } catch {
            Write-KeithBackendLog "[drive-access/catalog] Warning reading group '$($spec.adGroup)': $($_.Exception.Message)" -Level 'WARN'
        }

        $sortedMembers = @($membersOut | Sort-Object { $_.displayName })
        $item = [ordered]@{}
        foreach ($k in $spec.Keys) { $item[$k] = $spec[$k] }
        $item['memberCount'] = $sortedMembers.Count
        $item['members']     = $sortedMembers
        $outDrives.Add($item)
    }

    return [ordered]@{
        ok               = $true
        refreshedAt      = (Get-Date).ToUniversalTime().ToString('o')
        restrictedDrives = @($outDrives.ToArray())
        standardDrives   = @(Get-KeithStandardGpoDrives)
    }
}

function Resolve-KeithAdUserForDriveAccess {
    param([string]$Email, [string]$Alias)
    Import-Module ActiveDirectory -ErrorAction Stop

    $cleanEmail = if ($Email) { $Email.Trim() } else { '' }
    $cleanAlias = if ($Alias) { $Alias.Trim() } elseif ($cleanEmail -match '^([^@]+)@') { $Matches[1] } else { '' }

    $adUser = $null
    if ($cleanEmail) {
        $eEsc = $cleanEmail.Replace("'", "''")
        $adUser = Get-ADUser -Filter "UserPrincipalName -eq '$eEsc' -or Mail -eq '$eEsc'" `
            -Properties DisplayName, Mail, UserPrincipalName, SamAccountName, Title, Department, Enabled, MemberOf -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    if (-not $adUser -and $cleanAlias) {
        $aEsc = $cleanAlias.Replace("'", "''")
        $adUser = Get-ADUser -Filter "SamAccountName -eq '$aEsc'" `
            -Properties DisplayName, Mail, UserPrincipalName, SamAccountName, Title, Department, Enabled, MemberOf -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }
    return $adUser
}

function Get-KeithAdUserDriveAccess {
    param([string]$Email, [string]$Alias)
    $adUser = Resolve-KeithAdUserForDriveAccess -Email $Email -Alias $Alias
    if (-not $adUser) {
        return [ordered]@{
            ok             = $true
            foundInAd      = $false
            isCloudOnly    = $true
            email          = $Email
            assignedGroups = @()
        }
    }

    $memberOfSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($dn in @($adUser.MemberOf)) { if ($dn) { [void]$memberOfSet.Add($dn) } }

    $assigned = New-Object 'System.Collections.Generic.List[string]'
    foreach ($spec in (Get-KeithDriveAccessAllowlist)) {
        try {
            $g = Get-ADGroup -Identity $spec.adGroup -ErrorAction Stop
            if ($memberOfSet.Contains($g.DistinguishedName)) {
                $assigned.Add($spec.adGroup)
            }
        } catch {}
    }

    $elevated = New-Object 'System.Collections.Generic.List[string]'
    foreach ($elevName in @('All Access Users', 'Domain Admins', 'Keith IT Admins')) {
        try {
            $eg = Get-ADGroup -Identity $elevName -ErrorAction Stop
            if ($memberOfSet.Contains($eg.DistinguishedName)) { $elevated.Add($elevName) }
        } catch {}
    }

    return [ordered]@{
        ok             = $true
        foundInAd      = $true
        isCloudOnly    = $false
        enabled        = [bool]$adUser.Enabled
        samAccountName = [string]$adUser.SamAccountName
        displayName    = Get-KeithFirstString @($adUser.DisplayName, $adUser.Name, $adUser.SamAccountName)
        email          = Get-KeithFirstString @($adUser.Mail, $adUser.UserPrincipalName, $Email)
        department     = [string]$adUser.Department
        title          = [string]$adUser.Title
        assignedGroups = @($assigned.ToArray())
        elevatedGroups = @($elevated.ToArray())
        homeFolderPath = "\\KEITH-FS01\Users\$($adUser.SamAccountName)"
    }
}

#  Rule 1 / Rule 2 Alias Collision Engine (AD + Entra ID + Exchange Online)
# ==============================================================================

function Test-KeithSingleAliasCollision {
    param(
        [Parameter(Mandatory)][string]$AliasCandidate,
        [AllowNull()][object[]]$ActiveSubmissions = $null,
        [AllowNull()][string]$ExcludeHandoffId = $null,
        [switch]$FastLocalOnly
    )

    # Allow dot separator for firstName.lastName fallback while sanitizing everything else
    $cleanAlias = ([regex]::Replace($AliasCandidate, '[^a-zA-Z0-9.]', '')).Trim('.').ToLowerInvariant()
    $targetEmail = "$cleanAlias@$($script:KeithConfig.Domain)"
    $existsInAD = $false
    $existsInM365 = $false
    $existsInSubmissions = $false
    $collidingName = $null
    $sources = New-Object System.Collections.Generic.List[string]

    # 1. Fast On-Premises Active Directory Check (All AD users incl. disabled, contacts, groups — milliseconds)
    if (Get-Command Get-ADUser -ErrorAction SilentlyContinue) {
        try {
            $ldapUserFilter = "(|(sAMAccountName=$cleanAlias)(mail=$targetEmail)(userPrincipalName=$targetEmail)(proxyAddresses=smtp:$targetEmail)(proxyAddresses=SMTP:$targetEmail))"
            $adUserHit = Get-ADUser -LDAPFilter $ldapUserFilter -Properties DisplayName, Mail, UserPrincipalName, SamAccountName, proxyAddresses -ErrorAction Stop |
                Select-Object -First 1
            if ($adUserHit) {
                $existsInAD = $true
                $sources.Add('Active Directory')
                if (-not $collidingName) {
                    $collidingName = Get-KeithFirstString @($adUserHit.DisplayName, $adUserHit.Name, $adUserHit.SamAccountName)
                }
            }
        }
        catch {
            Write-Warning "AD user alias check error for $($cleanAlias): $($_.Exception.Message)"
        }
    }
    if (-not $existsInAD -and (Get-Command Get-ADObject -ErrorAction SilentlyContinue)) {
        try {
            $ldapFilter = "(|(sAMAccountName=$cleanAlias)(mail=$targetEmail)(userPrincipalName=$targetEmail)(proxyAddresses=smtp:$targetEmail)(proxyAddresses=SMTP:$targetEmail))"
            $adHit = Get-ADObject -LDAPFilter $ldapFilter -Properties displayName, mail, userPrincipalName, sAMAccountName -ErrorAction Stop |
                Select-Object -First 1
            if ($adHit) {
                $existsInAD = $true
                $sources.Add('Active Directory')
                if (-not $collidingName) {
                    $collidingName = Get-KeithFirstString @($adHit.displayName, $adHit.Name, $adHit.sAMAccountName)
                }
            }
        }
        catch {
            Write-Warning "AD object alias check error for $($cleanAlias): $($_.Exception.Message)"
        }
    }

    # 2. Fast Cached M365 Directory Check (Zero remote module load)
    $cachedDir = Get-KeithCachedDirectoryEmails
    if ($null -ne $cachedDir -and $cachedDir.ContainsKey($targetEmail)) {
        $existsInM365 = $true
        $sources.Add('M365 Directory Cache')
        if (-not $collidingName) { $collidingName = [string]$cachedDir[$targetEmail] }
    }

    # 3. Optional Live Entra ID / EXO Check ONLY when already loaded & connected in this session
    # (NEVER call Get-Command Get-MgUser / Get-Recipient unconditionally — PS 5.1 auto-imports huge modules for 60-180s!)
    if (-not $FastLocalOnly -and -not $existsInAD -and -not $existsInM365) {
        $mgLoaded = $null -ne (Get-Module -Name 'Microsoft.Graph.Users' -ErrorAction SilentlyContinue)
        $mgCtx    = if ($mgLoaded -and (Get-Module -Name 'Microsoft.Graph.Authentication' -ErrorAction SilentlyContinue)) {
            try { Get-MgContext -ErrorAction SilentlyContinue } catch { $null }
        } else { $null }

        if ($mgLoaded -and $mgCtx) {
            try {
                $mgFilter = "userPrincipalName eq '$targetEmail' or mail eq '$targetEmail' or mailNickname eq '$cleanAlias'"
                $mgHit = Get-MgUser -Filter $mgFilter -Property Id, DisplayName, Mail, UserPrincipalName -ErrorAction Stop |
                    Select-Object -First 1
                if ($mgHit) {
                    $existsInM365 = $true
                    $sources.Add('Entra ID')
                    if (-not $collidingName) { $collidingName = [string]$mgHit.DisplayName }
                }
            }
            catch {
                Write-Warning "Graph alias check error for $($cleanAlias): $($_.Exception.Message)"
            }
        }

        $exoLoaded = $null -ne (Get-Module -Name 'ExchangeOnlineManagement' -ErrorAction SilentlyContinue)
        $exoConn   = if ($exoLoaded) {
            try { @(Get-ConnectionInformation -ErrorAction SilentlyContinue | Where-Object { $_.State -eq 'Connected' }).Count -gt 0 } catch { $false }
        } else { $false }

        if ($exoLoaded -and $exoConn) {
            try {
                $exoHit = Get-Recipient -Identity $targetEmail -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($exoHit) {
                    $existsInM365 = $true
                    if ($sources -notcontains 'Exchange Online') { $sources.Add('Exchange Online') }
                    if (-not $collidingName) { $collidingName = [string]$exoHit.DisplayName }
                }
            }
            catch {
                # Not found is normal
            }
        }
    }

    # 4. Pending / Active Non-Dry-Run Onboarding Records in submissions.json
    $recordsToCheck = if ($null -ne $ActiveSubmissions) { $ActiveSubmissions } else { @(Read-KeithSubmissionsLedger) }
    foreach ($rec in $recordsToCheck) {
        if ($null -eq $rec) { continue }
        if ([bool]$rec.isDryRun) { continue }
        if ([string]$rec.workflowType -ne 'Onboarding') { continue }
        if ($ExcludeHandoffId -and ([string]$rec.handoffId -eq $ExcludeHandoffId)) { continue }

        $recEmails = @(
            [string]$rec.assignedEmail,
            [string]$rec.proposedEmail,
            $(if ($rec.hrData) { [string]$rec.hrData.proposedEmail } else { '' }),
            $(if ($rec.itData) { [string]$rec.itData.email } else { '' })
        ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim().ToLowerInvariant() }

        $recAliasHit = $false
        foreach ($em in $recEmails) {
            $emAlias = ($em -split '@')[0]
            if ($em -eq $targetEmail -or $emAlias -eq $cleanAlias) {
                $recAliasHit = $true
                break
            }
        }
        if ($recAliasHit) {
            $existsInSubmissions = $true
            if ($sources -notcontains 'Pending Onboarding Queue') { $sources.Add('Pending Onboarding Queue') }
            if (-not $collidingName) {
                $collidingName = Get-KeithFirstString @($rec.employeeName, $targetEmail)
            }
            break
        }
    }

    return [ordered]@{
        alias               = $cleanAlias
        email               = $targetEmail
        existsInAD          = $existsInAD
        existsInM365        = $existsInM365
        existsInSubmissions = $existsInSubmissions
        available           = (-not $existsInAD -and -not $existsInM365 -and -not $existsInSubmissions)
        collidingName       = $collidingName
        sourceSummary       = ($sources -join ' & ')
    }
}

function Resolve-KeithAliasCollision {
    <#
    .SYNOPSIS
        Evaluates email alias availability against AD (incl. disabled accounts), Entra ID, Exchange Online,
        and non-dry-run submissions.json records.
        Candidate priority:
          1. firstInitial + lastName (firstInitialLastName)
          2. firstName + lastInitial (firstNameLastInitial)
          3. firstInitial + middleInitial + lastName (firstMiddleInitialLastName)
          4. firstName.lastName (firstDotLast)
          5. numeric suffix on primary (numericSuffix)
    #>
    param(
        [AllowNull()][string]$Alias,
        [AllowNull()][string]$FirstName,
        [AllowNull()][string]$MiddleName,
        [AllowNull()][string]$LastName,
        [AllowNull()][string]$ExcludeHandoffId,
        [switch]$FastLocalOnly
    )

    $f = ConvertTo-KeithSanitizedAliasToken -Value $FirstName
    $m = ConvertTo-KeithSanitizedAliasToken -Value $MiddleName
    $l = ConvertTo-KeithSanitizedAliasToken -Value $LastName
    $activeSubmissions = @(Read-KeithSubmissionsLedger | Where-Object { $null -ne $_ -and -not [bool]$_.isDryRun -and [string]$_.workflowType -eq 'Onboarding' })

    if (-not ($f -and $l) -and [string]::IsNullOrWhiteSpace($Alias)) {
        return [ordered]@{
            ok                   = $false
            alias                = ''
            assignedAlias        = ''
            email                = ''
            primaryAlias         = ''
            primaryEmail         = ''
            primaryAvailable     = $false
            isPrimaryAvailable   = $false
            assignedEmail        = ''
            fallbackAlias        = ''
            fallbackEmail        = ''
            fallbackAvailable    = $false
            effectiveAlias       = ''
            effectiveEmail       = ''
            ruleUsed             = 'none'
            conflictSource       = ''
            explanation          = 'First name and last name (or alias) are required.'
            statusMessage        = 'First name and last name (or alias) are required.'
            existsInAD           = $false
            existsInM365         = $false
            available            = $false
            collisionDetected    = $false
            collidingDisplayName = $null
            collisionObject      = $null
            collisionSource      = ''
            collisionReason      = 'Alias or first/last name required.'
        }
    }

    $candidates = New-Object System.Collections.Generic.List[object]
    $seenAliases = New-Object System.Collections.Generic.HashSet[string]

    $addCandidate = {
        param([string]$CandidateAlias, [string]$RuleKey, [string]$RuleLabel)
        $clean = ([regex]::Replace($CandidateAlias, '[^a-zA-Z0-9.]', '')).Trim('.').ToLowerInvariant()
        if ($clean -and $seenAliases.Add($clean)) {
            $candidates.Add([pscustomobject]@{ Alias = $clean; Rule = $RuleKey; Label = $RuleLabel })
        }
    }

    if ($f -and $l) {
        $primaryAlias  = "$($f.Substring(0,1))$l"
        $fallbackAlias = "$f$($l.Substring(0,1))"
        & $addCandidate $primaryAlias 'firstInitialLastName' 'first initial + last name'
        & $addCandidate $fallbackAlias 'firstNameLastInitial' 'first name + last initial'
        if ($m) {
            & $addCandidate "$($f.Substring(0,1))$($m.Substring(0,1))$l" 'firstMiddleInitialLastName' 'first initial + middle initial + last name'
        }
        & $addCandidate "$f.$l" 'firstDotLast' 'first name . last name'
        for ($n = 2; $n -le 12; $n++) {
            & $addCandidate "$primaryAlias$n" 'numericSuffix' "numeric suffix ($n)"
        }
    }
    else {
        $primaryAlias = ConvertTo-KeithSanitizedAliasToken -Value $Alias
        $fallbackAlias = $primaryAlias
        & $addCandidate $primaryAlias 'directAlias' 'direct alias'
    }

    $primaryCand = $candidates[0]
    $primaryCheck = Test-KeithSingleAliasCollision -AliasCandidate $primaryCand.Alias -ActiveSubmissions $activeSubmissions -ExcludeHandoffId $ExcludeHandoffId -FastLocalOnly:$FastLocalOnly
    $primaryAvailable = [bool]$primaryCheck.available

    $assignedCheck = $primaryCheck
    $ruleUsed = $primaryCand.Rule
    $ruleLabel = $primaryCand.Label
    $fallbackAvailable = $false

    if (-not $primaryAvailable) {
        $foundFallback = $false
        for ($i = 1; $i -lt $candidates.Count; $i++) {
            $cand = $candidates[$i]
            $chk = Test-KeithSingleAliasCollision -AliasCandidate $cand.Alias -ActiveSubmissions $activeSubmissions -ExcludeHandoffId $ExcludeHandoffId -FastLocalOnly:$FastLocalOnly
            if ($chk.available) {
                $assignedCheck = $chk
                $ruleUsed = $cand.Rule
                $ruleLabel = $cand.Label
                $fallbackAvailable = $true
                $foundFallback = $true
                break
            }
        }
        if (-not $foundFallback -and $candidates.Count -gt 1) {
            $secondCand = $candidates[1]
            $assignedCheck = Test-KeithSingleAliasCollision -AliasCandidate $secondCand.Alias -ActiveSubmissions $activeSubmissions -ExcludeHandoffId $ExcludeHandoffId -FastLocalOnly:$FastLocalOnly
            $ruleUsed = $secondCand.Rule
            $ruleLabel = $secondCand.Label
            $fallbackAvailable = $false
        }
    }

    $conflictSource = if (-not $primaryAvailable) { [string]$primaryCheck.sourceSummary } else { '' }
    $holder = if ($primaryCheck.collidingName) { $primaryCheck.collidingName } else { $primaryCheck.email }

    $explanation = if ($primaryAvailable) {
        "Available — $($primaryCheck.email) is open."
    } elseif ($ruleUsed -eq 'firstNameLastInitial') {
        "Assigned $($assignedCheck.email) (first name + last initial) because $($primaryCheck.email) is already taken."
    } else {
        "Assigned $($assignedCheck.email) ($ruleLabel) because $($primaryCheck.email) is already taken."
    }

    $statusMessage = if ($primaryAvailable) {
        "Available — $($primaryCheck.email) is open."
    } elseif ($ruleUsed -eq 'firstNameLastInitial') {
        "$($primaryCheck.email) is already taken — assigned $($assignedCheck.email) (firstname + last initial)"
    } else {
        "$($primaryCheck.email) is already taken — assigned $($assignedCheck.email) ($ruleLabel)"
    }

    $collisionReason = if (-not $primaryAvailable) {
        "Rule 1 ($($primaryCheck.email)) exists in $($primaryCheck.sourceSummary) ($holder) — assigned $($assignedCheck.email)."
    } else {
        $null
    }

    return [ordered]@{
        ok                   = $true
        primaryEmail         = $primaryCheck.email
        primaryAlias         = $primaryCheck.alias
        primaryAvailable     = $primaryAvailable
        isPrimaryAvailable   = $primaryAvailable
        assignedEmail        = $assignedCheck.email
        assignedAlias        = $assignedCheck.alias
        alias                = $assignedCheck.alias
        email                = $assignedCheck.email
        ruleUsed             = $ruleUsed
        conflictSource       = $conflictSource
        explanation          = $explanation
        statusMessage        = $statusMessage
        fallbackAlias        = $fallbackAlias
        fallbackEmail        = if ($fallbackAlias) { "$fallbackAlias@$($script:KeithConfig.Domain)" } else { '' }
        fallbackAvailable    = $fallbackAvailable
        effectiveAlias       = $assignedCheck.alias
        effectiveEmail       = $assignedCheck.email
        existsInAD           = $primaryCheck.existsInAD
        existsInM365         = $primaryCheck.existsInM365
        existsInSubmissions  = $primaryCheck.existsInSubmissions
        available            = ($primaryAvailable -or $fallbackAvailable)
        collisionDetected    = (-not $primaryAvailable)
        collidingDisplayName = $primaryCheck.collidingName
        collisionObject      = $primaryCheck.collidingName
        collisionSource      = $conflictSource
        collisionReason      = $collisionReason
    }
}

# ==============================================================================
#  HTML Email Builders & Graph Mail + Teams Webhook Dispatchers
# ==============================================================================

function New-KeithHrAlertEmailHtml {
    param(
        [Parameter(Mandatory)]$Record,
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl
    )

    $canonicalOrigin = $script:KeithConfig.PortalBaseUrl
    $part2Url = "$canonicalOrigin/?tab=it-queue&handoffId=$([uri]::EscapeDataString([string]$Record.handoffId))"
    $hr = $Record.hrData
    $name = ConvertTo-KeithHtmlEncoded ([string]$Record.employeeName)
    $title = ConvertTo-KeithHtmlEncoded ([string]$Record.title)
    $dept = ConvertTo-KeithHtmlEncoded ([string]$Record.department)
    $loc = ConvertTo-KeithHtmlEncoded ([string]$Record.location)
    $start = ConvertTo-KeithHtmlEncoded ([string]$Record.startDate)
    $subBy = ConvertTo-KeithHtmlEncoded "$($Record.submittedByName) ($($Record.submittedByEmail))"
    $sup = if ($hr -and $hr.supervisorName) { ConvertTo-KeithHtmlEncoded ([string]$hr.supervisorName) } else { 'TBD' }
    $notes = if ($hr -and $hr.notes) { ConvertTo-KeithHtmlEncoded ([string]$hr.notes) } else { 'None provided' }
    $reqDriveSummary = 'None requested'
    if ($hr -and [bool]$hr.noAdditionalDriveAccess) {
        $reqDriveSummary = 'No additional network drive access needed'
    } elseif ($hr -and $hr.requestedDrives -and @($hr.requestedDrives).Count -gt 0) {
        $catLookup = @{}
        foreach ($ds in (Get-KeithDriveAccessAllowlist)) { $catLookup[$ds.adGroup.ToLowerInvariant()] = $ds }
        $parts = @($hr.requestedDrives | ForEach-Object {
            $k = ([string]$_).Trim().ToLowerInvariant()
            if ($catLookup.ContainsKey($k)) {
                $item = $catLookup[$k]
                "$($item.letter) $($item.label)$(if ($item.approvalRequired) { ' [Approval Required]' } else { '' })"
            } else { [string]$_ }
        })
        $reqDriveSummary = $parts -join ', '
        if ($hr.driveAccessApprovalNote) { $reqDriveSummary += " (Note: $($hr.driveAccessApprovalNote))" }
    }
    $reqDrivesEsc = ConvertTo-KeithHtmlEncoded $reqDriveSummary
    $handoffIdEsc = ConvertTo-KeithHtmlEncoded ([string]$Record.handoffId)
    $part2UrlEsc = ConvertTo-KeithHtmlEncoded $part2Url

    return @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="color-scheme" content="light" />
<title>New Hire Onboarding Handoff - $name</title>
</head>
<body style="margin:0;padding:0;background-color:#F4F6F8;font-family:'Segoe UI',Arial,sans-serif;color:#1F2937;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color:#F4F6F8;padding:24px 12px;">
    <tr>
      <td align="center">
        <table role="presentation" width="640" cellspacing="0" cellpadding="0" style="max-width:640px;width:100%;background-color:#FFFFFF;border-radius:10px;overflow:hidden;border:1px solid #D1D5DB;">
          <tr>
            <td style="background-color:#4C4256;padding:20px 24px;">
              <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#A0DDCF;font-weight:700;">KEITH People &amp; Access Portal</div>
              <h1 style="margin:6px 0 0 0;font-size:20px;line-height:26px;color:#FFFFFF;font-weight:700;">HR Submitted New Hire Request: $name</h1>
              <div style="margin-top:4px;font-size:12px;color:#E5E7EB;">Handoff ID: $handoffIdEsc &middot; Ready for IT Part 2 Provisioning</div>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 24px;background-color:#FFFFFF;">
              <table role="presentation" width="100%" cellspacing="0" cellpadding="8" style="border-collapse:collapse;border:1px solid #E5E7EB;font-size:13px;">
                <tr style="background-color:#F8FAFC;"><td width="34%" style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">New Hire</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;">$name</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">Title &amp; Department</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;">$title &middot; $dept</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">Office / Location</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;">$loc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">Start Date</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;font-weight:700;">$start</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">Supervisor</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;">$sup</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">Submitted By (HR)</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;">$subBy</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E5E7EB;">Requested Network Drives</td><td style="color:#111827;border-bottom:1px solid #E5E7EB;">$reqDrivesEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;">HR Notes</td><td style="color:#111827;">$notes</td></tr>
              </table>

              <div style="margin-top:22px;text-align:center;">
                <a href="$part2UrlEsc" style="display:inline-block;background-color:#327864;color:#FFFFFF;text-decoration:none;font-size:14px;font-weight:700;padding:12px 24px;border-radius:8px;">Complete IT Setup (Part 2) &rarr;</a>
              </div>
              <div style="margin-top:10px;text-align:center;font-size:11px;color:#6B7280;">
                Direct Portal Link: <a href="$part2UrlEsc" style="color:#536E83;">$part2UrlEsc</a>
              </div>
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

function New-KeithDqOnboardingEmailHtml {
    <#
    .SYNOPSIS
        Dark-mode-safe KEITH branded HTML email for Dynamic Quest New Hire Onboarding.
        Top summary table (#4C4256), Section 1 Action Required by DQ (6px solid #FC8473),
        Section 2 Completed by KEITH IT (6px solid #327864). Never includes HR recipients.
    #>
    param(
        [Parameter(Mandatory)]$HrData,
        [Parameter(Mandatory)]$ItData,
        [Parameter(Mandatory)][string]$EmployeeName,
        [Parameter(Mandatory)][string]$AssignedEmail,
        [string]$CertificationsLine = '',
        [string]$SubmittedByName = 'HR',
        [string]$ExecutedByName = 'KEITH IT',
        [string[]]$M365Groups = @(),
        [string[]]$DistributionLists = @(),
        [AllowNull()][object[]]$MobileDevices = @()
    )

    $nameEsc   = ConvertTo-KeithHtmlEncoded $EmployeeName
    $emailEsc  = ConvertTo-KeithHtmlEncoded $AssignedEmail
    $titleEsc  = ConvertTo-KeithHtmlEncoded ([string]$HrData.professionalTitle)
    $deptEsc   = ConvertTo-KeithHtmlEncoded ([string]$HrData.department)
    $locEsc    = ConvertTo-KeithHtmlEncoded ([string]$HrData.location)
    $startEsc  = ConvertTo-KeithHtmlEncoded ([string]$HrData.startDate)
    $supEsc    = ConvertTo-KeithHtmlEncoded ([string]$HrData.supervisorName)
    $certEsc   = if ($CertificationsLine) { ConvertTo-KeithHtmlEncoded $CertificationsLine } else { 'None' }
    $passEsc   = ConvertTo-KeithHtmlEncoded ([string]$ItData.tempPassword)
    $phoneEsc  = if ($ItData.teamsPhoneNumber) { ConvertTo-KeithHtmlEncoded ([string]$ItData.teamsPhoneNumber) } else { 'Not Required / N/A' }
    $groupsEsc = if ($M365Groups -and $M365Groups.Count -gt 0) { ConvertTo-KeithHtmlEncoded ($M365Groups -join ', ') } else { 'All Site Staff' }
    $dlsEsc    = if ($DistributionLists -and $DistributionLists.Count -gt 0) { ConvertTo-KeithHtmlEncoded ($DistributionLists -join ', ') } else { 'None' }
    $hrSubEsc  = ConvertTo-KeithHtmlEncoded $SubmittedByName
    $itExecEsc = ConvertTo-KeithHtmlEncoded $ExecutedByName

    $licenseLabel = switch ([string]$ItData.licenseBundle) {
        'BusinessStandard' { 'Microsoft 365 Business Standard' }
        'BusinessBasic'    { 'Microsoft 365 Business Basic' }
        default            { 'M365 Business Standard + Microsoft Teams Phone Standard' }
    }
    $licenseSection1Html = if ([bool]$ItData.licenseOutOfStock -or [bool]$ItData.forceDqLicensePurchase) {
        "<li style='margin-bottom:6px;'><strong style='color:#991B1B;'>OUT OF STOCK &mdash; Purchase &amp; Assign License:</strong> Please purchase <strong>$(ConvertTo-KeithHtmlEncoded $licenseLabel)</strong> (KEITH tenant pool is exhausted) and notify IT once assigned.</li>"
    } else {
        "<li style='margin-bottom:6px;'><strong>License Status:</strong> $licenseLabel assigned from KEITH tenant pool by KEITH IT. Confirm propagation in Entra/Exchange.</li>"
    }

    $shipNotice = ''
    if (([string]$HrData.provideComputer -ne 'No' -or [string]$HrData.provideRemoteWorkstation -ne 'No') -and $HrData.shippingAddress) {
        $shipEsc = ConvertTo-KeithHtmlEncoded ([string]$HrData.shippingAddress)
        $shipNotice = "<li style='margin-bottom:6px;'><strong>Ship / Coordinate Workstation:</strong> Computer=$($HrData.provideComputer), Remote Workstation=$($HrData.provideRemoteWorkstation). Shipping Address: <em>$shipEsc</em>.</li>"
    }
    elseif ([string]$HrData.provideComputer -ne 'No') {
        $shipNotice = "<li style='margin-bottom:6px;'><strong>Workstation Provisioning:</strong> Deploy laptop/workstation ($($HrData.provideComputer)) and coordinate pickup/desk setup for $($locEsc).</li>"
    }

    $fobText = "Fob: $($HrData.officeFob)"
    if ($HrData.officeKeys -and $HrData.officeKeys.Count -gt 0) {
        $fobText += " &middot; Keys: $($HrData.officeKeys -join ', ')"
    }
    $fobEsc = ConvertTo-KeithHtmlEncoded $fobText

    $kb4Target = if ([bool]$HrData.excludeFromKnowBe4) { 'Excluded (OU=KB4 Exclusions)' } else { 'Enroll in standard KnowBe4 Security Awareness' }
    $ouUsed    = if ([bool]$HrData.excludeFromKnowBe4) { $script:KeithConfig.Kb4ExclusionUsersOu } else { $script:KeithConfig.StandardUsersOu }

    return @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="color-scheme" content="light" />
<title>[KEITH Onboarding Completed] $nameEsc</title>
</head>
<body style="margin:0;padding:0;background-color:#F4F6F8;font-family:'Segoe UI',Arial,sans-serif;color:#111827;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color:#F4F6F8;padding:24px 12px;">
    <tr>
      <td align="center">
        <table role="presentation" width="680" cellspacing="0" cellpadding="0" style="max-width:680px;width:100%;background-color:#FFFFFF;border-radius:10px;overflow:hidden;border:1px solid #D1D5DB;">
          <tr>
            <td style="background-color:#4C4256;padding:20px 24px;">
              <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#A0DDCF;font-weight:700;">KEITH People &amp; Access Portal</div>
              <h1 style="margin:6px 0 0 0;font-size:20px;line-height:26px;color:#FFFFFF;font-weight:700;">New Hire Onboarding Completed: $nameEsc</h1>
              <div style="margin-top:4px;font-size:12px;color:#E5E7EB;">Requested by HR ($hrSubEsc) &middot; Provisioned by KEITH IT ($itExecEsc)</div>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 24px;background-color:#FFFFFF;">
              <!-- Top Summary Table -->
              <table role="presentation" width="100%" cellspacing="0" cellpadding="8" style="border-collapse:collapse;border:1px solid #CBD5E1;font-size:13px;margin-bottom:20px;">
                <tr><th colspan="2" align="left" style="background-color:#4C4256;color:#FFFFFF;padding:10px 12px;font-size:13px;">Employee &amp; Credential Summary</th></tr>
                <tr style="background-color:#F8FAFC;"><td width="35%" style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Employee Name</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;">$nameEsc (Certs: $certEsc)</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">KEITH Email / UPN</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;font-weight:700;">$emailEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Initial Temp Password</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;font-family:Consolas,monospace;">$passEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Title &amp; Department</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;">$titleEsc &middot; $deptEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Location &amp; Start Date</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;">$locEsc &middot; Start Date: <strong>$startEsc</strong></td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Supervisor</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;">$supEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">License &amp; Teams Phone</td><td style="color:#111827;border-bottom:1px solid #E2E8F0;">$(ConvertTo-KeithHtmlEncoded $licenseLabel) &middot; Teams: <strong>$phoneEsc</strong></td></tr>
                <tr><td style="font-weight:700;color:#4C4256;">Fob &amp; Office Keys</td><td style="color:#111827;">$fobEsc</td></tr>
              </table>

              <!-- Section 1: Action Required by Dynamic Quest (KEITH Coral #FC8473) -->
              <div style="border-left:6px solid #FC8473;background-color:#FFF7F5;padding:14px 16px;border-radius:4px;margin-bottom:18px;">
                <div style="font-size:14px;font-weight:700;color:#4C4256;margin-bottom:8px;">Section 1 &mdash; Action Required by Dynamic Quest</div>
                <ul style="margin:0;padding-left:18px;font-size:13px;line-height:20px;color:#1F2937;">
                  $licenseSection1Html
                  <li style='margin-bottom:6px;'><strong>INKY Email Protection:</strong> Verify user sync and active mailbox protection for $emailEsc.</li>
                  <li style='margin-bottom:6px;'><strong>KnowBe4 Security Training:</strong> $kb4Target.</li>
                  <li style='margin-bottom:6px;'><strong>Kaseya Cloud Backup (Spanning / Backupify):</strong> Add new user $emailEsc to active M365 cloud backup policy.</li>
                  <li style='margin-bottom:6px;'><strong>Duo MFA Enrollment &amp; PC Staging:</strong> Account is temporarily staged in Entra group <em>No MFA</em> for workstation setup. Send Duo activation upon PC handoff.</li>
                  $shipNotice
                </ul>
              </div>

              <!-- Section 2: Completed by KEITH IT (KEITH Primary Green #327864) -->
              <div style="border-left:6px solid #327864;background-color:#F2F8F6;padding:14px 16px;border-radius:4px;">
                <div style="font-size:14px;font-weight:700;color:#327864;margin-bottom:8px;">Section 2 &mdash; Completed by KEITH IT</div>
                <ul style="margin:0;padding-left:18px;font-size:13px;line-height:20px;color:#1F2937;">
                  <li style='margin-bottom:6px;'><strong>Active Directory &amp; Entra Sync:</strong> Provisioned in <code>$ouUsed</code>, added to <em>DUO Users</em>, Fax/Certs set to <em>$certEsc</em>.</li>
                  <li style='margin-bottom:6px;'><strong>M365 Groups &amp; Teams:</strong> $groupsEsc.</li>
                  <li style='margin-bottom:6px;'><strong>Distribution Lists:</strong> $dlsEsc.</li>
                  <li style='margin-bottom:6px;'><strong>No-MFA Staging Group:</strong> Added ($($script:KeithConfig.NoMfaGroupId)) for initial PC deployment.</li>
                </ul>
              </div>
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

function Send-KeithGraphHtmlMail {
    param(
        [Parameter(Mandatory)][string]$FromAddress,
        [Parameter(Mandatory)][string[]]$ToAddresses,
        [string[]]$CcAddresses = @(),
        [Parameter(Mandatory)][string]$Subject,
        [Parameter(Mandatory)][string]$HtmlBody,
        [int]$TimeoutSec = 10
    )

    $toList = @($ToAddresses | Where-Object { $_ } | ForEach-Object { @{ emailAddress = @{ address = $_ } } })
    $ccList = @($CcAddresses | Where-Object { $_ } | ForEach-Object { @{ emailAddress = @{ address = $_ } } })

    $payload = @{
        message         = @{
            subject      = $Subject
            body         = @{
                contentType = 'HTML'
                content     = $HtmlBody
            }
            toRecipients = $toList
            ccRecipients = $ccList
        }
        saveToSentItems = $true
    } | ConvertTo-Json -Depth 10

    $uri = "https://graph.microsoft.com/v1.0/users/$FromAddress/sendMail"

    # Primary: Pure managed HTTPS via cached OAuth2 token (ZERO Microsoft.Graph module cold-load!)
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        $tok = Get-KeithOAuth2ClientCredentialsToken -Scope $script:KeithConfig.GraphScope
        if ($tok -and -not [string]::IsNullOrWhiteSpace([string]$tok.accessToken)) {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
            $null = Invoke-WebRequest -Method POST -Uri $uri `
                -Headers @{
                    Authorization  = "Bearer $($tok.accessToken)"
                    'Content-Type' = 'application/json; charset=utf-8'
                } `
                -Body $bytes -UseBasicParsing -TimeoutSec $TimeoutSec -ErrorAction Stop
            return @{ sent = $true; error = $null; source = "OAuth2:$($tok.source)" }
        }
    }
    catch {
        $oauthErr = $_.Exception.Message
        # Only fall back to Invoke-MgGraphRequest if Microsoft.Graph.Authentication is ALREADY loaded & connected
        $mgAuthLoaded = $null -ne (Get-Module -Name 'Microsoft.Graph.Authentication' -ErrorAction SilentlyContinue)
        $mgCtx = if ($mgAuthLoaded) { try { Get-MgContext -ErrorAction SilentlyContinue } catch { $null } } else { $null }
        if ($mgAuthLoaded -and $mgCtx) {
            try {
                Invoke-MgGraphRequest -Method POST -Uri $uri -Body $payload -ContentType 'application/json' -ErrorAction Stop | Out-Null
                return @{ sent = $true; error = $null; source = 'MgGraphSession' }
            }
            catch {
                Write-Warning "Graph sendMail failed from $($FromAddress): $($_.Exception.Message)"
                return @{ sent = $false; error = $_.Exception.Message }
            }
        }
        Write-Warning "Graph sendMail failed from $($FromAddress): $oauthErr"
        return @{ sent = $false; error = $oauthErr }
    }

    return @{ sent = $false; error = 'Graph OAuth2 access token unavailable.' }
}

# ==============================================================================
#  Microsoft Graph Calendar Helpers & Dynamic AD VP/EVP Roster (Microphase 5)
# ==============================================================================

function Get-KeithGraphTokenInfo {
    <#
    .SYNOPSIS
        Reuses Get-KeithOAuth2ClientCredentialsToken for Microsoft Graph (.default),
        decodes the JWT payload `roles` claim, and checks whether `Calendars.ReadWrite`
        is consented (non-blocking).
    #>
    $rolesList = New-Object 'System.Collections.Generic.List[string]'
    try {
        $tok = Get-KeithOAuth2ClientCredentialsToken -Scope $script:KeithConfig.GraphScope
        $jwt = [string]$tok.accessToken
        if ($jwt -and $jwt.Contains('.')) {
            $parts = $jwt.Split('.')
            if ($parts.Length -ge 2) {
                $b64 = $parts[1].Replace('-', '+').Replace('_', '/')
                switch ($b64.Length % 4) {
                    2 { $b64 += '==' }
                    3 { $b64 += '=' }
                }
                $jsonText = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
                $claims = $jsonText | ConvertFrom-Json -ErrorAction Stop
                if ($claims -and $null -ne $claims.roles) {
                    foreach ($r in @($claims.roles)) {
                        $rs = ([string]$r).Trim()
                        if (-not [string]::IsNullOrWhiteSpace($rs) -and -not $rolesList.Contains($rs)) {
                            $rolesList.Add($rs)
                        }
                    }
                }
            }
        }
        $rolesArr = $rolesList.ToArray()
        return @{
            ok                           = $true
            accessToken                  = $jwt
            source                       = [string]$tok.source
            graphRoles                   = $rolesArr
            graphCalendarPermissionReady = ($rolesArr -contains 'Calendars.ReadWrite')
            error                        = $null
        }
    }
    catch {
        return @{
            ok                           = $false
            accessToken                  = $null
            source                       = $null
            graphRoles                   = @()
            graphCalendarPermissionReady = $false
            error                        = $_.Exception.Message
        }
    }
}

function Get-KeithCalendarAttendeesRoster {
    <#
    .SYNOPSIS
        Returns the default Required attendees and dynamically AD-synced Optional
        VP/EVP/Executive roster for 1st Day Calendar Invites.
        Auto-creates C:\PS\calendar-optional-leaders.json with 10 baseline leaders if missing.
    #>
    $leadersPath = $script:KeithConfig.CalendarOptionalLeadersPath
    $seeded = New-Object 'System.Collections.Generic.List[object]'

    # Ensure C:\PS\calendar-optional-leaders.json exists
    if (-not (Test-Path -LiteralPath $leadersPath -PathType Leaf)) {
        try {
            $parentDir = Split-Path -Path $leadersPath -Parent
            if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
                New-Item -ItemType Directory -Path $parentDir -Force -ErrorAction Stop | Out-Null
            }
            $seedJson = ConvertTo-Json -InputObject @($script:DefaultCalendarOptionalLeaders) -Depth 5
            [System.IO.File]::WriteAllText($leadersPath, $seedJson, [System.Text.UTF8Encoding]::new($false))
        }
        catch {
            Write-Warning "Could not auto-create $($leadersPath): $($_.Exception.Message)"
        }
    }

    if (Test-Path -LiteralPath $leadersPath -PathType Leaf) {
        try {
            $raw = [System.IO.File]::ReadAllText($leadersPath, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
                foreach ($item in @($parsed)) {
                    if ($null -eq $item) { continue }
                    if ($item -is [string]) {
                        $em = $item.Trim()
                        if ($em) {
                            $seeded.Add([ordered]@{ email = $em; name = $em; title = 'Leadership'; source = 'Baseline' })
                        }
                    }
                    else {
                        $em = Get-KeithFirstString @($item.email, $item.mail)
                        if ($em) {
                            $seeded.Add([ordered]@{
                                email  = $em.Trim()
                                name   = Get-KeithFirstString @($item.name, $item.displayName, $em)
                                title  = Get-KeithFirstString @($item.title, 'Leadership')
                                source = Get-KeithFirstString @($item.source, 'Baseline')
                            })
                        }
                    }
                }
            }
        }
        catch {
            Write-Warning "Failed reading $($leadersPath): $($_.Exception.Message)"
        }
    }

    if ($seeded.Count -eq 0) {
        foreach ($def in $script:DefaultCalendarOptionalLeaders) {
            $seeded.Add($def)
        }
    }

    # Build dynamic optional map keyed by lowercase email
    $optionalMap = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    $adSynced = $false
    $disabledSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $enabledByEmail = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([System.StringComparer]::OrdinalIgnoreCase)
    $vpTitlePattern = '(?i)\b(Executive\s+Vice\s+President|Senior\s+Vice\s+President|Vice\s+President|EVP|SVP|VP|President|Chief\s+\w+\s+Officer|CEO|COO|CFO|CTO)\b'

    if (Get-Command Get-ADUser -ErrorAction SilentlyContinue) {
        try {
            $disabledUsers = @(Get-ADUser -Filter { Enabled -eq $false } -Properties mail, UserPrincipalName -ErrorAction Stop)
            foreach ($du in $disabledUsers) {
                if ($du.mail) { [void]$disabledSet.Add(([string]$du.mail).Trim()) }
                if ($du.UserPrincipalName) { [void]$disabledSet.Add(([string]$du.UserPrincipalName).Trim()) }
            }

            $enabledUsers = @(Get-ADUser -Filter { Enabled -eq $true } -Properties Title, mail, DisplayName, UserPrincipalName -ErrorAction Stop)
            $adSynced = $true
            foreach ($eu in $enabledUsers) {
                $mailAddr = ''
                if ($eu.mail -and ([string]$eu.mail).Trim() -match '@keithteam\.com$') {
                    $mailAddr = ([string]$eu.mail).Trim()
                }
                elseif ($eu.UserPrincipalName -and ([string]$eu.UserPrincipalName).Trim() -match '@keithteam\.com$') {
                    $mailAddr = ([string]$eu.UserPrincipalName).Trim()
                }
                if (-not $mailAddr) { continue }

                $displayName = Get-KeithFirstString @($eu.DisplayName, $eu.Name, $mailAddr)
                $adTitle     = Get-KeithFirstString @($eu.Title)
                if (-not $enabledByEmail.ContainsKey($mailAddr)) {
                    $enabledByEmail[$mailAddr] = [ordered]@{
                        email = $mailAddr
                        name  = $displayName
                        title = $adTitle
                    }
                }
                if ($eu.UserPrincipalName) {
                    $upnTrim = ([string]$eu.UserPrincipalName).Trim()
                    if (-not $enabledByEmail.ContainsKey($upnTrim)) {
                        $enabledByEmail[$upnTrim] = [ordered]@{
                            email = $mailAddr
                            name  = $displayName
                            title = $adTitle
                        }
                    }
                }

                # Dynamically add enabled @keithteam.com VP/EVP/SVP/President/C-suite leaders
                if ($adTitle -and ($adTitle -match $vpTitlePattern)) {
                    $optionalMap[$mailAddr] = [ordered]@{
                        email  = $mailAddr
                        name   = $displayName
                        title  = $adTitle
                        source = 'ActiveDirectory'
                    }
                }
            }
        }
        catch {
            Write-Warning "Active Directory VP/EVP sync skipped: $($_.Exception.Message)"
        }
    }

    # Merge baseline leaders — excluding anyone whose AD account is disabled
    foreach ($leader in $seeded) {
        $em = ([string]$leader.email).Trim()
        if (-not $em) { continue }
        if ($adSynced -and $disabledSet.Contains($em) -and -not $enabledByEmail.ContainsKey($em)) {
            continue
        }
        if ($optionalMap.ContainsKey($em)) {
            # Keep AD-enriched title/name but mark as Baseline+AD
            $existingEntry = $optionalMap[$em]
            $optionalMap[$em] = [ordered]@{
                email  = $existingEntry.email
                name   = Get-KeithFirstString @($existingEntry.name, $leader.name, $em)
                title  = Get-KeithFirstString @($existingEntry.title, $leader.title, 'Leadership')
                source = 'Baseline+AD'
            }
        }
        else {
            $adMatch = if ($enabledByEmail.ContainsKey($em)) { $enabledByEmail[$em] } else { $null }
            $optionalMap[$em] = [ordered]@{
                email  = $em
                name   = Get-KeithFirstString @($(if ($adMatch) { $adMatch.name } else { $null }), $leader.name, $em)
                title  = Get-KeithFirstString @($(if ($adMatch) { $adMatch.title } else { $null }), $leader.title, 'Leadership')
                source = 'Baseline'
            }
        }
    }

    $sortedOptional = @($optionalMap.Values | Sort-Object { ([string]$_.name).ToLowerInvariant() })
    $tokenInfo = Get-KeithGraphTokenInfo

    return [ordered]@{
        ok                           = $true
        defaultRequired              = @($script:DefaultCalendarRequiredAttendees)
        dynamicOptional              = $sortedOptional
        graphCalendarPermissionReady = [bool]$tokenInfo.graphCalendarPermissionReady
        graphRoles                   = @($tokenInfo.graphRoles)
        graphTokenSource             = $tokenInfo.source
        graphTokenError              = $tokenInfo.error
        adSynced                     = $adSynced
    }
}

function ConvertTo-KeithCalendarEmailList {
    param([object[]]$Items)
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $list = New-Object 'System.Collections.Generic.List[string]'
    foreach ($it in @($Items)) {
        if ($null -eq $it) { continue }
        $raw = if ($it -is [string]) { $it } elseif ($it.email) { [string]$it.email } elseif ($it.address) { [string]$it.address } else { '' }
        $em = $raw.Trim()
        if ($em -match '^[^@\s]+@[^@\s]+\.[^@\s]+$' -and $seen.Add($em)) {
            $list.Add($em)
        }
    }
    return ,($list.ToArray())
}

function Get-KeithEmploymentCalendarTag {
    param([string]$EmploymentType)
    switch -Regex ($EmploymentType) {
        'Intern.*Full'  { return 'FULL TIME' }
        'Full[- ]?Time' { return 'FULL TIME' }
        'Part[- ]?Time' { return 'PART TIME' }
        'Intern'        { return 'INTERN' }
        'Contractor'    { return 'CONTRACTOR' }
        default {
            $clean = ([string]$EmploymentType).Trim() -replace '-', ' '
            if ([string]::IsNullOrWhiteSpace($clean)) { return 'FULL TIME' }
            return $clean.ToUpperInvariant()
        }
    }
}

function New-KeithFirstDayCalendarEvent {
    <#
    .SYNOPSIS
        Posts a branded "1st Day" calendar invite to IT@keithteam.com via Microsoft Graph
        using the proven OAuth2 client_credentials token helper.
        Enforces strict Dry-Run safety and non-fatal 403 PermissionRequired handling.
    #>
    param(
        [object]$CalendarInvite,
        [string]$HandoffId,
        [string]$EmployeeName,
        [string]$Title,
        [string]$EmploymentType,
        [string]$OrientationMode,
        [string]$TransitionNotes,
        [string]$StartDate,
        [string]$Location,
        [string]$SupervisorName,
        [string]$SupervisorEmail,
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl,
        [bool]$IsDryRun = $false,
        [string]$ExecutedByEmail = ''
    )

    $enabled = $false
    if ($null -ne $CalendarInvite -and $null -ne $CalendarInvite.enabled) {
        $enabled = [bool]$CalendarInvite.enabled
    }

    if (-not $enabled) {
        return [ordered]@{
            calendarEventId  = $null
            calendarICalUId  = $null
            calendarWebLink  = $null
            calendarSubject  = $null
            calendarStart    = $null
            calendarEnd      = $null
            calendarLocation = $null
            calendarRequired = @()
            calendarOptional = @()
            calendarStatus   = 'Skipped'
            calendarError    = $null
            logMessage       = '[Calendar] 1st Day calendar invite disabled by IT admin (Skipped).'
        }
    }

    $defaultSubject = if (-not [string]::IsNullOrWhiteSpace($Title)) {
        "$EmployeeName 1st day - $Title"
    } else {
        "$EmployeeName 1st day"
    }
    $subject = Get-KeithFirstString @($CalendarInvite.subject, $defaultSubject)

    $evtDate = Get-KeithFirstString @($CalendarInvite.date, $StartDate, (Get-Date).ToString('yyyy-MM-dd'))
    $rawStart = Get-KeithFirstString @($CalendarInvite.startTime, '08:00')
    $rawEnd   = Get-KeithFirstString @($CalendarInvite.endTime, '08:30')
    if ($rawStart -match '^\d{2}:\d{2}$') { $rawStart = "$($rawStart):00" }
    if ($rawEnd   -match '^\d{2}:\d{2}$') { $rawEnd   = "$($rawEnd):00" }
    $startIso = "$($evtDate)T$($rawStart)"
    $endIso   = "$($evtDate)T$($rawEnd)"

    $evtLocation = Get-KeithFirstString @($CalendarInvite.location, $Location, 'Corporate Office')

    # Deduplicate Required & Optional (anyone in Required is automatically stripped from Optional)
    $reqInput = if ($null -ne $CalendarInvite.requiredAttendees) {
        @($CalendarInvite.requiredAttendees)
    } else {
        @($script:DefaultCalendarRequiredAttendees) + $(if ($SupervisorEmail) { @($SupervisorEmail) } else { @() })
    }
    $reqEmails = ConvertTo-KeithCalendarEmailList -Items $reqInput
    $reqLookup = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($re in $reqEmails) { [void]$reqLookup.Add($re) }

    $optInput = if ($null -ne $CalendarInvite.optionalAttendees) { @($CalendarInvite.optionalAttendees) } else { @() }
    $optCandidates = ConvertTo-KeithCalendarEmailList -Items $optInput
    $optList = New-Object 'System.Collections.Generic.List[string]'
    foreach ($oe in $optCandidates) {
        if (-not $reqLookup.Contains($oe)) {
            $optList.Add($oe)
        }
    }
    $optEmails = $optList.ToArray()

    # Build Branded KEITH HTML Body
    $orientWord = if ($OrientationMode -match 'Virtual') { 'virtual' } else { 'in-person' }
    $defaultOrientLine = "Will attend $orientWord HR Orientation"
    $customNotes = Get-KeithFirstString @($CalendarInvite.notes)

    $notesBlocks = New-Object 'System.Collections.Generic.List[string]'
    if (-not [string]::IsNullOrWhiteSpace($customNotes)) {
        foreach ($nl in ($customNotes -split "`r?`n")) {
            $trimmedLine = $nl.Trim()
            if ($trimmedLine) {
                $notesBlocks.Add("<p style=`"margin:0 0 8px 0;font-size:14px;color:#1f1b24;line-height:1.5;`">$(ConvertTo-KeithHtmlEncoded $trimmedLine)</p>")
            }
        }
    }
    else {
        if (-not [string]::IsNullOrWhiteSpace($TransitionNotes)) {
            $notesBlocks.Add("<p style=`"margin:0 0 8px 0;font-size:14px;color:#4C4256;font-weight:700;line-height:1.5;`">$(ConvertTo-KeithHtmlEncoded $TransitionNotes)</p>")
        }
        $notesBlocks.Add("<p style=`"margin:0 0 8px 0;font-size:14px;color:#1f1b24;line-height:1.5;`">$(ConvertTo-KeithHtmlEncoded $defaultOrientLine)</p>")
    }

    $portalLink = "$($PortalBaseUrl.TrimEnd('/'))/?tab=it-queue&handoffId=$([Uri]::EscapeDataString($HandoffId))"
    $supDisplay = if ($SupervisorName -and $SupervisorEmail) {
        "$SupervisorName ($SupervisorEmail)"
    } else {
        Get-KeithFirstString @($SupervisorName, $SupervisorEmail, 'Assigned Manager')
    }
    $dryBannerHtml = if ($IsDryRun) {
        "<div style=`"background-color:#FEF3C7;border-left:4px solid #D97706;padding:10px 14px;margin-bottom:14px;font-size:12px;color:#92400E;font-weight:700;`">DRY-RUN TEST EVENT — Sent exclusively to IT administrator ($(ConvertTo-KeithHtmlEncoded $ExecutedByEmail)). No VPs, HR, or managers were invited.</div>"
    } else { '' }

    $bodyHtml = @"
<div style="font-family:'Segoe UI',Arial,sans-serif;color:#1f1b24;max-width:640px;margin:0 auto;">
  <div style="background-color:#4C4256;padding:16px 20px;border-radius:8px 8px 0 0;">
    <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#A0DDCF;font-weight:700;">KEITH People &amp; Access Portal</div>
    <div style="font-size:18px;font-weight:700;color:#ffffff;margin-top:4px;">$(ConvertTo-KeithHtmlEncoded $EmployeeName) — 1st Day Onboarding</div>
  </div>
  <div style="border:1px solid #e5e7eb;border-top:none;padding:18px 20px;background-color:#ffffff;border-radius:0 0 8px 8px;">
    $dryBannerHtml
    $($notesBlocks -join "`n    ")
    <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;margin-top:14px;font-size:13px;">
      <tr>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;background-color:#F8FAFC;font-weight:700;color:#4C4256;width:32%;">Start Date</td>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;color:#1f1b24;">
          <strong>$(ConvertTo-KeithHtmlEncoded $evtDate)</strong> ($(ConvertTo-KeithHtmlEncoded $rawStart) – $(ConvertTo-KeithHtmlEncoded $rawEnd) Eastern)
          &nbsp;·&nbsp;
          <a href="$portalLink" style="color:#327864;font-weight:700;text-decoration:underline;">Open Onboarding Record</a>
        </td>
      </tr>
      <tr>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;background-color:#F8FAFC;font-weight:700;color:#4C4256;">Role &amp; Type</td>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;color:#1f1b24;">$(ConvertTo-KeithHtmlEncoded $Title)</td>
      </tr>
      <tr>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;background-color:#F8FAFC;font-weight:700;color:#4C4256;">Location</td>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;color:#1f1b24;">$(ConvertTo-KeithHtmlEncoded $evtLocation)</td>
      </tr>
      <tr>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;background-color:#F8FAFC;font-weight:700;color:#4C4256;">Supervisor</td>
        <td style="padding:8px 10px;border:1px solid #e5e7eb;color:#1f1b24;">$(ConvertTo-KeithHtmlEncoded $supDisplay)</td>
      </tr>
    </table>
    <div style="margin-top:16px;padding-top:12px;border-top:1px solid #e5e7eb;font-size:12px;color:#536E83;">
      <strong>KEITH IT Support</strong> · <a href="mailto:IT@keithteam.com" style="color:#327864;text-decoration:none;">IT@keithteam.com</a>
    </div>
  </div>
</div>
"@

    # Dry-Run Safety Gate: NEVER invite VPs/EVPs, HR, or managers during Dry-Run
    $dryRunSendToSelf = ($null -ne $CalendarInvite.dryRunSendToSelf) -and [bool]$CalendarInvite.dryRunSendToSelf
    $effectiveSubject = $subject
    $effectiveReq     = $reqEmails
    $effectiveOpt     = $optEmails

    if ($IsDryRun) {
        $selfEmail = ([string]$ExecutedByEmail).Trim()
        $validSelf = ($selfEmail -match '^[^@\s]+@keithteam\.com$')
        if (-not $dryRunSendToSelf -or -not $validSelf) {
            $planLog = "[Dry-Run] Planned 1st Day Calendar Invite '$subject' ($startIso - $endIso Eastern; Location: $evtLocation; Required: $($reqEmails.Count), Optional: $($optEmails.Count)) — Graph POST skipped."
            return [ordered]@{
                calendarEventId  = $null
                calendarICalUId  = $null
                calendarWebLink  = $null
                calendarSubject  = $subject
                calendarStart    = $startIso
                calendarEnd      = $endIso
                calendarLocation = $evtLocation
                calendarRequired = @($reqEmails)
                calendarOptional = @($optEmails)
                calendarStatus   = 'DryRunSkipped'
                calendarError    = $null
                logMessage       = $planLog
            }
        }

        if (-not $effectiveSubject.StartsWith('[DRY-RUN]', [System.StringComparison]::OrdinalIgnoreCase)) {
            $effectiveSubject = "[DRY-RUN] $effectiveSubject"
        }
        $effectiveReq = @($selfEmail)
        $effectiveOpt = @()
    }

    # Build Microsoft Graph Event Payload
    $graphAttendees = New-Object 'System.Collections.Generic.List[object]'
    foreach ($addr in $effectiveReq) {
        $graphAttendees.Add([ordered]@{
            emailAddress = [ordered]@{ address = $addr; name = $addr }
            type         = 'required'
        })
    }
    foreach ($addr in $effectiveOpt) {
        $graphAttendees.Add([ordered]@{
            emailAddress = [ordered]@{ address = $addr; name = $addr }
            type         = 'optional'
        })
    }

    $eventPayload = [ordered]@{
        subject         = $effectiveSubject
        body            = [ordered]@{
            contentType = 'HTML'
            content     = $bodyHtml
        }
        start           = [ordered]@{
            dateTime = $startIso
            timeZone = 'Eastern Standard Time'
        }
        end             = [ordered]@{
            dateTime = $endIso
            timeZone = 'Eastern Standard Time'
        }
        location        = [ordered]@{
            displayName = $evtLocation
        }
        isOnlineMeeting = $false
        attendees       = $graphAttendees.ToArray()
    }

    $tokInfo = Get-KeithGraphTokenInfo
    if (-not $tokInfo.ok -or [string]::IsNullOrWhiteSpace($tokInfo.accessToken)) {
        $errMsg = Get-KeithFirstString @($tokInfo.error, 'Unable to acquire Microsoft Graph token.')
        return [ordered]@{
            calendarEventId  = $null
            calendarICalUId  = $null
            calendarWebLink  = $null
            calendarSubject  = $effectiveSubject
            calendarStart    = $startIso
            calendarEnd      = $endIso
            calendarLocation = $evtLocation
            calendarRequired = @($effectiveReq)
            calendarOptional = @($effectiveOpt)
            calendarStatus   = 'Failed'
            calendarError    = $errMsg
            logMessage       = "[Calendar] Failed to acquire Graph token for 1st Day invite: $errMsg"
        }
    }

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch {}

    $calendarOwner = $script:KeithConfig.DefaultMailSender
    $uri = "https://graph.microsoft.com/v1.0/users/$calendarOwner/events"
    $jsonBody = $eventPayload | ConvertTo-Json -Depth 10
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($jsonBody)

    try {
        $resp = Invoke-WebRequest -Method POST -Uri $uri `
            -Headers @{
                Authorization  = "Bearer $($tokInfo.accessToken)"
                'Content-Type' = 'application/json; charset=utf-8'
            } `
            -Body $bodyBytes -UseBasicParsing -TimeoutSec 20 -ErrorAction Stop

        $created = $resp.Content | ConvertFrom-Json -ErrorAction Stop
        $evId    = Get-KeithFirstString @($created.id)
        $icalId  = Get-KeithFirstString @($created.iCalUId)
        $webLink = Get-KeithFirstString @($created.webLink)
        $finalStatus = if ($IsDryRun) { 'DryRunCreated' } else { 'Created' }
        $logLine = if ($IsDryRun) {
            "[Dry-Run Calendar] Created test event '$effectiveSubject' on $calendarOwner ONLY for $($effectiveReq -join ', ') (EventId: $evId)."
        } else {
            "[Calendar] Created 1st Day event '$effectiveSubject' on $calendarOwner (Required: $($effectiveReq.Count), Optional: $($effectiveOpt.Count), EventId: $evId)."
        }

        return [ordered]@{
            calendarEventId  = $evId
            calendarICalUId  = $icalId
            calendarWebLink  = $webLink
            calendarSubject  = $effectiveSubject
            calendarStart    = $startIso
            calendarEnd      = $endIso
            calendarLocation = $evtLocation
            calendarRequired = @($effectiveReq)
            calendarOptional = @($effectiveOpt)
            calendarStatus   = $finalStatus
            calendarError    = $null
            logMessage       = $logLine
        }
    }
    catch {
        $statusCode = 0
        $errDetail = $_.Exception.Message
        if ($_.Exception.Response) {
            try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
            try {
                $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
                $respText = $sr.ReadToEnd()
                $sr.Close()
                if (-not [string]::IsNullOrWhiteSpace($respText)) {
                    $errDetail = "HTTP $($statusCode): $respText"
                    try {
                        $ej = $respText | ConvertFrom-Json -ErrorAction Stop
                        if ($ej.error -and $ej.error.message) {
                            $errDetail = "HTTP $statusCode ($($ej.error.code)): $($ej.error.message)"
                        }
                    } catch {}
                }
            } catch {}
        }

        $isForbidden = ($statusCode -eq 403) -or ($errDetail -match '403|AccessDenied|ErrorAccessDenied|Authorization_RequestDenied')
        $failStatus  = if ($isForbidden) { 'PermissionRequired' } else { 'Failed' }
        $logPrefix   = if ($isForbidden) { '[Calendar PermissionRequired]' } else { '[Calendar Failed]' }

        return [ordered]@{
            calendarEventId  = $null
            calendarICalUId  = $null
            calendarWebLink  = $null
            calendarSubject  = $effectiveSubject
            calendarStart    = $startIso
            calendarEnd      = $endIso
            calendarLocation = $evtLocation
            calendarRequired = @($effectiveReq)
            calendarOptional = @($effectiveOpt)
            calendarStatus   = $failStatus
            calendarError    = $errDetail
            logMessage       = "$logPrefix Non-fatal Graph calendar error on $($calendarOwner): $errDetail"
        }
    }
}

function Send-KeithTeamsWebhook {
    <#
    .SYNOPSIS
        Posts onboarding notifications to KEITH's "Any user in my tenant" Power Platform Teams webhook
        using an Entra OAuth2 Bearer token for https://service.flow.microsoft.com//.default.
        Includes BOTH formatted top-level HTML `text` and Adaptive Card v1.4 `attachments`.
    #>
    param(
        [Parameter(Mandatory)]$Record,
        [ValidateSet('hr-handoff', 'it-completed')][string]$EventType = 'hr-handoff',
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl,
        [string]$WebhookUrl = $script:KeithConfig.TeamsWebhookUrl
    )

    if ([string]::IsNullOrWhiteSpace($WebhookUrl)) {
        return @{
            sent         = $false
            statusCode   = 0
            responseBody = ''
            tokenSource  = ''
            deepLinkUrl  = ''
            error        = 'TEAMS_ONBOARDING_WEBHOOK_URL is not configured.'
        }
    }

    $canonicalBase = $script:KeithConfig.PortalBaseUrl.TrimEnd('/')
    $handoffIdEsc  = [uri]::EscapeDataString([string]$Record.handoffId)
    $part2Url      = "$canonicalBase/?tab=it-queue&handoffId=$handoffIdEsc"
    $historyUrl    = "$canonicalBase/?tab=it-history"

    $empEsc    = ConvertTo-KeithHtmlEncoded ([string]$Record.employeeName)
    $titleEsc  = ConvertTo-KeithHtmlEncoded ([string]$Record.title)
    $deptEsc   = ConvertTo-KeithHtmlEncoded ([string]$Record.department)
    $locEsc    = ConvertTo-KeithHtmlEncoded ([string]$Record.location)
    $startText = if ($Record.startDate) { [string]$Record.startDate } else { 'TBD' }
    $startEsc  = ConvertTo-KeithHtmlEncoded $startText
    $subEsc    = ConvertTo-KeithHtmlEncoded "$($Record.submittedByName) ($($Record.submittedByEmail))"
    $hidEsc    = ConvertTo-KeithHtmlEncoded ([string]$Record.handoffId)

    if ($EventType -eq 'it-completed') {
        $execName    = if ($Record.executedByName) { [string]$Record.executedByName } else { 'IT Admin' }
        $execEsc     = ConvertTo-KeithHtmlEncoded $execName
        $assignedEsc = ConvertTo-KeithHtmlEncoded ([string]$Record.assignedEmail)
        $summaryText = "<p><strong>KEITH Onboarding Completed by $execEsc</strong></p>" +
                       "<p><strong>New Hire Name:</strong> $empEsc<br/>" +
                       "<strong>Assigned Email:</strong> $assignedEsc<br/>" +
                       "<strong>Title &amp; Dept:</strong> $titleEsc &middot; $deptEsc ($locEsc)<br/>" +
                       "<strong>Start Date:</strong> $startEsc<br/>" +
                       "<a href=`"$historyUrl`">View IT Ledger &rarr;</a></p>"

        $cardBody = @{
            type        = 'message'
            text        = $summaryText
            attachments = @(
                @{
                    contentType = 'application/vnd.microsoft.card.adaptive'
                    contentUrl  = $null
                    content     = @{
                        '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'
                        type      = 'AdaptiveCard'
                        version   = '1.4'
                        body      = @(
                            @{
                                type   = 'TextBlock'
                                text   = "Completed by $execName"
                                weight = 'Bolder'
                                size   = 'Medium'
                                color  = 'Good'
                            }
                            @{
                                type  = 'FactSet'
                                facts = @(
                                    @{ title = 'New Hire'; value = [string]$Record.employeeName }
                                    @{ title = 'Assigned Email'; value = [string]$Record.assignedEmail }
                                    @{ title = 'Department / Office'; value = "$($Record.department) - $($Record.location)" }
                                    @{ title = 'Start Date'; value = $startText }
                                )
                            }
                        )
                        actions   = @(
                            @{
                                type  = 'Action.OpenUrl'
                                title = 'View IT Ledger'
                                url   = $historyUrl
                            }
                        )
                    }
                }
            )
        }
    }
    else {
        $isDryCard   = [bool]$Record.isDryRun
        $dryPrefix   = if ($isDryCard) { '[DRY-RUN SIMULATION] ' } else { '' }
        $empTypeText = Get-KeithFirstString @($Record.employmentType, $(if ($Record.hrData) { $Record.hrData.employmentType } else { $null }), 'Full-Time')
        $orientText  = Get-KeithFirstString @($Record.orientationMode, $(if ($Record.hrData) { $Record.hrData.orientationMode } else { $null }), 'In-Person')
        $transText   = Get-KeithFirstString @($Record.transitionNotes, $(if ($Record.hrData) { $Record.hrData.transitionNotes } else { $null }))
        $orientFull  = if ($transText) { "$orientText ($transText)" } else { $orientText }
        $reservedEm  = Get-KeithFirstString @($Record.assignedEmail, $Record.proposedEmail, $(if ($Record.hrData) { $Record.hrData.proposedEmail } else { $null }), 'Pending IT Assignment')

        $empTypeEsc  = ConvertTo-KeithHtmlEncoded $empTypeText
        $orientEsc   = ConvertTo-KeithHtmlEncoded $orientFull
        $resEmailEsc = ConvertTo-KeithHtmlEncoded $reservedEm

        $mobileReqItems = Get-KeithRequestedMobileEquipment -HrData $Record.hrData
        $personalAppsFlag = Get-KeithFirstString @($Record.installMobileApps, $(if ($Record.hrData) { $Record.hrData.installMobileApps } else { $null }), 'No')
        $personalAppsYes  = ($personalAppsFlag -ieq 'Yes')
        $hasMobileAlert   = ($mobileReqItems.Count -gt 0 -or $personalAppsYes)

        $mobileReqValue    = if ($mobileReqItems.Count -gt 0) { $mobileReqItems -join ', ' } else { 'None' }
        $personalAppsValue = if ($personalAppsYes) { 'YES - Install Outlook, Teams & Deltek on personal phone' } else { 'No' }
        $mobileAlertBanner = if ($hasMobileAlert) {
            $alertParts = New-Object System.Collections.Generic.List[string]
            if ($mobileReqItems.Count -gt 0) { $alertParts.Add("Mobile/Cellular: $($mobileReqItems -join ', ')") }
            if ($personalAppsYes) { $alertParts.Add('Personal Phone Setup: Outlook, Teams & Deltek') }
            "ATTENTION IT — $($alertParts -join ' | ')"
        } else { '' }

        $mobileHtmlLines = ''
        if ($mobileReqItems.Count -gt 0) {
            $mobileHtmlLines += "<strong>Mobile / Cellular Requested:</strong> $(ConvertTo-KeithHtmlEncoded $mobileReqValue)<br/>"
        }
        if ($personalAppsYes) {
            $mobileHtmlLines += "<strong>Personal Phone Setup (Outlook, Teams &amp; Deltek):</strong> YES<br/>"
        }

        $summaryText = "<p><strong>$($dryPrefix)New Hire Onboarding Handoff: $empEsc</strong></p>" +
                       $(if ($hasMobileAlert) { "<p><strong>$(ConvertTo-KeithHtmlEncoded $mobileAlertBanner)</strong></p>" } else { '' }) +
                       "<p><strong>Reserved Email:</strong> $resEmailEsc<br/>" +
                       "<strong>Title:</strong> $titleEsc<br/>" +
                       "<strong>Orientation:</strong> $orientEsc<br/>" +
                       $mobileHtmlLines +
                       "<strong>Department:</strong> $deptEsc ($locEsc)<br/>" +
                       "<strong>Start Date:</strong> $startEsc<br/>" +
                       "<strong>HR Submitter:</strong> $subEsc<br/>" +
                       "<strong>Handoff ID:</strong> $hidEsc<br/>" +
                       "<a href=`"$part2Url`">Complete IT Setup (Part 2) &rarr;</a></p>"

        $headerBlock = @{
            type   = 'TextBlock'
            text   = "$($dryPrefix)New Hire Onboarding Handoff: $($Record.employeeName)"
            weight = 'Bolder'
            size   = 'Medium'
            wrap   = $true
        }
        if ($isDryCard) {
            $headerBlock['color'] = 'Warning'
        }

        $cardBodyElements = New-Object 'System.Collections.Generic.List[object]'
        $cardBodyElements.Add($headerBlock)
        $cardBodyElements.Add(@{
            type = 'TextBlock'
            text = if ($isDryCard) {
                "[DRY-RUN SIMULATION] Test HR submission for $($Record.employeeName) — no live AD/M365 provisioning will run."
            } else {
                "<at>Doyle English</at> <at>Alexis Morales</at> <at>D'Angelo Brown</at> - HR submitted a new hire request ready for Part 2 IT Setup."
            }
            wrap = $true
        })
        if ($hasMobileAlert) {
            $cardBodyElements.Add(@{
                type   = 'TextBlock'
                text   = $mobileAlertBanner
                weight = 'Bolder'
                color  = 'Attention'
                wrap   = $true
            })
        }

        $factsList = New-Object 'System.Collections.Generic.List[object]'
        $factsList.Add(@{ title = 'Reserved Email'; value = $reservedEm })
        $factsList.Add(@{ title = 'Role'; value = "$($Record.title) ($($Record.department))" })
        $factsList.Add(@{ title = 'Employment Type'; value = $empTypeText })
        $factsList.Add(@{ title = 'Orientation'; value = $orientFull })
        if ($mobileReqItems.Count -gt 0 -or $personalAppsYes) {
            $factsList.Add(@{ title = 'Mobile / Cellular Requested'; value = $mobileReqValue })
            $factsList.Add(@{ title = 'Personal Phone Setup (Outlook, Teams & Deltek)'; value = $personalAppsValue })
        }
        $factsList.Add(@{ title = 'Location'; value = [string]$Record.location })
        $factsList.Add(@{ title = 'Start Date'; value = $startText })
        $factsList.Add(@{ title = 'Submitted By'; value = "$($Record.submittedByName) ($($Record.submittedByEmail))" })
        $factsList.Add(@{ title = 'Handoff ID'; value = [string]$Record.handoffId })

        $cardBodyElements.Add(@{
            type  = 'FactSet'
            facts = $factsList.ToArray()
        })

        $cardBody = @{
            type        = 'message'
            text        = $summaryText
            attachments = @(
                @{
                    contentType = 'application/vnd.microsoft.card.adaptive'
                    contentUrl  = $null
                    content     = @{
                        '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'
                        type      = 'AdaptiveCard'
                        version   = '1.4'
                        body      = $cardBodyElements.ToArray()
                        actions   = @(
                            @{
                                type  = 'Action.OpenUrl'
                                title = if ($isDryCard) { 'Open Dry-Run Handoff (Part 2) ->' } else { 'Complete IT Setup (Part 2) ->' }
                                url   = $part2Url
                            }
                        )
                        msteams   = @{
                            entities = @(
                                @{
                                    type      = 'mention'
                                    text      = '<at>Doyle English</at>'
                                    mentioned = @{ id = 'denglish@keithteam.com'; name = 'Doyle English' }
                                }
                                @{
                                    type      = 'mention'
                                    text      = '<at>Alexis Morales</at>'
                                    mentioned = @{ id = 'amorales@keithteam.com'; name = 'Alexis Morales' }
                                }
                                @{
                                    type      = 'mention'
                                    text      = "<at>D'Angelo Brown</at>"
                                    mentioned = @{ id = 'dbrown@keithteam.com'; name = "D'Angelo Brown" }
                                }
                            )
                        }
                    }
                }
            )
        }
    }

    $tokenSource = ''
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        $tok = Get-KeithOAuth2ClientCredentialsToken -Scope $script:KeithConfig.FlowScope
        $tokenSource = [string]$tok.source
        $json = $cardBody | ConvertTo-Json -Depth 14
        $jsonBytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $headers = @{
            Authorization  = "Bearer $($tok.accessToken)"
            'Content-Type' = 'application/json; charset=utf-8'
        }
        $resp = Invoke-WebRequest -Method Post -Uri $WebhookUrl -Headers $headers -Body $jsonBytes -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        $statusCode = [int]$resp.StatusCode
        return @{
            sent         = ($statusCode -ge 200 -and $statusCode -lt 300)
            statusCode   = $statusCode
            responseBody = [string]$resp.Content
            tokenSource  = $tokenSource
            deepLinkUrl  = if ($EventType -eq 'it-completed') { $historyUrl } else { $part2Url }
            error        = $null
        }
    }
    catch {
        $statusCode = 0
        $errBody = ''
        if ($_.Exception.Response) {
            try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
            try {
                $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
                $errBody = $sr.ReadToEnd()
                $sr.Dispose()
            } catch {}
        }
        Write-Warning "Teams Power Platform webhook dispatch failed (HTTP $statusCode): $($_.Exception.Message) $errBody"
        return @{
            sent         = $false
            statusCode   = $statusCode
            responseBody = $errBody
            tokenSource  = $tokenSource
            deepLinkUrl  = if ($EventType -eq 'it-completed') { $historyUrl } else { $part2Url }
            error        = $_.Exception.Message
        }
    }
}

function Send-KeithTeamsWebhookCard {
    param(
        [Parameter(Mandatory)]$Record,
        [ValidateSet('hr-handoff', 'it-completed')][string]$EventType = 'hr-handoff',
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl,
        [string]$WebhookUrl = $script:KeithConfig.TeamsWebhookUrl
    )
    return (Send-KeithTeamsWebhook -Record $Record -EventType $EventType -PortalBaseUrl $PortalBaseUrl -WebhookUrl $WebhookUrl)
}

function Get-KeithBgRunspacePool {
    if ($null -eq $script:KeithBgRunspacePool -or $script:KeithBgRunspacePool.RunspacePoolStateInfo.State -ne 'Opened') {
        $pool = [runspacefactory]::CreateRunspacePool(1, 4)
        $pool.Open()
        $script:KeithBgRunspacePool = $pool
    }
    return $script:KeithBgRunspacePool
}

function Clear-KeithCompletedBgHandles {
    $nowUtc = [DateTimeOffset]::UtcNow
    for ($i = $script:KeithBgNotificationHandles.Count - 1; $i -ge 0; $i--) {
        $h = $script:KeithBgNotificationHandles[$i]
        try {
            if ($h.AsyncResult -and $h.AsyncResult.IsCompleted) {
                try { $null = $h.PowerShell.EndInvoke($h.AsyncResult) } catch {}
                try { $h.PowerShell.Dispose() } catch {}
                $script:KeithBgNotificationHandles.RemoveAt($i)
            }
            elseif ($h.StartedAtUtc -and (($nowUtc - $h.StartedAtUtc).TotalSeconds -gt 60)) {
                # Non-blocking async stop for any stale worker (>60s) — NEVER block the HTTP listener thread
                try { $null = $h.PowerShell.BeginStop($null, $null) } catch {}
                $script:KeithBgNotificationHandles.RemoveAt($i)
            }
        }
        catch {
            try { $script:KeithBgNotificationHandles.RemoveAt($i) } catch {}
        }
    }
}

function Start-KeithAsyncHrSubmitNotifications {
    <#
    .SYNOPSIS
        Dispatches HR Part 1 IT Alert Email (Graph) + Microsoft Teams Power Platform Webhook
        in a lightweight background PowerShell Runspace with strict 10s HTTP timeouts,
        logging completion/failure to portal-listener.log and updating teamsNotified/itEmailSent
        on submissions.json under the global named mutex.
        Ensures POST /api/onboard/hr-submit returns immediately after persisting submissions.json.
    #>
    param(
        [Parameter(Mandatory)]$Record,
        [Parameter(Mandatory)][string]$AlertHtml,
        [Parameter(Mandatory)][string]$AlertSubject,
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl
    )

    Clear-KeithCompletedBgHandles

    $handoffId  = [string]$Record.handoffId
    $webhookUrl = [string]$script:KeithConfig.TeamsWebhookUrl
    $mailFrom   = [string]$script:KeithConfig.DefaultMailSender
    $tenantId   = [string]$script:KeithConfig.TenantId
    $clientId   = [string]$script:KeithConfig.ClientId
    $flowScope  = [string]$script:KeithConfig.FlowScope
    $graphScope = [string]$script:KeithConfig.GraphScope
    $subPath    = [string]$script:KeithConfig.SubmissionsPath
    $mutexName  = [string]$script:LedgerMutexName
    $logPath    = [string]$script:KeithConfig.ListenerLogPath

    # Pre-build Teams card payload synchronously (pure in-memory string/hashtable work, <2ms)
    $canonicalBase = $PortalBaseUrl.TrimEnd('/')
    $handoffIdEsc  = [uri]::EscapeDataString($handoffId)
    $part2Url      = "$canonicalBase/?tab=it-queue&handoffId=$handoffIdEsc"
    $isDryCard     = [bool]$Record.isDryRun
    $dryPrefix     = if ($isDryCard) { '[DRY-RUN SIMULATION] ' } else { '' }
    $empTypeText   = Get-KeithFirstString @($Record.employmentType, $(if ($Record.hrData) { $Record.hrData.employmentType } else { $null }), 'Full-Time')
    $orientText    = Get-KeithFirstString @($Record.orientationMode, $(if ($Record.hrData) { $Record.hrData.orientationMode } else { $null }), 'In-Person')
    $transText     = Get-KeithFirstString @($Record.transitionNotes, $(if ($Record.hrData) { $Record.hrData.transitionNotes } else { $null }))
    $orientFull    = if ($transText) { "$orientText ($transText)" } else { $orientText }
    $reservedEm    = Get-KeithFirstString @($Record.assignedEmail, $Record.proposedEmail, $(if ($Record.hrData) { $Record.hrData.proposedEmail } else { $null }), 'Pending IT Assignment')
    $startText     = if ($Record.startDate) { [string]$Record.startDate } else { 'TBD' }

    $mobileReqItems   = Get-KeithRequestedMobileEquipment -HrData $Record.hrData
    $personalAppsFlag = Get-KeithFirstString @($Record.installMobileApps, $(if ($Record.hrData) { $Record.hrData.installMobileApps } else { $null }), 'No')
    $personalAppsYes  = ($personalAppsFlag -ieq 'Yes')
    $hasMobileAlert   = ($mobileReqItems.Count -gt 0 -or $personalAppsYes)
    $mobileReqValue   = if ($mobileReqItems.Count -gt 0) { $mobileReqItems -join ', ' } else { 'None' }
    $personalAppsVal  = if ($personalAppsYes) { 'YES - Install Outlook, Teams & Deltek on personal phone' } else { 'No' }
    $mobileAlertBanner = if ($hasMobileAlert) {
        $ap = New-Object 'System.Collections.Generic.List[string]'
        if ($mobileReqItems.Count -gt 0) { $ap.Add("Mobile/Cellular: $($mobileReqItems -join ', ')") }
        if ($personalAppsYes) { $ap.Add('Personal Phone Setup: Outlook, Teams & Deltek') }
        "ATTENTION IT — $($ap -join ' | ')"
    } else { '' }

    $mobileHtmlLines = ''
    if ($mobileReqItems.Count -gt 0) { $mobileHtmlLines += "<strong>Mobile / Cellular Requested:</strong> $(ConvertTo-KeithHtmlEncoded $mobileReqValue)<br/>" }
    if ($personalAppsYes) { $mobileHtmlLines += "<strong>Personal Phone Setup (Outlook, Teams &amp; Deltek):</strong> YES<br/>" }

    $summaryText = "<p><strong>$($dryPrefix)New Hire Onboarding Handoff: $(ConvertTo-KeithHtmlEncoded ([string]$Record.employeeName))</strong></p>" +
                   $(if ($hasMobileAlert) { "<p><strong>$(ConvertTo-KeithHtmlEncoded $mobileAlertBanner)</strong></p>" } else { '' }) +
                   "<p><strong>Reserved Email:</strong> $(ConvertTo-KeithHtmlEncoded $reservedEm)<br/>" +
                   "<strong>Title:</strong> $(ConvertTo-KeithHtmlEncoded ([string]$Record.title))<br/>" +
                   "<strong>Orientation:</strong> $(ConvertTo-KeithHtmlEncoded $orientFull)<br/>" +
                   $mobileHtmlLines +
                   "<strong>Department:</strong> $(ConvertTo-KeithHtmlEncoded ([string]$Record.department)) ($(ConvertTo-KeithHtmlEncoded ([string]$Record.location)))<br/>" +
                   "<strong>Start Date:</strong> $(ConvertTo-KeithHtmlEncoded $startText)<br/>" +
                   "<strong>HR Submitter:</strong> $(ConvertTo-KeithHtmlEncoded "$($Record.submittedByName) ($($Record.submittedByEmail))")<br/>" +
                   "<strong>Handoff ID:</strong> $(ConvertTo-KeithHtmlEncoded $handoffId)<br/>" +
                   "<a href=`"$part2Url`">Complete IT Setup (Part 2) &rarr;</a></p>"

    $headerBlock = @{
        type   = 'TextBlock'
        text   = "$($dryPrefix)New Hire Onboarding Handoff: $($Record.employeeName)"
        weight = 'Bolder'
        size   = 'Medium'
        wrap   = $true
    }
    if ($isDryCard) { $headerBlock['color'] = 'Warning' }

    $cardBodyElements = New-Object 'System.Collections.Generic.List[object]'
    $cardBodyElements.Add($headerBlock)
    $cardBodyElements.Add(@{
        type = 'TextBlock'
        text = if ($isDryCard) {
            "[DRY-RUN SIMULATION] Test HR submission for $($Record.employeeName) — no live AD/M365 provisioning will run."
        } else {
            "<at>Doyle English</at> <at>Alexis Morales</at> <at>D'Angelo Brown</at> - HR submitted a new hire request ready for Part 2 IT Setup."
        }
        wrap = $true
    })
    if ($hasMobileAlert) {
        $cardBodyElements.Add(@{
            type   = 'TextBlock'
            text   = $mobileAlertBanner
            weight = 'Bolder'
            color  = 'Attention'
            wrap   = $true
        })
    }

    $factsList = New-Object 'System.Collections.Generic.List[object]'
    $factsList.Add(@{ title = 'Reserved Email'; value = $reservedEm })
    $factsList.Add(@{ title = 'Role'; value = "$($Record.title) ($($Record.department))" })
    $factsList.Add(@{ title = 'Employment Type'; value = $empTypeText })
    $factsList.Add(@{ title = 'Orientation'; value = $orientFull })
    if ($mobileReqItems.Count -gt 0 -or $personalAppsYes) {
        $factsList.Add(@{ title = 'Mobile / Cellular Requested'; value = $mobileReqValue })
        $factsList.Add(@{ title = 'Personal Phone Setup (Outlook, Teams & Deltek)'; value = $personalAppsVal })
    }
    $factsList.Add(@{ title = 'Location'; value = [string]$Record.location })
    $factsList.Add(@{ title = 'Start Date'; value = $startText })
    $factsList.Add(@{ title = 'Submitted By'; value = "$($Record.submittedByName) ($($Record.submittedByEmail))" })
    $factsList.Add(@{ title = 'Handoff ID'; value = $handoffId })
    $cardBodyElements.Add(@{ type = 'FactSet'; facts = $factsList.ToArray() })

    $teamsJson = (@{
        type        = 'message'
        text        = $summaryText
        attachments = @(
            @{
                contentType = 'application/vnd.microsoft.card.adaptive'
                contentUrl  = $null
                content     = @{
                    '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'
                    type      = 'AdaptiveCard'
                    version   = '1.4'
                    body      = $cardBodyElements.ToArray()
                    actions   = @(
                        @{
                            type  = 'Action.OpenUrl'
                            title = if ($isDryCard) { 'Open Dry-Run Handoff (Part 2) ->' } else { 'Complete IT Setup (Part 2) ->' }
                            url   = $part2Url
                        }
                    )
                    msteams   = @{
                        entities = @(
                            @{ type = 'mention'; text = '<at>Doyle English</at>'; mentioned = @{ id = 'denglish@keithteam.com'; name = 'Doyle English' } }
                            @{ type = 'mention'; text = '<at>Alexis Morales</at>'; mentioned = @{ id = 'amorales@keithteam.com'; name = 'Alexis Morales' } }
                            @{ type = 'mention'; text = "<at>D'Angelo Brown</at>"; mentioned = @{ id = 'dbrown@keithteam.com'; name = "D'Angelo Brown" } }
                        )
                    }
                }
            }
        )
    }) | ConvertTo-Json -Depth 14

    $mailJson = (@{
        message         = @{
            subject      = $AlertSubject
            body         = @{ contentType = 'HTML'; content = $AlertHtml }
            toRecipients = @(@{ emailAddress = @{ address = $mailFrom } })
            ccRecipients = @()
        }
        saveToSentItems = $true
    }) | ConvertTo-Json -Depth 10

    # Pass warm cached tokens if available so the background worker skips token POST when warm
    $cachedFlowTok = $null
    if ($script:KeithTokenCache.ContainsKey($flowScope) -and $script:KeithTokenCache[$flowScope].expiresAt -gt ([DateTimeOffset]::UtcNow.AddMinutes(5))) {
        $cachedFlowTok = [string]$script:KeithTokenCache[$flowScope].accessToken
    }
    $cachedGraphTok = $null
    if ($script:KeithTokenCache.ContainsKey($graphScope) -and $script:KeithTokenCache[$graphScope].expiresAt -gt ([DateTimeOffset]::UtcNow.AddMinutes(5))) {
        $cachedGraphTok = [string]$script:KeithTokenCache[$graphScope].accessToken
    }

    $workerScript = {
        param($cfg)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        } catch {}

        $writeLog = {
            param([string]$msg, [string]$lvl = 'INFO')
            if ([string]::IsNullOrWhiteSpace($cfg.LogPath)) { return }
            $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
            $line = "[$ts] [BG] [$lvl] $msg"
            try { [System.IO.File]::AppendAllText($cfg.LogPath, "$line`r`n", [System.Text.UTF8Encoding]::new($false)) } catch {}
        }

        $toBase64Url = {
            param([byte[]]$bytes)
            return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
        }

        $getToken = {
            param([string]$scope, [string]$warmToken)
            if (-not [string]::IsNullOrWhiteSpace($warmToken)) { return $warmToken }

            # Route A: Microsoft Graph (*graph.microsoft.com*) -> Keith Onboarding-Offboarding Script X.509 Cert (NEVER webhook-secret.txt)
            if ($scope -like '*graph.microsoft.com*') {
                $certCid = if (-not [string]::IsNullOrWhiteSpace($cfg.ClientId)) { $cfg.ClientId.Trim() } else { 'f08253c0-3d62-48bd-941d-dd11a5f21188' }
                $certTid = if (-not [string]::IsNullOrWhiteSpace($cfg.TenantId)) { $cfg.TenantId.Trim() } else { '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21' }
                $thumbs = New-Object 'System.Collections.Generic.List[string]'
                foreach ($tp in @($cfg.CertThumbprints)) {
                    $tpClean = ([string]$tp).Trim().ToUpperInvariant()
                    if ($tpClean -and -not $thumbs.Contains($tpClean)) { $thumbs.Add($tpClean) }
                }
                $certXmlPath = 'C:\PS\KeithScriptCert.XML'
                if (Test-Path -LiteralPath $certXmlPath -PathType Leaf) {
                    try {
                        $xmlCfg = Import-Clixml -Path $certXmlPath -ErrorAction Stop
                        if ($xmlCfg.thumbprint) {
                            $xmlTp = ([string]$xmlCfg.thumbprint).Trim().ToUpperInvariant()
                            if ($xmlTp) {
                                if ($thumbs.Contains($xmlTp)) { [void]$thumbs.Remove($xmlTp) }
                                $thumbs.Insert(0, $xmlTp)
                            }
                        }
                        if ($xmlCfg.clientID -and -not [string]::IsNullOrWhiteSpace([string]$xmlCfg.clientID)) { $certCid = ([string]$xmlCfg.clientID).Trim() }
                        if ($xmlCfg.tenantID -and -not [string]::IsNullOrWhiteSpace([string]$xmlCfg.tenantID)) { $certTid = ([string]$xmlCfg.tenantID).Trim() }
                    } catch {}
                }
                $allCerts = @(Get-ChildItem -Path 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue | Where-Object { $_.HasPrivateKey })
                $cert = $null
                foreach ($wantTp in $thumbs) {
                    $cert = $allCerts | Where-Object { $_.Thumbprint -ieq $wantTp } | Select-Object -First 1
                    if ($cert) { break }
                }
                if (-not $cert) {
                    $cert = $allCerts | Where-Object { $_.Subject -match 'KEITH-DC01-Offboard|Keith Onboarding' } | Select-Object -First 1
                }
                if (-not $cert) { throw "Graph certificate not found in LocalMachine\My ($($thumbs -join ', '))." }

                $tUrl   = "https://login.microsoftonline.com/$certTid/oauth2/v2.0/token"
                $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                $x5t    = & $toBase64Url ($cert.GetCertHash())
                $hdrJson = (@{ alg = 'RS256'; typ = 'JWT'; x5t = $x5t } | ConvertTo-Json -Compress)
                $payJson = (@{
                    aud = $tUrl
                    iss = $certCid
                    sub = $certCid
                    jti = [guid]::NewGuid().ToString()
                    nbf = $nowSec - 60
                    exp = $nowSec + 600
                } | ConvertTo-Json -Compress)
                $signingInput = "$(& $toBase64Url ([System.Text.Encoding]::UTF8.GetBytes($hdrJson))).$(& $toBase64Url ([System.Text.Encoding]::UTF8.GetBytes($payJson)))"
                Add-Type -AssemblyName System.Core -ErrorAction SilentlyContinue
                $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
                if (-not $rsa) { throw "GetRSAPrivateKey returned null for cert $($cert.Thumbprint)." }
                $sigBytes = $rsa.SignData([System.Text.Encoding]::UTF8.GetBytes($signingInput), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
                $jwt = "$signingInput.$(& $toBase64Url $sigBytes)"
                $resp = Invoke-RestMethod -Method POST -Uri $tUrl -Body @{
                    client_id             = $certCid
                    scope                 = $scope
                    grant_type            = 'client_credentials'
                    client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
                    client_assertion      = $jwt
                } -TimeoutSec 10 -ErrorAction Stop
                return [string]$resp.access_token
            }

            # Route B: Power Automate (*service.flow.microsoft.com*) -> C:\PS\webhook-secret.txt (SecretFileJSON)
            $secretFile = 'C:\PS\webhook-secret.txt'
            if (-not (Test-Path -LiteralPath $secretFile -PathType Leaf)) { return $null }
            $raw = (Get-Content -LiteralPath $secretFile -Raw -Encoding UTF8 -ErrorAction Stop).Trim()
            $cid = $cfg.ClientId
            $tid = $cfg.TenantId
            $sec = $raw
            if ($raw.StartsWith('{')) {
                $sj = $raw | ConvertFrom-Json -ErrorAction Stop
                if ($sj.clientId) { $cid = ([string]$sj.clientId).Trim() }
                if ($sj.tenantId) { $tid = ([string]$sj.tenantId).Trim() }
                $sec = if ($sj.clientSecret) { ([string]$sj.clientSecret).Trim() } else { ([string]$sj.secret).Trim() }
            }
            elseif ($raw -match '^([0-9a-fA-F-]{36}):(.+)$') {
                $cid = $Matches[1].Trim()
                $sec = $Matches[2].Trim()
            }
            $tUrl = "https://login.microsoftonline.com/$tid/oauth2/v2.0/token"
            $resp = Invoke-RestMethod -Method POST -Uri $tUrl -Body @{
                client_id     = $cid
                client_secret = $sec
                scope         = $scope
                grant_type    = 'client_credentials'
            } -TimeoutSec 10 -ErrorAction Stop
            return [string]$resp.access_token
        }

        $teamsSent = $false
        $teamsStatus = 0
        $teamsErr = $null
        if (-not [string]::IsNullOrWhiteSpace($cfg.WebhookUrl)) {
            $tw = [System.Diagnostics.Stopwatch]::StartNew()
            try {
                $ftok = & $getToken $cfg.FlowScope $cfg.CachedFlowTok
                if (-not $ftok) { throw 'Flow OAuth2 token unavailable.' }
                $bytes = [System.Text.Encoding]::UTF8.GetBytes($cfg.TeamsJson)
                $resp = Invoke-WebRequest -Method Post -Uri $cfg.WebhookUrl `
                    -Headers @{ Authorization = "Bearer $ftok"; 'Content-Type' = 'application/json; charset=utf-8' } `
                    -Body $bytes -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                $teamsStatus = [int]$resp.StatusCode
                $teamsSent = ($teamsStatus -ge 200 -and $teamsStatus -lt 300)
                & $writeLog "[hr-submit-bg] handoffId=$($cfg.HandoffId) Teams webhook sent=$teamsSent HTTP=$teamsStatus ($($tw.ElapsedMilliseconds)ms)"
            }
            catch {
                $teamsErr = $_.Exception.Message
                & $writeLog "[hr-submit-bg] handoffId=$($cfg.HandoffId) Teams webhook FAILED ($($tw.ElapsedMilliseconds)ms): $teamsErr" 'WARN'
            }
        }

        $mailSent = $false
        $mailErr = $null
        $mw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $gtok = & $getToken $cfg.GraphScope $cfg.CachedGraphTok
            if (-not $gtok) { throw 'Graph OAuth2 token unavailable.' }
            $mUri = "https://graph.microsoft.com/v1.0/users/$($cfg.MailFrom)/sendMail"
            $mBytes = [System.Text.Encoding]::UTF8.GetBytes($cfg.MailJson)
            $null = Invoke-WebRequest -Method POST -Uri $mUri `
                -Headers @{ Authorization = "Bearer $gtok"; 'Content-Type' = 'application/json; charset=utf-8' } `
                -Body $mBytes -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
            $mailSent = $true
            & $writeLog "[hr-submit-bg] handoffId=$($cfg.HandoffId) IT alert email sent=True ($($mw.ElapsedMilliseconds)ms)"
        }
        catch {
            $mailErr = $_.Exception.Message
            & $writeLog "[hr-submit-bg] handoffId=$($cfg.HandoffId) IT alert email FAILED ($($mw.ElapsedMilliseconds)ms): $mailErr" 'WARN'
        }

        # Safely update teamsNotified & itEmailSent in submissions.json under the global named mutex
        if ($cfg.SubmissionsPath -and (Test-Path -LiteralPath $cfg.SubmissionsPath -PathType Leaf)) {
            $mutex = New-Object System.Threading.Mutex($false, $cfg.MutexName)
            $acquired = $false
            try {
                try { $acquired = $mutex.WaitOne(5000) }
                catch [System.Threading.AbandonedMutexException] { $acquired = $true }
                if ($acquired) {
                    $rawText = [System.IO.File]::ReadAllText($cfg.SubmissionsPath, [System.Text.Encoding]::UTF8)
                    if (-not [string]::IsNullOrWhiteSpace($rawText)) {
                        $rows = @($rawText | ConvertFrom-Json -ErrorAction Stop)
                        $changed = $false
                        foreach ($row in $rows) {
                            if ($null -ne $row -and [string]$row.handoffId -eq $cfg.HandoffId) {
                                $row | Add-Member -NotePropertyName teamsNotified   -NotePropertyValue $teamsSent   -Force
                                $row | Add-Member -NotePropertyName teamsStatusCode -NotePropertyValue $teamsStatus -Force
                                $row | Add-Member -NotePropertyName itEmailSent     -NotePropertyValue $mailSent    -Force
                                $changed = $true
                                break
                            }
                        }
                        if ($changed) {
                            $outJson = ConvertTo-Json -InputObject @($rows) -Depth 14
                            if ($rows.Count -eq 1 -and -not $outJson.TrimStart().StartsWith('[')) {
                                $outJson = "[$outJson]"
                            }
                            $tmp = "$($cfg.SubmissionsPath).tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
                            [System.IO.File]::WriteAllText($tmp, $outJson, [System.Text.UTF8Encoding]::new($false))
                            Move-Item -LiteralPath $tmp -Destination $cfg.SubmissionsPath -Force
                        }
                    }
                }
            }
            catch {
                & $writeLog "[hr-submit-bg] handoffId=$($cfg.HandoffId) Ledger status update failed: $($_.Exception.Message)" 'WARN'
            }
            finally {
                if ($acquired) { try { $mutex.ReleaseMutex() } catch {} }
                $mutex.Dispose()
            }
        }
        & $writeLog "[hr-submit-bg] handoffId=$($cfg.HandoffId) Background dispatch finished in $($sw.ElapsedMilliseconds)ms (teamsNotified=$teamsSent, itEmailSent=$mailSent)"
    }

    try {
        $pool = Get-KeithBgRunspacePool
        $ps = [powershell]::Create()
        $ps.RunspacePool = $pool
        $null = $ps.AddScript($workerScript).AddArgument([pscustomobject]@{
            HandoffId       = $handoffId
            WebhookUrl      = $webhookUrl
            MailFrom        = $mailFrom
            TenantId        = $tenantId
            ClientId        = $clientId
            CertThumbprints = @($script:KeithConfig.CertThumbprints)
            FlowScope       = $flowScope
            GraphScope      = $graphScope
            SubmissionsPath = $subPath
            MutexName       = $mutexName
            LogPath         = $logPath
            TeamsJson       = $teamsJson
            MailJson        = $mailJson
            CachedFlowTok   = $cachedFlowTok
            CachedGraphTok  = $cachedGraphTok
        })
        $asyncRes = $ps.BeginInvoke()
        $script:KeithBgNotificationHandles.Add([pscustomobject]@{
            PowerShell   = $ps
            AsyncResult  = $asyncRes
            HandoffId    = $handoffId
            StartedAtUtc = [DateTimeOffset]::UtcNow
        })
        return @{ queued = $true; mode = 'async-runspace-pool'; error = $null }
    }
    catch {
        Write-KeithBackendLog "[hr-submit] Failed to spawn background notification worker for $($handoffId): $($_.Exception.Message)" -Level 'WARN'
        return @{ queued = $false; mode = 'failed'; error = $_.Exception.Message }
    }
}

# ==============================================================================
#  Microphase 6: 1-Click Start Date Rescheduler (Graph PATCH + Async Alerts)
# ==============================================================================

function Update-KeithFirstDayCalendarEvent {
    <#
    .SYNOPSIS
        Moves an existing IT@keithteam.com 1st Day Outlook calendar event via Microsoft Graph PATCH
        using the Keith Onboarding-Offboarding Script certificate token (Calendars.ReadWrite),
        prepending an amber START DATE UPDATED banner to the HTML body. Non-fatal on 404 or error.
    #>
    param(
        [AllowNull()][string]$CalendarEventId,
        [Parameter(Mandatory)][string]$OldDate,
        [Parameter(Mandatory)][string]$NewDate,
        [string]$NewStartTime = '08:00',
        [string]$NewEndTime = '08:30',
        [string]$Reason = '',
        [string]$ChangedBy = '',
        [string]$EmployeeName = '',
        [string]$Location = '',
        [string]$HandoffId = '',
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl
    )

    if ([string]::IsNullOrWhiteSpace($CalendarEventId)) {
        return [ordered]@{
            status          = 'NoCalendarEvent'
            calendarUpdated = $false
            error           = $null
        }
    }

    $tokInfo = Get-KeithGraphTokenInfo
    if (-not $tokInfo.ok -or [string]::IsNullOrWhiteSpace($tokInfo.accessToken)) {
        return [ordered]@{
            status          = 'Failed'
            calendarUpdated = $false
            error           = Get-KeithFirstString @($tokInfo.error, 'Unable to acquire Microsoft Graph certificate token.')
        }
    }

    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch {}

    $sTime = if ($NewStartTime -match '^\d{2}:\d{2}$') { "$($NewStartTime):00" } else { $NewStartTime }
    $eTime = if ($NewEndTime -match '^\d{2}:\d{2}$') { "$($NewEndTime):00" } else { $NewEndTime }
    $startIso = "$($NewDate)T$($sTime)"
    $endIso   = "$($NewDate)T$($eTime)"

    $calendarOwner = $script:KeithConfig.DefaultMailSender
    $evIdEsc       = [uri]::EscapeDataString($CalendarEventId.Trim())
    $eventUri      = "https://graph.microsoft.com/v1.0/users/$calendarOwner/events/$evIdEsc"
    $authHdr       = @{ Authorization = "Bearer $($tokInfo.accessToken)" }

    $existingBodyHtml = ''
    try {
        $getResp = Invoke-WebRequest -Method GET -Uri "$($eventUri)?`$select=id,body" -Headers $authHdr -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop
        $getObj  = $getResp.Content | ConvertFrom-Json -ErrorAction Stop
        if ($getObj -and $getObj.body -and $getObj.body.content) {
            $existingBodyHtml = [string]$getObj.body.content
        }
    }
    catch {
        $gCode = 0
        if ($_.Exception.Response) {
            try { $gCode = [int]$_.Exception.Response.StatusCode } catch {}
        }
        if ($gCode -eq 404) {
            return [ordered]@{
                status          = 'EventNotFound'
                calendarUpdated = $false
                error           = "Outlook calendar event '$CalendarEventId' was not found (HTTP 404 — may have been deleted)."
            }
        }
    }

    $reasonLine = if (-not [string]::IsNullOrWhiteSpace($Reason)) {
        "<div style=`"margin-top:4px;font-size:12px;color:#78350F;`"><strong>Reason:</strong> $(ConvertTo-KeithHtmlEncoded $Reason)</div>"
    } else { '' }
    $portalLink = "$($PortalBaseUrl.TrimEnd('/'))/?tab=it-queue&handoffId=$([uri]::EscapeDataString($HandoffId))"
    $bannerHtml = @"
<div style="font-family:'Segoe UI',Arial,sans-serif;background-color:#FEF3C7;border:1px solid #F59E0B;border-left:5px solid #D97706;border-radius:6px;padding:12px 16px;margin-bottom:14px;">
  <div style="font-size:11px;font-weight:800;letter-spacing:0.8px;text-transform:uppercase;color:#B45309;">START DATE UPDATED</div>
  <div style="font-size:14px;font-weight:700;color:#4C4256;margin-top:3px;">Moved from $(ConvertTo-KeithHtmlEncoded $OldDate) to $(ConvertTo-KeithHtmlEncoded $NewDate) ($(ConvertTo-KeithHtmlEncoded $NewStartTime) – $(ConvertTo-KeithHtmlEncoded $NewEndTime) ET)</div>
  $reasonLine
  <div style="margin-top:4px;font-size:11.5px;color:#92400E;">Updated by $(ConvertTo-KeithHtmlEncoded $ChangedBy) · <a href="$portalLink" style="color:#327864;font-weight:700;">View Onboarding Record</a></div>
</div>
"@

    $finalBodyHtml = if (-not [string]::IsNullOrWhiteSpace($existingBodyHtml)) {
        if ($existingBodyHtml -match '(?i)<body[^>]*>') {
            [regex]::Replace($existingBodyHtml, '(?i)(<body[^>]*>)', "`$1`n$bannerHtml", 1)
        } else {
            "$bannerHtml`n$existingBodyHtml"
        }
    } else {
        "$bannerHtml<p style=`"font-family:'Segoe UI',Arial,sans-serif;font-size:13px;color:#1f1b24;`">1st Day Onboarding for <strong>$(ConvertTo-KeithHtmlEncoded $EmployeeName)</strong> ($(ConvertTo-KeithHtmlEncoded $Location)).</p>"
    }

    $patchObj = [ordered]@{
        start = [ordered]@{ dateTime = $startIso; timeZone = 'Eastern Standard Time' }
        end   = [ordered]@{ dateTime = $endIso;   timeZone = 'Eastern Standard Time' }
        body  = [ordered]@{ contentType = 'HTML'; content = $finalBodyHtml }
    }
    $patchBytes = [System.Text.Encoding]::UTF8.GetBytes(($patchObj | ConvertTo-Json -Depth 6))

    try {
        $null = Invoke-WebRequest -Method PATCH -Uri $eventUri `
            -Headers @{
                Authorization  = "Bearer $($tokInfo.accessToken)"
                'Content-Type' = 'application/json; charset=utf-8'
            } `
            -Body $patchBytes -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop

        return [ordered]@{
            status          = 'Updated'
            calendarUpdated = $true
            error           = $null
        }
    }
    catch {
        $statusCode = 0
        $errDetail = $_.Exception.Message
        if ($_.Exception.Response) {
            try { $statusCode = [int]$_.Exception.Response.StatusCode } catch {}
            try {
                $sr = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
                $respText = $sr.ReadToEnd()
                $sr.Close()
                if (-not [string]::IsNullOrWhiteSpace($respText)) {
                    $errDetail = "HTTP $($statusCode): $respText"
                    try {
                        $ej = $respText | ConvertFrom-Json -ErrorAction Stop
                        if ($ej.error -and $ej.error.message) {
                            $errDetail = "HTTP $statusCode ($($ej.error.code)): $($ej.error.message)"
                        }
                    } catch {}
                }
            } catch {}
        }
        $st = if ($statusCode -eq 404) { 'EventNotFound' } else { 'Failed' }
        return [ordered]@{
            status          = $st
            calendarUpdated = $false
            error           = $errDetail
        }
    }
}

function Start-KeithAsyncRescheduleNotifications {
    <#
    .SYNOPSIS
        Dispatches [START DATE CHANGED] Teams Adaptive Card (webhook-secret.txt) and
        branded reschedule Email Alert (Graph Mail.Send via Keith Onboarding-Offboarding Script cert)
        asynchronously in the shared RunspacePool with strict 10s timeouts and Dry-Run safety.
    #>
    param(
        [Parameter(Mandatory)]$Record,
        [Parameter(Mandatory)][string]$OldDate,
        [Parameter(Mandatory)][string]$NewDate,
        [string]$NewStartTime = '08:00',
        [string]$NewEndTime = '08:30',
        [string]$Reason = '',
        [string]$ChangedByName = '',
        [string]$ChangedByEmail = '',
        [string]$CalendarRescheduleStatus = 'NoCalendarEvent',
        [bool]$NotifyTeams = $true,
        [bool]$NotifyEmail = $true,
        [string]$PortalBaseUrl = $script:KeithConfig.PortalBaseUrl
    )

    Clear-KeithCompletedBgHandles

    $handoffId  = [string]$Record.handoffId
    $isDryRun   = [bool]$Record.isDryRun
    $empName    = [string]$Record.employeeName
    $empEmail   = Get-KeithFirstString @($Record.assignedEmail, $Record.proposedEmail, 'Pending Assignment')
    $titleText  = Get-KeithFirstString @($Record.title, 'New Hire')
    $deptText   = Get-KeithFirstString @($Record.department, '')
    $locText    = Get-KeithFirstString @($Record.location, '')
    $reasonText = if ([string]::IsNullOrWhiteSpace($Reason)) { 'No reason specified' } else { $Reason.Trim() }
    $outlookStatusLabel = switch ($CalendarRescheduleStatus) {
        'Updated'         { 'Auto-Moved in Outlook' }
        'EventNotFound'   { 'Event Not Found (404)' }
        'Failed'          { 'Outlook Update Failed' }
        default           { 'Not Yet Created' }
    }
    $dryPrefix   = if ($isDryRun) { '[DRY-RUN SIMULATION] ' } else { '' }
    $portalUrl   = "$($PortalBaseUrl.TrimEnd('/'))/?tab=it-queue&handoffId=$([uri]::EscapeDataString($handoffId))"

    # 1. Build Teams [START DATE CHANGED] Adaptive Card JSON
    $summaryHtml = "<p><strong>$($dryPrefix)[START DATE CHANGED] $(ConvertTo-KeithHtmlEncoded $empName)</strong></p>" +
                   "<p><strong>Email:</strong> $(ConvertTo-KeithHtmlEncoded $empEmail)<br/>" +
                   "<strong>Start Date:</strong> $(ConvertTo-KeithHtmlEncoded $OldDate) &rarr; <strong>$(ConvertTo-KeithHtmlEncoded $NewDate)</strong> ($NewStartTime–$NewEndTime ET)<br/>" +
                   "<strong>Reason:</strong> $(ConvertTo-KeithHtmlEncoded $reasonText)<br/>" +
                   "<strong>Changed By:</strong> $(ConvertTo-KeithHtmlEncoded "$ChangedByName ($ChangedByEmail)")<br/>" +
                   "<strong>Outlook 1st Day Invite:</strong> $(ConvertTo-KeithHtmlEncoded $outlookStatusLabel)<br/>" +
                   "<a href=`"$portalUrl`">Open Onboarding Record &rarr;</a></p>"

    $teamsJson = (@{
        type        = 'message'
        text        = $summaryHtml
        attachments = @(
            @{
                contentType = 'application/vnd.microsoft.card.adaptive'
                contentUrl  = $null
                content     = @{
                    '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'
                    type      = 'AdaptiveCard'
                    version   = '1.4'
                    body      = @(
                        @{
                            type   = 'TextBlock'
                            text   = "$($dryPrefix)[START DATE CHANGED] $empName"
                            weight = 'Bolder'
                            size   = 'Medium'
                            color  = 'Warning'
                            wrap   = $true
                        }
                        @{
                            type  = 'FactSet'
                            facts = @(
                                @{ title = 'Employee'; value = "$empName ($titleText)" }
                                @{ title = 'Email'; value = $empEmail }
                                @{ title = 'Start Date'; value = "$OldDate -> $NewDate ($NewStartTime-$NewEndTime ET)" }
                                @{ title = 'Reason'; value = $reasonText }
                                @{ title = 'Changed By'; value = "$ChangedByName ($ChangedByEmail)" }
                                @{ title = 'Outlook Invite'; value = $outlookStatusLabel }
                            )
                        }
                    )
                    actions   = @(
                        @{
                            type  = 'Action.OpenUrl'
                            title = 'Open Onboarding Record ->'
                            url   = $portalUrl
                        }
                    )
                }
            }
        )
    }) | ConvertTo-Json -Depth 12

    # 2. Build Reschedule Email Recipients (Strict Dry-Run safety!)
    $recipientList = New-Object 'System.Collections.Generic.List[string]'
    $seenRecip     = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $addRecip = {
        param([string]$addr)
        $clean = ([string]$addr).Trim()
        if ($clean -match '^[^@\s]+@[^@\s]+\.[^@\s]+$' -and $seenRecip.Add($clean)) {
            $recipientList.Add($clean)
        }
    }

    if ($isDryRun) {
        if ($ChangedByEmail -match '^[^@\s]+@keithteam\.com$') {
            & $addRecip $ChangedByEmail
        }
    }
    else {
        foreach ($em in @(
            'IT@keithteam.com',
            'denglish@keithteam.com',
            'amorales@keithteam.com',
            'nconnors@keithteam.com',
            'rmagee@keithteam.com',
            'jwerthaiser@keithteam.com',
            'ldintelman@keithteam.com'
        )) { & $addRecip $em }
        $supMail = if ($Record.hrData -and $Record.hrData.supervisorEmail) { [string]$Record.hrData.supervisorEmail } else { '' }
        if ($supMail) { & $addRecip $supMail }
    }

    $dryMailBanner = if ($isDryRun) {
        "<div style=`"background-color:#FEF3C7;border-left:4px solid #D97706;padding:10px 14px;margin-bottom:14px;font-size:12px;color:#92400E;font-weight:700;`">DRY-RUN TEST NOTICE — Sent exclusively to $(ConvertTo-KeithHtmlEncoded $ChangedByEmail). No HR, VPs, or managers were emailed.</div>"
    } else { '' }

    $emailHtml = @"
<div style="font-family:'Segoe UI',Arial,sans-serif;color:#1f1b24;max-width:640px;margin:0 auto;">
  <div style="background-color:#4C4256;padding:16px 20px;border-radius:8px 8px 0 0;">
    <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#A0DDCF;font-weight:700;">KEITH People &amp; Access Portal</div>
    <div style="font-size:18px;font-weight:700;color:#ffffff;margin-top:4px;">$($dryPrefix)Start Date Updated — $(ConvertTo-KeithHtmlEncoded $empName)</div>
  </div>
  <div style="border:1px solid #e5e7eb;border-top:none;padding:18px 20px;background-color:#ffffff;border-radius:0 0 8px 8px;">
    $dryMailBanner
    <div style="background-color:#FEF3C7;border-left:5px solid #D97706;padding:12px 14px;border-radius:4px;margin-bottom:14px;">
      <div style="font-size:12px;font-weight:800;color:#B45309;text-transform:uppercase;">Start Date Changed</div>
      <div style="font-size:15px;font-weight:700;color:#4C4256;margin-top:3px;">$(ConvertTo-KeithHtmlEncoded $OldDate) &rarr; $(ConvertTo-KeithHtmlEncoded $NewDate) ($NewStartTime – $NewEndTime ET)</div>
    </div>
    <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;font-size:13px;">
      <tr><td style="padding:7px 10px;border:1px solid #e5e7eb;background:#F8FAFC;font-weight:700;color:#4C4256;width:32%;">Employee</td><td style="padding:7px 10px;border:1px solid #e5e7eb;">$(ConvertTo-KeithHtmlEncoded $empName) ($(ConvertTo-KeithHtmlEncoded $titleText))</td></tr>
      <tr><td style="padding:7px 10px;border:1px solid #e5e7eb;background:#F8FAFC;font-weight:700;color:#4C4256;">Email</td><td style="padding:7px 10px;border:1px solid #e5e7eb;font-family:Consolas,monospace;">$(ConvertTo-KeithHtmlEncoded $empEmail)</td></tr>
      <tr><td style="padding:7px 10px;border:1px solid #e5e7eb;background:#F8FAFC;font-weight:700;color:#4C4256;">Department / Office</td><td style="padding:7px 10px;border:1px solid #e5e7eb;">$(ConvertTo-KeithHtmlEncoded $deptText) · $(ConvertTo-KeithHtmlEncoded $locText)</td></tr>
      <tr><td style="padding:7px 10px;border:1px solid #e5e7eb;background:#F8FAFC;font-weight:700;color:#4C4256;">Reason</td><td style="padding:7px 10px;border:1px solid #e5e7eb;">$(ConvertTo-KeithHtmlEncoded $reasonText)</td></tr>
      <tr><td style="padding:7px 10px;border:1px solid #e5e7eb;background:#F8FAFC;font-weight:700;color:#4C4256;">Updated By</td><td style="padding:7px 10px;border:1px solid #e5e7eb;">$(ConvertTo-KeithHtmlEncoded "$ChangedByName ($ChangedByEmail)")</td></tr>
      <tr><td style="padding:7px 10px;border:1px solid #e5e7eb;background:#F8FAFC;font-weight:700;color:#4C4256;">Outlook 1st Day Invite</td><td style="padding:7px 10px;border:1px solid #e5e7eb;font-weight:700;color:#327864;">$(ConvertTo-KeithHtmlEncoded $outlookStatusLabel)</td></tr>
    </table>
    <div style="margin-top:14px;font-size:12px;"><a href="$portalUrl" style="color:#327864;font-weight:700;">Open Onboarding Record in Portal &rarr;</a></div>
    <div style="margin-top:16px;padding-top:10px;border-top:1px solid #e5e7eb;font-size:11.5px;color:#536E83;"><strong>KEITH IT Support</strong> · IT@keithteam.com</div>
  </div>
</div>
"@

    $toRecipientsArr = @($recipientList | ForEach-Object { @{ emailAddress = @{ address = $_ } } })
    $mailSubject = "$($dryPrefix)[START DATE CHANGED] $empName ($OldDate -> $NewDate)"
    $mailJson = (@{
        message         = @{
            subject      = $mailSubject
            body         = @{ contentType = 'HTML'; content = $emailHtml }
            toRecipients = $toRecipientsArr
            ccRecipients = @()
        }
        saveToSentItems = $true
    }) | ConvertTo-Json -Depth 10

    $flowScope  = [string]$script:KeithConfig.FlowScope
    $graphScope = [string]$script:KeithConfig.GraphScope
    $cachedFlowTok = if ($script:KeithTokenCache.ContainsKey($flowScope) -and $script:KeithTokenCache[$flowScope].expiresAt -gt ([DateTimeOffset]::UtcNow.AddMinutes(5))) { [string]$script:KeithTokenCache[$flowScope].accessToken } else { $null }
    $cachedGraphTok = if ($script:KeithTokenCache.ContainsKey($graphScope) -and $script:KeithTokenCache[$graphScope].expiresAt -gt ([DateTimeOffset]::UtcNow.AddMinutes(5))) { [string]$script:KeithTokenCache[$graphScope].accessToken } else { $null }

    $workerScript = {
        param($cfg)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        } catch {}

        $writeLog = {
            param([string]$msg, [string]$lvl = 'INFO')
            if ([string]::IsNullOrWhiteSpace($cfg.LogPath)) { return }
            $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
            try { [System.IO.File]::AppendAllText($cfg.LogPath, "[$ts] [BG] [$lvl] $msg`r`n", [System.Text.UTF8Encoding]::new($false)) } catch {}
        }

        $toB64Url = { param([byte[]]$b) [Convert]::ToBase64String($b).TrimEnd('=').Replace('+', '-').Replace('/', '_') }

        $getTok = {
            param([string]$scope, [string]$warm)
            if (-not [string]::IsNullOrWhiteSpace($warm)) { return $warm }
            if ($scope -like '*graph.microsoft.com*') {
                $certCid = if ($cfg.ClientId) { $cfg.ClientId.Trim() } else { 'f08253c0-3d62-48bd-941d-dd11a5f21188' }
                $certTid = if ($cfg.TenantId) { $cfg.TenantId.Trim() } else { '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21' }
                $thumbs = New-Object 'System.Collections.Generic.List[string]'
                foreach ($tp in @($cfg.CertThumbprints)) {
                    $c = ([string]$tp).Trim().ToUpperInvariant()
                    if ($c -and -not $thumbs.Contains($c)) { $thumbs.Add($c) }
                }
                if (Test-Path -LiteralPath 'C:\PS\KeithScriptCert.XML' -PathType Leaf) {
                    try {
                        $xc = Import-Clixml -Path 'C:\PS\KeithScriptCert.XML' -ErrorAction Stop
                        if ($xc.thumbprint) { $xt = ([string]$xc.thumbprint).Trim().ToUpperInvariant(); if ($xt) { [void]$thumbs.Remove($xt); $thumbs.Insert(0, $xt) } }
                        if ($xc.clientID) { $certCid = ([string]$xc.clientID).Trim() }
                        if ($xc.tenantID) { $certTid = ([string]$xc.tenantID).Trim() }
                    } catch {}
                }
                $allCerts = @(Get-ChildItem -Path 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue | Where-Object { $_.HasPrivateKey })
                $cert = $null
                foreach ($wt in $thumbs) { $cert = $allCerts | Where-Object { $_.Thumbprint -ieq $wt } | Select-Object -First 1; if ($cert) { break } }
                if (-not $cert) { $cert = $allCerts | Where-Object { $_.Subject -match 'KEITH-DC01-Offboard|Keith Onboarding' } | Select-Object -First 1 }
                if (-not $cert) { throw 'Graph cert unavailable.' }
                $tUrl = "https://login.microsoftonline.com/$certTid/oauth2/v2.0/token"
                $nowSec = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                $hdr = (@{ alg = 'RS256'; typ = 'JWT'; x5t = (& $toB64Url ($cert.GetCertHash())) } | ConvertTo-Json -Compress)
                $pay = (@{ aud = $tUrl; iss = $certCid; sub = $certCid; jti = [guid]::NewGuid().ToString(); nbf = $nowSec - 60; exp = $nowSec + 600 } | ConvertTo-Json -Compress)
                $si  = "$(& $toB64Url ([System.Text.Encoding]::UTF8.GetBytes($hdr))).$(& $toB64Url ([System.Text.Encoding]::UTF8.GetBytes($pay)))"
                Add-Type -AssemblyName System.Core -ErrorAction SilentlyContinue
                $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
                $sig = $rsa.SignData([System.Text.Encoding]::UTF8.GetBytes($si), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
                $resp = Invoke-RestMethod -Method POST -Uri $tUrl -Body @{
                    client_id = $certCid; scope = $scope; grant_type = 'client_credentials'
                    client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
                    client_assertion = "$si.$(& $toB64Url $sig)"
                } -TimeoutSec 10 -ErrorAction Stop
                return [string]$resp.access_token
            }
            $sf = 'C:\PS\webhook-secret.txt'
            if (-not (Test-Path -LiteralPath $sf -PathType Leaf)) { return $null }
            $raw = (Get-Content -LiteralPath $sf -Raw -Encoding UTF8 -ErrorAction Stop).Trim()
            $cid = $cfg.ClientId; $tid = $cfg.TenantId; $sec = $raw
            if ($raw.StartsWith('{')) {
                $sj = $raw | ConvertFrom-Json -ErrorAction Stop
                if ($sj.clientId) { $cid = ([string]$sj.clientId).Trim() }
                if ($sj.tenantId) { $tid = ([string]$sj.tenantId).Trim() }
                $sec = if ($sj.clientSecret) { ([string]$sj.clientSecret).Trim() } else { ([string]$sj.secret).Trim() }
            }
            $resp = Invoke-RestMethod -Method POST -Uri "https://login.microsoftonline.com/$tid/oauth2/v2.0/token" -Body @{
                client_id = $cid; client_secret = $sec; scope = $scope; grant_type = 'client_credentials'
            } -TimeoutSec 10 -ErrorAction Stop
            return [string]$resp.access_token
        }

        if ($cfg.NotifyTeams -and -not [string]::IsNullOrWhiteSpace($cfg.WebhookUrl)) {
            try {
                $ft = & $getTok $cfg.FlowScope $cfg.CachedFlowTok
                if (-not $ft) { throw 'Flow token unavailable.' }
                $b = [System.Text.Encoding]::UTF8.GetBytes($cfg.TeamsJson)
                $r = Invoke-WebRequest -Method Post -Uri $cfg.WebhookUrl `
                    -Headers @{ Authorization = "Bearer $ft"; 'Content-Type' = 'application/json; charset=utf-8' } `
                    -Body $b -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                & $writeLog "[reschedule-bg] handoffId=$($cfg.HandoffId) Teams card HTTP=$([int]$r.StatusCode) ($($sw.ElapsedMilliseconds)ms)"
            }
            catch {
                & $writeLog "[reschedule-bg] handoffId=$($cfg.HandoffId) Teams card FAILED: $($_.Exception.Message)" 'WARN'
            }
        }

        if ($cfg.NotifyEmail -and $cfg.RecipientCount -gt 0) {
            try {
                $gt = & $getTok $cfg.GraphScope $cfg.CachedGraphTok
                if (-not $gt) { throw 'Graph token unavailable.' }
                $mb = [System.Text.Encoding]::UTF8.GetBytes($cfg.MailJson)
                $null = Invoke-WebRequest -Method POST -Uri "https://graph.microsoft.com/v1.0/users/$($cfg.MailFrom)/sendMail" `
                    -Headers @{ Authorization = "Bearer $gt"; 'Content-Type' = 'application/json; charset=utf-8' } `
                    -Body $mb -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
                & $writeLog "[reschedule-bg] handoffId=$($cfg.HandoffId) Reschedule email sent to $($cfg.RecipientCount) recipient(s) ($($sw.ElapsedMilliseconds)ms)"
            }
            catch {
                & $writeLog "[reschedule-bg] handoffId=$($cfg.HandoffId) Reschedule email FAILED: $($_.Exception.Message)" 'WARN'
            }
        }
    }

    try {
        $pool = Get-KeithBgRunspacePool
        $ps = [powershell]::Create()
        $ps.RunspacePool = $pool
        $null = $ps.AddScript($workerScript).AddArgument([pscustomobject]@{
            HandoffId       = $handoffId
            WebhookUrl      = [string]$script:KeithConfig.TeamsWebhookUrl
            MailFrom        = [string]$script:KeithConfig.DefaultMailSender
            TenantId        = [string]$script:KeithConfig.TenantId
            ClientId        = [string]$script:KeithConfig.ClientId
            CertThumbprints = @($script:KeithConfig.CertThumbprints)
            FlowScope       = $flowScope
            GraphScope      = $graphScope
            LogPath         = [string]$script:KeithConfig.ListenerLogPath
            NotifyTeams     = $NotifyTeams
            NotifyEmail     = $NotifyEmail
            RecipientCount  = $recipientList.Count
            TeamsJson       = $teamsJson
            MailJson        = $mailJson
            CachedFlowTok   = $cachedFlowTok
            CachedGraphTok  = $cachedGraphTok
        })
        $ar = $ps.BeginInvoke()
        $script:KeithBgNotificationHandles.Add([pscustomobject]@{
            PowerShell   = $ps
            AsyncResult  = $ar
            HandoffId    = $handoffId
            StartedAtUtc = [DateTimeOffset]::UtcNow
        })
        return @{ queued = $true; recipientCount = $recipientList.Count }
    }
    catch {
        Write-KeithBackendLog "[reschedule] Failed to queue async alerts for $($handoffId): $($_.Exception.Message)" -Level 'WARN'
        return @{ queued = $false; recipientCount = $recipientList.Count }
    }
}

# ==============================================================================
#  Provisioning Engine (IT Part 2: Live AD / Entra / EXO / No-MFA Staging)
# ==============================================================================

function Invoke-KeithLiveOnboardingProvisioning {
    param(
        [Parameter(Mandatory)]$HrData,
        [Parameter(Mandatory)]$ItData,
        [Parameter(Mandatory)][string]$EmployeeName,
        [Parameter(Mandatory)][string]$AssignedEmail,
        [string]$CertificationsLine = '',
        [string[]]$M365Groups = @(),
        [string[]]$DistributionLists = @()
    )

    $log = New-Object System.Collections.Generic.List[string]
    $alias = ($AssignedEmail -split '@')[0]
    $targetOu = if ([bool]$HrData.excludeFromKnowBe4) { $script:KeithConfig.Kb4ExclusionUsersOu } else { $script:KeithConfig.StandardUsersOu }
    $log.Add("[OU] Target Organizational Unit resolved: $targetOu")

    # 1. On-Premises Active Directory Creation / Attribute Update
    if (Get-Command Get-ADUser -ErrorAction SilentlyContinue) {
        $existingAd = Get-ADUser -Filter "sAMAccountName -eq '$alias' -or UserPrincipalName -eq '$AssignedEmail'" -ErrorAction SilentlyContinue |
            Select-Object -First 1

        $otherParams = @{}
        if (-not [string]::IsNullOrWhiteSpace($CertificationsLine)) {
            $otherParams['facsimileTelephoneNumber'] = $CertificationsLine
        }

        if (-not $existingAd) {
            $securePass = ConvertTo-SecureString ([string]$ItData.tempPassword) -AsPlainText -Force
            $newAdParams = @{
                Name                  = $EmployeeName
                GivenName             = [string]$HrData.firstName
                Surname               = [string]$HrData.lastName
                DisplayName           = $EmployeeName
                SamAccountName        = $alias
                UserPrincipalName     = $AssignedEmail
                EmailAddress          = $AssignedEmail
                Title                 = [string]$HrData.professionalTitle
                Department            = [string]$HrData.department
                Office                = [string]$HrData.location
                Company               = 'KEITH'
                Path                  = $targetOu
                AccountPassword       = $securePass
                ChangePasswordAtLogon = $true
                Enabled               = $true
            }
            if ($otherParams.Count -gt 0) { $newAdParams['OtherAttributes'] = $otherParams }
            New-ADUser @newAdParams -ErrorAction Stop
            $log.Add("[AD] Created New-ADUser '$alias' ($AssignedEmail) in $targetOu.")
        }
        else {
            Set-ADUser -Identity $existingAd.DistinguishedName -Title ([string]$HrData.professionalTitle) `
                -Department ([string]$HrData.department) -Office ([string]$HrData.location) `
                -Company 'KEITH' -ErrorAction Stop
            if (-not [string]::IsNullOrWhiteSpace($CertificationsLine)) {
                Set-ADUser -Identity $existingAd.DistinguishedName -Fax $CertificationsLine -ErrorAction Stop
            }
            $log.Add("[AD] Updated existing AD user '$alias' attributes.")
        }

        if (-not [string]::IsNullOrWhiteSpace($CertificationsLine)) {
            $log.Add("[AD] Applied AD Fax / Certifications field: $CertificationsLine")
        }

        try {
            Add-ADGroupMember -Identity $script:KeithConfig.DuoUsersGroupName -Members $alias -ErrorAction Stop
            $log.Add("[AD] Added '$alias' to security group '$($script:KeithConfig.DuoUsersGroupName)'.")
        }
        catch {
            $log.Add("[AD] Warning adding DUO Users: $($_.Exception.Message)")
        }
    }
    else {
        $log.Add("[AD] ActiveDirectory module unavailable in host runspace; recorded planned AD step for '$alias'.")
    }

    # 2. Entra Connect Delta Sync + Cloud User Lookup
    if (Get-Command Start-ADSyncSyncCycle -ErrorAction SilentlyContinue) {
        try {
            Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop | Out-Null
            $log.Add('[EntraSync] Triggered Start-ADSyncSyncCycle -PolicyType Delta.')
        }
        catch {
            $log.Add("[EntraSync] Warning triggering delta sync: $($_.Exception.Message)")
        }
    }

    # 3. No-MFA PC Staging Group (84a89bcb-0a34-43f8-abba-1bedd3429b7a)
    if ([bool]$ItData.addToNoMfaGroup) {
        if (Test-KeithNoMfaHumanExclusion -EmailOrUpn $AssignedEmail -Alias $alias -DisplayName $EmployeeName) {
            $log.Add("[Entra] Guardrail blocked non-human account '$AssignedEmail' from No MFA staging group.")
        }
        elseif ((Get-Command Get-MgUser -ErrorAction SilentlyContinue) -and (Get-Command New-MgGroupMember -ErrorAction SilentlyContinue)) {
            try {
                $mgUser = Get-MgUser -Filter "userPrincipalName eq '$AssignedEmail'" -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($mgUser) {
                    New-MgGroupMember -GroupId $script:KeithConfig.NoMfaGroupId -DirectoryObjectId $mgUser.Id -ErrorAction Stop
                    $log.Add("[Entra] Added user to 'No MFA' staging group ($($script:KeithConfig.NoMfaGroupId)).")
                }
                else {
                    $log.Add("[Entra] User '$AssignedEmail' pending initial Entra delta sync before No MFA group assignment.")
                }
            }
            catch {
                $log.Add("[Entra] No MFA assignment note: $($_.Exception.Message)")
            }
        }
        else {
            $log.Add("[Entra] Planned 'No MFA' staging group membership ($($script:KeithConfig.NoMfaGroupId)).")
        }
    }

    # 4. License Tier Handling
    if ([bool]$ItData.licenseOutOfStock -or [bool]$ItData.forceDqLicensePurchase) {
        $log.Add("[Licensing] Marked OUT OF STOCK - Dynamic Quest instructed in Section 1 to purchase & assign license.")
    }
    else {
        $log.Add("[Licensing] Selected bundle '$($ItData.licenseBundle)' ready for assignment.")
    }

    # 5. Microsoft 365 Groups (Always ensuring All Site Staff when flagged) + Distribution Lists
    $finalGroups = @($M365Groups | Where-Object { $_ } | Select-Object -Unique)
    if ($finalGroups.Count -gt 0) {
        $log.Add("[M365 Groups] Queued memberships ($($finalGroups.Count)): $($finalGroups -join ', ').")
    }
    if ($DistributionLists -and $DistributionLists.Count -gt 0) {
        $log.Add("[Distribution Lists] Queued memberships ($($DistributionLists.Count)): $($DistributionLists -join ', ').")
    }

    return $log.ToArray()
}

# ==============================================================================
#  HTTP Helper Utilities & Route Dispatcher (Keith-DC01:8765)
# ==============================================================================

function Write-KeithHttpJsonResponse {
    param(
        [Parameter(Mandatory)]$Response,
        [Parameter(Mandatory)]$BodyObject,
        [int]$StatusCode = 200
    )

    try {
        $Response.StatusCode = $StatusCode
        $Response.Headers['Cache-Control'] = 'no-store'
        $Response.Headers['Access-Control-Allow-Origin'] = '*'
        $Response.Headers['Access-Control-Allow-Methods'] = 'GET, POST, PATCH, DELETE, OPTIONS'
        $Response.Headers['Access-Control-Allow-Headers'] = 'Content-Type, Accept, x-keith-user-email, x-keith-user-role'

        # RFC 7540 / HTTP.sys: 204 No Content MUST send zero body bytes or HTTP/2 aborts the stream
        if ($StatusCode -eq 204) {
            $Response.ContentLength64 = 0
            $Response.OutputStream.Flush()
            return
        }

        $json = if ($BodyObject -is [string]) { $BodyObject } else { $BodyObject | ConvertTo-Json -Depth 14 }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
        $Response.ContentType = 'application/json; charset=utf-8'
        $Response.ContentLength64 = $bytes.Length
        $Response.OutputStream.Write($bytes, 0, $bytes.Length)
        $Response.OutputStream.Flush()
    }
    catch [System.Net.HttpListenerException] {
        Write-KeithBackendLog "[http] Client closed connection before response completed (Status=$StatusCode): $($_.Exception.Message)" -Level 'WARN'
    }
    catch [System.IO.IOException] {
        Write-KeithBackendLog "[http] Stream I/O interrupted (Status=$StatusCode): $($_.Exception.Message)" -Level 'WARN'
    }
    finally {
        try { $Response.OutputStream.Close() } catch {}
        try { $Response.Close() } catch {}
    }
}

function Read-KeithHttpBodyJson {
    param([Parameter(Mandatory)]$Request)
    $reader = New-Object System.IO.StreamReader($Request.InputStream, [System.Text.Encoding]::UTF8)
    try {
        $raw = $reader.ReadToEnd()
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    }
    finally {
        $reader.Dispose()
    }
}

function Invoke-KeithPortalApiRoute {
    <#
    .SYNOPSIS
        Dispatches KEITH People & Access Portal API routes for HttpListener requests.
        Returns $true if the route was handled, $false if the caller should continue to legacy routes.
    #>
    param(
        [Parameter(Mandatory)]$Request,
        [Parameter(Mandatory)]$Response
    )

    $method = $Request.HttpMethod.ToUpperInvariant()
    $path   = $Request.Url.AbsolutePath.TrimEnd('/').ToLowerInvariant()
    if ([string]::IsNullOrEmpty($path)) { $path = '/' }

    # CORS Preflight
    if ($method -eq 'OPTIONS' -and $path -like '/api/*') {
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true } -StatusCode 204
        return $true
    }

    # 0c. IT-Only Network Drive Access Catalog (GET /api/drive-access/catalog)
    if ($method -eq 'GET' -and $path -eq '/api/drive-access/catalog') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may view Network Drive Access.' } -StatusCode 403
            return $true
        }
        try {
            $cat = Get-KeithDriveAccessCatalog
            Write-KeithHttpJsonResponse -Response $Response -BodyObject $cat -StatusCode 200
            return $true
        } catch {
            Write-KeithBackendLog "[drive-access/catalog] Error: $($_.Exception.Message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
            return $true
        }
    }

    # 0d. IT-Only Network Drive Access User Lookup (GET /api/drive-access/user?email=...&alias=...)
    if ($method -eq 'GET' -and $path -eq '/api/drive-access/user') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may query user drive access.' } -StatusCode 403
            return $true
        }
        $qEmail = [string]$Request.QueryString['email']
        $qAlias = [string]$Request.QueryString['alias']
        if ([string]::IsNullOrWhiteSpace($qEmail) -and [string]::IsNullOrWhiteSpace($qAlias)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Query parameter email or alias is required.' } -StatusCode 400
            return $true
        }
        try {
            $uRes = Get-KeithAdUserDriveAccess -Email $qEmail -Alias $qAlias
            Write-KeithHttpJsonResponse -Response $Response -BodyObject $uRes -StatusCode 200
            return $true
        } catch {
            Write-KeithBackendLog "[drive-access/user] Error for '$qEmail': $($_.Exception.Message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
            return $true
        }
    }

    # 0e. IT-Only Network Drive Access Update (POST /api/drive-access/update — Hard Allowlist + Verification + Audit)
    if ($method -eq 'POST' -and $path -eq '/api/drive-access/update') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may modify Network Drive Access.' } -StatusCode 403
            return $true
        }
        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Missing JSON request body.' } -StatusCode 400
            return $true
        }

        $targetEmail = Get-KeithFirstString @($body.email)
        $targetAlias = Get-KeithFirstString @($body.alias)
        $approvedBy  = Get-KeithFirstString @($body.approvedBy)
        $notes       = Get-KeithFirstString @($body.notes)
        $isDryRun    = [bool]$body.isDryRun
        $reqGroups   = @($body.targetGroups | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })

        $allowlist   = Get-KeithDriveAccessAllowlist
        $allowByName = @{}
        foreach ($sp in $allowlist) { $allowByName[$sp.adGroup.ToLowerInvariant()] = $sp }

        $targetCanon = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rg in $reqGroups) {
            $k = ([string]$rg).Trim().ToLowerInvariant()
            if (-not $allowByName.ContainsKey($k)) {
                Write-KeithBackendLog "[drive-access/update] BLOCKED non-allowlisted group '$rg' requested by $callerEmail." -Level 'WARN'
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "Group '$rg' is not an approved Network Drive security group." } -StatusCode 400
                return $true
            }
            [void]$targetCanon.Add($allowByName[$k].adGroup)
        }

        try {
            $adUser = Resolve-KeithAdUserForDriveAccess -Email $targetEmail -Alias $targetAlias
            if (-not $adUser) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "No on-premises Active Directory account found for '$targetEmail' (Cloud-Only M365 user)." } -StatusCode 404
                return $true
            }
            if (-not [bool]$adUser.Enabled) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "AD account '$($adUser.SamAccountName)' is disabled; drive changes are blocked." } -StatusCode 400
                return $true
            }

            $currentState = Get-KeithAdUserDriveAccess -Email $targetEmail -Alias $adUser.SamAccountName
            $curSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($cg in @($currentState.assignedGroups)) { [void]$curSet.Add($cg) }

            $toAdd    = @($allowlist | Where-Object { $targetCanon.Contains($_.adGroup) -and -not $curSet.Contains($_.adGroup) })
            $toRemove = @($allowlist | Where-Object { -not $targetCanon.Contains($_.adGroup) -and $curSet.Contains($_.adGroup) })

            if ($toAdd.Count -eq 0 -and $toRemove.Count -eq 0) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                    ok             = $true
                    noChanges      = $true
                    isDryRun       = $isDryRun
                    verified       = $true
                    assignedGroups = @($currentState.assignedGroups)
                }) -StatusCode 200
                return $true
            }

            $sensitiveAdded = @($toAdd | Where-Object { [bool]$_.approvalRequired })
            if ($sensitiveAdded.Count -gt 0 -and [string]::IsNullOrWhiteSpace($approvedBy)) {
                $names = ($sensitiveAdded | ForEach-Object { "$($_.letter) $($_.label)" }) -join ', '
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                    ok    = $false
                    error = "Approval name is required before granting access to sensitive drive(s): $names."
                } -StatusCode 400
                return $true
            }

            $logLines = New-Object 'System.Collections.Generic.List[string]'
            $nowIso   = (Get-Date).ToUniversalTime().ToString('o')
            $handoff  = "DRV-$(Get-Date -Format 'yyyyMMdd-HHmmss')-$($adUser.SamAccountName.ToUpperInvariant())"

            if ($isDryRun) {
                $logLines.Add("[$nowIso] DRY-RUN by $callerEmail for $($adUser.DisplayName) ($($adUser.SamAccountName))")
                foreach ($a in $toAdd)    { $logLines.Add("[DRY-RUN] WOULD ADD '$($adUser.SamAccountName)' -> '$($a.adGroup)' ($($a.letter) $($a.label))") }
                foreach ($r in $toRemove) { $logLines.Add("[DRY-RUN] WOULD REMOVE '$($adUser.SamAccountName)' <- '$($r.adGroup)' ($($r.letter) $($r.label))") }
                if ($approvedBy) { $logLines.Add("[DRY-RUN] Approved By: $approvedBy") }
                if ($notes)      { $logLines.Add("[DRY-RUN] Notes: $notes") }
                $verified      = $true
                $finalAssigned = @($targetCanon | ForEach-Object { [string]$_ })
            } else {
                $logLines.Add("[$nowIso] LIVE AD UPDATE by $callerEmail for $($adUser.DisplayName) ($($adUser.SamAccountName))")
                foreach ($a in $toAdd) {
                    Add-ADGroupMember -Identity $a.adGroup -Members $adUser.SamAccountName -ErrorAction Stop
                    $logLines.Add("[LIVE] ADDED '$($adUser.SamAccountName)' -> '$($a.adGroup)' ($($a.letter) $($a.label))")
                }
                foreach ($r in $toRemove) {
                    Remove-ADGroupMember -Identity $r.adGroup -Members $adUser.SamAccountName -Confirm:$false -ErrorAction Stop
                    $logLines.Add("[LIVE] REMOVED '$($adUser.SamAccountName)' <- '$($r.adGroup)' ($($r.letter) $($r.label))")
                }

                $postState     = Get-KeithAdUserDriveAccess -Email $targetEmail -Alias $adUser.SamAccountName
                $finalAssigned = @($postState.assignedGroups)
                $postSet       = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($pg in $finalAssigned) { [void]$postSet.Add($pg) }

                $verified = $true
                foreach ($a in $toAdd)    { if (-not $postSet.Contains($a.adGroup)) { $verified = $false; $logLines.Add("[VERIFY FAIL] Missing expected group '$($a.adGroup)'") } }
                foreach ($r in $toRemove) { if ($postSet.Contains($r.adGroup))      { $verified = $false; $logLines.Add("[VERIFY FAIL] Group still present '$($r.adGroup)'") } }
                if ($verified) { $logLines.Add("[VERIFY PASS] Confirmed live AD group memberships on KEITH-DC01.") }

                $csvDir  = "C:\PS\Logs"
                if (-not (Test-Path -LiteralPath $csvDir)) { New-Item -ItemType Directory -Path $csvDir -Force | Out-Null }
                $csvPath = Join-Path $csvDir "DriveAccess-Audit.csv"
                $csvRow  = [pscustomobject]@{
                    Timestamp      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                    ExecutedBy     = $callerEmail
                    EmployeeName   = Get-KeithFirstString @($adUser.DisplayName, $body.employeeName)
                    EmployeeEmail  = Get-KeithFirstString @($adUser.Mail, $adUser.UserPrincipalName, $targetEmail)
                    SamAccountName = $adUser.SamAccountName
                    AddedDrives    = (($toAdd | ForEach-Object { "$($_.letter) $($_.label) [$($_.adGroup)]" }) -join '; ')
                    RemovedDrives  = (($toRemove | ForEach-Object { "$($_.letter) $($_.label) [$($_.adGroup)]" }) -join '; ')
                    ApprovedBy     = $approvedBy
                    Notes          = $notes
                    Verified       = $verified
                }
                $csvRow | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Append -Encoding UTF8
            }

            $addText = if ($toAdd.Count -gt 0)    { 'Added: ' + (($toAdd | ForEach-Object { "$($_.letter) $($_.label)" }) -join ', ') } else { '' }
            $remText = if ($toRemove.Count -gt 0) { 'Removed: ' + (($toRemove | ForEach-Object { "$($_.letter) $($_.label)" }) -join ', ') } else { '' }
            $appText = if ($approvedBy)           { "Approved by: $approvedBy" } else { '' }
            $noteTxt = if ($notes)                { "Notes: $notes" } else { '' }
            $summary = (@($addText, $remText, $appText, $noteTxt) | Where-Object { $_ }) -join ' | '

            $itEmailSent   = $false
            $teamsNotified = $false
            if (-not $isDryRun) {
                $empDisp  = Get-KeithFirstString @($adUser.DisplayName, $body.employeeName, $adUser.SamAccountName)
                $empMail  = Get-KeithFirstString @($adUser.Mail, $adUser.UserPrincipalName, $targetEmail)
                $itRecips = @('IT@keithteam.com', 'denglish@keithteam.com', 'amorales@keithteam.com', 'dbrown@keithteam.com')
                $addHtml  = if ($toAdd.Count -gt 0)    { (($toAdd    | ForEach-Object { [System.Net.WebUtility]::HtmlEncode("$($_.letter) $($_.label) [$($_.adGroup)]") }) -join '<br/>') } else { '<span style="color:#6B7280;">None</span>' }
                $remHtml  = if ($toRemove.Count -gt 0) { (($toRemove | ForEach-Object { [System.Net.WebUtility]::HtmlEncode("$($_.letter) $($_.label) [$($_.adGroup)]") }) -join '<br/>') } else { '<span style="color:#6B7280;">None</span>' }
                $verBadge = if ($verified) { '<span style="display:inline-block;padding:2px 8px;border-radius:10px;background:#327864;color:#FFFFFF;font-size:11px;font-weight:700;">VERIFIED IN AD</span>' } else { '<span style="display:inline-block;padding:2px 8px;border-radius:10px;background:#D97706;color:#FFFFFF;font-size:11px;font-weight:700;">VERIFY WARNING</span>' }

                try {
                    $drvHtml = @"
<div style="background:#F4F3F6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="max-width:720px;margin:0 auto;background:#FFFFFF;border:1px solid #D1D5DB;border-radius:8px;overflow:hidden;">
    <tr><td style="background:#4C4256;padding:16px 22px;border-bottom:4px solid #327864;">
      <div style="font-size:11px;font-weight:700;letter-spacing:0.8px;color:#A0DDCF;text-transform:uppercase;">INTERNAL KEITH IT ONLY — NETWORK DRIVE ACCESS</div>
      <div style="font-size:18px;font-weight:700;color:#FFFFFF;margin-top:4px;">Network Drive Access Updated: $([System.Net.WebUtility]::HtmlEncode($empDisp))</div>
      <div style="font-size:12px;color:#E2E8F0;margin-top:4px;">Ref: $([System.Net.WebUtility]::HtmlEncode($handoff)) · Executed by: $([System.Net.WebUtility]::HtmlEncode($callerEmail))</div>
    </td></tr>
    <tr><td style="padding:18px 22px;font-size:13px;color:#1F1B24;">
      <p style="margin-top:0;"><strong>Employee:</strong> $([System.Net.WebUtility]::HtmlEncode($empDisp)) (<code>$([System.Net.WebUtility]::HtmlEncode($empMail))</code> · AD: <code>$([System.Net.WebUtility]::HtmlEncode($adUser.SamAccountName))</code>)<br/>
      <strong>AD Read-Back Status:</strong> $verBadge</p>
      <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:12.5px;margin-top:10px;">
        <tr><td style="padding:8px 12px;border:1px solid #E5E7EB;background:#F8FAFC;font-weight:700;color:#4C4256;width:170px;">Drives Granted</td><td style="padding:8px 12px;border:1px solid #E5E7EB;color:#327864;font-weight:600;">$addHtml</td></tr>
        <tr><td style="padding:8px 12px;border:1px solid #E5E7EB;background:#F8FAFC;font-weight:700;color:#4C4256;">Drives Revoked</td><td style="padding:8px 12px;border:1px solid #E5E7EB;color:#991B1B;font-weight:600;">$remHtml</td></tr>
        <tr><td style="padding:8px 12px;border:1px solid #E5E7EB;background:#F8FAFC;font-weight:700;color:#4C4256;">Approval Note</td><td style="padding:8px 12px;border:1px solid #E5E7EB;">$([System.Net.WebUtility]::HtmlEncode($(if ($approvedBy) { $approvedBy } else { 'N/A (Standard / Removal)' })))</td></tr>
        <tr><td style="padding:8px 12px;border:1px solid #E5E7EB;background:#F8FAFC;font-weight:700;color:#4C4256;">IT Notes</td><td style="padding:8px 12px;border:1px solid #E5E7EB;">$([System.Net.WebUtility]::HtmlEncode($(if ($notes) { $notes } else { 'None' })))</td></tr>
      </table>
    </td></tr>
  </table>
</div>
"@
                    $mailRes = Send-KeithGraphHtmlMail `
                        -FromAddress 'IT@keithteam.com' `
                        -ToAddresses $itRecips `
                        -Subject "[KEITH Internal IT] Network Drive Access Updated - $empDisp ($($adUser.SamAccountName))" `
                        -HtmlBody $drvHtml `
                        -TimeoutSec 10
                    if ($mailRes -and $mailRes.ok) {
                        $itEmailSent = $true
                        $logLines.Add("[LIVE] Sent Internal IT Drive Access confirmation email to $($itRecips -join ', ').")
                    } else {
                        $logLines.Add("[WARN] Internal IT Drive Access email warning: $(if ($mailRes -and $mailRes.error) { $mailRes.error } else { 'Unknown Graph error' })")
                    }
                } catch {
                    $logLines.Add("[WARN] Internal IT Drive Access email warning (non-blocking): $($_.Exception.Message)")
                }

                $teamsHelperPath = 'C:\PS\Keith-LifecycleTeams.ps1'
                if (Test-Path -LiteralPath $teamsHelperPath -PathType Leaf) {
                    try {
                        . $teamsHelperPath
                        $drvFacts = @(
                            @{ title = 'Employee';    value = "$empDisp ($($adUser.SamAccountName))" }
                            @{ title = 'Executed By'; value = $callerEmail }
                            @{ title = 'Changes';     value = $summary }
                            @{ title = 'AD Verify';   value = $(if ($verified) { 'Verified on KEITH-DC01' } else { 'Verification Warning' }) }
                        )
                        Send-KeithLifecycleTeamsCard `
                            -Title "Network Drive Access Updated: $empDisp" `
                            -Subtitle "Ref $handoff | Verified on KEITH-DC01" `
                            -Color $(if ($verified) { 'Good' } else { 'Warning' }) `
                            -Facts $drvFacts `
                            -ActionUrl "https://keith-dc01:8765/?tab=it-history" `
                            -ActionLabel "View Audit Ledger" | Out-Null
                        $teamsNotified = $true
                        $logLines.Add("[LIVE] Posted Drive Access confirmation card to Teams channel.")
                    } catch {
                        $logLines.Add("[WARN] Teams card warning (non-blocking): $($_.Exception.Message)")
                    }
                }
            }
            $auditRec = [ordered]@{
                handoffId        = $handoff
                workflowType     = 'DriveAccess'
                isDryRun         = $isDryRun
                createdAt        = $nowIso
                updatedAt        = $nowIso
                completedAt      = $nowIso
                submittedByName  = $callerEmail
                submittedByEmail = $callerEmail
                executedByName   = $callerEmail
                executedByEmail  = $callerEmail
                status           = 'Completed'
                employeeName     = Get-KeithFirstString @($adUser.DisplayName, $body.employeeName, $adUser.SamAccountName)
                assignedEmail    = Get-KeithFirstString @($adUser.Mail, $adUser.UserPrincipalName, $targetEmail)
                title            = Get-KeithFirstString @($adUser.Title, $body.title, '')
                department       = Get-KeithFirstString @($adUser.Department, $body.department, '')
                location         = Get-KeithFirstString @($body.location, '')
                transitionNotes  = $summary
                executionLog     = @($logLines.ToArray())
            }
            $existing = Read-KeithSubmissionsLedger
            $updated  = @($auditRec) + @($existing | Where-Object { $_.handoffId -ne $handoff })
            Write-KeithSubmissionsLedger -Records $updated

            Write-KeithBackendLog "[drive-access/update] $($adUser.SamAccountName) (DryRun=$isDryRun, Verified=$verified): $summary"

            Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                ok             = $true
                isDryRun       = $isDryRun
                noChanges      = $false
                verified       = $verified
                itEmailSent    = $itEmailSent
                teamsNotified  = $teamsNotified
                handoffId      = $handoff
                added          = @($toAdd | ForEach-Object { [ordered]@{ letter = $_.letter; label = $_.label; adGroup = $_.adGroup } })
                removed        = @($toRemove | ForEach-Object { [ordered]@{ letter = $_.letter; label = $_.label; adGroup = $_.adGroup } })
                assignedGroups = $finalAssigned
                executionLog   = @($logLines.ToArray())
            }) -StatusCode 200
            return $true
        } catch {
            Write-KeithBackendLog "[drive-access/update] Error: $($_.Exception.Message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
            return $true
        }
    }

    # 0a. Live No-MFA Staging Group Sync (GET /api/no-mfa/members — Fast <500ms direct Graph query)
    if ($method -eq 'GET' -and $path -eq '/api/no-mfa/members') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may query No MFA staging members.' } -StatusCode 403
            return $true
        }

        $swNoMfa = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $liveRes = Get-KeithLiveNoMfaGroupMembers
            $null = Update-KeithOnboardOptionsNoMfaCache -NoMfaStagingUsers $liveRes.filteredMembers -RefreshedAt $liveRes.refreshedAt
            $elapsed = [int]$swNoMfa.ElapsedMilliseconds
            Write-KeithBackendLog "[no-mfa/members] Synced $(@($liveRes.filteredMembers).Count) live No MFA user(s) in $($elapsed)ms."

            Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                ok                = $true
                refreshedAt       = $liveRes.refreshedAt
                count             = @($liveRes.filteredMembers).Count
                noMfaStagingUsers = @($liveRes.filteredMembers)
                elapsedMs         = $elapsed
            }) -StatusCode 200
            return $true
        }
        catch {
            $errInfo = Get-KeithHttpErrorDetail -ErrorRecord $_
            Write-KeithBackendLog "[no-mfa/members] Live Entra sync failed: $($errInfo.message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                ok    = $false
                error = $errInfo.message
            }) -StatusCode 500
            return $true
        }
    }

    # 0b. Synchronous Verified Activate MFA (POST /api/no-mfa/activate — Live Graph DELETE + 3x Post-Verification)
    if ($method -eq 'POST' -and $path -eq '/api/no-mfa/activate') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may activate MFA.' } -StatusCode 403
            return $true
        }

        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Missing JSON request body.' } -StatusCode 400
            return $true
        }

        $targetEmail = Get-KeithFirstString @($body.userPrincipalName, $body.email)
        $targetId    = Get-KeithFirstString @($body.userId, $body.id)
        $targetName  = Get-KeithFirstString @($body.displayName)
        $targetAlias = Get-KeithFirstString @($body.alias, $(if ($targetEmail) { ($targetEmail -split '@')[0] } else { $null }))
        $targetKey   = Get-KeithFirstString @($targetId, $targetEmail, $targetAlias)
        $isDryRun    = [bool]$body.isDryRun

        if ([string]::IsNullOrWhiteSpace($targetKey)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Target user email, userPrincipalName, or userId is required.' } -StatusCode 400
            return $true
        }

        # Hard Safety Guardrail (PRE-Graph HTTP 400 check — runs BEFORE GET /v1.0/users/{target})
        if (Test-KeithNoMfaHumanExclusion -EmailOrUpn $targetEmail -Alias $targetAlias -DisplayName $targetName -UserId $targetId) {
            Write-KeithBackendLog "[no-mfa/activate] Pre-Graph blocked removal of protected non-human account '$targetKey' by $callerEmail." -Level 'WARN'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok    = $false
                error = 'Protected non-human account cannot be removed from No MFA.'
            } -StatusCode 400
            return $true
        }

        $swAct = [System.Diagnostics.Stopwatch]::StartNew()
        $tok = Get-KeithGraphTokenInfo
        if (-not $tok.ok -or [string]::IsNullOrWhiteSpace([string]$tok.accessToken)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok    = $false
                error = "Microsoft Graph token unavailable: $(Get-KeithFirstString @($tok.error, 'Token error'))"
            } -StatusCode 500
            return $true
        }

        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
        } catch {}

        $authHeaders = @{ Authorization = "Bearer $($tok.accessToken)"; Accept = 'application/json' }

        # 1. Resolve target user in Entra ID
        $userUri = "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($targetKey))?`$select=id,displayName,userPrincipalName,mail,accountEnabled,jobTitle,department"
        $resolvedUser = $null
        try {
            $uResp = Invoke-WebRequest -Method GET -Uri $userUri -Headers $authHeaders -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
            $resolvedUser = $uResp.Content | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            $errInfo = Get-KeithHttpErrorDetail -ErrorRecord $_
            if ($errInfo.statusCode -eq 404) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                    ok    = $false
                    error = "User '$targetKey' was not found in Entra ID."
                } -StatusCode 404
                return $true
            }
            Write-KeithBackendLog "[no-mfa/activate] Failed resolving user '$targetKey': $($errInfo.message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok    = $false
                error = "Failed to look up user in Entra ID: $($errInfo.message)"
            } -StatusCode 500
            return $true
        }

        $resolvedUpn   = Get-KeithFirstString @($resolvedUser.userPrincipalName, $resolvedUser.mail, $targetEmail)
        $resolvedDisp  = Get-KeithFirstString @($resolvedUser.displayName, $resolvedUpn)
        $resolvedAlias = if ($resolvedUpn -and $resolvedUpn.Contains('@')) { ($resolvedUpn -split '@')[0] } else { '' }

        # Hard Safety Guardrail (post-resolution check — prevents GUID bypass)
        if (Test-KeithNoMfaHumanExclusion -EmailOrUpn $resolvedUpn -Alias $resolvedAlias -DisplayName $resolvedDisp -UserId ([string]$resolvedUser.id)) {
            Write-KeithBackendLog "[no-mfa/activate] Blocked removal of resolved protected non-human account '$resolvedUpn' ($($resolvedUser.id)) by $callerEmail." -Level 'WARN'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok    = $false
                error = 'Protected non-human account cannot be removed from No MFA.'
            } -StatusCode 400
            return $true
        }

        # 2. Dry-Run Path: zero Entra mutation, return current live members
        if ($isDryRun) {
            try {
                $liveDry = Get-KeithLiveNoMfaGroupMembers
                Write-KeithBackendLog "[DRY-RUN] Simulated ActivateMFA for '$resolvedDisp' ($resolvedUpn) by $callerEmail ($($swAct.ElapsedMilliseconds)ms)."
                Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                    ok                = $true
                    dryRun            = $true
                    verifiedRemoved   = $false
                    user              = [ordered]@{
                        id          = [string]$resolvedUser.id
                        displayName = $resolvedDisp
                        email       = $resolvedUpn
                    }
                    refreshedAt       = $liveDry.refreshedAt
                    noMfaStagingUsers = @($liveDry.filteredMembers)
                }) -StatusCode 200
                return $true
            }
            catch {
                $errInfo = Get-KeithHttpErrorDetail -ErrorRecord $_
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $errInfo.message } -StatusCode 500
                return $true
            }
        }

        # 3. Live Execution: DELETE group membership $ref in Entra ID
        $groupId   = $script:KeithConfig.NoMfaGroupId
        $deleteUri = "https://graph.microsoft.com/v1.0/groups/$groupId/members/$($resolvedUser.id)/`$ref"
        $wasAlreadyAbsent = $false
        try {
            $null = Invoke-WebRequest -Method DELETE -Uri $deleteUri -Headers $authHeaders -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        }
        catch {
            $errInfo = Get-KeithHttpErrorDetail -ErrorRecord $_
            if ($errInfo.statusCode -eq 404) {
                $wasAlreadyAbsent = $true
            }
            else {
                Write-KeithBackendLog "[no-mfa/activate] Graph DELETE failed for '$resolvedUpn' ($($resolvedUser.id)): $($errInfo.message)" -Level 'ERROR'
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                    ok              = $false
                    dryRun          = $false
                    verifiedRemoved = $false
                    error           = "Graph removal failed: $($errInfo.message)"
                } -StatusCode 500
                return $true
            }
        }

        # 4. Mandatory Post-Verification Loop (up to 3 attempts, 1s apart for Graph replication)
        $verifiedAbsent = $false
        $latestLive     = $null
        try {
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                $latestLive = Get-KeithLiveNoMfaGroupMembers
                $stillPresent = $false
                foreach ($rm in @($latestLive.rawMembers)) {
                    if ($rm.id -and ([string]$rm.id -ieq [string]$resolvedUser.id)) {
                        $stillPresent = $true
                        break
                    }
                }
                if (-not $stillPresent) {
                    $verifiedAbsent = $true
                    break
                }
                if ($attempt -lt 3) {
                    Start-Sleep -Seconds 1
                }
            }
        }
        catch {
            $errInfo = Get-KeithHttpErrorDetail -ErrorRecord $_
            Write-KeithBackendLog "[no-mfa/activate] Post-verification Graph read failed for '$resolvedUpn': $($errInfo.message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok              = $false
                dryRun          = $false
                verifiedRemoved = $false
                error           = "Entra ID post-verification query failed: $($errInfo.message)"
            } -StatusCode 500
            return $true
        }

        if (-not $verifiedAbsent) {
            Write-KeithBackendLog "[no-mfa/activate] Post-verification FAILED: '$resolvedUpn' ($($resolvedUser.id)) is still in group $groupId after 3 retries." -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                ok                = $false
                dryRun            = $false
                verifiedRemoved   = $false
                error             = 'Entra ID verification failed: user is still a member of the No MFA group.'
                refreshedAt       = $latestLive.refreshedAt
                noMfaStagingUsers = @($latestLive.filteredMembers)
            }) -StatusCode 500
            return $true
        }

        # 5. Verified Absent -> Atomically sync onboard-options.json & write Audit Ledger entry
        $null = Update-KeithOnboardOptionsNoMfaCache -NoMfaStagingUsers $latestLive.filteredMembers -RefreshedAt $latestLive.refreshedAt

        try {
            $nowIso = $latestLive.refreshedAt
            $auditId = "KEITH-MFA-$(Get-Date -Format 'yyyyMMddHHmmss')-$([guid]::NewGuid().ToString('N').Substring(0,4).ToUpperInvariant())"
            $execByEmail = Get-KeithFirstString @($callerEmail, 'IT@keithteam.com')
            $auditEntry = [ordered]@{
                handoffId        = $auditId
                workflowType     = 'ActivateMFA'
                isDryRun         = $false
                createdAt        = $nowIso
                updatedAt        = $nowIso
                completedAt      = $nowIso
                submittedByName  = $execByEmail
                submittedByEmail = $execByEmail
                executedByName   = $execByEmail
                executedByEmail  = $execByEmail
                status           = 'Completed'
                employeeName     = $resolvedDisp
                assignedEmail    = $resolvedUpn
                title            = Get-KeithFirstString @($resolvedUser.jobTitle, 'MFA Activation')
                department       = Get-KeithFirstString @($resolvedUser.department, 'IT Security')
                location         = 'Entra ID'
                executionLog     = @(
                    "[ActivateMFA] Removed $resolvedDisp ($resolvedUpn, id=$($resolvedUser.id)) from Entra No MFA group ($groupId)$(if ($wasAlreadyAbsent) { ' (already absent on DELETE)' } else { '' })."
                    "[ActivateMFA] Post-verification PASSED in Entra ID ($($swAct.ElapsedMilliseconds)ms) by $execByEmail."
                )
            }
            $ledger = @(Read-KeithSubmissionsLedger)
            Write-KeithSubmissionsLedger -Records (@($auditEntry) + @($ledger))
        }
        catch {
            Write-KeithBackendLog "[no-mfa/activate] Audit ledger append warning: $($_.Exception.Message)" -Level 'WARN'
        }

        $elapsed = [int]$swAct.ElapsedMilliseconds
        Write-KeithBackendLog "[no-mfa/activate] Verified MFA activated for '$resolvedDisp' ($resolvedUpn) by $callerEmail in $($elapsed)ms."

        Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
            ok                = $true
            dryRun            = $false
            verifiedRemoved   = $true
            removedUser       = [ordered]@{
                id          = [string]$resolvedUser.id
                displayName = $resolvedDisp
                email       = $resolvedUpn
            }
            refreshedAt       = $latestLive.refreshedAt
            noMfaStagingUsers = @($latestLive.filteredMembers)
            elapsedMs         = $elapsed
        }) -StatusCode 200
        return $true
    }

    # 0. Live Onboard Options (GET /api/onboard-options — strictly filters No-MFA + Unassigned UserAssignment Teams Phones + Office Phone Blocklist)
    if ($method -eq 'GET' -and ($path -eq '/api/onboard-options' -or $path -eq '/onboard-options')) {
        $optPath    = $script:KeithConfig.OnboardOptionsPath
        $exportPath = 'C:\PS\Export-KeithOnboardOptions.ps1'
        if (($Request.QueryString['refresh'] -eq '1' -or -not (Test-Path -LiteralPath $optPath -PathType Leaf)) -and (Test-Path -LiteralPath $exportPath -PathType Leaf)) {
            try {
                Write-KeithBackendLog 'Refreshing C:\PS\onboard-options.json via Export-KeithOnboardOptions.ps1...'
                & $exportPath | Out-Null
            }
            catch {
                Write-KeithBackendLog "Export-KeithOnboardOptions.ps1 refresh warning: $($_.Exception.Message)" -Level 'WARN'
            }
        }

        if (-not (Test-Path -LiteralPath $optPath -PathType Leaf)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = "Onboard options file not found at $optPath." } -StatusCode 404
            return $true
        }

        try {
            $rawOptions = [System.IO.File]::ReadAllText($optPath, [System.Text.Encoding]::UTF8)
            $parsedOptions = $rawOptions | ConvertFrom-Json -ErrorAction Stop

            # 1. Permanent KB4Admin + Crew/Rooms/Service + Disabled/Offboarded No-MFA staging filter
            if ($null -ne $parsedOptions.noMfaStagingUsers) {
                $filteredStaging = Get-KeithFilteredNoMfaStagingUsers -Members @($parsedOptions.noMfaStagingUsers)
                $parsedOptions | Add-Member -NotePropertyName noMfaStagingUsers -NotePropertyValue ([object[]]@($filteredStaging)) -Force
            }

            # 2. Normalize M365 License Pools (O365/SMB Business Standard, MCOEV Teams Phone, O365/SMB Business Basic)
            if ($null -ne $parsedOptions.licenses) {
                $normLic = ConvertTo-KeithNormalizedLicensePools -RawLicenses $parsedOptions.licenses
                if ($null -ne $normLic) {
                    $parsedOptions | Add-Member -NotePropertyName licenses -NotePropertyValue $normLic -Force
                }
            }

            # 3. Strict Unassigned + UserAssignment + 10-digit Dedup + 6-Office-Line Blocklist filter
            if ($null -ne $parsedOptions.phones) {
                $rawUnassigned = if ($null -ne $parsedOptions.phones.unassigned) { @($parsedOptions.phones.unassigned) } else { @() }
                $rawAssigned   = if ($null -ne $parsedOptions.phones.assigned)   { @($parsedOptions.phones.assigned) }   else { @() }
                $cleanUnassigned = Get-KeithFilteredUnassignedTeamsPhones -UnassignedPhones $rawUnassigned -AssignedPhones $rawAssigned
                $parsedOptions.phones | Add-Member -NotePropertyName unassigned      -NotePropertyValue ([object[]]@($cleanUnassigned)) -Force
                $parsedOptions.phones | Add-Member -NotePropertyName unassignedCount -NotePropertyValue ([int]$cleanUnassigned.Count)   -Force
                $locs = @($cleanUnassigned | ForEach-Object { [string]$_.city } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
                if ($locs.Count -gt 0) {
                    $parsedOptions.phones | Add-Member -NotePropertyName locations -NotePropertyValue ([object[]]$locs) -Force
                }
            }

            # 4. Always provide an accurate refreshedAt timestamp (falling back to file LastWriteTimeUtc)
            $refreshedIso = Get-KeithFirstString @($parsedOptions.refreshedAt, $parsedOptions.generatedAt, $parsedOptions.updatedAt)
            if ([string]::IsNullOrWhiteSpace($refreshedIso)) {
                try { $refreshedIso = (Get-Item -LiteralPath $optPath -ErrorAction Stop).LastWriteTimeUtc.ToString('o') } catch {}
            }
            if ($refreshedIso) {
                $parsedOptions | Add-Member -NotePropertyName refreshedAt -NotePropertyValue $refreshedIso -Force
            }

            Write-KeithHttpJsonResponse -Response $Response -BodyObject $parsedOptions -StatusCode 200
            return $true
        }
        catch {
            Write-KeithBackendLog "GET /api/onboard-options failed: $($_.Exception.Message)" -Level 'ERROR'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = "Failed to load onboard options: $($_.Exception.Message)" } -StatusCode 500
            return $true
        }
    }

    # 1. Alias Collision Check (GET & POST /api/check-alias and /api/validate-alias)
    if (($method -eq 'GET' -or $method -eq 'POST') -and ($path -eq '/api/check-alias' -or $path -eq '/api/validate-alias')) {
        $q = $Request.QueryString
        $aliasParam   = $q['alias']
        $firstParam   = $q['firstName']
        $middleParam  = $q['middleName']
        $lastParam    = $q['lastName']
        $excludeParam = $q['excludeHandoffId']

        if ($method -eq 'POST') {
            $body = $null
            try { $body = Read-KeithHttpBodyJson -Request $Request } catch {}
            if ($body) {
                $aliasParam   = Get-KeithFirstString @($body.alias, $aliasParam)
                $firstParam   = Get-KeithFirstString @($body.firstName, $firstParam)
                $middleParam  = Get-KeithFirstString @($body.middleName, $middleParam)
                $lastParam    = Get-KeithFirstString @($body.lastName, $lastParam)
                $excludeParam = Get-KeithFirstString @($body.excludeHandoffId, $excludeParam)
            }
        }

        $result = Resolve-KeithAliasCollision -Alias $aliasParam -FirstName $firstParam -MiddleName $middleParam -LastName $lastParam -ExcludeHandoffId $excludeParam
        Write-KeithHttpJsonResponse -Response $Response -BodyObject $result -StatusCode 200
        return $true
    }

    # 2. Submissions Ledger Read (Role-filtered: HR redacted vs IT full ledger)
    if ($method -eq 'GET' -and $path -eq '/api/submissions') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $reqRole     = Get-KeithFirstString @($Request.QueryString['role'], $Request.Headers['x-keith-user-role'])
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $reqRole
        if ($role -eq 'Unauthorized') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Unauthorized portal user.' } -StatusCode 403
            return $true
        }
        $rawRows  = Get-KeithFilteredSubmissions -Role $role
        $flatList = New-Object 'System.Collections.Generic.List[object]'
        foreach ($r in $rawRows) {
            if ($null -ne $r -and $r -isnot [System.Array]) {
                $flatList.Add($r)
            }
        }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ role = $role; submissions = $flatList.ToArray() } -StatusCode 200
        return $true
    }

    # 2a. Dynamic 1st Day Calendar Attendees & Graph Permission Readiness (GET /api/calendar-attendees — IT only)
    if ($method -eq 'GET' -and $path -eq '/api/calendar-attendees') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only IT Administrators may load calendar attendee rosters.' } -StatusCode 403
            return $true
        }
        $roster = Get-KeithCalendarAttendeesRoster
        Write-KeithHttpJsonResponse -Response $Response -BodyObject $roster -StatusCode 200
        return $true
    }

    # 2c. 1-Click Start Date Rescheduler (POST /api/submissions/:id/reschedule — Allows BOTH HR and IT)
    if ($method -eq 'POST' -and $path -match '^/api/submissions/([^/]+)/reschedule$') {
        $swResTotal = [System.Diagnostics.Stopwatch]::StartNew()
        $swResStage = [System.Diagnostics.Stopwatch]::StartNew()

        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -eq 'Unauthorized') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only HR or IT Administrators may reschedule onboarding start dates.' } -StatusCode 403
            return $true
        }

        $rawTargetId = [uri]::UnescapeDataString($Matches[1])
        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body -or [string]::IsNullOrWhiteSpace([string]$body.newStartDate) -or ([string]$body.newStartDate).Trim() -notmatch '^\d{4}-\d{2}-\d{2}$') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Valid newStartDate (YYYY-MM-DD) is required.' } -StatusCode 400
            return $true
        }

        $newStartDate = ([string]$body.newStartDate).Trim()
        $newStartTime = Get-KeithFirstString @($body.newStartTime, '08:00')
        $newEndTime   = Get-KeithFirstString @($body.newEndTime, '08:30')
        $reason       = (Get-KeithFirstString @($body.reason)).Trim()
        $notifyTeams  = if ($null -ne $body.notifyTeams) { [bool]$body.notifyTeams } else { $true }
        $notifyEmail  = if ($null -ne $body.notifyEmail) { [bool]$body.notifyEmail } else { $true }
        $changedByEmail = Get-KeithFirstString @($body.changedByEmail, $callerEmail, 'IT@keithteam.com')
        $changedByName  = Get-KeithFirstString @($body.changedByName, $changedByEmail, $role)

        $existing = @(Read-KeithSubmissionsLedger)
        $target = $existing | Where-Object { $null -ne $_ -and [string]$_.handoffId -ieq $rawTargetId } | Select-Object -First 1
        if (-not $target) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = "Submission '$rawTargetId' not found." } -StatusCode 404
            return $true
        }

        $oldDate = Get-KeithFirstString @($target.startDate, $(if ($target.hrData) { $target.hrData.startDate } else { $null }), 'TBD')
        $oldStartTime = '08:00'
        if ($target.calendarStart -and ([string]$target.calendarStart) -match 'T(\d{2}:\d{2})') {
            $oldStartTime = $Matches[1]
        }
        $msResVal = [int]$swResStage.ElapsedMilliseconds

        # 1. Move Outlook 1st Day Calendar Event via Graph PATCH if calendarEventId exists (non-fatal)
        $swResStage.Restart()
        $calPatch = Update-KeithFirstDayCalendarEvent `
            -CalendarEventId ([string]$target.calendarEventId) `
            -OldDate $oldDate -NewDate $newStartDate `
            -NewStartTime $newStartTime -NewEndTime $newEndTime `
            -Reason $reason -ChangedBy "$changedByName ($changedByEmail)" `
            -EmployeeName ([string]$target.employeeName) `
            -Location ([string]$target.location) `
            -HandoffId ([string]$target.handoffId) `
            -PortalBaseUrl $script:KeithConfig.PortalBaseUrl
        $msResCal = [int]$swResStage.ElapsedMilliseconds

        # 2. Update submission record & persist to submissions.json
        $swResStage.Restart()
        $nowIso = (Get-Date).ToUniversalTime().ToString('o')
        $sSec = if ($newStartTime -match '^\d{2}:\d{2}$') { "$($newStartTime):00" } else { $newStartTime }
        $eSec = if ($newEndTime -match '^\d{2}:\d{2}$') { "$($newEndTime):00" } else { $newEndTime }
        $newCalStart = "$($newStartDate)T$($sSec)"
        $newCalEnd   = "$($newStartDate)T$($eSec)"

        $historyList = New-Object 'System.Collections.Generic.List[object]'
        if ($null -ne $target.startDateHistory) {
            foreach ($he in @($target.startDateHistory)) {
                if ($null -ne $he) { $historyList.Add($he) }
            }
        }
        $historyList.Add([ordered]@{
            oldDate         = $oldDate
            newDate         = $newStartDate
            oldStartTime    = $oldStartTime
            newStartTime    = $newStartTime
            reason          = $reason
            changedBy       = $changedByName
            changedByEmail  = $changedByEmail
            changedByRole   = $role
            changedAt       = $nowIso
            calendarUpdated = [bool]$calPatch.calendarUpdated
        })

        $target | Add-Member -NotePropertyName previousStartDate        -NotePropertyValue $oldDate                 -Force
        $target | Add-Member -NotePropertyName startDate                -NotePropertyValue $newStartDate            -Force
        $target | Add-Member -NotePropertyName updatedAt                -NotePropertyValue $nowIso                  -Force
        $target | Add-Member -NotePropertyName calendarStart            -NotePropertyValue $newCalStart             -Force
        $target | Add-Member -NotePropertyName calendarEnd              -NotePropertyValue $newCalEnd               -Force
        $target | Add-Member -NotePropertyName calendarRescheduleStatus -NotePropertyValue $calPatch.status         -Force
        $target | Add-Member -NotePropertyName calendarRescheduleError  -NotePropertyValue $calPatch.error          -Force
        $target | Add-Member -NotePropertyName startDateHistory         -NotePropertyValue $historyList.ToArray()   -Force

        if ($target.hrData) {
            $target.hrData | Add-Member -NotePropertyName startDate -NotePropertyValue $newStartDate -Force
        }
        if ($null -ne $target.executionLog) {
            $logEntry = "[Reschedule] Start date moved $oldDate -> $newStartDate ($newStartTime-$newEndTime ET) by $changedByName ($role); Outlook=$($calPatch.status)$(if ($reason) { "; Reason: $reason" } else { '' })"
            $target | Add-Member -NotePropertyName executionLog -NotePropertyValue (@($target.executionLog) + @($logEntry)) -Force
        }

        $nextLedger = @($target) + @($existing | Where-Object { $null -ne $_ -and [string]$_.handoffId -ine [string]$target.handoffId })
        Write-KeithSubmissionsLedger -Records $nextLedger
        $msResPersist = [int]$swResStage.ElapsedMilliseconds

        # 3. Dispatch Teams + Email reschedule alerts asynchronously in shared RunspacePool
        $swResStage.Restart()
        $notifRes = Start-KeithAsyncRescheduleNotifications `
            -Record $target -OldDate $oldDate -NewDate $newStartDate `
            -NewStartTime $newStartTime -NewEndTime $newEndTime `
            -Reason $reason -ChangedByName $changedByName -ChangedByEmail $changedByEmail `
            -CalendarRescheduleStatus $calPatch.status `
            -NotifyTeams $notifyTeams -NotifyEmail $notifyEmail `
            -PortalBaseUrl $script:KeithConfig.PortalBaseUrl
        $msResNotif = [int]$swResStage.ElapsedMilliseconds
        $msResTotal = [int]$swResTotal.ElapsedMilliseconds

        $resTimings = [ordered]@{
            validation    = $msResVal
            calendarPatch = $msResCal
            persistence   = $msResPersist
            notifications = $msResNotif
            total         = $msResTotal
        }
        Write-KeithBackendLog "[reschedule] handoffId=$($target.handoffId) $oldDate->$newStartDate role=$role cal=$($calPatch.status) timingsMs: val=$($msResVal)ms cal=$($msResCal)ms save=$($msResPersist)ms notify=$($msResNotif)ms total=$($msResTotal)ms"

        $respRecord = if ($role -eq 'HR') { ConvertTo-KeithHrRedactedRecord -Record $target } else { $target }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
            ok                       = $true
            submission               = $respRecord
            record                   = $respRecord
            calendarRescheduleStatus = [string]$calPatch.status
            calendarRescheduleError  = $calPatch.error
            notificationsQueued      = [bool]$notifRes.queued
            timingsMs                = $resTimings
        }) -StatusCode 200
        return $true
    }

    # 2b. Safe Dry-Run Cleanup (DELETE /api/submissions/:id — IT only, strictly isDryRun: true)
    if ($method -eq 'DELETE' -and $path -match '^/api/submissions/([^/]+)$') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only IT Administrators may delete dry-run submissions.' } -StatusCode 403
            return $true
        }

        $rawTargetId = [uri]::UnescapeDataString($Matches[1])
        $existing = @(Read-KeithSubmissionsLedger)
        $target = $existing | Where-Object { [string]$_.handoffId -ieq $rawTargetId } | Select-Object -First 1
        if (-not $target) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = "Submission '$rawTargetId' not found." } -StatusCode 404
            return $true
        }
        if (-not [bool]$target.isDryRun) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                error = 'Forbidden: Live production submissions (isDryRun: false) cannot be deleted.'
            } -StatusCode 403
            return $true
        }

        $remaining = @($existing | Where-Object { [string]$_.handoffId -ine $rawTargetId })
        Write-KeithSubmissionsLedger -Records $remaining
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; deletedId = [string]$target.handoffId } -StatusCode 200
        return $true
    }

    # 3. Record IT Offboarding / Manual Ledger Entry (POST /api/submissions)
    if ($method -eq 'POST' -and $path -eq '/api/submissions') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -eq 'Unauthorized') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Unauthorized caller.' } -StatusCode 403
            return $true
        }
        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Empty request body.' } -StatusCode 400
            return $true
        }
        $rec = if ($body.record) { $body.record } else { $body }
        if ($role -ne 'IT' -and -not ($role -eq 'HR' -and [string]$rec.workflowType -eq 'Offboarding')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only IT Admins (or HR for Employee Offboarding) may append ledger records.' } -StatusCode 403
            return $true
        }
        if ([string]$rec.workflowType -eq 'Onboarding') {
            if (-not ($rec.PSObject.Properties.Name -contains 'isDryRun')) {
                $rec | Add-Member -NotePropertyName isDryRun -NotePropertyValue $false -Force
            }
            if ([string]::IsNullOrWhiteSpace([string]$rec.employmentType)) {
                $rec | Add-Member -NotePropertyName employmentType -NotePropertyValue (Get-KeithFirstString @($(if ($rec.hrData) { $rec.hrData.employmentType } else { $null }), 'Full-Time')) -Force
            }
            if ([string]::IsNullOrWhiteSpace([string]$rec.orientationMode)) {
                $rec | Add-Member -NotePropertyName orientationMode -NotePropertyValue (Get-KeithFirstString @($(if ($rec.hrData) { $rec.hrData.orientationMode } else { $null }), 'In-Person')) -Force
            }
            if (-not ($rec.PSObject.Properties.Name -contains 'transitionNotes')) {
                $rec | Add-Member -NotePropertyName transitionNotes -NotePropertyValue (Get-KeithFirstString @($(if ($rec.hrData) { $rec.hrData.transitionNotes } else { $null }))) -Force
            }
            $resMail = Get-KeithFirstString @($rec.assignedEmail, $rec.proposedEmail, $(if ($rec.hrData) { $rec.hrData.proposedEmail } else { $null }))
            if (-not ($rec.PSObject.Properties.Name -contains 'proposedEmail')) {
                $rec | Add-Member -NotePropertyName proposedEmail -NotePropertyValue $resMail -Force
            }
            if ([string]::IsNullOrWhiteSpace([string]$rec.assignedEmail) -and $resMail) {
                $rec | Add-Member -NotePropertyName assignedEmail -NotePropertyValue $resMail -Force
            }
            if (-not ($rec.PSObject.Properties.Name -contains 'installMobileApps')) {
                $rec | Add-Member -NotePropertyName installMobileApps -NotePropertyValue (Get-KeithFirstString @($(if ($rec.hrData) { $rec.hrData.installMobileApps } else { $null }), 'No')) -Force
            }
            if ($rec.PSObject.Properties.Name -contains 'mobileDevices' -and $null -ne $rec.mobileDevices) {
                $rec.mobileDevices = ConvertTo-KeithSanitizedMobileDevices -Devices @($rec.mobileDevices)
            }
        }
        $existing   = @(Read-KeithSubmissionsLedger)
        $recJobId   = if ($rec.PSObject.Properties.Name -contains 'jobId' -and $rec.jobId) { [string]$rec.jobId } else { [string]$rec.handoffId }
        $recIsDry   = if ($rec.PSObject.Properties.Name -contains 'isDryRun') { [bool]$rec.isDryRun } else { $false }
        $priorMatch = $existing | Where-Object {
            ($_.handoffId -eq $rec.handoffId) -or
            ($recJobId -and $_.PSObject.Properties.Name -contains 'jobId' -and $_.jobId -eq $recJobId) -or
            ([string]$rec.workflowType -eq 'Offboarding' -and -not $recIsDry -and [string]$_.workflowType -eq 'Offboarding' -and -not [bool]$_.isDryRun -and [string]$_.assignedEmail -ieq [string]$rec.assignedEmail -and $_.completedAt -and (
                try { [Math]::Abs(([datetime]::Parse([string]$_.completedAt).ToUniversalTime() - (Get-Date).ToUniversalTime()).TotalMinutes) -lt 20 } catch { $false }
            ))
        } | Select-Object -First 1

        if ($priorMatch -and [string]$rec.workflowType -eq 'Offboarding') {
            # Preserve server-verified Stage 10 fields so browser POST enriches rather than overwrites or duplicates
            foreach ($k in @('jobId', 'dqEmailHtml', 'dqEmailSent', 'itDataHubStatus', 'itDataHubDetail')) {
                $hasPrior = ($priorMatch.PSObject.Properties.Name -contains $k) -and ($null -ne $priorMatch.$k) -and (-not [string]::IsNullOrWhiteSpace([string]$priorMatch.$k))
                $hasRec   = ($rec.PSObject.Properties.Name -contains $k) -and ($null -ne $rec.$k) -and (-not [string]::IsNullOrWhiteSpace([string]$rec.$k))
                if ($hasPrior -and ($k -in @('jobId', 'dqEmailHtml', 'dqEmailSent', 'itDataHubStatus', 'itDataHubDetail') -or -not $hasRec)) {
                    $rec | Add-Member -NotePropertyName $k -NotePropertyValue $priorMatch.$k -Force
                }
            }
            if ($priorMatch.PSObject.Properties.Name -contains 'executionLog' -and @($priorMatch.executionLog).Count -gt @($rec.executionLog).Count) {
                $rec | Add-Member -NotePropertyName executionLog -NotePropertyValue @($priorMatch.executionLog) -Force
            }
        }

        $updated = @($rec) + @($existing | Where-Object {
            if ($priorMatch -and $_.handoffId -eq $priorMatch.handoffId) { return $false }
            if ($_.handoffId -eq $rec.handoffId) { return $false }
            if ($recJobId -and $_.PSObject.Properties.Name -contains 'jobId' -and $_.jobId -eq $recJobId) { return $false }
            return $true
        })
        Write-KeithSubmissionsLedger -Records $updated
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; record = $rec } -StatusCode 200
        return $true
    }

    # 4. HR Part 1 New Hire Submit (Supports Live and End-to-End Dry-Run Simulation)
    if ($method -eq 'POST' -and $path -eq '/api/onboard/hr-submit') {
        $swTotal = [System.Diagnostics.Stopwatch]::StartNew()
        $swStage = [System.Diagnostics.Stopwatch]::StartNew()

        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -eq 'Unauthorized') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only HR or IT Administrators may submit Part 1 onboarding requests.' } -StatusCode 403
            return $true
        }

        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body -or -not $body.hrData) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Missing hrData payload.' } -StatusCode 400
            return $true
        }

        $isDryRun = [bool]$body.isDryRun
        $nowIso = (Get-Date).ToUniversalTime().ToString('o')
        $idPrefix = if ($isDryRun) { 'KEITH-DRY' } else { 'KEITH-OB' }
        $handoffId = if ($body.handoffId) { [string]$body.handoffId } else { "$idPrefix-$(Get-Date -Format 'yyyyMMdd')-$([guid]::NewGuid().ToString('N').Substring(0,6).ToUpperInvariant())" }
        $portalOrigin = $script:KeithConfig.PortalBaseUrl

        $empType       = Get-KeithFirstString @($body.employmentType, $body.hrData.employmentType, 'Full-Time')
        $orientMode    = Get-KeithFirstString @($body.orientationMode, $body.hrData.orientationMode, 'In-Person')
        $transNotes    = Get-KeithFirstString @($body.transitionNotes, $body.hrData.transitionNotes)
        $installApps   = Get-KeithFirstString @($body.installMobileApps, $body.hrData.installMobileApps, 'No')
        $proposedEmail = Get-KeithFirstString @($body.proposedEmail, $body.assignedEmail, $body.hrData.proposedEmail)
        $assignedEmail = Get-KeithFirstString @($body.assignedEmail, $proposedEmail)
        $collisionNote = Get-KeithFirstString @($body.emailCollisionNote, $body.hrData.emailCollisionNote)
        $isPrimaryAvail = if ($null -ne $body.isPrimaryEmailAvailable) {
            [bool]$body.isPrimaryEmailAvailable
        } elseif ($null -ne $body.hrData.isPrimaryEmailAvailable) {
            [bool]$body.hrData.isPrimaryEmailAvailable
        } else {
            $true
        }

        # Read ledger once for both fast local validation and persistence
        $existing = @(Read-KeithSubmissionsLedger)
        $activeNonDry = @($existing | Where-Object { $null -ne $_ -and -not [bool]$_.isDryRun -and [string]$_.workflowType -eq 'Onboarding' })

        # Fast-Path Alias Double-Check: zero synchronous AD/M365/Graph/Teams calls when Part 1 already verified assignedEmail!
        # Double-checks in-memory submissions.json active queue only (microseconds); runs -FastLocalOnly AD fallback ONLY if omitted or colliding in queue.
        if (-not [string]::IsNullOrWhiteSpace($assignedEmail)) {
            $preEmailLow = $assignedEmail.Trim().ToLowerInvariant()
            $preAlias    = (($preEmailLow -split '@')[0]).Trim()
            $queueCollision = $false
            foreach ($qrec in $activeNonDry) {
                if ([string]$qrec.handoffId -eq $handoffId) { continue }
                $qEmails = @(
                    [string]$qrec.assignedEmail,
                    [string]$qrec.proposedEmail,
                    $(if ($qrec.hrData) { [string]$qrec.hrData.proposedEmail } else { '' })
                )
                foreach ($qe in $qEmails) {
                    if ([string]::IsNullOrWhiteSpace($qe)) { continue }
                    $qeLow = $qe.Trim().ToLowerInvariant()
                    if ($qeLow -eq $preEmailLow -or (($qeLow -split '@')[0]) -eq $preAlias) {
                        $queueCollision = $true
                        break
                    }
                }
                if ($queueCollision) { break }
            }
            if ($queueCollision -and $body.hrData.firstName -and $body.hrData.lastName) {
                $aliasRes = Resolve-KeithAliasCollision -FirstName ([string]$body.hrData.firstName) -MiddleName ([string]$body.hrData.middleName) -LastName ([string]$body.hrData.lastName) -ExcludeHandoffId $handoffId -FastLocalOnly
                $assignedEmail  = [string]$aliasRes.assignedEmail
                $proposedEmail  = [string]$aliasRes.assignedEmail
                $isPrimaryAvail = [bool]$aliasRes.isPrimaryAvailable
                $collisionNote  = [string]$aliasRes.explanation
            }
        }
        elseif ($body.hrData.firstName -and $body.hrData.lastName) {
            $aliasRes = Resolve-KeithAliasCollision -FirstName ([string]$body.hrData.firstName) -MiddleName ([string]$body.hrData.middleName) -LastName ([string]$body.hrData.lastName) -ExcludeHandoffId $handoffId -FastLocalOnly
            $assignedEmail  = [string]$aliasRes.assignedEmail
            $proposedEmail  = [string]$aliasRes.assignedEmail
            $isPrimaryAvail = [bool]$aliasRes.isPrimaryAvailable
            $collisionNote  = [string]$aliasRes.explanation
        }
        $msValidation = [int]$swStage.ElapsedMilliseconds

        # Persist submission to submissions.json FIRST
        $swStage.Restart()
        $record = [ordered]@{
            handoffId               = $handoffId
            workflowType            = 'Onboarding'
            isDryRun                = $isDryRun
            createdAt               = $nowIso
            updatedAt               = $nowIso
            submittedByName         = Get-KeithFirstString @($body.submittedByName, $callerEmail, 'HR')
            submittedByEmail        = Get-KeithFirstString @($body.submittedByEmail, $callerEmail)
            status                  = 'SentForIT'
            employeeName            = [string]$body.employeeName
            proposedEmail           = $proposedEmail
            assignedEmail           = $assignedEmail
            emailCollisionNote      = $collisionNote
            isPrimaryEmailAvailable = $isPrimaryAvail
            employmentType          = $empType
            orientationMode         = $orientMode
            transitionNotes         = $transNotes
            installMobileApps       = $installApps
            title                   = [string]$body.title
            department              = [string]$body.department
            location                = [string]$body.location
            startDate               = [string]$body.startDate
            hrData                  = $body.hrData
            teamsNotified           = $false
            itEmailSent             = $false
        }

        $next = @($record) + @($existing | Where-Object { $null -ne $_ -and [string]$_.handoffId -ne $handoffId })
        Write-KeithSubmissionsLedger -Records $next
        $msPersistence = [int]$swStage.ElapsedMilliseconds

        # Dispatch Teams Webhook + IT Alert Email asynchronously in a lightweight background runspace (strict 10s HTTP timeouts)
        $swStage.Restart()
        $drySubjPrefix = if ($isDryRun) { '[DRY-RUN SIMULATION] ' } else { '' }
        $alertSubject  = "$($drySubjPrefix)[KEITH Onboarding Handoff] $($record.employeeName) - Ready for IT Setup (Part 2)"
        $alertHtml     = New-KeithHrAlertEmailHtml -Record $record -PortalBaseUrl $portalOrigin
        $bgRes         = Start-KeithAsyncHrSubmitNotifications -Record $record -AlertHtml $alertHtml -AlertSubject $alertSubject -PortalBaseUrl $portalOrigin
        $msNotifications = [int]$swStage.ElapsedMilliseconds
        $msTotal         = [int]$swTotal.ElapsedMilliseconds

        $timings = [ordered]@{
            validation    = $msValidation
            persistence   = $msPersistence
            notifications = $msNotifications
            total         = $msTotal
        }
        Write-KeithBackendLog "[hr-submit] handoffId=$handoffId isDryRun=$isDryRun timingsMs: validation=$($msValidation)ms persistence=$($msPersistence)ms notifications=$($msNotifications)ms total=$($msTotal)ms asyncQueued=$($bgRes.queued)"

        Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
            ok            = $true
            dryRun        = $isDryRun
            record        = $record
            timingsMs     = $timings
            notifications = [ordered]@{
                itEmailSent   = $false
                teamsSent     = $false
                asyncQueued   = [bool]$bgRes.queued
                dispatchMode  = [string]$bgRes.mode
            }
        }) -StatusCode 200
        return $true
    }

    # 5. HR Part 1 Edit (Only allowed while status == SentForIT)
    if (($method -eq 'PATCH' -or $method -eq 'POST') -and $path -eq '/api/onboard/hr-edit') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -eq 'Unauthorized') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Unauthorized portal user.' } -StatusCode 403
            return $true
        }

        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body -or -not $body.handoffId) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'handoffId is required.' } -StatusCode 400
            return $true
        }

        $existing = Read-KeithSubmissionsLedger
        $target = $existing | Where-Object { $_.handoffId -eq [string]$body.handoffId } | Select-Object -First 1
        if (-not $target) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Handoff record not found.' } -StatusCode 404
            return $true
        }
        if ([string]$target.status -ne 'SentForIT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Completed onboarding requests cannot be edited by HR.' } -StatusCode 409
            return $true
        }

        $nowIso = (Get-Date).ToUniversalTime().ToString('o')
        $hrObj  = if ($body.hrData) { $body.hrData } else { $target.hrData }
        $empType       = Get-KeithFirstString @($body.employmentType, $(if ($hrObj) { $hrObj.employmentType } else { $null }), $target.employmentType, 'Full-Time')
        $orientMode    = Get-KeithFirstString @($body.orientationMode, $(if ($hrObj) { $hrObj.orientationMode } else { $null }), $target.orientationMode, 'In-Person')
        $transNotes    = Get-KeithFirstString @($body.transitionNotes, $(if ($hrObj) { $hrObj.transitionNotes } else { $null }), $target.transitionNotes)
        $installApps   = Get-KeithFirstString @($body.installMobileApps, $(if ($hrObj) { $hrObj.installMobileApps } else { $null }), $target.installMobileApps, 'No')
        $proposedEmail = Get-KeithFirstString @($body.proposedEmail, $body.assignedEmail, $(if ($hrObj) { $hrObj.proposedEmail } else { $null }), $target.proposedEmail, $target.assignedEmail)
        $assignedEmail = Get-KeithFirstString @($body.assignedEmail, $proposedEmail)
        $collisionNote = Get-KeithFirstString @($body.emailCollisionNote, $(if ($hrObj) { $hrObj.emailCollisionNote } else { $null }), $target.emailCollisionNote)
        $isPrimaryAvail = if ($null -ne $body.isPrimaryEmailAvailable) {
            [bool]$body.isPrimaryEmailAvailable
        } elseif ($null -ne $target.isPrimaryEmailAvailable) {
            [bool]$target.isPrimaryEmailAvailable
        } else {
            $true
        }

        $updatedRecord = [ordered]@{
            handoffId               = [string]$target.handoffId
            workflowType            = 'Onboarding'
            isDryRun                = [bool]$target.isDryRun
            createdAt               = [string]$target.createdAt
            updatedAt               = $nowIso
            submittedByName         = [string]$target.submittedByName
            submittedByEmail        = [string]$target.submittedByEmail
            status                  = 'SentForIT'
            employeeName            = Get-KeithFirstString @($body.employeeName, $target.employeeName)
            proposedEmail           = $proposedEmail
            assignedEmail           = $assignedEmail
            emailCollisionNote      = $collisionNote
            isPrimaryEmailAvailable = $isPrimaryAvail
            employmentType          = $empType
            orientationMode         = $orientMode
            transitionNotes         = $transNotes
            installMobileApps       = $installApps
            title                   = Get-KeithFirstString @($body.title, $target.title)
            department              = Get-KeithFirstString @($body.department, $target.department)
            location                = Get-KeithFirstString @($body.location, $target.location)
            startDate               = Get-KeithFirstString @($body.startDate, $target.startDate)
            hrData                  = $hrObj
        }

        $next = @($updatedRecord) + @($existing | Where-Object { $_.handoffId -ne [string]$body.handoffId })
        Write-KeithSubmissionsLedger -Records $next

        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; record = $updatedRecord } -StatusCode 200
        return $true
    }

    # 6. IT Part 2 Completion (Dry-Run or Live Provisioning + DQ HTML Email)
    if ($method -eq 'POST' -and $path -eq '/api/onboard/it-complete') {
        $swItTotal = [System.Diagnostics.Stopwatch]::StartNew()
        $swItStage = [System.Diagnostics.Stopwatch]::StartNew()
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only IT Administrators may execute Part 2 onboarding provisioning.' } -StatusCode 403
            return $true
        }

        $body = Read-KeithHttpBodyJson -Request $Request
        if (-not $body -or -not $body.hrData -or -not $body.itData) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Missing hrData or itData payload.' } -StatusCode 400
            return $true
        }

        # Permanent Server-Side Guardrail: Reject protected KEITH main office phone numbers (HTTP 400)
        $requestedTeamsPhone = Get-KeithFirstString @($body.itData.teamsPhoneNumber)
        if ($requestedTeamsPhone -and (Test-KeithIsProtectedOfficePhone -Phone $requestedTeamsPhone)) {
            Write-KeithBackendLog "[it-complete] Blocked assignment of protected KEITH office number '$requestedTeamsPhone' by $callerEmail." -Level 'WARN'
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                error = "Blocked: '$requestedTeamsPhone' is a protected KEITH main office phone number and cannot be assigned to an individual user."
                code  = 'PROTECTED_OFFICE_PHONE'
            } -StatusCode 400
            return $true
        }

        # Hard Allowlist Guardrail for Optional Network Drive Access (\\KEITH-FS01)
        $noAddDrives   = if ($null -ne $body.noAdditionalDriveAccess) { [bool]$body.noAdditionalDriveAccess } elseif ($body.hrData -and $null -ne $body.hrData.noAdditionalDriveAccess) { [bool]$body.hrData.noAdditionalDriveAccess } else { $false }
        $driveApprNote = Get-KeithFirstString @($body.driveAccessApprovalNote, $(if ($body.hrData) { $body.hrData.driveAccessApprovalNote } else { $null }), '')
        $rawDriveGrps  = if ($noAddDrives) { @() }
                         elseif ($null -ne $body.driveAccessGroupsFinal) { @($body.driveAccessGroupsFinal) }
                         elseif ($body.itData -and $null -ne $body.itData.driveAccessGroups) { @($body.itData.driveAccessGroups) }
                         elseif ($body.hrData -and $null -ne $body.hrData.requestedDrives) { @($body.hrData.requestedDrives) }
                         else { @() }
        $driveCatalogMap = @{}
        foreach ($dSpec in (Get-KeithDriveAccessAllowlist)) { $driveCatalogMap[$dSpec.adGroup.ToLowerInvariant()] = $dSpec }
        $driveGroupsList = New-Object 'System.Collections.Generic.List[string]'
        $seenDrv = @{}
        foreach ($dg in $rawDriveGrps) {
            $dgClean = ([string]$dg).Trim()
            if (-not $dgClean) { continue }
            $dgKey = $dgClean.ToLowerInvariant()
            if (-not $driveCatalogMap.ContainsKey($dgKey)) {
                Write-KeithBackendLog "[it-complete] BLOCKED non-allowlisted drive group '$dgClean' requested by $callerEmail." -Level 'WARN'
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                    error = "Blocked: '$dgClean' is not an allowlisted KEITH-FS01 network drive group."
                    code  = 'NON_ALLOWLISTED_DRIVE_GROUP'
                } -StatusCode 400
                return $true
            }
            $canonGrp = [string]$driveCatalogMap[$dgKey].adGroup
            if (-not $seenDrv.ContainsKey($dgKey)) {
                $seenDrv[$dgKey] = $true
                $driveGroupsList.Add($canonGrp)
            }
        }
        $driveGroupsFinal = @($driveGroupsList.ToArray())
        $existing     = @(Read-KeithSubmissionsLedger)
        $prior        = if ($body.handoffId) { $existing | Where-Object { $_.handoffId -eq [string]$body.handoffId } | Select-Object -First 1 } else { $null }
        $priorIsDry   = if ($prior) { [bool]$prior.isDryRun } else { $false }
        # Defense in depth: an isDryRun Part 1 handoff can NEVER trigger live AD/M365 provisioning
        $isDryRun     = [bool]$body.isDryRun -or $priorIsDry
        $nowIso       = (Get-Date).ToUniversalTime().ToString('o')
        $portalOrigin = $script:KeithConfig.PortalBaseUrl
        $m365Final    = if ($body.m365GroupsFinal) { @($body.m365GroupsFinal) } else { @('All Site Staff') }
        $dlsFinal     = if ($body.distributionListsFinal) { @($body.distributionListsFinal) } else { @() }
        $certsLine    = Get-KeithFirstString @($body.certificationsLine)
        $empName      = [string]$body.employeeName
        $assignedMail = [string]$body.assignedEmail

        $empType       = Get-KeithFirstString @($body.employmentType, $body.hrData.employmentType, $(if ($prior) { $prior.employmentType } else { $null }), 'Full-Time')
        $orientMode    = Get-KeithFirstString @($body.orientationMode, $body.hrData.orientationMode, $(if ($prior) { $prior.orientationMode } else { $null }), 'In-Person')
        $transNotes    = Get-KeithFirstString @($body.transitionNotes, $body.hrData.transitionNotes, $(if ($prior) { $prior.transitionNotes } else { $null }))
        $installApps   = Get-KeithFirstString @($body.installMobileApps, $body.hrData.installMobileApps, $(if ($prior) { $prior.installMobileApps } else { $null }), 'No')
        $rawDevices    = if ($null -ne $body.mobileDevices) { @($body.mobileDevices) } elseif ($body.itData -and $null -ne $body.itData.mobileDevices) { @($body.itData.mobileDevices) } else { @() }
        $sanitizedMobileDevs = ConvertTo-KeithSanitizedMobileDevices -Devices $rawDevices
        $proposedEmail = Get-KeithFirstString @($body.proposedEmail, $(if ($prior) { $prior.proposedEmail } else { $null }), $assignedMail)
        $collisionNote = Get-KeithFirstString @($body.emailCollisionNote, $body.hrData.emailCollisionNote, $(if ($prior) { $prior.emailCollisionNote } else { $null }))
        $isPrimaryAvail = if ($null -ne $body.isPrimaryEmailAvailable) {
            [bool]$body.isPrimaryEmailAvailable
        } elseif ($prior -and $null -ne $prior.isPrimaryEmailAvailable) {
            [bool]$prior.isPrimaryEmailAvailable
        } else {
            $true
        }

        $dqHtml = if ($body.dqEmailHtml) {
            [string]$body.dqEmailHtml
        } else {
            New-KeithDqOnboardingEmailHtml -HrData $body.hrData -ItData $body.itData `
                -EmployeeName $empName -AssignedEmail $assignedMail -CertificationsLine $certsLine `
                -SubmittedByName ([string]$body.submittedByName) -ExecutedByName ([string]$body.executedByName) `
                -M365Groups $m365Final -DistributionLists $dlsFinal -MobileDevices $sanitizedMobileDevs
        }

        $supName  = Get-KeithFirstString @($body.hrData.supervisorName, $body.hrData.supervisorOtherText)
        $supEmail = Get-KeithFirstString @($body.hrData.supervisorEmail)
        $execEmail = Get-KeithFirstString @($body.executedByEmail, $callerEmail)

        if ($isDryRun) {
            $dryId = if ($priorIsDry -and $prior.handoffId) {
                [string]$prior.handoffId
            } else {
                "DRYRUN-$(Get-Date -Format 'yyyyMMddHHmmss')-$([guid]::NewGuid().ToString('N').Substring(0,4).ToUpperInvariant())"
            }

            $calRes = New-KeithFirstDayCalendarEvent -CalendarInvite $body.calendarInvite `
                -HandoffId $dryId -EmployeeName $empName -Title ([string]$body.title) `
                -EmploymentType $empType -OrientationMode $orientMode -TransitionNotes $transNotes `
                -StartDate ([string]$body.startDate) -Location ([string]$body.location) `
                -SupervisorName $supName -SupervisorEmail $supEmail `
                -PortalBaseUrl $portalOrigin -IsDryRun $true -ExecutedByEmail $execEmail

            $simLog = @(
                "[Dry-Run] Validated alias collision engine for '$assignedMail' (zero live changes performed)."
                "[Dry-Run] HR Orientation: $orientMode."
                "[Dry-Run] Network Drive Access: $(if ($noAddDrives) { 'No additional drives needed (skipped)' } elseif ($driveGroupsFinal.Count -gt 0) { $driveGroupsFinal -join ', ' } else { 'None selected (skipped)' })."
                "[Dry-Run] Personal Phone Apps: $installApps | Mobile Assets Logged: $($sanitizedMobileDevs.Count)."
                "[Dry-Run] Planned OU: $(if ([bool]$body.hrData.excludeFromKnowBe4) { $script:KeithConfig.Kb4ExclusionUsersOu } else { $script:KeithConfig.StandardUsersOu })."
                "[Dry-Run] Planned Certifications -> AD Fax: $(if ($certsLine) { $certsLine } else { 'None' })."
                "[Dry-Run] Planned M365 Groups: $($m365Final -join ', ')."
                "[Dry-Run] Skipped Dynamic Quest email and Teams webhook."
                $calRes.logMessage
            )
            $dryRecord = [ordered]@{
                handoffId               = $dryId
                workflowType            = 'Onboarding'
                isDryRun                = $true
                createdAt               = if ($priorIsDry -and $prior.createdAt) { [string]$prior.createdAt } else { $nowIso }
                updatedAt               = $nowIso
                completedAt             = $nowIso
                submittedByName         = [string]$body.submittedByName
                submittedByEmail        = [string]$body.submittedByEmail
                executedByName          = [string]$body.executedByName
                executedByEmail         = $execEmail
                status                  = 'Completed'
                employeeName            = $empName
                proposedEmail           = $proposedEmail
                assignedEmail           = $assignedMail
                emailCollisionNote      = $collisionNote
                isPrimaryEmailAvailable = $isPrimaryAvail
                employmentType          = $empType
                orientationMode         = $orientMode
                transitionNotes         = $transNotes
                installMobileApps       = $installApps
                mobileDevices           = $sanitizedMobileDevs
                title                   = [string]$body.title
                department              = [string]$body.department
                location                = [string]$body.location
                startDate               = [string]$body.startDate
                hrData                  = $body.hrData
                itData                  = $body.itData
                dqEmailHtml             = $dqHtml
                executionLog            = $simLog
                calendarEventId         = $calRes.calendarEventId
                calendarICalUId         = $calRes.calendarICalUId
                calendarWebLink         = $calRes.calendarWebLink
                calendarSubject         = $calRes.calendarSubject
                calendarStart           = $calRes.calendarStart
                calendarEnd             = $calRes.calendarEnd
                calendarLocation        = $calRes.calendarLocation
                calendarRequired        = @($calRes.calendarRequired)
                calendarOptional        = @($calRes.calendarOptional)
                calendarStatus          = $calRes.calendarStatus
                calendarError           = $calRes.calendarError
            }

            if ($priorIsDry) {
                # End-to-end Dry-Run: mark the test handoff Completed (and deletable via DELETE /api/submissions/:id)
                $nextDry = @($dryRecord) + @($existing | Where-Object { $_.handoffId -ne $dryId })
                Write-KeithSubmissionsLedger -Records $nextDry
            } else {
                # Keep real HR SentForIT queue intact during IT Dry-Run against a live hire
                Write-KeithSubmissionsLedger -Records (@($dryRecord) + @($existing))
            }
            $itDryTotal = [int]$swItTotal.ElapsedMilliseconds
            Write-KeithBackendLog "[it-complete] handoffId=$dryId dryRun=True total=$($itDryTotal)ms calendarStatus=$($calRes.calendarStatus)"
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok            = $true
                dryRun        = $true
                record        = $dryRecord
                timingsMs     = @{ total = $itDryTotal }
                notifications = @{
                    calendarStatus  = $calRes.calendarStatus
                    calendarEventId = $calRes.calendarEventId
                    calendarError   = $calRes.calendarError
                }
            } -StatusCode 200
            return $true
        }

        # Live Execution Path — Detached Full Cloud Provisioning Engine (Invoke-KeithPortalProvisioning.ps1)
        $handoffId     = if ($body.handoffId) { [string]$body.handoffId } else { "KEITH-OB-$(Get-Date -Format 'yyyyMMdd')-$([guid]::NewGuid().ToString('N').Substring(0,6).ToUpperInvariant())" }
        $safeHandoffId = ($handoffId -replace '[^a-zA-Z0-9\-_]', '')
        $createdAt     = if ($prior -and $prior.createdAt) { [string]$prior.createdAt } else { $nowIso }
        $msItVal       = [int]$swItStage.ElapsedMilliseconds

        # 1. Create Automated 1st Day Calendar Invite on IT@keithteam.com immediately (non-fatal if 403 PermissionRequired)
        $swItStage.Restart()
        $calRes = New-KeithFirstDayCalendarEvent -CalendarInvite $body.calendarInvite `
            -HandoffId $handoffId -EmployeeName $empName -Title ([string]$body.title) `
            -EmploymentType $empType -OrientationMode $orientMode -TransitionNotes $transNotes `
            -StartDate ([string]$body.startDate) -Location ([string]$body.location) `
            -SupervisorName $supName -SupervisorEmail $supEmail `
            -PortalBaseUrl $portalOrigin -IsDryRun $false -ExecutedByEmail $execEmail
        $msItCal = [int]$swItStage.ElapsedMilliseconds

        # 2. Write payload & initial job status JSON atomically, then launch Invoke-KeithPortalProvisioning.ps1
        $swItStage.Restart()
        $logsDir = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        if ([string]::IsNullOrWhiteSpace($logsDir)) { $logsDir = 'C:\PS\Logs' }
        if (-not (Test-Path -LiteralPath $logsDir)) {
            New-Item -ItemType Directory -Path $logsDir -Force | Out-Null
        }

        $payloadPath = Join-Path $logsDir "onboard-payload-$safeHandoffId.json"
        $jobPath     = Join-Path $logsDir "onboard-job-$safeHandoffId.json"

        $sharedMbxFinal = if ($null -ne $body.sharedMailboxesFinal) {
            @($body.sharedMailboxesFinal)
        } elseif ($body.itData -and $null -ne $body.itData.sharedMailboxes) {
            @($body.itData.sharedMailboxes)
        } elseif ($body.hrData -and $null -ne $body.hrData.sharedMailboxes) {
            @($body.hrData.sharedMailboxes)
        } else {
            @()
        }

        $initLog = @(
            $calRes.logMessage
            "[Provisioning] Dispatched full cloud provisioning engine (C:\PS\Invoke-KeithPortalProvisioning.ps1) for $empName ($assignedMail)."
        )

        $jobPayloadObj = [ordered]@{
            handoffId              = $handoffId
            employeeName           = $empName
            assignedEmail          = $assignedMail
            alias                  = if ($assignedMail -and $assignedMail.Contains('@')) { ($assignedMail -split '@')[0] } else { [string]$body.itData.alias }
            firstName              = [string]$body.hrData.firstName
            middleName             = [string]$body.hrData.middleName
            lastName               = [string]$body.hrData.lastName
            title                  = [string]$body.title
            department             = [string]$body.department
            location               = [string]$body.location
            startDate              = [string]$body.startDate
            certificationsLine     = $certsLine
            supervisorName         = $supName
            supervisorAlias        = Get-KeithFirstString @($body.hrData.supervisorAlias)
            supervisorEmail        = $supEmail
            excludeFromKnowBe4     = [bool]$body.hrData.excludeFromKnowBe4
            licenseBundle          = [string]$body.itData.licenseBundle
            forceDqLicensePurchase = [bool]$body.itData.forceDqLicensePurchase
            teamsPhoneNumber       = [string]$body.itData.teamsPhoneNumber
            tempPassword           = [string]$body.itData.tempPassword
            addToNoMfaGroup        = if ($null -ne $body.itData.addToNoMfaGroup) { [bool]$body.itData.addToNoMfaGroup } else { $true }
            cellPhone              = Get-KeithFirstString @($body.itData.cellPhone)
            mobileDevices          = @($sanitizedMobileDevs)
            m365Groups             = @($m365Final)
            distributionLists      = @($dlsFinal)
            sharedMailboxes        = @($sharedMbxFinal)
            driveAccessGroups      = @($driveGroupsFinal)
            noAdditionalDriveAccess= $noAddDrives
            driveAccessApprovalNote= $driveApprNote
            dqEmailHtml            = $dqHtml
            submittedByName        = Get-KeithFirstString @($(if ($prior) { $prior.submittedByName } else { $null }), $body.submittedByName)
            submittedByEmail       = Get-KeithFirstString @($(if ($prior) { $prior.submittedByEmail } else { $null }), $body.submittedByEmail)
            executedByName         = [string]$body.executedByName
            executedByEmail        = $execEmail
            hrData                 = $body.hrData
            itData                 = $body.itData
            initialLog             = @($initLog)
        }

        $initialJobState = [ordered]@{
            handoffId     = $handoffId
            employeeName  = $empName
            assignedEmail = $assignedMail
            licenseBundle = [string]$body.itData.licenseBundle
            state         = 'Running'
            currentStage  = 'Launching KEITH-DC01 Provisioning Engine'
            startedAt     = $nowIso
            updatedAt     = $nowIso
            completedAt   = $null
            steps         = @(
                [ordered]@{ key = 'account';     label = 'AD / Cloud Account';              status = 'running'; detail = 'Launching provisioning worker...' }
                [ordered]@{ key = 'sync_nomfa';  label = 'Entra Sync & No MFA';             status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'licenses';    label = 'M365 Licenses';                   status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'calendar';    label = 'Calendar Reviewer';               status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'teams_phone'; label = 'Teams Phone';                     status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'groups';      label = 'Groups, DLs & Shared Mailboxes';  status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'drive_access'; label = 'Network Drive Access (AD GPO)';        status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'it_data_hub'; label = 'IT Data Hub (Firebase) Sync & Verify'; status = 'pending'; detail = 'Queued' }
                [ordered]@{ key = 'finalize';    label = 'Audit, DQ Email & Cache Refresh'; status = 'pending'; detail = 'Queued' }
            )
            log           = @($initLog)
        }

        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $payloadTmp = "$payloadPath.tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
        [System.IO.File]::WriteAllText($payloadTmp, ($jobPayloadObj | ConvertTo-Json -Depth 14), $utf8NoBom)
        Move-Item -LiteralPath $payloadTmp -Destination $payloadPath -Force

        $jobTmp = "$jobPath.tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
        [System.IO.File]::WriteAllText($jobTmp, ($initialJobState | ConvertTo-Json -Depth 10), $utf8NoBom)
        Move-Item -LiteralPath $jobTmp -Destination $jobPath -Force

        $provScriptPath = 'C:\PS\Invoke-KeithPortalProvisioning.ps1'
        if (-not (Test-Path -LiteralPath $provScriptPath -PathType Leaf)) {
            $localFallback = Join-Path (Split-Path -Parent $PSCommandPath) 'Invoke-KeithPortalProvisioning.ps1'
            if (Test-Path -LiteralPath $localFallback -PathType Leaf) {
                $provScriptPath = $localFallback
            }
        }

        $launchStatus = 'Running'
        $launchError  = $null
        try {
            if (-not (Test-Path -LiteralPath $provScriptPath -PathType Leaf)) {
                throw "Provisioning script not found at '$provScriptPath'."
            }
            $procArgs = "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$provScriptPath`" -JobFile `"$payloadPath`""
            Start-Process -FilePath 'powershell.exe' -ArgumentList $procArgs -WindowStyle Hidden -ErrorAction Stop | Out-Null
            Write-KeithBackendLog "[it-complete] Launched provisioning worker: $provScriptPath -JobFile $payloadPath"
        }
        catch {
            $launchStatus = 'Failed'
            $launchError  = $_.Exception.Message
            $initLog = @($initLog) + @("[Provisioning] ERROR launching provisioning worker: $launchError")
            $initialJobState.state        = 'Failed'
            $initialJobState.currentStage = "Failed to launch worker: $launchError"
            $initialJobState.completedAt  = (Get-Date).ToUniversalTime().ToString('o')
            $initialJobState.steps[0].status = 'failed'
            $initialJobState.steps[0].detail = $launchError
            $initialJobState.log             = @($initLog)
            $jobErrTmp = "$jobPath.tmp.$([guid]::NewGuid().ToString('N').Substring(0,8))"
            [System.IO.File]::WriteAllText($jobErrTmp, ($initialJobState | ConvertTo-Json -Depth 10), $utf8NoBom)
            Move-Item -LiteralPath $jobErrTmp -Destination $jobPath -Force
            Write-KeithBackendLog "[it-complete] Failed launching provisioning worker for ${handoffId}: $launchError" -Level 'ERROR'
        }
        $msItLaunch = [int]$swItStage.ElapsedMilliseconds

        # 3. Persist In Progress record immediately (DQ completion email is sent by Invoke-KeithPortalProvisioning.ps1 Step 7)
        $swItStage.Restart()
        $inProgressRecord = [ordered]@{
            handoffId               = $handoffId
            workflowType            = 'Onboarding'
            isDryRun                = $false
            createdAt               = $createdAt
            updatedAt               = $nowIso
            completedAt             = $null
            submittedByName         = Get-KeithFirstString @($(if ($prior) { $prior.submittedByName } else { $null }), $body.submittedByName)
            submittedByEmail        = Get-KeithFirstString @($(if ($prior) { $prior.submittedByEmail } else { $null }), $body.submittedByEmail)
            executedByName          = [string]$body.executedByName
            executedByEmail         = $execEmail
            status                  = if ($launchStatus -eq 'Failed') { 'Failed' } else { 'In Progress' }
            provisioningStatus      = $launchStatus
            dqEmailSent             = $false
            employeeName            = $empName
            proposedEmail           = $proposedEmail
            assignedEmail           = $assignedMail
            emailCollisionNote      = $collisionNote
            isPrimaryEmailAvailable = $isPrimaryAvail
            employmentType          = $empType
            orientationMode         = $orientMode
            transitionNotes         = $transNotes
            installMobileApps       = $installApps
            mobileDevices           = $sanitizedMobileDevs
            title                   = [string]$body.title
            department              = [string]$body.department
            location                = [string]$body.location
            startDate               = [string]$body.startDate
            hrData                  = $body.hrData
            itData                  = $body.itData
            dqEmailHtml             = $dqHtml
            executionLog            = @($initLog)
            calendarEventId         = $calRes.calendarEventId
            calendarICalUId         = $calRes.calendarICalUId
            calendarWebLink         = $calRes.calendarWebLink
            calendarSubject         = $calRes.calendarSubject
            calendarStart           = $calRes.calendarStart
            calendarEnd             = $calRes.calendarEnd
            calendarLocation        = $calRes.calendarLocation
            calendarRequired        = @($calRes.calendarRequired)
            calendarOptional        = @($calRes.calendarOptional)
            calendarStatus          = $calRes.calendarStatus
            calendarError           = $calRes.calendarError
        }

        $next = @($inProgressRecord) + @($existing | Where-Object { $_.handoffId -ne $handoffId })
        Write-KeithSubmissionsLedger -Records $next
        $msItPersist = [int]$swItStage.ElapsedMilliseconds

        # 4. Fire Teams notification webhook (non-fatal)
        $swItStage.Restart()
        $teamsRes = @{ sent = $false; statusCode = 0; error = $null }
        try {
            $teamsRes = Send-KeithTeamsWebhook -Record $inProgressRecord -EventType 'it-completed' -PortalBaseUrl $portalOrigin
        }
        catch {
            $teamsRes = @{ sent = $false; statusCode = 0; error = $_.Exception.Message }
        }
        $msItNotif = [int]$swItStage.ElapsedMilliseconds

        $msItTotal = [int]$swItTotal.ElapsedMilliseconds
        Write-KeithBackendLog "[it-complete] handoffId=$handoffId dryRun=False provisioningStatus=$launchStatus timingsMs: validation=$($msItVal)ms calendar=$($msItCal)ms launch=$($msItLaunch)ms persistence=$($msItPersist)ms teams=$($msItNotif)ms total=$($msItTotal)ms"
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
            ok                 = ($launchStatus -ne 'Failed')
            dryRun             = $false
            provisioningStatus = $launchStatus
            jobId              = $handoffId
            error              = $launchError
            record             = $inProgressRecord
            timingsMs          = @{
                validation    = $msItVal
                provisioning  = $msItLaunch
                notifications = ($msItCal + $msItNotif)
                persistence   = $msItPersist
                total         = $msItTotal
            }
            notifications      = @{
                dqEmailSent     = $false
                teamsSent       = $teamsRes.sent
                teamsStatus     = $teamsRes.statusCode
                calendarStatus  = $calRes.calendarStatus
                calendarEventId = $calRes.calendarEventId
                calendarError   = $calRes.calendarError
            }
        } -StatusCode $(if ($launchStatus -eq 'Failed') { 500 } else { 200 })
        return $true
    }

    # 6b. Live Provisioning Job Status Polling (GET /api/onboard/job-status?handoffId=<id> — IT Only)
    if ($method -eq 'GET' -and $path -eq '/api/onboard/job-status') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may inspect provisioning job status.' } -StatusCode 403
            return $true
        }

        $rawId  = [string]$Request.QueryString['handoffId']
        $safeId = ($rawId -replace '[^a-zA-Z0-9\-_]', '')
        if ([string]::IsNullOrWhiteSpace($safeId)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Missing handoffId query parameter.' } -StatusCode 400
            return $true
        }

        $logsDir = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        if ([string]::IsNullOrWhiteSpace($logsDir)) { $logsDir = 'C:\PS\Logs' }
        $jobPath = Join-Path $logsDir "onboard-job-$safeId.json"
        if (-not (Test-Path -LiteralPath $jobPath -PathType Leaf)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "Provisioning job '$safeId' not found." } -StatusCode 404
            return $true
        }

        try {
            $jobJsonText = [System.IO.File]::ReadAllText($jobPath, [System.Text.Encoding]::UTF8)
            $jobObj      = $jobJsonText | ConvertFrom-Json -ErrorAction Stop

            # On failure, include the last 20 lines of the PowerShell transcript for IT troubleshooting
            if ([string]$jobObj.state -eq 'Failed') {
                $transcriptPath = Join-Path $logsDir "onboard-transcript-$safeId.log"
                if (Test-Path -LiteralPath $transcriptPath -PathType Leaf) {
                    try {
                        $tailLines = @(Get-Content -LiteralPath $transcriptPath -Tail 20 -ErrorAction SilentlyContinue)
                        if ($jobObj.PSObject.Properties.Match('transcriptTail').Count -gt 0) {
                            $jobObj.transcriptTail = $tailLines
                        }
                        else {
                            $jobObj | Add-Member -NotePropertyName 'transcriptTail' -NotePropertyValue $tailLines -Force
                        }
                    } catch {}
                }
            }

            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok  = $true
                job = $jobObj
            } -StatusCode 200
        }
        catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{
                ok    = $false
                error = "Unable to read provisioning job '$safeId': $($_.Exception.Message)"
            } -StatusCode 500
        }
        return $true
    }

    # 7. IT-Admin-Only Teams Power Platform Webhook Verification (POST /api/test-teams-webhook)
    if ($method -eq 'POST' -and $path -eq '/api/test-teams-webhook') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ error = 'Only IT Administrators may trigger /api/test-teams-webhook.' } -StatusCode 403
            return $true
        }

        $body = $null
        try { $body = Read-KeithHttpBodyJson -Request $Request } catch {}
        $eventType = if ($body -and $body.eventType -eq 'it-completed') { 'it-completed' } else { 'hr-handoff' }
        $sampleId  = if ($body -and $body.handoffId) { [string]$body.handoffId } else { "KEITH-TEST-$(Get-Date -Format 'yyyyMMdd-HHmmss')" }

        $sampleRecord = [ordered]@{
            handoffId        = $sampleId
            employeeName     = if ($body -and $body.employeeName) { [string]$body.employeeName } else { 'Test Hire (Webhook Verification)' }
            assignedEmail    = 'thire@keithteam.com'
            title            = 'Civil Project Engineer'
            department       = 'Civil'
            location         = 'Corporate Office'
            startDate        = (Get-Date).AddDays(7).ToString('yyyy-MM-dd')
            submittedByName  = 'KEITH IT Verification'
            submittedByEmail = Get-KeithFirstString @($callerEmail, 'denglish@keithteam.com')
            executedByName   = Get-KeithFirstString @($callerEmail, 'Doyle English')
        }

        $teamsRes = Send-KeithTeamsWebhook -Record $sampleRecord -EventType $eventType -PortalBaseUrl $script:KeithConfig.PortalBaseUrl
        Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
            ok           = [bool]$teamsRes.sent
            sent         = [bool]$teamsRes.sent
            statusCode   = [int]$teamsRes.statusCode
            responseBody = [string]$teamsRes.responseBody
            tokenSource  = [string]$teamsRes.tokenSource
            deepLinkUrl  = [string]$teamsRes.deepLinkUrl
            timestamp    = (Get-Date).ToUniversalTime().ToString('o')
            error        = $teamsRes.error
        }) -StatusCode 200
        return $true
    }

    # ==========================================================================
    # 8. LIFECYCLE AUTOMATION: Profile Changes, Temporary Leave & Scheduler
    # ==========================================================================
    if ($method -eq 'GET' -and $path -eq '/api/lifecycle/directory') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        $usersPath = 'C:\PS\users.json'
        $users = @()
        if (Test-Path -LiteralPath $usersPath) {
            try {
                $uRaw = [System.IO.File]::ReadAllText($usersPath, [System.Text.Encoding]::UTF8)
                if (-not [string]::IsNullOrWhiteSpace($uRaw)) { $users = @(($uRaw | ConvertFrom-Json) | ForEach-Object { $_ }) }
            } catch {}
        }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; users = @($users) } -StatusCode 200
        return $true
    }
    # ==========================================================================
    if ($method -eq 'POST' -and $path -eq '/api/lifecycle/teams-card') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Forbidden' } -StatusCode 403
            return $true
        }
        $body = Read-KeithHttpBodyJson -Request $Request
        $webhookUrl = [string]$script:KeithConfig.TeamsWebhookUrl
        if ([string]::IsNullOrWhiteSpace($webhookUrl)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; sent = $false; error = 'Teams webhook URL not configured.' } -StatusCode 200
            return $true
        }
        $tTitle  = if ($body.title) { [string]$body.title } else { 'KEITH Lifecycle Update' }
        $tSub    = if ($body.subtitle) { [string]$body.subtitle } else { '' }
        $tColor  = if ($body.color) { [string]$body.color } else { 'Good' }
        $tUrl    = if ($body.actionUrl) { [string]$body.actionUrl } else { "$($script:KeithConfig.PortalBaseUrl.TrimEnd('/'))/?tab=it-history" }
        $tLabel  = if ($body.actionLabel) { [string]$body.actionLabel } else { 'Open KEITH Portal' }
        $tFacts  = @()
        if ($body.facts) {
            foreach ($f in @($body.facts)) {
                $tFacts += @{ title = [string]$f.title; value = [string]$f.value }
            }
        }
        $factsHtml = ($tFacts | ForEach-Object { "<strong>$(ConvertTo-KeithHtmlEncoded $_.title):</strong> $(ConvertTo-KeithHtmlEncoded $_.value)" }) -join '<br/>'
        $summaryHtml = "<p><strong>$(ConvertTo-KeithHtmlEncoded $tTitle)</strong><br/>$(ConvertTo-KeithHtmlEncoded $tSub)</p><p>$factsHtml<br/><a href=`"$tUrl`">$(ConvertTo-KeithHtmlEncoded $tLabel) →</a></p>"

        $cardElements = @(
            @{ type = 'TextBlock'; text = $tTitle; weight = 'Bolder'; size = 'Medium'; color = $tColor; wrap = $true }
        )
        if ($tSub) {
            $cardElements += @{ type = 'TextBlock'; text = $tSub; isSubtle = $true; spacing = 'None'; wrap = $true }
        }
        if ($tFacts.Count -gt 0) {
            $cardElements += @{ type = 'FactSet'; facts = $tFacts }
        }

        $cardBody = @{
            type        = 'message'
            text        = $summaryHtml
            attachments = @(
                @{
                    contentType = 'application/vnd.microsoft.card.adaptive'
                    contentUrl  = $null
                    content     = @{
                        '$schema' = 'http://adaptivecards.io/schemas/adaptive-card.json'
                        type      = 'AdaptiveCard'
                        version   = '1.4'
                        body      = $cardElements
                        actions   = @(@{ type = 'Action.OpenUrl'; title = $tLabel; url = $tUrl })
                    }
                }
            )
        }
        try {
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
            $tok = Get-KeithOAuth2ClientCredentialsToken -Scope $script:KeithConfig.FlowScope
            $jsonBytes = [System.Text.Encoding]::UTF8.GetBytes(($cardBody | ConvertTo-Json -Depth 14))
            $resp = Invoke-WebRequest -Method Post -Uri $webhookUrl -Headers @{ Authorization = "Bearer $($tok.accessToken)"; 'Content-Type' = 'application/json; charset=utf-8' } -Body $jsonBytes -UseBasicParsing -TimeoutSec 12 -ErrorAction Stop
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; sent = $true; statusCode = [int]$resp.StatusCode } -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; sent = $false; error = $_.Exception.Message } -StatusCode 200
        }
        return $true
    }

    if ($method -eq 'GET' -and $path -eq '/api/lifecycle/job-status') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        $rawId  = Get-KeithFirstString @([string]$Request.QueryString['jobId'], [string]$Request.QueryString['handoffId'])
        $safeId = ($rawId -replace '[^a-zA-Z0-9\-_]', '')
        if ([string]::IsNullOrWhiteSpace($safeId)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Missing jobId parameter.' } -StatusCode 400
            return $true
        }
        $logsDir = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        if ([string]::IsNullOrWhiteSpace($logsDir)) { $logsDir = 'C:\PS\Logs' }
        $jobPath = Join-Path $logsDir "lifecycle-job-$safeId.json"
        if (-not (Test-Path -LiteralPath $jobPath -PathType Leaf)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "Lifecycle job '$safeId' not found." } -StatusCode 404
            return $true
        }
        try {
            $jobObj = ([System.IO.File]::ReadAllText($jobPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json -ErrorAction Stop
            if ([string]$jobObj.state -eq 'Failed') {
                $trPath = Join-Path $logsDir "lifecycle-transcript-$safeId.log"
                if (Test-Path -LiteralPath $trPath -PathType Leaf) {
                    $tail = @(Get-Content -LiteralPath $trPath -Tail 20 -ErrorAction SilentlyContinue | ForEach-Object { [string]$_ })
                    $jobObj | Add-Member -NotePropertyName 'transcriptTail' -NotePropertyValue $tail -Force
                }
            }
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; job = $jobObj } -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    if ($method -eq 'GET' -and $path -eq '/api/lifecycle/scheduled') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        $logsDir   = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
        $items = @()
        if (Test-Path -LiteralPath $schedFile) {
            try {
                $raw = [System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)
                if (-not [string]::IsNullOrWhiteSpace($raw)) { $items = @(($raw | ConvertFrom-Json) | ForEach-Object { $_ }) }
            } catch {}
        }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; jobs = @($items) } -StatusCode 200
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/lifecycle/cancel-scheduled') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        $body      = Read-KeithHttpBodyJson -Request $Request
        $targetId  = [string]$body.jobId
        $logsDir   = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
        $utf8      = New-Object System.Text.UTF8Encoding($false)
        $updated   = $false
        if (Test-Path -LiteralPath $schedFile) {
            $jobs = @((([System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ })
            foreach ($j in $jobs) {
                if ([string]$j.jobId -eq $targetId -and [string]$j.status -eq 'Scheduled') {
                    $j.status = 'Cancelled'
                    $j | Add-Member -NotePropertyName 'cancelledAt' -NotePropertyValue (Get-Date).ToUniversalTime().ToString('o') -Force
                    $j | Add-Member -NotePropertyName 'cancelledBy' -NotePropertyValue ([string]$callerEmail) -Force
                    $updated = $true
                }
            }
            $tmp = "$schedFile.tmp"
            [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($jobs) -Depth 8), $utf8)
            Move-Item -LiteralPath $tmp -Destination $schedFile -Force
        }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $updated; jobId = $targetId } -StatusCode 200
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/profile-change/submit') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        try {
            $body        = Read-KeithHttpBodyJson -Request $Request
            $logsDir     = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
            $utf8        = New-Object System.Text.UTF8Encoding($false)
            $isDryRun    = [bool]$body.isDryRun
            $randHex     = -join ((1..6) | ForEach-Object { '{0:X}' -f (Get-Random -Maximum 16) })
            $jobId       = "KEITH-PC-$(Get-Date -Format 'yyyyMMdd')-$randHex"
            $payloadPath = Join-Path $logsDir "lifecycle-payload-$jobId.json"

            $batchEmployees = @()
            if ($body.employees) {
                foreach ($be in @($body.employees)) {
                    if ($be -and (-not [string]::IsNullOrWhiteSpace([string]$be.email) -or -not [string]::IsNullOrWhiteSpace([string]$be.alias))) {
                        $batchEmployees += [ordered]@{
                            name  = [string]$be.name
                            alias = [string]$be.alias
                            email = [string]$be.email
                        }
                    }
                }
            }
            $isBatchMode = ([bool]$body.batchMode) -or ($batchEmployees.Count -gt 1)
            if ($isBatchMode -and $batchEmployees.Count -eq 0) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Batch profile change requires at least one employee.' } -StatusCode 400
                return $true
            }
            $resolvedEmpName  = if ($isBatchMode) {
                Get-KeithFirstString @([string]$body.employeeName, "Group Update ($($batchEmployees.Count) Employees)")
            } else { [string]$body.employeeName }
            $resolvedEmpAlias = if ($isBatchMode) { "batch-$($batchEmployees.Count)" } else { [string]$body.employeeAlias }
            $resolvedEmpEmail = if ($isBatchMode) {
                Get-KeithFirstString @([string]$body.employeeEmail, "$($batchEmployees.Count) employees")
            } else { [string]$body.employeeEmail }

            $payloadObj = [ordered]@{
                jobId            = $jobId
                workflowType     = 'ProfileChange'
                isDryRun         = $isDryRun
                batchMode        = $isBatchMode
                batchCount       = $batchEmployees.Count
                employees        = @($batchEmployees)
                employeeName     = $resolvedEmpName
                employeeAlias    = $resolvedEmpAlias
                employeeEmail    = $resolvedEmpEmail
                effectiveDate    = if ($body.effectiveDate) { [string]$body.effectiveDate } else { (Get-Date -Format 'yyyy-MM-dd') }
                executionMode    = if ($body.executionMode) { [string]$body.executionMode } else { 'Immediate' }
                scheduledForUtc  = [string]$body.scheduledForUtc
                changeTypes      = @($body.changeTypes)
                changes          = $body.changes
                submittedByName  = Get-KeithFirstString @([string]$body.submittedByName, [string]$callerEmail, 'KEITH Portal')
                submittedByEmail = Get-KeithFirstString @([string]$callerEmail, [string]$body.submittedByEmail, 'IT@keithteam.com')
                executedByName   = Get-KeithFirstString @([string]$body.submittedByName, [string]$callerEmail, 'KEITH Portal')
                executedByEmail  = Get-KeithFirstString @([string]$callerEmail, [string]$body.submittedByEmail, 'IT@keithteam.com')
            }
            [System.IO.File]::WriteAllText($payloadPath, ($payloadObj | ConvertTo-Json -Depth 10), $utf8)

            $runScheduled = (-not $isDryRun) -and ($payloadObj.executionMode -eq 'Scheduled') -and (-not [string]::IsNullOrWhiteSpace($payloadObj.scheduledForUtc))
            if ($runScheduled) {
                $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
                $schedList = @()
                if (Test-Path -LiteralPath $schedFile) {
                    try { $schedList = @((([System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ }) } catch {}
                }
                $schedEntry = [ordered]@{
                    jobId           = $jobId
                    workflowType    = 'ProfileChange'
                    action          = 'Apply'
                    employeeName    = $payloadObj.employeeName
                    employeeAlias   = $payloadObj.employeeAlias
                    employeeEmail   = $payloadObj.employeeEmail
                    summary         = (@($payloadObj.changeTypes) -join ', ')
                    effectiveDate   = $payloadObj.effectiveDate
                    scheduledForUtc = $payloadObj.scheduledForUtc
                    submittedByName = $payloadObj.submittedByName
                    submittedByEmail= $payloadObj.submittedByEmail
                    payloadPath     = $payloadPath
                    status          = 'Scheduled'
                    createdAt       = (Get-Date).ToUniversalTime().ToString('o')
                }
                $tmp = "$schedFile.tmp"
                [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject (@($schedEntry) + @($schedList)) -Depth 8), $utf8)
                Move-Item -LiteralPath $tmp -Destination $schedFile -Force
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; scheduled = $true; jobId = $jobId; scheduledForUtc = $payloadObj.scheduledForUtc } -StatusCode 200
                return $true
            }

            $initJob = [ordered]@{
                jobId        = $jobId
                workflowType = 'ProfileChange'
                isDryRun     = $isDryRun
                state        = 'Running'
                percent      = 5
                activeStage  = 0
                employeeName = $payloadObj.employeeName
                email        = $payloadObj.employeeEmail
                startedAt    = (Get-Date).ToUniversalTime().ToString('o')
                updatedAt    = (Get-Date).ToUniversalTime().ToString('o')
                stages       = @(
                    [ordered]@{ id = 'preflight'; label = 'Pre-Flight & Snapshot'; status = 'running'; detail = 'Dispatching verified automation engine...' },
                    [ordered]@{ id = 'ad_write';  label = 'Active Directory Write & Read-Back'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'entra_sync';label = 'Entra Delta Sync & Cloud Verification'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'm365_align';label = 'Teams E911, Groups & Alias Sync'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'it_data_hub'; label = 'IT Data Hub (Firebase) Sync & Verify'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'notify';    label = 'Directory Cache, IT Email & Teams Alert'; status = 'pending'; detail = 'Waiting...' }
                )
                logs         = @("[$(Get-Date -Format 'HH:mm:ss')] Dispatched Invoke-KeithProfileChange.ps1 ($jobId).")
            }
            [System.IO.File]::WriteAllText((Join-Path $logsDir "lifecycle-job-$jobId.json"), ($initJob | ConvertTo-Json -Depth 8), $utf8)

            $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'C:\PS\Invoke-KeithProfileChange.ps1', '-PayloadPath', $payloadPath, '-JobId', $jobId)
            if ($isDryRun) { $psArgs += '-DryRun' }
            Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $psArgs

            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; dispatched = $true; jobId = $jobId; isDryRun = $isDryRun } -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/profile-change/run-now') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        $body      = Read-KeithHttpBodyJson -Request $Request
        $targetId  = [string]$body.jobId
        $logsDir   = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
        $utf8      = New-Object System.Text.UTF8Encoding($false)
        $foundJob  = $null
        if (Test-Path -LiteralPath $schedFile) {
            $jobs = @((([System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ })
            foreach ($j in $jobs) {
                if ([string]$j.jobId -eq $targetId -and [string]$j.status -eq 'Scheduled') {
                    $j.status = 'Dispatched'
                    $j | Add-Member -NotePropertyName 'dispatchedAt' -NotePropertyValue (Get-Date).ToUniversalTime().ToString('o') -Force
                    $foundJob = $j
                    break
                }
            }
            if ($foundJob) {
                $tmp = "$schedFile.tmp"
                [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($jobs) -Depth 8), $utf8)
                Move-Item -LiteralPath $tmp -Destination $schedFile -Force
                $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'C:\PS\Invoke-KeithProfileChange.ps1', '-PayloadPath', ([string]$foundJob.payloadPath), '-JobId', $targetId)
                Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $psArgs
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; dispatched = $true; jobId = $targetId } -StatusCode 200
                return $true
            }
        }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "Scheduled job '$targetId' not found." } -StatusCode 404
        return $true
    }

    if ($method -eq 'GET' -and $path -eq '/api/temp-leave/records') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        $logsDir   = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
        $leaveFile = Join-Path $logsDir 'temp-leave-state.json'
        $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
        $records   = @()
        $scheduled = @()
        if (Test-Path -LiteralPath $leaveFile) {
            try { $records = @((([System.IO.File]::ReadAllText($leaveFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ }) } catch {}
        }
        if (Test-Path -LiteralPath $schedFile) {
            try {
                $allSched = @((([System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ })
                $scheduled = @($allSched | Where-Object { $_.workflowType -eq 'TempLeave' -and $_.status -eq 'Scheduled' })
            } catch {}
        }
        Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; records = @($records); scheduled = @($scheduled) } -StatusCode 200
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/temp-leave/seed-vault') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may seed the encrypted password vault.' } -StatusCode 403
            return $true
        }
        try {
            $body  = Read-KeithHttpBodyJson -Request $Request
            $alias = ([string]$body.employeeAlias).Trim().ToLower()
            $sam   = Get-KeithFirstString @([string]$body.samAccountName, $alias)
            $pwd   = [string]$body.currentPassword
            if ([string]::IsNullOrWhiteSpace($alias) -or [string]::IsNullOrWhiteSpace($pwd)) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Missing employeeAlias or currentPassword.' } -StatusCode 400
                return $true
            }
            . 'C:\PS\Keith-CredentialVault.ps1'
            Save-KeithVaultPassword -Alias $alias -SamAccountName $sam -PlainPassword $pwd -UpdatedBy ([string]$callerEmail) -Source 'PortalItSeed' -VerifyAgainstAD | Out-Null

            # Flip hasVaultedPassword flag in C:\PS\users.json immediately
            $usersPath = 'C:\PS\users.json'
            if (Test-Path -LiteralPath $usersPath) {
                try {
                    $uList = @((([System.IO.File]::ReadAllText($usersPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ })
                    foreach ($u in $uList) {
                        if ([string]$u.alias -eq $alias) {
                            $u | Add-Member -NotePropertyName 'hasVaultedPassword' -NotePropertyValue $true -Force
                        }
                    }
                    $utf8 = New-Object System.Text.UTF8Encoding($false)
                    $tmp  = "$usersPath.tmp"
                    [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($uList) -Depth 5), $utf8)
                    Move-Item -LiteralPath $tmp -Destination $usersPath -Force
                } catch {}
            }
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; alias = $alias; verified = $true } -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 400
        }
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/temp-leave/activate') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        try {
            $body     = Read-KeithHttpBodyJson -Request $Request
            $logsDir  = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
            $utf8     = New-Object System.Text.UTF8Encoding($false)
            $isDryRun = [bool]$body.isDryRun
            $alias    = ([string]$body.employeeAlias).Trim().ToLower()
            $sam      = Get-KeithFirstString @([string]$body.samAccountName, $alias)

            . 'C:\PS\Keith-CredentialVault.ps1'
            $hasVault = Test-KeithVaultHasUser -Alias $alias
            if (-not $hasVault) {
                if ($role -eq 'IT' -and -not [string]::IsNullOrWhiteSpace([string]$body.currentPassword)) {
                    if ($isDryRun) {
                        if (-not (Test-KeithAdPassword -SamAccountName $sam -PlainPassword ([string]$body.currentPassword))) {
                            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Provided current password failed AD validation.' } -StatusCode 400
                            return $true
                        }
                    } else {
                        Save-KeithVaultPassword -Alias $alias -SamAccountName $sam -PlainPassword ([string]$body.currentPassword) -UpdatedBy ([string]$callerEmail) -Source 'TempLeaveActivate' -VerifyAgainstAD | Out-Null
                    }
                } else {
                    Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = "Original password for '$alias' is not yet vaulted. Ask IT to verify & seed it once before placing on Temporary Leave." } -StatusCode 400
                    return $true
                }
            }

            $randHex     = -join ((1..6) | ForEach-Object { '{0:X}' -f (Get-Random -Maximum 16) })
            $jobId       = "KEITH-TL-$(Get-Date -Format 'yyyyMMdd')-$randHex"
            $payloadPath = Join-Path $logsDir "lifecycle-payload-$jobId.json"
            $schedReturn = if ($body.scheduledReturnAt) { [string]$body.scheduledReturnAt } else { '' }

            # Note: Never write plaintext currentPassword to disk payload (already DPAPI-vaulted above)
            $payloadObj = [ordered]@{
                jobId             = $jobId
                workflowType      = 'TempLeave'
                action            = 'Activate'
                isDryRun          = $isDryRun
                employeeName      = [string]$body.employeeName
                employeeAlias     = $alias
                employeeEmail     = [string]$body.employeeEmail
                executionMode     = if ($body.executionMode) { [string]$body.executionMode } else { 'Immediate' }
                scheduledStartUtc = [string]$body.scheduledStartUtc
                scheduledReturnAt = $schedReturn
                setAutoReply      = [bool]$body.setAutoReply
                autoReplyMessage  = [string]$body.autoReplyMessage
                notes             = [string]$body.notes
                submittedByName   = Get-KeithFirstString @([string]$body.submittedByName, [string]$callerEmail, 'KEITH Portal')
                submittedByEmail  = Get-KeithFirstString @([string]$callerEmail, [string]$body.submittedByEmail, 'IT@keithteam.com')
                executedByName    = Get-KeithFirstString @([string]$body.submittedByName, [string]$callerEmail, 'KEITH Portal')
                executedByEmail   = Get-KeithFirstString @([string]$callerEmail, [string]$body.submittedByEmail, 'IT@keithteam.com')
            }
            [System.IO.File]::WriteAllText($payloadPath, ($payloadObj | ConvertTo-Json -Depth 8), $utf8)

            # Register optional Scheduled Auto-Return job (if not dry-run)
            $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
            $schedList = @()
            if (Test-Path -LiteralPath $schedFile) {
                try { $schedList = @((([System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ }) } catch {}
            }
            $schedDirty = $false

            if ((-not $isDryRun) -and (-not [string]::IsNullOrWhiteSpace($schedReturn))) {
                $retHex     = -join ((1..6) | ForEach-Object { '{0:X}' -f (Get-Random -Maximum 16) })
                $retJobId   = "KEITH-TLR-$(Get-Date -Format 'yyyyMMdd')-$retHex"
                $retPayload = Join-Path $logsDir "lifecycle-payload-$retJobId.json"
                $retObj = [ordered]@{
                    jobId            = $retJobId
                    workflowType     = 'TempLeave'
                    action           = 'Restore'
                    isDryRun         = $false
                    isEarlyReturn    = $false
                    employeeName     = $payloadObj.employeeName
                    employeeAlias    = $alias
                    employeeEmail    = $payloadObj.employeeEmail
                    submittedByName  = 'Scheduled Auto-Return'
                    submittedByEmail = $payloadObj.submittedByEmail
                    executedByName   = 'KEITH Portal Scheduler'
                    executedByEmail  = 'IT@keithteam.com'
                }
                [System.IO.File]::WriteAllText($retPayload, ($retObj | ConvertTo-Json -Depth 8), $utf8)
                $schedList = @([ordered]@{
                    jobId           = $retJobId
                    workflowType    = 'TempLeave'
                    action          = 'Restore'
                    employeeName    = $payloadObj.employeeName
                    employeeAlias   = $alias
                    employeeEmail   = $payloadObj.employeeEmail
                    summary         = 'Scheduled Temp Leave Auto-Return'
                    scheduledForUtc = ([datetime]::Parse($schedReturn)).ToUniversalTime().ToString('o')
                    submittedByName = $payloadObj.submittedByName
                    submittedByEmail= $payloadObj.submittedByEmail
                    payloadPath     = $retPayload
                    status          = 'Scheduled'
                    createdAt       = (Get-Date).ToUniversalTime().ToString('o')
                }) + @($schedList)
                $schedDirty = $true
            }

            $runScheduledStart = (-not $isDryRun) -and ($payloadObj.executionMode -eq 'Scheduled') -and (-not [string]::IsNullOrWhiteSpace($payloadObj.scheduledStartUtc))
            if ($runScheduledStart) {
                $schedList = @([ordered]@{
                    jobId           = $jobId
                    workflowType    = 'TempLeave'
                    action          = 'Activate'
                    employeeName    = $payloadObj.employeeName
                    employeeAlias   = $alias
                    employeeEmail   = $payloadObj.employeeEmail
                    summary         = 'Scheduled Temp Leave Freeze'
                    scheduledForUtc = $payloadObj.scheduledStartUtc
                    submittedByName = $payloadObj.submittedByName
                    submittedByEmail= $payloadObj.submittedByEmail
                    payloadPath     = $payloadPath
                    status          = 'Scheduled'
                    createdAt       = (Get-Date).ToUniversalTime().ToString('o')
                }) + @($schedList)
                $schedDirty = $true
            }

            if ($schedDirty) {
                $tmp = "$schedFile.tmp"
                [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($schedList) -Depth 8), $utf8)
                Move-Item -LiteralPath $tmp -Destination $schedFile -Force
            }

            if ($runScheduledStart) {
                Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; scheduled = $true; jobId = $jobId; scheduledStartUtc = $payloadObj.scheduledStartUtc } -StatusCode 200
                return $true
            }

            $initJob = [ordered]@{
                jobId        = $jobId
                workflowType = 'TempLeave'
                action       = 'Activate'
                isDryRun     = $isDryRun
                state        = 'Running'
                percent      = 5
                activeStage  = 0
                employeeName = $payloadObj.employeeName
                email        = $payloadObj.employeeEmail
                startedAt    = (Get-Date).ToUniversalTime().ToString('o')
                updatedAt    = (Get-Date).ToUniversalTime().ToString('o')
                stages       = @(
                    [ordered]@{ id = 'vault';    label = 'Pre-Flight & Original Password Vault Check'; status = 'running'; detail = 'Dispatching Temp Leave freeze engine...' },
                    [ordered]@{ id = 'ad_lock';  label = 'Lock On-Premises AD Password'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'm365_phs'; label = 'Verify M365 Password Sync (Event 657)'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'revoke';   label = 'Revoke M365 Sessions & Optional OOO'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'notify';   label = 'Update Leave State, IT Email & Teams'; status = 'pending'; detail = 'Waiting...' }
                )
                logs         = @("[$(Get-Date -Format 'HH:mm:ss')] Dispatched Invoke-KeithTempLeave.ps1 [Activate] ($jobId).")
            }
            [System.IO.File]::WriteAllText((Join-Path $logsDir "lifecycle-job-$jobId.json"), ($initJob | ConvertTo-Json -Depth 8), $utf8)

            $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'C:\PS\Invoke-KeithTempLeave.ps1', '-PayloadPath', $payloadPath, '-JobId', $jobId)
            if ($isDryRun) { $psArgs += '-DryRun' }
            Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $psArgs

            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; dispatched = $true; jobId = $jobId; isDryRun = $isDryRun } -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/temp-leave/restore') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -notin @('HR', 'IT')) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Unauthorized' } -StatusCode 403
            return $true
        }
        try {
            $body     = Read-KeithHttpBodyJson -Request $Request
            $logsDir  = Split-Path -Path $script:KeithConfig.SubmissionsPath -Parent
            $utf8     = New-Object System.Text.UTF8Encoding($false)
            $isDryRun = [bool]$body.isDryRun
            $alias    = ([string]$body.employeeAlias).Trim().ToLower()
            $randHex  = -join ((1..6) | ForEach-Object { '{0:X}' -f (Get-Random -Maximum 16) })
            $jobId    = "KEITH-TLR-$(Get-Date -Format 'yyyyMMdd')-$randHex"
            $payloadPath = Join-Path $logsDir "lifecycle-payload-$jobId.json"

            # Cancel any pending scheduled auto-return for this alias so it won't fire twice
            $schedFile = Join-Path $logsDir 'scheduled-lifecycle-jobs.json'
            if ((-not $isDryRun) -and (Test-Path -LiteralPath $schedFile)) {
                try {
                    $sJobs = @((([System.IO.File]::ReadAllText($schedFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json) | ForEach-Object { $_ })
                    $sDirty = $false
                    foreach ($sj in $sJobs) {
                        if ($sj.workflowType -eq 'TempLeave' -and $sj.action -eq 'Restore' -and $sj.employeeAlias -eq $alias -and $sj.status -eq 'Scheduled') {
                            $sj.status = 'Cancelled (Early Return)'
                            $sDirty = $true
                        }
                    }
                    if ($sDirty) {
                        $tmp = "$schedFile.tmp"
                        [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($sJobs) -Depth 8), $utf8)
                        Move-Item -LiteralPath $tmp -Destination $schedFile -Force
                    }
                } catch {}
            }

            $payloadObj = [ordered]@{
                jobId            = $jobId
                workflowType     = 'TempLeave'
                action           = 'Restore'
                isDryRun         = $isDryRun
                isEarlyReturn    = if ($null -ne $body.isEarlyReturn) { [bool]$body.isEarlyReturn } else { $true }
                employeeName     = [string]$body.employeeName
                employeeAlias    = $alias
                employeeEmail    = [string]$body.employeeEmail
                submittedByName  = Get-KeithFirstString @([string]$body.submittedByName, [string]$callerEmail, 'KEITH Portal')
                submittedByEmail = Get-KeithFirstString @([string]$callerEmail, [string]$body.submittedByEmail, 'IT@keithteam.com')
                executedByName   = Get-KeithFirstString @([string]$body.submittedByName, [string]$callerEmail, 'KEITH Portal')
                executedByEmail  = Get-KeithFirstString @([string]$callerEmail, [string]$body.submittedByEmail, 'IT@keithteam.com')
            }
            [System.IO.File]::WriteAllText($payloadPath, ($payloadObj | ConvertTo-Json -Depth 8), $utf8)

            $initJob = [ordered]@{
                jobId        = $jobId
                workflowType = 'TempLeave'
                action       = 'Restore'
                isDryRun     = $isDryRun
                state        = 'Running'
                percent      = 5
                activeStage  = 0
                employeeName = $payloadObj.employeeName
                email        = $payloadObj.employeeEmail
                startedAt    = (Get-Date).ToUniversalTime().ToString('o')
                updatedAt    = (Get-Date).ToUniversalTime().ToString('o')
                stages       = @(
                    [ordered]@{ id = 'vault';    label = 'Decrypt Vaulted Original Password'; status = 'running'; detail = 'Dispatching Temp Leave restore engine...' },
                    [ordered]@{ id = 'ad_rest';  label = 'Restore Original AD Password & Verify Login'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'm365_phs'; label = 'Verify M365 Password Restore (Event 657)'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'ooo_clr';  label = 'Clear Temporary Leave Auto-Reply'; status = 'pending'; detail = 'Waiting...' },
                    [ordered]@{ id = 'notify';   label = 'Mark Returned, IT Email & Teams Alert'; status = 'pending'; detail = 'Waiting...' }
                )
                logs         = @("[$(Get-Date -Format 'HH:mm:ss')] Dispatched Invoke-KeithTempLeave.ps1 [Restore] ($jobId).")
            }
            [System.IO.File]::WriteAllText((Join-Path $logsDir "lifecycle-job-$jobId.json"), ($initJob | ConvertTo-Json -Depth 8), $utf8)

            $psArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', 'C:\PS\Invoke-KeithTempLeave.ps1', '-PayloadPath', $payloadPath, '-JobId', $jobId)
            if ($isDryRun) { $psArgs += '-DryRun' }
            Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList $psArgs

            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $true; dispatched = $true; jobId = $jobId; isDryRun = $isDryRun } -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    
    # ==========================================================================
    #  IT-Only Azure SQL Lifecycle Database Explorer (/api/lifecycle-db/*)
    # ==========================================================================
    if ($method -eq 'GET' -and $path -eq '/api/lifecycle-db/overview') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may view the Lifecycle Database.' } -StatusCode 403
            return $true
        }
        try {
            . 'C:\PS\Keith-LifecycleAzureSql.ps1'
            $vaultCfg = (Get-Content -LiteralPath 'C:\PS\Vault\keith-azuresql.json' -Raw -Encoding UTF8) | ConvertFrom-Json
            $conn = Open-KeithAzureSqlConnection
            try {
                $cntCmd = $conn.CreateCommand()
                $cntCmd.CommandText = @"
SELECT
    (SELECT COUNT(*) FROM [m365].[EmployeeState] WHERE [LifecycleStatus] <> 'Terminated') AS ActiveEmployees,
    (SELECT COUNT(*) FROM [m365].[EmployeeState] WHERE [LifecycleStatus] = 'Terminated')  AS TerminatedEmployees,
    (SELECT COUNT(*) FROM [m365].[EmployeeState])                                         AS TotalEmployees,
    (SELECT COUNT(*) FROM [core].[LifecycleEvents])                                       AS LifecycleEvents,
    (SELECT COUNT(*) FROM [m365].[EventQuestions])                                        AS M365Questions,
    (SELECT COUNT(*) FROM [non_m365].[EventQuestions])                                    AS NonM365Questions,
    (SELECT COUNT(*) FROM [m365].[AttributeAudit])                                        AS AttributeAudit,
    (SELECT COUNT(*) FROM [non_m365].[DrivePermissions])                                  AS DrivePermissions,
    (SELECT COUNT(*) FROM [non_m365].[MobileAssets])                                      AS MobileAssets,
    (SELECT COUNT(*) FROM [sync].[ReconciliationLog])                                     AS ReconciliationLogs,
    (SELECT ISNULL(SUM(CASE WHEN [AllCollectionsVerified]=1 THEN 1 ELSE 0 END),0) FROM [sync].[EmployeeSyncStatus]) AS SyncVerified,
    (SELECT ISNULL(SUM(CASE WHEN [AllCollectionsVerified]=0 THEN 1 ELSE 0 END),0) FROM [sync].[EmployeeSyncStatus]) AS SyncUnverified,
    (SELECT ISNULL(SUM(CASE WHEN [NeedsImmediateSync]=1 THEN 1 ELSE 0 END),0)     FROM [sync].[EmployeeSyncStatus]) AS SyncPending,
    (SELECT ISNULL(SUM(CASE WHEN [LastError] IS NOT NULL THEN 1 ELSE 0 END),0)    FROM [sync].[EmployeeSyncStatus]) AS SyncErrors;
"@
                $cr = $cntCmd.ExecuteReader()
                $countsObj = [ordered]@{}
                $healthObj = [ordered]@{}
                if ($cr.Read()) {
                    $countsObj = [ordered]@{
                        activeEmployees     = [int]$cr['ActiveEmployees']
                        terminatedEmployees = [int]$cr['TerminatedEmployees']
                        totalEmployees      = [int]$cr['TotalEmployees']
                        lifecycleEvents     = [int]$cr['LifecycleEvents']
                        m365Questions       = [int]$cr['M365Questions']
                        nonM365Questions    = [int]$cr['NonM365Questions']
                        attributeAudit      = [int]$cr['AttributeAudit']
                        drivePermissions    = [int]$cr['DrivePermissions']
                        mobileAssets        = [int]$cr['MobileAssets']
                        reconciliationLogs  = [int]$cr['ReconciliationLogs']
                    }
                    $healthObj = [ordered]@{
                        verified   = [int]$cr['SyncVerified']
                        unverified = [int]$cr['SyncUnverified']
                        pending    = [int]$cr['SyncPending']
                        errors     = [int]$cr['SyncErrors']
                    }
                }
                $cr.Close()

                $wmCmd = $conn.CreateCommand()
                $wmCmd.CommandText = "SELECT TOP 1 [LastSyncVersion],[LastFullAuditUtc],[LastRunUtc],[LastStatus] FROM [sync].[Watermark] WHERE [TargetSystem]='Firebase_ITDataHub';"
                $wr = $wmCmd.ExecuteReader()
                $wmObj = [ordered]@{ lastSyncVersion = 0; lastFullAuditUtc = ''; lastRunUtc = ''; lastStatus = '' }
                if ($wr.Read()) {
                    $wmObj = [ordered]@{
                        lastSyncVersion  = [long]$wr['LastSyncVersion']
                        lastFullAuditUtc = if ($wr['LastFullAuditUtc'] -ne [DBNull]::Value) { ([datetime]$wr['LastFullAuditUtc']).ToString('o') } else { '' }
                        lastRunUtc       = if ($wr['LastRunUtc']       -ne [DBNull]::Value) { ([datetime]$wr['LastRunUtc']).ToString('o') }       else { '' }
                        lastStatus       = if ($wr['LastStatus']       -ne [DBNull]::Value) { [string]$wr['LastStatus'] } else { '' }
                    }
                }
                $wr.Close()

                $empCmd = $conn.CreateCommand()
                $empCmd.CommandText = @"
SELECT
    m.[EmployeeEmail], m.[PreviousEmail], m.[Alias], m.[AccountMode], m.[LifecycleStatus],
    m.[DisplayName], m.[Title], m.[LicensesCerts], m.[Department],
    COALESCE(NULLIF(m.[OfficeLocation],''), n.[OfficeLocation], '') AS OfficeLocation,
    m.[ManagerName], m.[ManagerEmail], m.[LicenseTierFormatted], m.[LicenseAssignedDate],
    m.[MfaEnabled], m.[InNoMfaStagingGroup], m.[TeamsPhoneNumber], m.[PhoneSystems],
    m.[AudioConferencing], m.[M365GroupsJson], m.[OffboardMailboxAction], m.[OffboardForwardTo],
    n.[StartDate], n.[PcAssigned], n.[OfficeFob], n.[OfficeKeysJson], n.[OfficeKeysOtherText],
    n.[ProvideComputer], n.[ProvideRemoteWorkstation], n.[RemoteWorkLocation], n.[ShippingAddress],
    n.[OtherEquipmentDetails], n.[OtherEquipmentJson], n.[IsFieldCrew], n.[PersonalEmail],
    n.[InstallMobileApps], n.[OrientationMode], n.[ApprovedDriveGroupsJson],
    n.[OffboardBackupAction], n.[HrNotes], m.[LastHandoffId], m.[UpdatedAtUtc],
    ISNULL(s.[AllCollectionsVerified], 0) AS SyncVerified,
    ISNULL(s.[NeedsImmediateSync], 0)     AS NeedsImmediateSync,
    s.[CollectionsSummary], s.[LastVerifiedUtc], s.[LastError]
FROM [m365].[EmployeeState] m
LEFT JOIN [non_m365].[EmployeeState] n ON n.[EmployeeEmail] = m.[EmployeeEmail]
LEFT JOIN [sync].[EmployeeSyncStatus] s ON s.[EmployeeEmail] = m.[EmployeeEmail]
ORDER BY CASE WHEN m.[LifecycleStatus] = 'Terminated' THEN 1 ELSE 0 END, m.[DisplayName], m.[EmployeeEmail];
"@
                $er = $empCmd.ExecuteReader()
                $empList = New-Object 'System.Collections.Generic.List[object]'
                while ($er.Read()) {
                    $keysText = ''
                    if ($er['OfficeKeysJson'] -ne [DBNull]::Value -and [string]$er['OfficeKeysJson']) {
                        $rawK = ([string]$er['OfficeKeysJson']).Trim()
                        if ($rawK.StartsWith('[')) {
                            try { $keysText = (@($rawK | ConvertFrom-Json) -join ', ') } catch { $keysText = $rawK }
                        } else { $keysText = $rawK }
                    }
                    if ($er['OfficeKeysOtherText'] -ne [DBNull]::Value -and [string]$er['OfficeKeysOtherText']) {
                        $keysText = if ($keysText) { "$keysText ($($er['OfficeKeysOtherText']))" } else { [string]$er['OfficeKeysOtherText'] }
                    }
                    $eqText = if ($er['OtherEquipmentDetails'] -ne [DBNull]::Value -and [string]$er['OtherEquipmentDetails']) { [string]$er['OtherEquipmentDetails'] }
                              elseif ($er['OtherEquipmentJson'] -ne [DBNull]::Value -and [string]$er['OtherEquipmentJson']) { [string]$er['OtherEquipmentJson'] }
                              else { '' }

                    $empList.Add([ordered]@{
                        email                    = [string]$er['EmployeeEmail']
                        previousEmail            = if ($er['PreviousEmail'] -ne [DBNull]::Value) { [string]$er['PreviousEmail'] } else { '' }
                        alias                    = if ($er['Alias'] -ne [DBNull]::Value) { [string]$er['Alias'] } else { '' }
                        accountMode              = if ($er['AccountMode'] -ne [DBNull]::Value) { [string]$er['AccountMode'] } else { '' }
                        lifecycleStatus          = [string]$er['LifecycleStatus']
                        displayName              = if ($er['DisplayName'] -ne [DBNull]::Value) { [string]$er['DisplayName'] } else { '' }
                        title                    = if ($er['Title'] -ne [DBNull]::Value) { [string]$er['Title'] } else { '' }
                        licensesCerts            = if ($er['LicensesCerts'] -ne [DBNull]::Value) { [string]$er['LicensesCerts'] } else { '' }
                        department               = if ($er['Department'] -ne [DBNull]::Value) { [string]$er['Department'] } else { '' }
                        officeLocation           = [string]$er['OfficeLocation']
                        managerName              = if ($er['ManagerName'] -ne [DBNull]::Value) { [string]$er['ManagerName'] } else { '' }
                        managerEmail             = if ($er['ManagerEmail'] -ne [DBNull]::Value) { [string]$er['ManagerEmail'] } else { '' }
                        licenseTier              = if ($er['LicenseTierFormatted'] -ne [DBNull]::Value) { [string]$er['LicenseTierFormatted'] } else { '' }
                        licenseAssignedDate      = if ($er['LicenseAssignedDate'] -ne [DBNull]::Value) { [string]$er['LicenseAssignedDate'] } else { '' }
                        mfaEnabled               = if ($er['MfaEnabled'] -ne [DBNull]::Value) { [string]$er['MfaEnabled'] } else { 'Yes' }
                        inNoMfaStagingGroup      = if ($er['InNoMfaStagingGroup'] -ne [DBNull]::Value) { [bool]$er['InNoMfaStagingGroup'] } else { $false }
                        teamsPhoneNumber         = if ($er['TeamsPhoneNumber'] -ne [DBNull]::Value) { [string]$er['TeamsPhoneNumber'] } else { '' }
                        phoneSystems             = if ($er['PhoneSystems'] -ne [DBNull]::Value) { [string]$er['PhoneSystems'] } else { '' }
                        audioConferencing        = if ($er['AudioConferencing'] -ne [DBNull]::Value) { [string]$er['AudioConferencing'] } else { '' }
                        m365GroupsJson           = if ($er['M365GroupsJson'] -ne [DBNull]::Value) { [string]$er['M365GroupsJson'] } else { '[]' }
                        offboardMailboxAction    = if ($er['OffboardMailboxAction'] -ne [DBNull]::Value) { [string]$er['OffboardMailboxAction'] } else { '' }
                        offboardForwardTo        = if ($er['OffboardForwardTo'] -ne [DBNull]::Value) { [string]$er['OffboardForwardTo'] } else { '' }
                        startDate                = if ($er['StartDate'] -ne [DBNull]::Value) { [string]$er['StartDate'] } else { '' }
                        pcAssigned               = if ($er['PcAssigned'] -ne [DBNull]::Value) { [string]$er['PcAssigned'] } else { '' }
                        officeFob                = if ($er['OfficeFob'] -ne [DBNull]::Value) { [string]$er['OfficeFob'] } else { '' }
                        officeKeys               = $keysText
                        provideComputer          = if ($er['ProvideComputer'] -ne [DBNull]::Value) { [string]$er['ProvideComputer'] } else { '' }
                        provideRemoteWorkstation = if ($er['ProvideRemoteWorkstation'] -ne [DBNull]::Value) { [string]$er['ProvideRemoteWorkstation'] } else { '' }
                        remoteLocation           = if ($er['RemoteWorkLocation'] -ne [DBNull]::Value) { [string]$er['RemoteWorkLocation'] } else { '' }
                        shippingAddress          = if ($er['ShippingAddress'] -ne [DBNull]::Value) { [string]$er['ShippingAddress'] } else { '' }
                        otherEquipment           = $eqText
                        fieldCrew                = if ($er['IsFieldCrew'] -ne [DBNull]::Value) { [string]$er['IsFieldCrew'] } else { '' }
                        personalEmail            = if ($er['PersonalEmail'] -ne [DBNull]::Value) { [string]$er['PersonalEmail'] } else { '' }
                        installMobileApps        = if ($er['InstallMobileApps'] -ne [DBNull]::Value) { [string]$er['InstallMobileApps'] } else { '' }
                        orientationMode          = if ($er['OrientationMode'] -ne [DBNull]::Value) { [string]$er['OrientationMode'] } else { '' }
                        networkDrivesJson        = if ($er['ApprovedDriveGroupsJson'] -ne [DBNull]::Value -and [string]$er['ApprovedDriveGroupsJson']) { [string]$er['ApprovedDriveGroupsJson'] } else { '[]' }
                        offboardBackupAction     = if ($er['OffboardBackupAction'] -ne [DBNull]::Value) { [string]$er['OffboardBackupAction'] } else { '' }
                        hrNotes                  = if ($er['HrNotes'] -ne [DBNull]::Value) { [string]$er['HrNotes'] } else { '' }
                        lastHandoffId            = if ($er['LastHandoffId'] -ne [DBNull]::Value) { [string]$er['LastHandoffId'] } else { '' }
                        updatedAtUtc             = if ($er['UpdatedAtUtc'] -ne [DBNull]::Value) { ([datetime]$er['UpdatedAtUtc']).ToString('o') } else { '' }
                        syncVerified             = [bool]$er['SyncVerified']
                        needsImmediateSync       = [bool]$er['NeedsImmediateSync']
                        syncSummary              = if ($er['CollectionsSummary'] -ne [DBNull]::Value) { [string]$er['CollectionsSummary'] } else { '' }
                        lastVerifiedUtc          = if ($er['LastVerifiedUtc'] -ne [DBNull]::Value) { ([datetime]$er['LastVerifiedUtc']).ToString('o') } else { '' }
                        lastSyncError            = if ($er['LastError'] -ne [DBNull]::Value) { [string]$er['LastError'] } else { '' }
                    })
                }
                $er.Close()

                $rcCmd = $conn.CreateCommand()
                $rcCmd.CommandText = "SELECT TOP 150 [LogId],[RunId],[TriggerSource],[EmployeeEmail],[FirestoreCollection],[FirestoreDocId],[Operation],[DriftBeforeJson],[PatchedAfterJson],[VerifiedReadBack],[CreatedAtUtc] FROM [sync].[ReconciliationLog] ORDER BY [LogId] DESC;"
                $rr = $rcCmd.ExecuteReader()
                $reconList = New-Object 'System.Collections.Generic.List[object]'
                while ($rr.Read()) {
                    $reconList.Add([ordered]@{
                        logId            = [long]$rr['LogId']
                        runId            = [string]$rr['RunId']
                        triggerSource    = [string]$rr['TriggerSource']
                        employeeEmail    = [string]$rr['EmployeeEmail']
                        collection       = [string]$rr['FirestoreCollection']
                        docId            = if ($rr['FirestoreDocId'] -ne [DBNull]::Value) { [string]$rr['FirestoreDocId'] } else { '' }
                        operation        = [string]$rr['Operation']
                        driftBeforeJson  = if ($rr['DriftBeforeJson'] -ne [DBNull]::Value) { [string]$rr['DriftBeforeJson'] } else { '' }
                        patchedAfterJson = if ($rr['PatchedAfterJson'] -ne [DBNull]::Value) { [string]$rr['PatchedAfterJson'] } else { '' }
                        verifiedReadBack = [bool]$rr['VerifiedReadBack']
                        createdAtUtc     = ([datetime]$rr['CreatedAtUtc']).ToString('o')
                    })
                }
                $rr.Close()

                $auCmd = $conn.CreateCommand()
                $auCmd.CommandText = "SELECT TOP 150 [AuditId],[HandoffId],[WorkflowType],[EmployeeEmail],[AttributeName],[BeforeValue],[AfterValue],[VerificationSummary],[RecordedAtUtc] FROM [m365].[AttributeAudit] ORDER BY [AuditId] DESC;"
                $ar = $auCmd.ExecuteReader()
                $auditList = New-Object 'System.Collections.Generic.List[object]'
                while ($ar.Read()) {
                    $auditList.Add([ordered]@{
                        auditId             = [long]$ar['AuditId']
                        handoffId           = [string]$ar['HandoffId']
                        workflowType        = [string]$ar['WorkflowType']
                        employeeEmail       = [string]$ar['EmployeeEmail']
                        attributeName       = [string]$ar['AttributeName']
                        beforeValue         = if ($ar['BeforeValue'] -ne [DBNull]::Value) { [string]$ar['BeforeValue'] } else { '' }
                        afterValue          = if ($ar['AfterValue'] -ne [DBNull]::Value) { [string]$ar['AfterValue'] } else { '' }
                        verificationSummary = if ($ar['VerificationSummary'] -ne [DBNull]::Value) { [string]$ar['VerificationSummary'] } else { '' }
                        recordedAtUtc       = ([datetime]$ar['RecordedAtUtc']).ToString('o')
                    })
                }
                $ar.Close()

                Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                    ok                    = $true
                    serverFqdn            = [string]$vaultCfg.serverFqdn
                    databaseName          = [string]$vaultCfg.databaseName
                    counts                = $countsObj
                    watermark             = $wmObj
                    syncHealth            = $healthObj
                    employees             = @($empList.ToArray())
                    recentReconciliations = @($reconList.ToArray())
                    recentAudit           = @($auditList.ToArray())
                }) -StatusCode 200
            } finally {
                $conn.Close()
            }
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    if ($method -eq 'GET' -and $path -eq '/api/lifecycle-db/employee') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may inspect employee SQL records.' } -StatusCode 403
            return $true
        }
        $targetEm = ([string]$Request.QueryString['email']).Trim().ToLowerInvariant()
        if ([string]::IsNullOrWhiteSpace($targetEm)) {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Missing email query parameter.' } -StatusCode 400
            return $true
        }
        try {
            . 'C:\PS\Keith-LifecycleAzureSql.ps1'
            $conn = Open-KeithAzureSqlConnection
            try {
                function Read-SqlRows([string]$SqlText) {
                    $c = $conn.CreateCommand()
                    $c.CommandText = $SqlText
                    Set-KeithSqlParam $c '@E' $targetEm 256
                    $r = $c.ExecuteReader()
                    $out = New-Object 'System.Collections.Generic.List[object]'
                    while ($r.Read()) {
                        $row = [ordered]@{}
                        for ($i = 0; $i -lt $r.FieldCount; $i++) {
                            $fn = $r.GetName($i)
                            $camel = $fn.Substring(0,1).ToLowerInvariant() + $fn.Substring(1)
                            $v = $r.GetValue($i)
                            if ($v -eq [DBNull]::Value) { $row[$camel] = '' }
                            elseif ($v -is [datetime])  { $row[$camel] = $v.ToString('o') }
                            else                        { $row[$camel] = $v }
                        }
                        $out.Add($row)
                    }
                    $r.Close()
                    return @($out.ToArray())
                }

                $m365Q  = Read-SqlRows "SELECT [HandoffId],[WorkflowType],[Category],[QuestionLabel],[AnswerText],[CapturedAtUtc] FROM [m365].[EventQuestions] WHERE [EmployeeEmail]=@E ORDER BY [QuestionRowId] DESC;"
                $nonQ   = Read-SqlRows "SELECT [HandoffId],[WorkflowType],[Category],[QuestionLabel],[AnswerText],[CapturedAtUtc] FROM [non_m365].[EventQuestions] WHERE [EmployeeEmail]=@E ORDER BY [QuestionRowId] DESC;"
                $audQ   = Read-SqlRows "SELECT [AuditId],[HandoffId],[WorkflowType],[EmployeeEmail],[AttributeName],[BeforeValue],[AfterValue],[VerificationSummary],[RecordedAtUtc] FROM [m365].[AttributeAudit] WHERE [EmployeeEmail]=@E ORDER BY [AuditId] DESC;"
                $drvQ   = Read-SqlRows "SELECT [HandoffId],[DriveLetter],[DriveLabel],[AdGroupName],[Sensitivity],[ActionTaken],[UpdatedAtUtc] FROM [non_m365].[DrivePermissions] WHERE [EmployeeEmail]=@E ORDER BY [DriveLetter], [AdGroupName];"
                $mobQ   = Read-SqlRows "SELECT [HandoffId],[DeviceType],[PhoneNumber],[SimNumber],[Imei],[Manufacturer],[Model],[AssetStatus] FROM [non_m365].[MobileAssets] WHERE [EmployeeEmail]=@E ORDER BY [AssetRowId] DESC;"
                $recQ   = Read-SqlRows "SELECT TOP 50 [LogId],[RunId],[TriggerSource],[EmployeeEmail],[FirestoreCollection],[FirestoreDocId],[Operation],[DriftBeforeJson],[PatchedAfterJson],[VerifiedReadBack],[CreatedAtUtc] FROM [sync].[ReconciliationLog] WHERE [EmployeeEmail]=@E ORDER BY [LogId] DESC;"

                Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                    ok                = $true
                    m365Questions     = $m365Q
                    nonM365Questions  = $nonQ
                    attributeAudit    = $audQ
                    drivePermissions  = $drvQ
                    mobileAssets      = $mobQ
                    reconciliationLog = $recQ
                }) -StatusCode 200
            } finally {
                $conn.Close()
            }
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    if ($method -eq 'POST' -and $path -eq '/api/lifecycle-db/reconcile') {
        $callerEmail = $Request.Headers['x-keith-user-email']
        $role        = Get-KeithPortalRole -CallerEmail $callerEmail -RequestedRole $Request.Headers['x-keith-user-role']
        if ($role -ne 'IT') {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = 'Only IT Administrators may trigger Azure SQL -> Firebase reconciliation.' } -StatusCode 403
            return $true
        }
        try {
            $body = Read-KeithRequestJsonBody -Request $Request
            $doFull = if ($body -and $null -ne $body.fullAudit) { [bool]$body.fullAudit } else { $false }
            $res = if ($doFull) {
                @(& 'C:\PS\Invoke-KeithAzureFirebaseReconciler.ps1' -TriggerSource "PortalUI:$callerEmail" -FullAudit) | Select-Object -Last 1
            } else {
                @(& 'C:\PS\Invoke-KeithAzureFirebaseReconciler.ps1' -TriggerSource "PortalUI:$callerEmail") | Select-Object -Last 1
            }
            Write-KeithHttpJsonResponse -Response $Response -BodyObject ([ordered]@{
                ok        = $true
                runId     = [string]$res.runId
                checked   = [int]$res.checked
                repaired  = [int]$res.repaired
                watermark = [long]$res.watermark
            }) -StatusCode 200
        } catch {
            Write-KeithHttpJsonResponse -Response $Response -BodyObject @{ ok = $false; error = $_.Exception.Message } -StatusCode 500
        }
        return $true
    }

    return $false
}

function Invoke-KeithPortalStaticFileRoute {
    <#
    .SYNOPSIS
        Serves static SPA files from C:\PS\dist with path-traversal protection and SPA fallback.
        Returns $true if a response was written, $false otherwise.
    #>
    param(
        [Parameter(Mandatory)]$Request,
        [Parameter(Mandatory)]$Response,
        [string]$DistRoot = $script:KeithConfig.DistPath
    )

    if ($Request.HttpMethod.ToUpperInvariant() -ne 'GET') { return $false }
    $reqPath = $Request.Url.AbsolutePath
    if ($reqPath.ToLowerInvariant().StartsWith('/api/')) { return $false }
    if (-not (Test-Path -LiteralPath $DistRoot)) { return $false }

    $distFull = [System.IO.Path]::GetFullPath($DistRoot).TrimEnd('\') + '\'
    $rel = $reqPath.TrimStart('/').Replace('/', '\')
    if ([string]::IsNullOrWhiteSpace($rel)) { $rel = 'index.html' }

    $candidate = [System.IO.Path]::GetFullPath((Join-Path $distFull $rel))
    if (-not $candidate.StartsWith($distFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        $Response.StatusCode = 403
        $Response.OutputStream.Close()
        return $true
    }

    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
        $candidate = Join-Path $distFull 'index.html'
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) { return $false }
    }

    $ext = [System.IO.Path]::GetExtension($candidate).ToLowerInvariant()
    $mime = switch ($ext) {
        '.html'  { 'text/html; charset=utf-8' }
        '.js'    { 'application/javascript; charset=utf-8' }
        '.mjs'   { 'application/javascript; charset=utf-8' }
        '.css'   { 'text/css; charset=utf-8' }
        '.json'  { 'application/json; charset=utf-8' }
        '.svg'   { 'image/svg+xml' }
        '.png'   { 'image/png' }
        '.jpg'   { 'image/jpeg' }
        '.jpeg'  { 'image/jpeg' }
        '.ico'   { 'image/x-icon' }
        '.woff2' { 'font/woff2' }
        default  { 'application/octet-stream' }
    }

    $bytes = [System.IO.File]::ReadAllBytes($candidate)
    $Response.StatusCode = 200
    $Response.ContentType = $mime
    $Response.Headers['Cache-Control'] = if ($ext -eq '.html') { 'no-cache, no-store, must-revalidate' } else { 'public, max-age=31536000, immutable' }
    $Response.ContentLength64 = $bytes.Length
    $Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $Response.OutputStream.Close()
    return $true
}

# ==============================================================================
#  Optional Standalone Listener Mode (-Listen switch)
# ==============================================================================

if ($Listen) {
    $prefix = "https://+:$Port/"
    $listener = New-Object System.Net.HttpListener
    $listener.Prefixes.Add($prefix)
    $listener.Start()
    Write-Host "KEITH Portal Backend routes listening on $prefix (Submissions ledger: $SubmissionsPath | Dist: $DistPath)" -ForegroundColor Green

    try {
        while ($listener.IsListening) {
            $ctx = $listener.GetContext()
            try {
                $handled = Invoke-KeithPortalApiRoute -Request $ctx.Request -Response $ctx.Response
                if (-not $handled) {
                    $handled = Invoke-KeithPortalStaticFileRoute -Request $ctx.Request -Response $ctx.Response
                }
                if (-not $handled) {
                    Write-KeithHttpJsonResponse -Response $ctx.Response -BodyObject @{
                        error = "Route $($ctx.Request.Url.AbsolutePath) not handled by standalone portal backend."
                    } -StatusCode 404
                }
            }
            catch {
                Write-Warning "Unhandled route error: $($_.Exception.Message)"
                if ($ctx.Response.OutputStream.CanWrite) {
                    Write-KeithHttpJsonResponse -Response $ctx.Response -BodyObject @{ error = $_.Exception.Message } -StatusCode 500
                }
            }
        }
    }
    finally {
        $listener.Stop()
        $listener.Close()
    }
}
