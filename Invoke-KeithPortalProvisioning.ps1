<#
.SYNOPSIS
    KEITH People & Access Portal - Full Live Cloud Provisioning Engine for KEITH-DC01.

.DESCRIPTION
    Standalone PowerShell 5.1 worker invoked by POST /api/onboard/it-complete (and by the
    5-minute out-of-license watcher task with -ResumeAfterLicense).
    Executes the full 7-step KEITH onboarding provisioning sequence:
      1. Account Creation (On-Prem AD + DUO Users + Delta Sync, OR Cloud-Only Entra for BusinessBasic)
      2. Entra Sync Wait, UsageLocation/PasswordPolicies, No MFA Staging & Internal IT Credentials Card
      3. M365 License Assignment & Verification (or Urgent DQ Purchase + 5-min Auto-Watcher Task)
      4. Exchange Online Calendar Default = Reviewer
      5. Teams Operator Connect Phone & Emergency Location (with protected office phone blocklist)
      6. M365 Groups, Distribution Lists & Shared Mailboxes (FullAccess + SendAs)
      7. KeithNewUserLog.txt Audit, Verified Dynamic Quest Completion Email (IT-only CC),
         submissions.json ledger update & Export-KeithUsers / Export-KeithOnboardOptions refresh.

    SECURITY & PRIVACY RULES:
      - Internal IT Credentials Card email goes ONLY to internal KEITH IT (NEVER Dynamic Quest, NEVER HR).
      - Dynamic Quest emails (Urgent License Purchase & Completion) CC ONLY internal KEITH IT
        (IT@keithteam.com, denglish@keithteam.com, amorales@keithteam.com, dbrown@keithteam.com). NEVER HR.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$JobFile,
    [switch]$ResumeAfterLicense
)

$ErrorActionPreference = 'Stop'
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch {}

# ==============================================================================
#  Constants & Configuration
# ==============================================================================

$script:LogDir                    = 'C:\PS\Logs'
$script:SubmissionsPath           = 'C:\PS\Logs\submissions.json'
$script:LedgerMutexName           = 'Global\KeithPortalSubmissionsLedgerMutex'
$script:CertXmlPath               = 'C:\PS\KeithScriptCert.XML'
$script:ProtectedOfficePhonesPath = 'C:\PS\protected-office-phones.json'
$script:NewUserLogPath            = 'C:\PS\KeithNewUserLog.txt'
$script:ExportUsersScript         = 'C:\PS\Export-KeithUsers.ps1'
$script:ExportOnboardOptionsScript = 'C:\PS\Export-KeithOnboardOptions.ps1'
$script:SelfScriptPath            = 'C:\PS\Invoke-KeithPortalProvisioning.ps1'

$script:DefaultTenantId           = '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21'
$script:DefaultClientId           = 'f08253c0-3d62-48bd-941d-dd11a5f21188'
$script:DefaultThumbprint         = '0E673ED21A53BA27FFC1691772AD84823E0F2E0C'
$script:DefaultOrgDomain          = 'keithteam.onmicrosoft.com'

$script:StandardUsersOu           = 'OU=Users (Sync),OU=KAAI,DC=kaai,DC=local'
$script:Kb4ExclusionUsersOu       = 'OU=KB4 Exclusions,OU=Users (Sync),OU=KAAI,DC=kaai,DC=local'
$script:DuoUsersGroupName         = 'DUO Users'
$script:NoMfaGroupId              = '84a89bcb-0a34-43f8-abba-1bedd3429b7a'
$script:KeithEngageGroupId        = 'a8bc200d-7866-4d74-bd7c-030c44756ece'
$script:KeithEngageGroupName      = 'The KEITH Team'
$script:KeithEngageGroupMail      = 'keithteam@keithteam.com'

$script:MailSender                = 'IT@keithteam.com'
$script:DqRecipientEmail          = 'helpdesk@dynamicquest.com'
# STRICTLY internal IT only - NEVER HR recipients
$script:InternalItEmails          = @(
    'IT@keithteam.com'
    'denglish@keithteam.com'
    'amorales@keithteam.com'
    'dbrown@keithteam.com'
)

$script:DefaultProtectedOfficePhones = @(
    '9544432847'
    '9547511838'
    '9547883400'
    '3056675474'
    '7724053959'
    '5614690992'
)

$script:ProtectedNoMfaObjectIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
[void]$script:ProtectedNoMfaObjectIds.Add('c8ac0ee3-c398-4166-bfbe-2eee576b6c7a')

$script:ProtectedNoMfaAliases = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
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
    'peeralerts', 'pompanobackroom', 'surveytrimble', 'keithengage', 'alexoffice'
)) { [void]$script:ProtectedNoMfaAliases.Add($pa) }

# ==============================================================================
#  Helper Functions
# ==============================================================================

function Get-FirstNonEmptyString {
    param([object[]]$Values)
    foreach ($v in $Values) {
        if ($null -ne $v) {
            $s = ([string]$v).Trim()
            if (-not [string]::IsNullOrWhiteSpace($s)) { return $s }
        }
    }
    return ''
}

function ConvertTo-HtmlSafe {
    param([AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function ConvertTo-UsPhone10 {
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

function ConvertTo-E164UsPhone {
    param([AllowNull()][string]$Phone)
    $d10 = ConvertTo-UsPhone10 -Phone $Phone
    if ($d10) { return "+1$d10" }
    if ($Phone) { return $Phone.Trim() }
    return ''
}

function Get-ProtectedOfficePhoneSet {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($d in $script:DefaultProtectedOfficePhones) {
        $n = ConvertTo-UsPhone10 -Phone $d
        if ($n) { [void]$set.Add($n) }
    }
    if (Test-Path -LiteralPath $script:ProtectedOfficePhonesPath -PathType Leaf) {
        try {
            $raw = [System.IO.File]::ReadAllText($script:ProtectedOfficePhonesPath, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json -ErrorAction Stop
                foreach ($item in @($parsed)) {
                    if ($null -eq $item) { continue }
                    $val = if ($item -is [string]) { $item } else { Get-FirstNonEmptyString @($item.digits, $item.e164, $item.telephoneNumber, $item.phone) }
                    $n = ConvertTo-UsPhone10 -Phone $val
                    if ($n) { [void]$set.Add($n) }
                }
            }
        } catch {}
    }
    return $set
}

function Test-IsProtectedNoMfaNonHuman {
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

    if ($uid -and $script:ProtectedNoMfaObjectIds.Contains($uid)) { return $true }
    foreach ($cand in @($emailAlias, $sam)) {
        if ([string]::IsNullOrWhiteSpace($cand)) { continue }
        if ($script:ProtectedNoMfaAliases.Contains($cand)) { return $true }
        if ($cand -match '^(crew|inspector)\d+$') { return $true }
        if ($cand -match '^(svc[_-]|service[_-]|room[_-]|conf[_-]|truck\d+|vehicle\d+|noreply|scanner|copier)') { return $true }
    }
    if ($name -match '(?i)^knowbe4\b|knowbe4|\bkb4\b') { return $true }
    if ($name -match '(?i)^crew[\s_-]*0?\d{1,2}\b') { return $true }
    if ($name -match '(?i)\b(conference\s*room|board\s*room|huddle\s*room|conf[\s_-]+rm)\b') { return $true }
    if ($name -match '(?i)^(svc\b|service\s+account|vehicle\s+|truck\s+\d+)') { return $true }
    return $false
}

function Resolve-NormalizedLicenseBundle {
    param([AllowNull()][string]$RawBundle)
    if ([string]::IsNullOrWhiteSpace($RawBundle)) { return 'StandardAndPhone' }
    $v = $RawBundle.Trim()
    if ($v -ieq 'BusinessBasic' -or $v -match '(?i)\bbasic\b|essentials|cloud[\s-]*only') {
        return 'BusinessBasic'
    }
    if ($v -ieq 'BusinessStandard' -or ($v -match '(?i)business\s*standard' -and $v -notmatch '(?i)phone|voice')) {
        return 'BusinessStandard'
    }
    if ($v -ieq 'StandardAndPhone' -or $v -match '(?i)phone|voice|standard\s*(&|and|\+)') {
        return 'StandardAndPhone'
    }
    return 'StandardAndPhone'
}

function Get-LicenseBundleDisplayLabel {
    param([string]$NormalizedBundle)
    switch ($NormalizedBundle) {
        'BusinessBasic'    { return 'Microsoft 365 Business Basic (Cloud-Only)' }
        'BusinessStandard' { return 'Microsoft 365 Business Standard' }
        default            { return 'Microsoft 365 Business Standard + Microsoft Teams Phone Standard' }
    }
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
    $tmpPath = "$Path.tmp.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    [System.IO.File]::WriteAllText($tmpPath, $Content, [System.Text.UTF8Encoding]::new($false))
    Move-Item -LiteralPath $tmpPath -Destination $Path -Force
}

function Update-SubmissionsLedgerRecord {
    param(
        [Parameter(Mandatory)][string]$HandoffId,
        [Parameter(Mandatory)][hashtable]$Patch
    )
    if (-not (Test-Path -LiteralPath $script:SubmissionsPath -PathType Leaf)) {
        return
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
            Write-Warning "Could not acquire submissions ledger mutex within 5000ms."
            return
        }
        $raw = [System.IO.File]::ReadAllText($script:SubmissionsPath, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return }
        $parsed = $raw | ConvertFrom-Json
        $records = if ($parsed -is [System.Array]) { @($parsed) } else { @($parsed) }

        $updated = $false
        foreach ($rec in $records) {
            if ($null -eq $rec) { continue }
            if ([string]$rec.handoffId -eq $HandoffId) {
                foreach ($k in $Patch.Keys) {
                    $val = $Patch[$k]
                    if ($rec.PSObject.Properties.Match($k).Count -gt 0) {
                        $rec.$k = $val
                    }
                    else {
                        $rec | Add-Member -NotePropertyName $k -NotePropertyValue $val -Force
                    }
                }
                $updated = $true
                break
            }
        }

        if ($updated) {
            $json = ConvertTo-Json -InputObject $records -Depth 14
            if ($records.Count -eq 1 -and -not $json.TrimStart().StartsWith('[')) {
                $json = "[$json]"
            }
            Write-AtomicUtf8File -Path $script:SubmissionsPath -Content $json
            if ($Patch.ContainsKey('status') -or $Patch.ContainsKey('completedAt') -or $Patch.ContainsKey('itDataHubStatus')) {
                try {
                    if (Test-Path -LiteralPath 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -PathType Leaf) {
                        Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File','C:\PS\Invoke-KeithAzureSqlSyncJob.ps1','-HandoffId',$HandoffId,'-ReconcileFirebase') | Out-Null
                    }
                } catch {}
            }
        }
    }
    catch {
        Write-Warning "Failed updating submissions.json for ${HandoffId}: $($_.Exception.Message)"
    }
    finally {
        if ($acquired) { try { $mutex.ReleaseMutex() } catch {} }
        $mutex.Dispose()
    }
}

function Send-KeithProvisioningGraphMail {
    param(
        [Parameter(Mandatory)][string[]]$ToAddresses,
        [string[]]$CcAddresses = @(),
        [Parameter(Mandatory)][string]$Subject,
        [Parameter(Mandatory)][string]$HtmlBody
    )
    $toList = @($ToAddresses | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { @{ emailAddress = @{ address = $_.Trim() } } })
    $ccList = @($CcAddresses | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { @{ emailAddress = @{ address = $_.Trim() } } })

    $payloadObj = @{
        message = @{
            subject      = $Subject
            body         = @{
                contentType = 'HTML'
                content     = $HtmlBody
            }
            toRecipients = $toList
            ccRecipients = $ccList
        }
        saveToSentItems = $true
    }
    $payloadJson = $payloadObj | ConvertTo-Json -Depth 10
    $uri = "https://graph.microsoft.com/v1.0/users/$($script:MailSender)/sendMail"
    Invoke-MgGraphRequest -Method POST -Uri $uri -Body $payloadJson -ContentType 'application/json' -ErrorAction Stop | Out-Null
}

function Get-LisLocationCandidatesForOffice {
    param([AllowNull()][string]$OfficeName)
    $norm = if ($OfficeName) { $OfficeName.Trim().ToLowerInvariant() } else { '' }
    switch ($norm) {
        'corporate office' { return @('Keith Pompano', 'Pompano Beach') }
        'pompano beach'    { return @('Keith Pompano', 'Pompano Beach') }
        'pompano'          { return @('Keith Pompano', 'Pompano Beach') }
        'port st. lucie'   { return @('Port Saint Lucie Office', 'Port St. Lucie', 'Port Saint Lucie') }
        'port saint lucie' { return @('Port Saint Lucie Office', 'Port St. Lucie', 'Port Saint Lucie') }
        'miami'            { return @('Miami Office', 'Miami') }
        'miami beach'      { return @('Miami Office', 'Miami') }
        'west palm beach'  { return @('West Palm Beach Office', 'West Palm Beach') }
        'west palm'        { return @('West Palm Beach Office', 'West Palm Beach') }
        'orlando'          { return @('Orlando Office', 'Orlando') }
        'remote'           { return @('Remote') }
        default {
            if ($OfficeName -match '(?i)pompano|corporate') { return @('Keith Pompano', 'Pompano Beach') }
            if ($OfficeName -match '(?i)lucie')             { return @('Port Saint Lucie Office', 'Port St. Lucie', 'Port Saint Lucie') }
            if ($OfficeName -match '(?i)miami')             { return @('Miami Office', 'Miami') }
            if ($OfficeName -match '(?i)west\s*palm')       { return @('West Palm Beach Office', 'West Palm Beach') }
            if ($OfficeName -match '(?i)orlando')           { return @('Orlando Office', 'Orlando') }
            if ($OfficeName -match '(?i)remote')            { return @('Remote') }
            return @('Keith Pompano', 'Pompano Beach')
        }
    }
}

function Resolve-AdManagerDn {
    param(
        [string]$SupervisorEmail,
        [string]$SupervisorAlias,
        [string]$SupervisorName
    )
    if (-not (Get-Command Get-ADUser -ErrorAction SilentlyContinue)) { return $null }

    if (-not [string]::IsNullOrWhiteSpace($SupervisorEmail)) {
        $safe = $SupervisorEmail.Trim().Replace("'", "''")
        $u = Get-ADUser -Filter "mail -eq '$safe' -or UserPrincipalName -eq '$safe'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($u) { return $u.DistinguishedName }
        if ($SupervisorEmail.Contains('@')) {
            $prefix = ($SupervisorEmail -split '@')[0].Trim().Replace("'", "''")
            $u2 = Get-ADUser -Filter "SamAccountName -eq '$prefix'" -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($u2) { return $u2.DistinguishedName }
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($SupervisorAlias)) {
        $safeA = $SupervisorAlias.Trim().Replace("'", "''")
        $u3 = Get-ADUser -Filter "SamAccountName -eq '$safeA'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($u3) { return $u3.DistinguishedName }
    }
    if (-not [string]::IsNullOrWhiteSpace($SupervisorName)) {
        $safeN = $SupervisorName.Trim().Replace("'", "''")
        $u4 = Get-ADUser -Filter "DisplayName -eq '$safeN' -or Name -eq '$safeN'" -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($u4) { return $u4.DistinguishedName }
    }
    return $null
}

function Build-InternalItCredentialsCardHtml {
    param(
        [string]$HandoffId,
        [string]$EmployeeName,
        [string]$AssignedEmail,
        [string]$TempPassword,
        [string]$LicenseLabel,
        [string]$TargetAccountSummary,
        [string]$Title,
        [string]$Department,
        [string]$Office,
        [string]$StartDate,
        [string]$SupervisorName,
        [string]$MobilePhone,
        [object[]]$MobileDevices,
        [string]$TeamsPhone,
        [string]$NoMfaStatus
    )
    $nameEsc   = ConvertTo-HtmlSafe $EmployeeName
    $emailEsc  = ConvertTo-HtmlSafe $AssignedEmail
    $passEsc   = ConvertTo-HtmlSafe $TempPassword
    $licEsc    = ConvertTo-HtmlSafe $LicenseLabel
    $acctEsc   = ConvertTo-HtmlSafe $TargetAccountSummary
    $titleEsc  = ConvertTo-HtmlSafe $Title
    $deptEsc   = ConvertTo-HtmlSafe $Department
    $locEsc    = ConvertTo-HtmlSafe $Office
    $startEsc  = ConvertTo-HtmlSafe $StartDate
    $supEsc    = ConvertTo-HtmlSafe $(if ($SupervisorName) { $SupervisorName } else { 'N/A' })
    $cellEsc   = ConvertTo-HtmlSafe $(if ($MobilePhone) { $MobilePhone } else { 'None' })
    $teamsEsc  = ConvertTo-HtmlSafe $(if ($TeamsPhone) { $TeamsPhone } else { 'None / N/A' })
    $noMfaEsc  = ConvertTo-HtmlSafe $NoMfaStatus
    $hidEsc    = ConvertTo-HtmlSafe $HandoffId

    $mobileRowsHtml = ''
    if ($MobileDevices -and $MobileDevices.Count -gt 0) {
        $rows = New-Object 'System.Collections.Generic.List[string]'
        foreach ($d in $MobileDevices) {
            if ($null -eq $d) { continue }
            $dt = ConvertTo-HtmlSafe (Get-FirstNonEmptyString @($d.deviceType, 'Mobile'))
            $pn = ConvertTo-HtmlSafe (Get-FirstNonEmptyString @($d.phoneNumber, '-'))
            $sm = ConvertTo-HtmlSafe (Get-FirstNonEmptyString @($d.simNumber, '-'))
            $im = ConvertTo-HtmlSafe (Get-FirstNonEmptyString @($d.imei, '-'))
            $mf = ConvertTo-HtmlSafe (Get-FirstNonEmptyString @($d.manufacturer, '-'))
            $md = ConvertTo-HtmlSafe (Get-FirstNonEmptyString @($d.model, '-'))
            $rows.Add("<tr><td style='padding:6px 8px;border:1px solid #CBD5E1;'>$dt</td><td style='padding:6px 8px;border:1px solid #CBD5E1;font-family:Consolas,monospace;'>$pn</td><td style='padding:6px 8px;border:1px solid #CBD5E1;font-family:Consolas,monospace;'>$sm</td><td style='padding:6px 8px;border:1px solid #CBD5E1;font-family:Consolas,monospace;'>$im</td><td style='padding:6px 8px;border:1px solid #CBD5E1;'>$mf $md</td></tr>")
        }
        if ($rows.Count -gt 0) {
            $mobileRowsHtml = @"
              <div style="margin-top:16px;">
                <div style="font-size:12px;font-weight:700;color:#4C4256;text-transform:uppercase;margin-bottom:6px;">Internal IT Mobile &amp; Cellular Assets</div>
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-collapse:collapse;font-size:12px;">
                  <tr style="background-color:#4C4256;color:#FFFFFF;">
                    <th align="left" style="padding:6px 8px;border:1px solid #4C4256;">Type</th>
                    <th align="left" style="padding:6px 8px;border:1px solid #4C4256;">Phone #</th>
                    <th align="left" style="padding:6px 8px;border:1px solid #4C4256;">SIM</th>
                    <th align="left" style="padding:6px 8px;border:1px solid #4C4256;">IMEI</th>
                    <th align="left" style="padding:6px 8px;border:1px solid #4C4256;">Device</th>
                  </tr>
                  $($rows -join "`r`n")
                </table>
              </div>
"@
        }
    }

    return @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="color-scheme" content="light" />
<title>[KEITH Internal IT] Credentials Card - $nameEsc</title>
</head>
<body style="margin:0;padding:0;background-color:#F4F6F8;font-family:'Segoe UI',Arial,sans-serif;color:#111827;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color:#F4F6F8;padding:24px 12px;">
    <tr>
      <td align="center">
        <table role="presentation" width="640" cellspacing="0" cellpadding="0" style="max-width:640px;width:100%;background-color:#FFFFFF;border-radius:10px;overflow:hidden;border:1px solid #CBD5E1;">
          <tr>
            <td style="background-color:#4C4256;padding:18px 24px;">
              <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#A0DDCF;font-weight:700;">INTERNAL KEITH IT ONLY &mdash; DO NOT FORWARD EXTERNALLY</div>
              <h1 style="margin:6px 0 0 0;font-size:19px;color:#FFFFFF;font-weight:700;">New Hire Credentials Card: $nameEsc</h1>
              <div style="margin-top:4px;font-size:12px;color:#E5E7EB;">Handoff ID: $hidEsc &middot; Account synced in Entra ID</div>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 24px;">
              <table role="presentation" width="100%" cellspacing="0" cellpadding="8" style="border-collapse:collapse;border:1px solid #CBD5E1;font-size:13px;">
                <tr style="background-color:#F8FAFC;"><td width="36%" style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Employee Name</td><td style="border-bottom:1px solid #E2E8F0;">$nameEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">KEITH Email / UPN</td><td style="border-bottom:1px solid #E2E8F0;font-weight:700;font-family:Consolas,monospace;">$emailEsc</td></tr>
                <tr style="background-color:#FFF7F5;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Temporary Password</td><td style="border-bottom:1px solid #E2E8F0;font-weight:700;font-family:Consolas,monospace;color:#991B1B;">$passEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Account / OU Target</td><td style="border-bottom:1px solid #E2E8F0;">$acctEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Title &amp; Department</td><td style="border-bottom:1px solid #E2E8F0;">$titleEsc &middot; $deptEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Office &amp; Start Date</td><td style="border-bottom:1px solid #E2E8F0;">$locEsc &middot; Start: <strong>$startEsc</strong></td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Supervisor</td><td style="border-bottom:1px solid #E2E8F0;">$supEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Requested License Bundle</td><td style="border-bottom:1px solid #E2E8F0;">$licEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Teams Phone / Cell</td><td style="border-bottom:1px solid #E2E8F0;">Teams: $teamsEsc &middot; Cell: $cellEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;">No MFA Staging Group</td><td>$noMfaEsc</td></tr>
              </table>
              $mobileRowsHtml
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

function Build-UrgentLicensePurchaseEmailHtml {
    param(
        [string]$HandoffId,
        [string]$EmployeeName,
        [string]$AssignedEmail,
        [string]$Title,
        [string]$Department,
        [string]$Office,
        [string]$StartDate,
        [string]$LicenseLabel,
        [string[]]$MissingSkus,
        [string]$WatcherTaskName
    )
    $nameEsc  = ConvertTo-HtmlSafe $EmployeeName
    $emailEsc = ConvertTo-HtmlSafe $AssignedEmail
    $titleEsc = ConvertTo-HtmlSafe $Title
    $deptEsc  = ConvertTo-HtmlSafe $Department
    $locEsc   = ConvertTo-HtmlSafe $Office
    $startEsc = ConvertTo-HtmlSafe $StartDate
    $licEsc   = ConvertTo-HtmlSafe $LicenseLabel
    $hidEsc   = ConvertTo-HtmlSafe $HandoffId
    $taskEsc  = ConvertTo-HtmlSafe $WatcherTaskName
    $skuItems = ($MissingSkus | ForEach-Object { "<li style='margin-bottom:4px;'><strong>$(ConvertTo-HtmlSafe $_)</strong></li>" }) -join "`r`n"

    return @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="color-scheme" content="light" />
<title>[URGENT] M365 License Purchase Required - $nameEsc</title>
</head>
<body style="margin:0;padding:0;background-color:#F4F6F8;font-family:'Segoe UI',Arial,sans-serif;color:#111827;">
  <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="background-color:#F4F6F8;padding:24px 12px;">
    <tr>
      <td align="center">
        <table role="presentation" width="660" cellspacing="0" cellpadding="0" style="max-width:660px;width:100%;background-color:#FFFFFF;border-radius:10px;overflow:hidden;border:1px solid #D1D5DB;">
          <tr>
            <td style="background-color:#991B1B;padding:20px 24px;">
              <div style="font-size:11px;letter-spacing:1.2px;text-transform:uppercase;color:#FECACA;font-weight:700;">URGENT ACTION REQUIRED &mdash; KEITH M365 LICENSE PROCUREMENT</div>
              <h1 style="margin:6px 0 0 0;font-size:20px;color:#FFFFFF;font-weight:700;">M365 License Purchase Needed: $nameEsc</h1>
              <div style="margin-top:4px;font-size:12px;color:#FEE2E2;">Handoff ID: $hidEsc &middot; Start Date: $startEsc</div>
            </td>
          </tr>
          <tr>
            <td style="padding:20px 24px;">
              <div style="border-left:6px solid #FC8473;background-color:#FFF7F5;padding:14px 16px;border-radius:4px;margin-bottom:18px;">
                <div style="font-size:14px;font-weight:700;color:#991B1B;margin-bottom:8px;">Requested License Seat(s) Out of Stock in KEITH Tenant</div>
                <p style="margin:0 0 8px 0;font-size:13px;line-height:20px;color:#1F2937;">
                  Dynamic Quest &mdash; please purchase and add the following Microsoft 365 license(s) to the KEITH tenant immediately so automated onboarding can resume for <strong>$nameEsc</strong> (<code>$emailEsc</code>):
                </p>
                <ul style="margin:0;padding-left:20px;font-size:13px;color:#111827;">
                  $skuItems
                </ul>
              </div>
              <table role="presentation" width="100%" cellspacing="0" cellpadding="8" style="border-collapse:collapse;border:1px solid #CBD5E1;font-size:13px;margin-bottom:16px;">
                <tr style="background-color:#F8FAFC;"><td width="35%" style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">New Hire</td><td style="border-bottom:1px solid #E2E8F0;">$nameEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">KEITH Email / UPN</td><td style="border-bottom:1px solid #E2E8F0;font-weight:700;">$emailEsc</td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Title &amp; Department</td><td style="border-bottom:1px solid #E2E8F0;">$titleEsc &middot; $deptEsc</td></tr>
                <tr><td style="font-weight:700;color:#4C4256;border-bottom:1px solid #E2E8F0;">Location &amp; Start Date</td><td style="border-bottom:1px solid #E2E8F0;">$locEsc &middot; <strong>$startEsc</strong></td></tr>
                <tr style="background-color:#F8FAFC;"><td style="font-weight:700;color:#4C4256;">License Bundle</td><td>$licEsc</td></tr>
              </table>
              <div style="border-left:4px solid #327864;background-color:#F2F8F6;padding:12px 14px;border-radius:4px;font-size:12px;color:#1F2937;">
                <strong>Automated Resume Active:</strong> KEITH-DC01 watcher task <code>$taskEsc</code> checks tenant SKU availability every 5 minutes. As soon as the seat is added to the tenant (or assigned to $emailEsc), KEITH-DC01 will automatically complete license assignment, Calendar Reviewer permission, Teams Phone assignment, group memberships, and send the final Dynamic Quest onboarding checklist.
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

function Add-VerifiedOutputToDqHtml {
    param(
        [string]$BaseHtml,
        [string]$HandoffId,
        [string]$FinalState,
        [object[]]$Steps
    )
    $rows = New-Object 'System.Collections.Generic.List[string]'
    foreach ($st in $Steps) {
        $badgeBg = switch ([string]$st.status) {
            'completed' { '#327864' }
            'warning'   { '#D97706' }
            'failed'    { '#991B1B' }
            'skipped'   { '#536E83' }
            default     { '#4C4256' }
        }
        $statusLabel = ([string]$st.status).ToUpperInvariant()
        $lblEsc = ConvertTo-HtmlSafe ([string]$st.label)
        $detEsc = ConvertTo-HtmlSafe ([string]$st.detail)
        $rows.Add("<tr><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;font-weight:700;color:#4C4256;'>$lblEsc</td><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;white-space:nowrap;'><span style='display:inline-block;padding:2px 8px;border-radius:10px;background-color:$badgeBg;color:#FFFFFF;font-size:10px;font-weight:700;'>$statusLabel</span></td><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;color:#1F2937;'>$detEsc</td></tr>")
    }

    $verifiedSection = @"
              <!-- KEITH-DC01 Verified Provisioning Output -->
              <div style="margin-top:18px;border:1px solid #CBD5E1;border-radius:6px;overflow:hidden;background-color:#FFFFFF;">
                <div style="background-color:#4C4256;color:#FFFFFF;padding:10px 14px;font-size:13px;font-weight:700;">
                  KEITH-DC01 Verified Provisioning Output &mdash; $(ConvertTo-HtmlSafe $FinalState) (Handoff $(ConvertTo-HtmlSafe $HandoffId))
                </div>
                <table role="presentation" width="100%" cellspacing="0" cellpadding="0" style="border-collapse:collapse;font-size:12px;">
                  <tr style="background-color:#F8FAFC;color:#4C4256;">
                    <th align="left" style="padding:7px 10px;border-bottom:1px solid #CBD5E1;">Stage</th>
                    <th align="left" style="padding:7px 10px;border-bottom:1px solid #CBD5E1;">Result</th>
                    <th align="left" style="padding:7px 10px;border-bottom:1px solid #CBD5E1;">Verified Detail</th>
                  </tr>
                  $($rows -join "`r`n")
                </table>
              </div>
"@

    if ([string]::IsNullOrWhiteSpace($BaseHtml)) {
        return "<!DOCTYPE html><html lang='en'><head><meta charset='UTF-8' /></head><body style='font-family:Segoe UI,Arial,sans-serif;'>$verifiedSection</body></html>"
    }

    # Inject inside the main card if possible, else immediately before </body>
    if ($BaseHtml -match '(?is)</td>\s*</tr>\s*</table>\s*</td>\s*</tr>\s*</table>\s*</body>') {
        return [regex]::Replace($BaseHtml, '(?is)(</td>\s*</tr>\s*</table>\s*</td>\s*</tr>\s*</table>\s*</body>)', "$verifiedSection`r`n`$1", 1)
    }
    if ($BaseHtml -match '(?is)</body>') {
        return [regex]::Replace($BaseHtml, '(?is)</body>', "<div style='max-width:680px;margin:0 auto 24px auto;'>$verifiedSection</div></body>", 1)
    }
    return "$BaseHtml`r`n$verifiedSection"
}

# ==============================================================================
#  Load Job Payload & Initialize Live Job State + Transcript
# ==============================================================================

if (-not (Test-Path -LiteralPath $script:LogDir)) {
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null
}
if (-not (Test-Path -LiteralPath $JobFile -PathType Leaf)) {
    throw "JobFile not found: $JobFile"
}

$jobRaw = [System.IO.File]::ReadAllText($JobFile, [System.Text.Encoding]::UTF8)
$payload = $jobRaw | ConvertFrom-Json

$handoffId = Get-FirstNonEmptyString @($payload.handoffId)
if ([string]::IsNullOrWhiteSpace($handoffId)) {
    $handoffId = "KEITH-OB-$(Get-Date -Format 'yyyyMMddHHmmss')"
}
$safeHandoffId = ($handoffId -replace '[^a-zA-Z0-9\-_]', '')
$jobStatusPath = Join-Path $script:LogDir "onboard-job-$safeHandoffId.json"
$transcriptPath = Join-Path $script:LogDir "onboard-transcript-$safeHandoffId.log"

$transcriptStarted = $false
try {
    Start-Transcript -Path $transcriptPath -Append -ErrorAction Stop | Out-Null
    $transcriptStarted = $true
} catch {}

# Map payload fields defensively from both top-level and hrData/itData
$hrData = $payload.hrData
$itData = $payload.itData

$firstName          = Get-FirstNonEmptyString @($payload.firstName, $(if ($hrData) { $hrData.firstName } else { $null }))
$middleName         = Get-FirstNonEmptyString @($payload.middleName, $(if ($hrData) { $hrData.middleName } else { $null }))
$lastName           = Get-FirstNonEmptyString @($payload.lastName, $(if ($hrData) { $hrData.lastName } else { $null }))
$employeeName       = Get-FirstNonEmptyString @($payload.employeeName, "$firstName $lastName".Trim())
$assignedEmail      = Get-FirstNonEmptyString @($payload.assignedEmail, $(if ($itData) { $itData.email } else { $null }))
$alias              = Get-FirstNonEmptyString @($payload.alias, $(if ($itData) { $itData.alias } else { $null }), $(if ($assignedEmail -and $assignedEmail.Contains('@')) { ($assignedEmail -split '@')[0] } else { $null }))
$title              = Get-FirstNonEmptyString @($payload.title, $(if ($hrData) { $hrData.professionalTitle } else { $null }))
$department         = Get-FirstNonEmptyString @($payload.department, $(if ($hrData) { $hrData.department } else { $null }))
$office             = Get-FirstNonEmptyString @($payload.location, $(if ($hrData) { $hrData.location } else { $null }))
if (-not [string]::IsNullOrWhiteSpace($office)) {
    $office = switch ($office.Trim().ToLower()) {
        'corporate office' { 'Pompano Beach' }
        'pompano'          { 'Pompano Beach' }
        'pompano beach'    { 'Pompano Beach' }
        'west palm'        { 'West Palm Beach' }
        'west palm beach'  { 'West Palm Beach' }
        'port st. lucie'   { 'Port Saint Lucie' }
        'port saint lucie' { 'Port Saint Lucie' }
        'miami'            { 'Miami' }
        'orlando'          { 'Orlando' }
        'remote'           { 'Remote' }
        default            { $office.Trim() }
    }
}
$startDate          = Get-FirstNonEmptyString @($payload.startDate, $(if ($hrData) { $hrData.startDate } else { $null }))
$certificationsLine = Get-FirstNonEmptyString @($payload.certificationsLine)
$supervisorName     = Get-FirstNonEmptyString @($payload.supervisorName, $(if ($hrData) { $hrData.supervisorName } else { $null }), $(if ($hrData) { $hrData.supervisorOtherText } else { $null }))
$supervisorAlias    = Get-FirstNonEmptyString @($payload.supervisorAlias, $(if ($hrData) { $hrData.supervisorAlias } else { $null }))
$supervisorEmail    = Get-FirstNonEmptyString @($payload.supervisorEmail, $(if ($hrData) { $hrData.supervisorEmail } else { $null }))

$provideComputer    = Get-FirstNonEmptyString @($payload.provideComputer, $(if ($hrData) { $hrData.provideComputer } else { $null }), 'Yes')
$isNoComputer       = ($provideComputer.Trim() -ieq 'No')

$excludeFromKb4     = $false
if ($null -ne $payload.excludeFromKnowBe4) { $excludeFromKb4 = [bool]$payload.excludeFromKnowBe4 }
elseif ($hrData -and $null -ne $hrData.excludeFromKnowBe4) { $excludeFromKb4 = [bool]$hrData.excludeFromKnowBe4 }
if ($isNoComputer) { $excludeFromKb4 = $true }

$rawLicenseBundle   = Get-FirstNonEmptyString @($payload.licenseBundle, $(if ($itData) { $itData.licenseBundle } else { $null }), 'StandardAndPhone')
$licenseBundle      = Resolve-NormalizedLicenseBundle -RawBundle $rawLicenseBundle
$licenseLabel       = Get-LicenseBundleDisplayLabel -NormalizedBundle $licenseBundle
$isCloudOnly        = ($isNoComputer -or ($licenseBundle -eq 'BusinessBasic'))

$forceDqLicense     = $false
if ($null -ne $payload.forceDqLicensePurchase) { $forceDqLicense = [bool]$payload.forceDqLicensePurchase }
elseif ($itData -and $null -ne $itData.forceDqLicensePurchase) { $forceDqLicense = [bool]$itData.forceDqLicensePurchase }

$teamsPhoneRaw      = Get-FirstNonEmptyString @($payload.teamsPhoneNumber, $(if ($itData) { $itData.teamsPhoneNumber } else { $null }))
$tempPassword       = Get-FirstNonEmptyString @($payload.tempPassword, $(if ($itData) { $itData.tempPassword } else { $null }))

$addToNoMfaGroup    = $true
if ($null -ne $payload.addToNoMfaGroup) { $addToNoMfaGroup = [bool]$payload.addToNoMfaGroup }
elseif ($itData -and $null -ne $itData.addToNoMfaGroup) { $addToNoMfaGroup = [bool]$itData.addToNoMfaGroup }
if ($isCloudOnly) { $addToNoMfaGroup = $false }

$mobileDevices = @()
if ($null -ne $payload.mobileDevices) { $mobileDevices = @($payload.mobileDevices) }
elseif ($itData -and $null -ne $itData.mobileDevices) { $mobileDevices = @($itData.mobileDevices) }

# Signature Cell Phone ONLY (writes to AD/Entra MobilePhone -> CodeTwo {Mobile} signature line)
$mobilePhone = Get-FirstNonEmptyString @($payload.cellPhone, $(if ($itData) { $itData.cellPhone } else { $null }))

$m365Groups = New-Object 'System.Collections.Generic.List[string]'
$rawM365 = if ($null -ne $payload.m365Groups) { @($payload.m365Groups) } elseif ($null -ne $payload.m365GroupsFinal) { @($payload.m365GroupsFinal) } elseif ($hrData -and $null -ne $hrData.m365Groups) { @($hrData.m365Groups) } else { @() }
foreach ($g in $rawM365) {
    $gs = ([string]$g).Trim()
    if ($gs -ieq 'Corporate Remote') { $gs = 'Corporate Office Remote' }
    if (-not [string]::IsNullOrWhiteSpace($gs) -and -not ($m365Groups | Where-Object { $_ -ieq $gs })) {
        $m365Groups.Add($gs)
    }
}

$distributionLists = New-Object 'System.Collections.Generic.List[string]'
$rawDls = if ($null -ne $payload.distributionLists) { @($payload.distributionLists) } elseif ($null -ne $payload.distributionListsFinal) { @($payload.distributionListsFinal) } elseif ($hrData -and $null -ne $hrData.distributionLists) { @($hrData.distributionLists) } else { @() }
foreach ($d in $rawDls) {
    $ds = ([string]$d).Trim()
    if (-not [string]::IsNullOrWhiteSpace($ds) -and -not ($distributionLists | Where-Object { $_ -ieq $ds })) {
        $distributionLists.Add($ds)
    }
}

$sharedMailboxes = New-Object 'System.Collections.Generic.List[string]'
$rawShared = if ($null -ne $payload.sharedMailboxes) { @($payload.sharedMailboxes) } elseif ($null -ne $payload.sharedMailboxesFinal) { @($payload.sharedMailboxesFinal) } elseif ($itData -and $null -ne $itData.sharedMailboxes) { @($itData.sharedMailboxes) } elseif ($hrData -and $null -ne $hrData.sharedMailboxes) { @($hrData.sharedMailboxes) } else { @() }
foreach ($sm in $rawShared) {
    $sms = if ($sm -is [string]) { $sm.Trim() } elseif ($null -ne $sm) { Get-FirstNonEmptyString @($sm.email, $sm.identity, $sm.name) } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($sms) -and -not ($sharedMailboxes | Where-Object { $_ -ieq $sms })) {
        $sharedMailboxes.Add($sms)
    }
}

$dqEmailHtml    = Get-FirstNonEmptyString @($payload.dqEmailHtml)
$initialLogList = New-Object 'System.Collections.Generic.List[string]'
if ($null -ne $payload.initialLog) {
    foreach ($l in @($payload.initialLog)) {
        if (-not [string]::IsNullOrWhiteSpace([string]$l)) { $initialLogList.Add([string]$l) }
    }
}

# Build / hydrate live job state object
$startedAtIso = (Get-Date).ToUniversalTime().ToString('o')
$steps = @(
    [ordered]@{ key = 'account';     label = 'AD / Cloud Account';              status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'sync_nomfa';  label = 'Entra Sync & No MFA';             status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'licenses';    label = 'M365 Licenses';                   status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'calendar';    label = 'Calendar Reviewer';               status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'teams_phone'; label = 'Teams Phone';                     status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'groups';      label = 'Groups, DLs & Shared Mailboxes';  status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'drive_access'; label = 'Network Drive Access (AD GPO)';        status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'it_data_hub'; label = 'IT Data Hub (Firebase) Sync & Verify'; status = 'pending'; detail = 'Queued' }
    [ordered]@{ key = 'finalize';    label = 'Audit, DQ Email & Cache Refresh'; status = 'pending'; detail = 'Queued' }
)

if ($ResumeAfterLicense -and (Test-Path -LiteralPath $jobStatusPath -PathType Leaf)) {
    try {
        $prevJob = ([System.IO.File]::ReadAllText($jobStatusPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
        if ($prevJob.startedAt) { $startedAtIso = [string]$prevJob.startedAt }
        if ($prevJob.log) {
            $initialLogList.Clear()
            foreach ($pl in @($prevJob.log)) {
                if (-not [string]::IsNullOrWhiteSpace([string]$pl)) { $initialLogList.Add([string]$pl) }
            }
        }
        if ($prevJob.steps) {
            foreach ($ps in @($prevJob.steps)) {
                $matchStep = $steps | Where-Object { $_.key -eq [string]$ps.key } | Select-Object -First 1
                if ($matchStep -and ([string]$ps.status -eq 'completed' -or [string]$ps.status -eq 'skipped')) {
                    $matchStep.status = [string]$ps.status
                    $matchStep.detail = [string]$ps.detail
                }
            }
        }
    } catch {}
}

$script:JobState = [ordered]@{
    handoffId     = $handoffId
    employeeName  = $employeeName
    assignedEmail = $assignedEmail
    licenseBundle = $licenseBundle
    state         = 'Running'
    currentStage  = if ($ResumeAfterLicense) { 'Resuming after license availability check' } else { 'Initializing KEITH-DC01 provisioning engine' }
    startedAt     = $startedAtIso
    updatedAt     = (Get-Date).ToUniversalTime().ToString('o')
    completedAt   = $null
    steps         = $steps
    log           = @($initialLogList.ToArray())
}
$script:LogBuffer   = $initialLogList
$script:HasWarnings = $false
$script:CurrentKey  = 'account'

function Save-JobStatus {
    $script:JobState.updatedAt = (Get-Date).ToUniversalTime().ToString('o')
    $script:JobState.log       = @($script:LogBuffer.ToArray())
    $json = ConvertTo-Json -InputObject $script:JobState -Depth 10
    Write-AtomicUtf8File -Path $jobStatusPath -Content $json
}

function Add-ProvisionLog {
    param([string]$Message)
    $ts = (Get-Date).ToString('HH:mm:ss')
    $line = "[$ts] $Message"
    $script:LogBuffer.Add($line)
    Write-Output $line
    Save-JobStatus
}

function Invoke-KeithSafeDeltaSync {
    param([string]$ContextLabel = 'Step 1')
    try {
        Import-Module ADSync -ErrorAction SilentlyContinue
        if (Get-Command Get-ADSyncConnectorRunStatus -ErrorAction SilentlyContinue) {
            $activeRuns = @(Get-ADSyncConnectorRunStatus -ErrorAction SilentlyContinue)
            if ($activeRuns.Count -gt 0) {
                Add-ProvisionLog "[$ContextLabel] Entra Connect sync cycle is already running; waiting for cloud export to finish."
                return
            }
        }
        if (-not (Get-Command Start-ADSyncSyncCycle -ErrorAction SilentlyContinue)) {
            Add-ProvisionLog "[$ContextLabel] ADSync module not available on host; waiting for scheduled Entra Connect sync."
            return
        }
        Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop | Out-Null
        Add-ProvisionLog "[$ContextLabel] Triggered Start-ADSyncSyncCycle -PolicyType Delta."
    }
    catch {
        $singleLine = (([string]$_.Exception.Message) -replace '[\r\n]+', ' ').Trim()
        if ($singleLine -match '(?i)already\s+running|sync\s+cycle.*busy|connector.*running') {
            Add-ProvisionLog "[$ContextLabel] Entra Connect sync cycle is already running; waiting for cloud export to finish."
        }
        else {
            Add-ProvisionLog "[$ContextLabel] Entra Connect delta sync note: $singleLine"
        }
    }
}

function Set-StepState {
    param(
        [Parameter(Mandatory)][string]$Key,
        [Parameter(Mandatory)][ValidateSet('pending', 'running', 'completed', 'warning', 'skipped', 'failed')][string]$Status,
        [Parameter(Mandatory)][string]$Detail,
        [string]$CurrentStage = ''
    )
    $script:CurrentKey = $Key
    $st = $script:JobState.steps | Where-Object { $_.key -eq $Key } | Select-Object -First 1
    if ($st) {
        $st.status = $Status
        $st.detail = $Detail
    }
    if (-not [string]::IsNullOrWhiteSpace($CurrentStage)) {
        $script:JobState.currentStage = $CurrentStage
    }
    if ($Status -eq 'warning') {
        $script:HasWarnings = $true
    }
    Save-JobStatus
}

Save-JobStatus

# ==============================================================================
#  Main Provisioning Execution
# ==============================================================================

$mgConnected    = $false
$exoConnected   = $false
$teamsConnected = $false
$watcherTaskName = "KEITH_Onboard_WaitLicense_$($alias -replace '[^a-zA-Z0-9_\-]', '')"

try {
    if ([string]::IsNullOrWhiteSpace($assignedEmail) -or [string]::IsNullOrWhiteSpace($alias)) {
        throw "Missing assignedEmail or alias in job payload ($JobFile)."
    }

    Add-ProvisionLog "Starting KEITH Portal Provisioning for $employeeName ($assignedEmail) | Bundle=$licenseBundle | ResumeAfterLicense=$($ResumeAfterLicense.IsPresent)"

    # Load certificate parameters from C:\PS\KeithScriptCert.XML
    $clientId   = $script:DefaultClientId
    $tenantId   = $script:DefaultTenantId
    $thumbprint = $script:DefaultThumbprint
    $orgDomain  = $script:DefaultOrgDomain

    if (Test-Path -LiteralPath $script:CertXmlPath -PathType Leaf) {
        $certCfg = Import-Clixml -Path $script:CertXmlPath -ErrorAction Stop
        if ($certCfg.clientID)     { $clientId   = ([string]$certCfg.clientID).Trim() }
        if ($certCfg.tenantID)     { $tenantId   = ([string]$certCfg.tenantID).Trim() }
        if ($certCfg.thumbprint)   { $thumbprint = ([string]$certCfg.thumbprint).Trim().ToUpperInvariant() }
        if ($certCfg.organization) { $orgDomain  = ([string]$certCfg.organization).Trim() }
        Add-ProvisionLog "[Auth] Loaded KeithScriptCert.XML (ClientId=$clientId, Thumbprint=$thumbprint)."
    }
    else {
        Add-ProvisionLog "[Auth] KeithScriptCert.XML not found; using default KEITH certificate configuration ($thumbprint)."
    }

    # Connect Microsoft Graph
    $mgConnectParams = @{
        ClientId              = $clientId
        TenantId              = $tenantId
        CertificateThumbprint = $thumbprint
        ErrorAction           = 'Stop'
    }
    $mgCmd = Get-Command Connect-MgGraph -ErrorAction Stop
    if ($mgCmd.Parameters.ContainsKey('NoWelcome')) {
        $mgConnectParams['NoWelcome'] = $true
    }
    Connect-MgGraph @mgConnectParams | Out-Null
    $mgConnected = $true
    Add-ProvisionLog '[Auth] Connected to Microsoft Graph via certificate.'

    # Connect Exchange Online (non-fatal until EXO steps if transient, try primary then fallback domain)
    try {
        Connect-ExchangeOnline -CertificateThumbprint $thumbprint -AppId $clientId -Organization $orgDomain -ShowBanner:$false -ErrorAction Stop | Out-Null
        $exoConnected = $true
        Add-ProvisionLog "[Auth] Connected to Exchange Online ($orgDomain)."
    }
    catch {
        try {
            Connect-ExchangeOnline -CertificateThumbprint $thumbprint -AppId $clientId -Organization 'keithteam.com' -ShowBanner:$false -ErrorAction Stop | Out-Null
            $exoConnected = $true
            Add-ProvisionLog '[Auth] Connected to Exchange Online (keithteam.com).'
        }
        catch {
            $script:HasWarnings = $true
            Add-ProvisionLog "[Auth] WARNING: Connect-ExchangeOnline failed: $($_.Exception.Message)"
        }
    }

    # Connect Microsoft Teams (required when StandardAndPhone + Teams phone number selected)
    $needsTeams = ($licenseBundle -eq 'StandardAndPhone') -and (-not [string]::IsNullOrWhiteSpace($teamsPhoneRaw))
    if ($needsTeams) {
        try {
            Connect-MicrosoftTeams -CertificateThumbprint $thumbprint -ApplicationId $clientId -TenantId $tenantId -ErrorAction Stop | Out-Null
            $teamsConnected = $true
            Add-ProvisionLog '[Auth] Connected to Microsoft Teams.'
        }
        catch {
            $script:HasWarnings = $true
            Add-ProvisionLog "[Auth] WARNING: Connect-MicrosoftTeams failed: $($_.Exception.Message)"
        }
    }

    # ==========================================================================
    #  STEP 1: Account Creation (Skipped on -ResumeAfterLicense)
    # ==========================================================================
    $targetAccountSummary = if ($isCloudOnly) {
        if ($isNoComputer) { 'Entra ID Cloud-Only Account (No KEITH Computer / No AD / No Duo)' }
        else { 'Entra ID Cloud-Only Account' }
    } elseif ($excludeFromKb4) {
        $script:Kb4ExclusionUsersOu
    } else {
        $script:StandardUsersOu
    }

    if ($ResumeAfterLicense) {
        $acctStep = $script:JobState.steps | Where-Object { $_.key -eq 'account' } | Select-Object -First 1
        if (-not $acctStep -or $acctStep.status -ne 'completed') {
            Set-StepState -Key 'account' -Status 'skipped' -Detail 'Skipped on license watcher resume (-ResumeAfterLicense).' -CurrentStage 'Resuming from license check'
        }
        Add-ProvisionLog '[Step 1] Skipped account creation (-ResumeAfterLicense).'
    }
    else {
        Set-StepState -Key 'account' -Status 'running' -Detail "Provisioning $targetAccountSummary" -CurrentStage 'Step 1: Creating user account'

        if (-not $isCloudOnly) {
            Import-Module ActiveDirectory -ErrorAction Stop
            $targetOu = if ($excludeFromKb4) { $script:Kb4ExclusionUsersOu } else { $script:StandardUsersOu }
            $managerDn = Resolve-AdManagerDn -SupervisorEmail $supervisorEmail -SupervisorAlias $supervisorAlias -SupervisorName $supervisorName
            if ($managerDn) {
                Add-ProvisionLog "[Step 1] Resolved AD Manager DN: $managerDn"
            }
            elseif ($supervisorName -or $supervisorEmail) {
                $script:HasWarnings = $true
                Add-ProvisionLog "[Step 1] WARNING: Could not resolve AD Manager for '$supervisorName' ($supervisorEmail)."
            }

            $safeAliasFilter = $alias.Replace("'", "''")
            $safeEmailFilter = $assignedEmail.Replace("'", "''")
            $existingAd = Get-ADUser -Filter "SamAccountName -eq '$safeAliasFilter' -or UserPrincipalName -eq '$safeEmailFilter'" -ErrorAction SilentlyContinue | Select-Object -First 1

            if (-not $existingAd) {
                if ([string]::IsNullOrWhiteSpace($tempPassword)) {
                    throw 'Temporary password is required to create a new AD account.'
                }
                $secPass = ConvertTo-SecureString $tempPassword -AsPlainText -Force
                $newParams = @{
                    Name                  = $employeeName
                    DisplayName           = $employeeName
                    GivenName             = $firstName
                    Surname               = $lastName
                    Company               = 'KEITH'
                    UserPrincipalName     = $assignedEmail
                    SamAccountName        = $alias
                    EmailAddress          = $assignedEmail
                    Path                  = $targetOu
                    AccountPassword       = $secPass
                    PasswordNeverExpires  = $true
                    CannotChangePassword  = $true
                    ChangePasswordAtLogon = $false
                    Enabled               = $true
                    ErrorAction           = 'Stop'
                }
                if (-not [string]::IsNullOrWhiteSpace($title))              { $newParams['Title']       = $title }
                if (-not [string]::IsNullOrWhiteSpace($department))         { $newParams['Department']  = $department }
                # Canonical AD Office normalization for CodeTwo & Teams E911
                if (-not [string]::IsNullOrWhiteSpace($office)) {
                    $office = switch ($office.Trim().ToLower()) {
                        'corporate office' { 'Pompano Beach' }
                        'pompano'          { 'Pompano Beach' }
                        'pompano beach'    { 'Pompano Beach' }
                        'west palm'        { 'West Palm Beach' }
                        'west palm beach'  { 'West Palm Beach' }
                        'port st. lucie'   { 'Port Saint Lucie' }
                        'port saint lucie' { 'Port Saint Lucie' }
                        'miami'            { 'Miami' }
                        'orlando'          { 'Orlando' }
                        'remote'           { 'Remote' }
                        default            { $office.Trim() }
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($office))             { $newParams['Office']      = $office }
                if (-not [string]::IsNullOrWhiteSpace($managerDn))          { $newParams['Manager']     = $managerDn }
                if (-not [string]::IsNullOrWhiteSpace($certificationsLine)) { $newParams['Fax']         = $certificationsLine }
                if (-not [string]::IsNullOrWhiteSpace($mobilePhone))        { $newParams['MobilePhone'] = $mobilePhone }

                New-ADUser @newParams
                Add-ProvisionLog "[Step 1] Created on-prem AD user '$alias' ($assignedEmail) in $targetOu (PasswordNeverExpires=True, CannotChangePassword=True)."
                if (Test-Path -LiteralPath "C:\PS\Keith-CredentialVault.ps1") {
                    try {
                        . "C:\PS\Keith-CredentialVault.ps1"
                        Save-KeithVaultPassword -Alias $alias -SamAccountName $alias -PlainPassword $tempPassword -UpdatedBy "OnboardingEngine" -Source "OnboardingAutoVault" | Out-Null
                        Add-ProvisionLog "[Step 1] Encrypted & vaulted initial password in DPAPI store for future Temp Leave restore."
                    } catch {
                        Add-ProvisionLog "[Step 1] Vault auto-save warning (non-fatal): $($_.Exception.Message)"
                    }
                }
            }
            else {
                $setParams = @{
                    Identity              = $existingAd.DistinguishedName
                    DisplayName           = $employeeName
                    GivenName             = $firstName
                    Surname               = $lastName
                    Company               = 'KEITH'
                    EmailAddress          = $assignedEmail
                    PasswordNeverExpires  = $true
                    CannotChangePassword  = $true
                    ChangePasswordAtLogon = $false
                    Enabled               = $true
                    ErrorAction           = 'Stop'
                }
                if (-not [string]::IsNullOrWhiteSpace($title))              { $setParams['Title']       = $title }
                if (-not [string]::IsNullOrWhiteSpace($department))         { $setParams['Department']  = $department }
                # Canonical AD Office normalization for CodeTwo & Teams E911
                if (-not [string]::IsNullOrWhiteSpace($office)) {
                    $office = switch ($office.Trim().ToLower()) {
                        'corporate office' { 'Pompano Beach' }
                        'pompano'          { 'Pompano Beach' }
                        'pompano beach'    { 'Pompano Beach' }
                        'west palm'        { 'West Palm Beach' }
                        'west palm beach'  { 'West Palm Beach' }
                        'port st. lucie'   { 'Port Saint Lucie' }
                        'port saint lucie' { 'Port Saint Lucie' }
                        'miami'            { 'Miami' }
                        'orlando'          { 'Orlando' }
                        'remote'           { 'Remote' }
                        default            { $office.Trim() }
                    }
                }
                if (-not [string]::IsNullOrWhiteSpace($office))             { $setParams['Office']      = $office }
                if (-not [string]::IsNullOrWhiteSpace($managerDn))          { $setParams['Manager']     = $managerDn }
                if (-not [string]::IsNullOrWhiteSpace($certificationsLine)) { $setParams['Fax']         = $certificationsLine }
                if (-not [string]::IsNullOrWhiteSpace($mobilePhone))        { $setParams['MobilePhone'] = $mobilePhone }

                Set-ADUser @setParams
                Add-ProvisionLog "[Step 1] Updated existing AD user '$alias' ($($existingAd.DistinguishedName))."
            }

            # Add to DUO Users
            try {
                Add-ADGroupMember -Identity $script:DuoUsersGroupName -Members $alias -ErrorAction Stop
                Add-ProvisionLog "[Step 1] Added '$alias' to AD group '$($script:DuoUsersGroupName)'."
            }
            catch {
                if ($_.Exception.Message -match '(?i)already a member') {
                    Add-ProvisionLog "[Step 1] '$alias' is already a member of '$($script:DuoUsersGroupName)'."
                }
                else {
                    $script:HasWarnings = $true
                    Add-ProvisionLog "[Step 1] WARNING adding '$alias' to '$($script:DuoUsersGroupName)': $($_.Exception.Message)"
                }
            }

            # Trigger Entra Connect Delta Sync (safe check avoids overlapping an active sync cycle)
            Invoke-KeithSafeDeltaSync -ContextLabel 'Step 1'

            Set-StepState -Key 'account' -Status 'completed' -Detail "AD account '$alias' provisioned in $targetOu + DUO Users + Delta Sync."
        }
        else {
            # BusinessBasic -> Cloud-Only Entra ID user
            $existingCloud = $null
            try { $existingCloud = Get-MgUser -UserId $assignedEmail -ErrorAction SilentlyContinue } catch {}

            if (-not $existingCloud) {
                if ([string]::IsNullOrWhiteSpace($tempPassword)) {
                    throw 'Temporary password is required to create a new Cloud-Only Entra user.'
                }
                $newMgParams = @{
                    AccountEnabled    = $true
                    DisplayName       = $employeeName
                    GivenName         = $firstName
                    Surname           = $lastName
                    MailNickname      = $alias
                    UserPrincipalName = $assignedEmail
                    CompanyName       = 'KEITH'
                    UsageLocation     = 'US'
                    PasswordPolicies  = 'DisablePasswordExpiration'
                    PasswordProfile   = @{
                        Password                      = $tempPassword
                        ForceChangePasswordNextSignIn = $false
                    }
                    ErrorAction       = 'Stop'
                }
                if (-not [string]::IsNullOrWhiteSpace($title))       { $newMgParams['JobTitle']       = $title }
                if (-not [string]::IsNullOrWhiteSpace($department))  { $newMgParams['Department']     = $department }
                if (-not [string]::IsNullOrWhiteSpace($office))             { $newMgParams['OfficeLocation'] = $office }
                if (-not [string]::IsNullOrWhiteSpace($mobilePhone))        { $newMgParams['MobilePhone']    = $mobilePhone }
                if (-not [string]::IsNullOrWhiteSpace($certificationsLine)) { $newMgParams['FaxNumber']      = $certificationsLine }

                $createdCloud = New-MgUser @newMgParams
                Add-ProvisionLog "[Step 1] Created Cloud-Only Entra ID user '$assignedEmail' (Id=$($createdCloud.Id), UsageLocation=US, PasswordPolicies=DisablePasswordExpiration)."
            }
            else {
                $updParams = @{
                    UserId           = $existingCloud.Id
                    DisplayName      = $employeeName
                    UsageLocation    = 'US'
                    PasswordPolicies = 'DisablePasswordExpiration'
                    ErrorAction      = 'Stop'
                }
                if (-not [string]::IsNullOrWhiteSpace($title))       { $updParams['JobTitle']       = $title }
                if (-not [string]::IsNullOrWhiteSpace($department))  { $updParams['Department']     = $department }
                if (-not [string]::IsNullOrWhiteSpace($office))             { $updParams['OfficeLocation'] = $office }
                if (-not [string]::IsNullOrWhiteSpace($mobilePhone))        { $updParams['MobilePhone']    = $mobilePhone }
                if (-not [string]::IsNullOrWhiteSpace($certificationsLine)) { $updParams['FaxNumber']      = $certificationsLine }
                Update-MgUser @updParams
                Add-ProvisionLog "[Step 1] Updated existing Cloud-Only Entra ID user '$assignedEmail' (Id=$($existingCloud.Id))."
            }

            # Cloud-only Entra manager link runs in Step 2 after $mgUser is confirmed indexed in Entra ID

            $cloudDetailReason = if ($isNoComputer) { "No KEITH Computer - Cloud-Only M365 ($licenseBundle), No AD/Duo, KB4 Excluded" } else { $licenseBundle }
            Set-StepState -Key 'account' -Status 'completed' -Detail "Cloud-Only Entra user '$assignedEmail' created ($cloudDetailReason)."
        }
    }

    # ==========================================================================
    #  STEP 2: Entra Sync Wait, Policies, No MFA Staging & IT Credentials Card
    # ==========================================================================
    Set-StepState -Key 'sync_nomfa' -Status 'running' -Detail "Waiting for $assignedEmail in Entra ID..." -CurrentStage 'Step 2: Entra Sync & No MFA Staging'

    $mgUser = $null
    $maxSyncAttempts = 20
    for ($attempt = 1; $attempt -le $maxSyncAttempts; $attempt++) {
        try {
            $mgUser = Get-MgUser -UserId $assignedEmail -ErrorAction Stop
            if ($mgUser -and $mgUser.Id) {
                Add-ProvisionLog "[Step 2] Located Entra ID user '$assignedEmail' (Id=$($mgUser.Id)) on attempt $attempt/$maxSyncAttempts."
                break
            }
        } catch {}

        if ($attempt -eq $maxSyncAttempts) {
            throw "Entra ID user '$assignedEmail' was not found after $maxSyncAttempts polling attempts."
        }

        if (($attempt -eq 5 -or $attempt -eq 10) -and (-not $isCloudOnly)) {
            Invoke-KeithSafeDeltaSync -ContextLabel "Step 2 (attempt $attempt/$maxSyncAttempts)"
        }

        Set-StepState -Key 'sync_nomfa' -Status 'running' -Detail "Waiting for Entra ID sync (attempt $attempt/$maxSyncAttempts)..."
        Start-Sleep -Seconds 30
    }

    # Set UsageLocation = US and PasswordPolicies = DisablePasswordExpiration
    try {
        Update-MgUser -UserId $mgUser.Id -UsageLocation 'US' -PasswordPolicies 'DisablePasswordExpiration' -ErrorAction Stop
        Add-ProvisionLog "[Step 2] Set UsageLocation='US' and PasswordPolicies='DisablePasswordExpiration'."
    }
    catch {
        $script:HasWarnings = $true
        Add-ProvisionLog "[Step 2] WARNING updating UsageLocation/PasswordPolicies: $($_.Exception.Message)"
    }

    # Link Entra manager for Cloud-Only user after $mgUser is confirmed indexed
    if ($isCloudOnly -and -not $ResumeAfterLicense -and -not [string]::IsNullOrWhiteSpace($supervisorEmail)) {
        $mgrLinked  = $false
        $mgrLastErr = ''
        for ($mTry = 1; $mTry -le 3; $mTry++) {
            try {
                $supMg = Get-MgUser -UserId $supervisorEmail -ErrorAction Stop
                if ($supMg -and $supMg.Id) {
                    $mgrBody = @{ '@odata.id' = "https://graph.microsoft.com/v1.0/users/$($supMg.Id)" } | ConvertTo-Json
                    Invoke-MgGraphRequest -Method PUT -Uri "https://graph.microsoft.com/v1.0/users/$($mgUser.Id)/manager/`$ref" -Body $mgrBody -ContentType 'application/json' -ErrorAction Stop | Out-Null
                    Add-ProvisionLog "[Step 2] Linked Entra manager '$supervisorEmail' for cloud-only user (attempt $mTry/3)."
                    $mgrLinked = $true
                    break
                }
            }
            catch {
                $mgrLastErr = $_.Exception.Message
                if ($mTry -lt 3) { Start-Sleep -Seconds 5 }
            }
        }
        if (-not $mgrLinked) {
            Add-ProvisionLog "[Step 2] Note linking cloud manager '$supervisorEmail': $mgrLastErr"
        }
    }

    # No MFA staging group membership
    $noMfaSummary = if ($isNoComputer) { 'Skipped (No KEITH computer - workstation staging not required)' } elseif ($isCloudOnly) { 'Skipped (Cloud-Only M365 user)' } else { 'Not requested' }
    if ($addToNoMfaGroup) {
        if (Test-IsProtectedNoMfaNonHuman -EmailOrUpn $assignedEmail -Alias $alias -DisplayName $employeeName -UserId $mgUser.Id) {
            $noMfaSummary = 'Blocked by non-human guardrail'
            Add-ProvisionLog "[Step 2] Guardrail skipped adding protected non-human account '$assignedEmail' to No MFA group."
        }
        else {
            try {
                $existingNoMfa = @(Get-MgGroupMember -GroupId $script:NoMfaGroupId -All -ErrorAction Stop)
                $alreadyInNoMfa = $null -ne ($existingNoMfa | Where-Object { $_.Id -eq $mgUser.Id } | Select-Object -First 1)
                if ($alreadyInNoMfa) {
                    $noMfaSummary = 'Already in No MFA staging group'
                    Add-ProvisionLog "[Step 2] '$assignedEmail' is already a member of No MFA ($($script:NoMfaGroupId))."
                }
                else {
                    New-MgGroupMember -GroupId $script:NoMfaGroupId -DirectoryObjectId $mgUser.Id -ErrorAction Stop
                    $noMfaSummary = 'Added to No MFA staging group'
                    Add-ProvisionLog "[Step 2] Added '$assignedEmail' to No MFA staging group ($($script:NoMfaGroupId))."
                }
            }
            catch {
                if ($_.Exception.Message -match '(?i)already exist') {
                    $noMfaSummary = 'Already in No MFA staging group'
                    Add-ProvisionLog "[Step 2] '$assignedEmail' already exists in No MFA staging group."
                }
                else {
                    $script:HasWarnings = $true
                    $noMfaSummary = "Warning: $($_.Exception.Message)"
                    Add-ProvisionLog "[Step 2] WARNING adding to No MFA group: $($_.Exception.Message)"
                }
            }
        }
    }

    # Send Internal IT Credentials Card ONLY to internal KEITH IT (NEVER DQ, NEVER HR)
    if (-not $ResumeAfterLicense) {
        try {
            $credHtml = Build-InternalItCredentialsCardHtml `
                -HandoffId $handoffId `
                -EmployeeName $employeeName `
                -AssignedEmail $assignedEmail `
                -TempPassword $tempPassword `
                -LicenseLabel $licenseLabel `
                -TargetAccountSummary $targetAccountSummary `
                -Title $title `
                -Department $department `
                -Office $office `
                -StartDate $startDate `
                -SupervisorName $supervisorName `
                -MobilePhone $mobilePhone `
                -MobileDevices $mobileDevices `
                -TeamsPhone $teamsPhoneRaw `
                -NoMfaStatus $noMfaSummary

            Send-KeithProvisioningGraphMail `
                -ToAddresses $script:InternalItEmails `
                -CcAddresses @() `
                -Subject "[KEITH Internal IT] Credentials Card - $employeeName ($assignedEmail)" `
                -HtmlBody $credHtml
            Add-ProvisionLog "[Step 2] Sent Internal IT Credentials Card email ONLY to KEITH IT ($($script:InternalItEmails -join ', '))."
        }
        catch {
            $script:HasWarnings = $true
            Add-ProvisionLog "[Step 2] WARNING sending Internal IT Credentials Card email: $($_.Exception.Message)"
        }
    }

    Set-StepState -Key 'sync_nomfa' -Status 'completed' -Detail "Entra ID synced (Id=$($mgUser.Id)); UsageLocation=US; $noMfaSummary."

    # ==========================================================================
    #  STEP 3: M365 License Assignment & Out-of-License Auto-Watcher
    # ==========================================================================
    Set-StepState -Key 'licenses' -Status 'running' -Detail "Checking tenant SKU availability for $licenseBundle..." -CurrentStage 'Step 3: M365 License Assignment'

    $requiredSkuGroups = switch ($licenseBundle) {
        'BusinessBasic' {
            @(
                @{ Label = 'Microsoft 365 Business Basic'; PartNumbers = @('O365_BUSINESS_ESSENTIALS', 'SMB_BUSINESS_ESSENTIALS') }
            )
        }
        'BusinessStandard' {
            @(
                @{ Label = 'Microsoft 365 Business Standard'; PartNumbers = @('O365_BUSINESS_PREMIUM', 'SMB_BUSINESS_PREMIUM') }
            )
        }
        default {
            @(
                @{ Label = 'Microsoft 365 Business Standard'; PartNumbers = @('O365_BUSINESS_PREMIUM', 'SMB_BUSINESS_PREMIUM') }
                @{ Label = 'Microsoft Teams Phone Standard';  PartNumbers = @('MCOEV') }
            )
        }
    }

    $allSkus = @(Get-MgSubscribedSku -All -ErrorAction Stop)
    $currentUserLicenses = @(Get-MgUserLicenseDetail -UserId $mgUser.Id -ErrorAction SilentlyContinue)
    $assignedSkuIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ul in $currentUserLicenses) {
        if ($ul.SkuId) { [void]$assignedSkuIds.Add([string]$ul.SkuId) }
    }

    $skusToAssign = New-Object 'System.Collections.Generic.List[object]'
    $missingSkuLabels = New-Object 'System.Collections.Generic.List[string]'
    $resolvedRequiredSkuIds = New-Object 'System.Collections.Generic.List[string]'

    foreach ($req in $requiredSkuGroups) {
        $matchedSku = $null
        foreach ($pn in $req.PartNumbers) {
            $matchedSku = $allSkus | Where-Object { $_.SkuPartNumber -ieq $pn -and $_.CapabilityStatus -eq 'Enabled' } | Select-Object -First 1
            if ($matchedSku) { break }
        }
        if (-not $matchedSku) {
            $missingSkuLabels.Add("$($req.Label) ($($req.PartNumbers -join '/') - SKU not found in tenant)")
            continue
        }
        $skuIdStr = [string]$matchedSku.SkuId
        $resolvedRequiredSkuIds.Add($skuIdStr)
        if ($assignedSkuIds.Contains($skuIdStr)) {
            Add-ProvisionLog "[Step 3] User already has '$($req.Label)' ($($matchedSku.SkuPartNumber))."
            continue
        }
        $avail = [int]$matchedSku.PrepaidUnits.Enabled - [int]$matchedSku.ConsumedUnits
        Add-ProvisionLog "[Step 3] Live SKU '$($matchedSku.SkuPartNumber)': Enabled=$($matchedSku.PrepaidUnits.Enabled), Consumed=$($matchedSku.ConsumedUnits), Available=$avail."
        if ($avail -le 0) {
            $missingSkuLabels.Add("$($req.Label) ($($matchedSku.SkuPartNumber) - 0 available)")
        }
        else {
            $skusToAssign.Add(@{ SkuId = $matchedSku.SkuId; Label = $req.Label; PartNumber = $matchedSku.SkuPartNumber })
        }
    }

    $triggerOutOfStock = ($missingSkuLabels.Count -gt 0) -or ($forceDqLicense -and (-not $ResumeAfterLicense) -and ($skusToAssign.Count -gt 0))
    if ($triggerOutOfStock) {
        if ($missingSkuLabels.Count -eq 0) {
            foreach ($req in $requiredSkuGroups) {
                $missingSkuLabels.Add("$($req.Label) (Requested via Force Dynamic Quest License Purchase)")
            }
        }

        Add-ProvisionLog "[Step 3] Out-of-License / DQ Purchase triggered: $($missingSkuLabels -join '; ')."

        # Send Urgent M365 License Purchase email ONLY on initial run (STRICTLY IT-only CC, NEVER HR)
        if (-not $ResumeAfterLicense) {
            try {
                $urgentHtml = Build-UrgentLicensePurchaseEmailHtml `
                    -HandoffId $handoffId `
                    -EmployeeName $employeeName `
                    -AssignedEmail $assignedEmail `
                    -Title $title `
                    -Department $department `
                    -Office $office `
                    -StartDate $startDate `
                    -LicenseLabel $licenseLabel `
                    -MissingSkus @($missingSkuLabels.ToArray()) `
                    -WatcherTaskName $watcherTaskName

                Send-KeithProvisioningGraphMail `
                    -ToAddresses @($script:DqRecipientEmail) `
                    -CcAddresses $script:InternalItEmails `
                    -Subject "[URGENT] M365 License Purchase Required - $employeeName ($assignedEmail)" `
                    -HtmlBody $urgentHtml
                Add-ProvisionLog "[Step 3] Sent URGENT M365 License Purchase email to $($script:DqRecipientEmail) (CC: $($script:InternalItEmails -join ', '))."
            }
            catch {
                Add-ProvisionLog "[Step 3] WARNING sending URGENT License Purchase email: $($_.Exception.Message)"
            }
        }
        else {
            Add-ProvisionLog '[Step 3] Watcher check: required license seat(s) still unavailable; waiting for next 5-minute cycle.'
        }

        # Register 5-minute watcher scheduled task (7-day duration, running as SYSTEM)
        try {
            $scriptTarget = if (Test-Path -LiteralPath $script:SelfScriptPath -PathType Leaf) { $script:SelfScriptPath } else { $MyInvocation.MyCommand.Path }
            $taskAction = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptTarget`" -JobFile `"$JobFile`" -ResumeAfterLicense"
            $taskTrigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(5)) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 7)
            $taskPrincipal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
            $taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew
            Register-ScheduledTask -TaskName $watcherTaskName -Action $taskAction -Trigger $taskTrigger -Principal $taskPrincipal -Settings $taskSettings -Force -ErrorAction Stop | Out-Null
            Add-ProvisionLog "[Step 3] Registered 5-minute license watcher task '$watcherTaskName' (SYSTEM, 7 days)."
        }
        catch {
            Add-ProvisionLog "[Step 3] WARNING registering watcher task '$watcherTaskName': $($_.Exception.Message)"
        }

        $script:JobState.state        = 'WaitingForLicense'
        $script:JobState.currentStage = 'Waiting for Dynamic Quest M365 license purchase (auto-checking every 5m)'
        Set-StepState -Key 'licenses' -Status 'warning' -Detail "Waiting for license: $($missingSkuLabels -join ', '). Watcher task '$watcherTaskName' active."

        Update-SubmissionsLedgerRecord -HandoffId $handoffId -Patch @{
            status             = 'WaitingForLicense'
            provisioningStatus = 'WaitingForLicense'
            updatedAt          = (Get-Date).ToUniversalTime().ToString('o')
            executionLog       = @($script:LogBuffer.ToArray())
        }

        Add-ProvisionLog '[Step 3] Exiting cleanly in WaitingForLicense state until license seat becomes available.'
        return
    }

    # Assign missing licenses via Set-MgUserLicense
    if ($skusToAssign.Count -gt 0) {
        $addLicensesParam = @($skusToAssign | ForEach-Object { @{ SkuId = $_.SkuId } })
        Set-MgUserLicense -UserId $mgUser.Id -AddLicenses $addLicensesParam -RemoveLicenses @() -ErrorAction Stop | Out-Null
        Add-ProvisionLog "[Step 3] Assigned licenses via Set-MgUserLicense: $(($skusToAssign | ForEach-Object { $_.PartNumber }) -join ', ')."
    }

    # Re-verify license assignment via Get-MgUserLicenseDetail
    $verifiedAllLicenses = $false
    $verifiedSkuNames = @()
    for ($vTry = 1; $vTry -le 4; $vTry++) {
        $details = @(Get-MgUserLicenseDetail -UserId $mgUser.Id -ErrorAction SilentlyContinue)
        $detailIds = @($details | ForEach-Object { [string]$_.SkuId })
        $verifiedSkuNames = @($details | ForEach-Object { [string]$_.SkuPartNumber })
        $allPresent = $true
        foreach ($reqId in $resolvedRequiredSkuIds) {
            if ($detailIds -notcontains $reqId) { $allPresent = $false; break }
        }
        if ($allPresent) {
            $verifiedAllLicenses = $true
            break
        }
        Start-Sleep -Seconds 5
    }

    if ($verifiedAllLicenses) {
        Add-ProvisionLog "[Step 3] Verified assigned licenses via Get-MgUserLicenseDetail: $($verifiedSkuNames -join ', ')."
        Set-StepState -Key 'licenses' -Status 'completed' -Detail "Verified assigned: $($verifiedSkuNames -join ', ')."
    }
    else {
        $script:HasWarnings = $true
        Add-ProvisionLog "[Step 3] WARNING: License verification incomplete after retries. Current details: $($verifiedSkuNames -join ', ')."
        Set-StepState -Key 'licenses' -Status 'warning' -Detail "License propagation pending ($($verifiedSkuNames -join ', '))."
    }

    # Unregister license watcher task if it existed from a prior Out-of-Stock run
    try {
        $existingTask = Get-ScheduledTask -TaskName $watcherTaskName -ErrorAction SilentlyContinue
        if ($existingTask) {
            Unregister-ScheduledTask -TaskName $watcherTaskName -Confirm:$false -ErrorAction Stop
            Add-ProvisionLog "[Step 3] Unregistered completed license watcher task '$watcherTaskName'."
        }
    }
    catch {
        Add-ProvisionLog "[Step 3] Note unregistering watcher task '$watcherTaskName': $($_.Exception.Message)"
    }

    # ==========================================================================
    #  STEP 4: Calendar Default = Reviewer
    # ==========================================================================
    Set-StepState -Key 'calendar' -Status 'running' -Detail "Setting ${assignedEmail}:\Calendar Default = Reviewer..." -CurrentStage 'Step 4: Calendar Reviewer Permission'

    if (-not $exoConnected) {
        $script:HasWarnings = $true
        Add-ProvisionLog '[Step 4] WARNING: Exchange Online not connected; cannot set Calendar Default = Reviewer.'
        Set-StepState -Key 'calendar' -Status 'warning' -Detail 'Skipped: Exchange Online connection unavailable.'
    }
    else {
        $calDone = $false
        $calLastErr = ''
        $maxCalAttempts = 12
        for ($cTry = 1; $cTry -le $maxCalAttempts; $cTry++) {
            try {
                Set-MailboxFolderPermission -Identity "${assignedEmail}:\Calendar" -User Default -AccessRights Reviewer -ErrorAction Stop | Out-Null
                $calDone = $true
                Add-ProvisionLog "[Step 4] Set ${assignedEmail}:\Calendar Default = Reviewer (attempt $cTry/$maxCalAttempts)."
                break
            }
            catch {
                $calLastErr = $_.Exception.Message
                if ($cTry -lt $maxCalAttempts) {
                    Set-StepState -Key 'calendar' -Status 'running' -Detail "Waiting for mailbox provisioning (attempt $cTry/$maxCalAttempts)..."
                    Start-Sleep -Seconds 30
                }
            }
        }
        if ($calDone) {
            Set-StepState -Key 'calendar' -Status 'completed' -Detail 'Default Calendar access set to Reviewer.'
        }
        else {
            $script:HasWarnings = $true
            Add-ProvisionLog "[Step 4] WARNING: Failed to set Calendar Default = Reviewer after $maxCalAttempts attempts: $calLastErr"
            Set-StepState -Key 'calendar' -Status 'warning' -Detail "Failed after $maxCalAttempts attempts: $calLastErr"
        }
    }

    # ==========================================================================
    #  STEP 5: Teams Phone + Emergency Location
    # ==========================================================================
    if (($licenseBundle -eq 'StandardAndPhone') -and (-not [string]::IsNullOrWhiteSpace($teamsPhoneRaw))) {
        Set-StepState -Key 'teams_phone' -Status 'running' -Detail "Validating & assigning Teams phone $teamsPhoneRaw..." -CurrentStage 'Step 5: Teams Phone & Emergency Location'

        $protectedPhones = Get-ProtectedOfficePhoneSet
        $d10 = ConvertTo-UsPhone10 -Phone $teamsPhoneRaw
        if ($d10 -and $protectedPhones.Contains($d10)) {
            $script:HasWarnings = $true
            $blkMsg = "BLOCKED: '$teamsPhoneRaw' is a protected KEITH main office phone number and cannot be assigned."
            Add-ProvisionLog "[Step 5] WARNING: $blkMsg"
            Set-StepState -Key 'teams_phone' -Status 'warning' -Detail $blkMsg
        }
        elseif (-not $teamsConnected) {
            $script:HasWarnings = $true
            Add-ProvisionLog '[Step 5] WARNING: Microsoft Teams connection unavailable; phone number not assigned.'
            Set-StepState -Key 'teams_phone' -Status 'warning' -Detail 'Skipped: Microsoft Teams connection unavailable.'
        }
        else {
            $e164Phone = ConvertTo-E164UsPhone -Phone $teamsPhoneRaw
            $lisCandidates = Get-LisLocationCandidatesForOffice -OfficeName $office
            $lisLocation = $null
            try {
                $allLis = @(Get-CsOnlineLisLocation -ErrorAction Stop)
                foreach ($cand in $lisCandidates) {
                    $lisLocation = $allLis | Where-Object {
                        ([string]$_.Description -ieq $cand) -or ([string]$_.Location -ieq $cand)
                    } | Select-Object -First 1
                    if ($lisLocation) { break }
                }
                if (-not $lisLocation) {
                    foreach ($cand in $lisCandidates) {
                        $lisLocation = $allLis | Where-Object {
                            ([string]$_.Description -like "*$cand*") -or ([string]$_.Location -like "*$cand*")
                        } | Select-Object -First 1
                        if ($lisLocation) { break }
                    }
                }
                if ($lisLocation) {
                    Add-ProvisionLog "[Step 5] Matched Teams Emergency Location '$($lisLocation.Description)' (LocationId=$($lisLocation.LocationId)) for office '$office'."
                }
                else {
                    Add-ProvisionLog "[Step 5] Note: No LIS location matched candidates [$($lisCandidates -join ', ')] for office '$office'; assigning without LocationId."
                }
            }
            catch {
                Add-ProvisionLog "[Step 5] Note querying Get-CsOnlineLisLocation: $($_.Exception.Message)"
            }

            $teamsDone = $false
            $teamsLastErr = ''
            $maxTeamsAttempts = 5
            for ($tTry = 1; $tTry -le $maxTeamsAttempts; $tTry++) {
                try {
                    $assignParams = @{
                        Identity        = $assignedEmail
                        PhoneNumber     = $e164Phone
                        PhoneNumberType = 'OperatorConnect'
                        ErrorAction     = 'Stop'
                    }
                    if ($lisLocation -and $lisLocation.LocationId) {
                        $assignParams['LocationId'] = $lisLocation.LocationId
                    }
                    Set-CsPhoneNumberAssignment @assignParams | Out-Null
                    $teamsDone = $true
                    Add-ProvisionLog "[Step 5] Assigned Teams Operator Connect phone $e164Phone (attempt $tTry/$maxTeamsAttempts)."
                    break
                }
                catch {
                    $teamsLastErr = $_.Exception.Message
                    if ($tTry -lt $maxTeamsAttempts) {
                        Set-StepState -Key 'teams_phone' -Status 'running' -Detail "Waiting for Teams Voice propagation (attempt $tTry/$maxTeamsAttempts)..."
                        Start-Sleep -Seconds 45
                    }
                }
            }

            if ($teamsDone) {
                $locNote = if ($lisLocation) { " (E911: $($lisLocation.Description))" } else { '' }
                Set-StepState -Key 'teams_phone' -Status 'completed' -Detail "Assigned $e164Phone$locNote."
            }
            else {
                $script:HasWarnings = $true
                Add-ProvisionLog "[Step 5] WARNING: Set-CsPhoneNumberAssignment failed after $maxTeamsAttempts attempts: $teamsLastErr"
                Set-StepState -Key 'teams_phone' -Status 'warning' -Detail "Failed assigning ${e164Phone}: $teamsLastErr"
            }
        }
    }
    else {
        $skipReason = if ($licenseBundle -ne 'StandardAndPhone') { "Not applicable for $licenseBundle." } else { 'No Teams phone number selected.' }
        Add-ProvisionLog "[Step 5] Skipped Teams Phone assignment ($skipReason)"
        Set-StepState -Key 'teams_phone' -Status 'skipped' -Detail $skipReason
    }

    # ==========================================================================
    #  STEP 6: M365 Groups, Distribution Lists & Shared Mailboxes
    # ==========================================================================
    Set-StepState -Key 'groups' -Status 'running' -Detail 'Applying M365 Groups, Distribution Lists & Shared Mailboxes...' -CurrentStage 'Step 6: Groups, DLs & Shared Mailboxes'

    $grpOkCount = 0
    $grpWarnCount = 0
    $dqGroupStepStatus = 'skipped'
    $dqGroupStepDetail = 'No M365 Groups, DLs, or Shared Mailboxes requested.'
    $keithEngageStatus = 'SkippedNoLicense'
    $keithEngageDetail = 'Skipped (No M365 license assigned)'

    if (-not $exoConnected) {
        if ($m365Groups.Count -gt 0 -or $distributionLists.Count -gt 0 -or $sharedMailboxes.Count -gt 0) {
            $script:HasWarnings = $true
            $grpWarnCount++
            Add-ProvisionLog '[Step 6] WARNING: Exchange Online not connected; could not apply groups/DLs/shared mailboxes.'
            $dqGroupStepStatus = 'warning'
            $dqGroupStepDetail = 'Skipped: Exchange Online connection unavailable.'
        }
        else {
            $dqGroupStepStatus = 'skipped'
            $dqGroupStepDetail = 'No groups, DLs, or shared mailboxes requested.'
        }
    }
    else {
        # 6a. Microsoft 365 Groups (Unified Groups)
        foreach ($grpName in $m365Groups) {
            try {
                $grpIdentity = $grpName
                $ug = $null
                try {
                    $ug = Get-UnifiedGroup -Identity $grpName -ErrorAction Stop
                }
                catch {
                    $safeGrp = $grpName.Replace("'", "''")
                    $ug = Get-UnifiedGroup -Filter "DisplayName -eq '$safeGrp'" -ErrorAction SilentlyContinue | Select-Object -First 1
                }
                if ($ug -and $ug.PrimarySmtpAddress) { $grpIdentity = [string]$ug.PrimarySmtpAddress }
                Add-UnifiedGroupLinks -Identity $grpIdentity -LinkType Members -Links $assignedEmail -ErrorAction Stop
                $grpOkCount++
                Add-ProvisionLog "[Step 6] Added '$assignedEmail' to M365 Group '$grpName'."
            }
            catch {
                if ($_.Exception.Message -match '(?i)already a member|already exists') {
                    $grpOkCount++
                    Add-ProvisionLog "[Step 6] '$assignedEmail' is already a member of M365 Group '$grpName'."
                }
                else {
                    $script:HasWarnings = $true
                    $grpWarnCount++
                    Add-ProvisionLog "[Step 6] WARNING adding to M365 Group '$grpName': $($_.Exception.Message)"
                }
            }
        }

        # 6b. Distribution Lists
        foreach ($dlName in $distributionLists) {
            try {
                $dlIdentity = $dlName
                $dlObj = $null
                try {
                    $dlObj = Get-DistributionGroup -Identity $dlName -ErrorAction Stop
                }
                catch {
                    $safeDl = $dlName.Replace("'", "''")
                    $dlObj = Get-DistributionGroup -Filter "DisplayName -eq '$safeDl'" -ErrorAction SilentlyContinue | Select-Object -First 1
                }
                if ($dlObj -and $dlObj.PrimarySmtpAddress) { $dlIdentity = [string]$dlObj.PrimarySmtpAddress }
                try {
                    Add-DistributionGroupMember -Identity $dlIdentity -Member $assignedEmail -BypassSecurityGroupManagerCheck -ErrorAction Stop
                }
                catch {
                    if ($_.Exception.Message -match '(?i)already a member|already exists') { throw }
                    Add-DistributionGroupMember -Identity $dlIdentity -Member $assignedEmail -ErrorAction Stop
                }
                $grpOkCount++
                Add-ProvisionLog "[Step 6] Added '$assignedEmail' to Distribution List '$dlName'."
            }
            catch {
                if ($_.Exception.Message -match '(?i)already a member|already exists') {
                    $grpOkCount++
                    Add-ProvisionLog "[Step 6] '$assignedEmail' is already a member of Distribution List '$dlName'."
                }
                else {
                    $script:HasWarnings = $true
                    $grpWarnCount++
                    Add-ProvisionLog "[Step 6] WARNING adding to Distribution List '$dlName': $($_.Exception.Message)"
                }
            }
        }

        # 6c. Shared Mailboxes (FullAccess + AutoMapping:$true + SendAs)
        foreach ($mbx in $sharedMailboxes) {
            try {
                Add-MailboxPermission -Identity $mbx -User $assignedEmail -AccessRights FullAccess -InheritanceType All -AutoMapping:$true -Confirm:$false -ErrorAction Stop | Out-Null
                Add-ProvisionLog "[Step 6] Granted FullAccess (AutoMapping=True) on Shared Mailbox '$mbx' to '$assignedEmail'."
                $grpOkCount++
            }
            catch {
                if ($_.Exception.Message -match '(?i)already has the permission') {
                    $grpOkCount++
                    Add-ProvisionLog "[Step 6] '$assignedEmail' already has FullAccess on Shared Mailbox '$mbx'."
                }
                else {
                    $script:HasWarnings = $true
                    $grpWarnCount++
                    Add-ProvisionLog "[Step 6] WARNING granting FullAccess on Shared Mailbox '$mbx': $($_.Exception.Message)"
                }
            }

            try {
                Add-RecipientPermission -Identity $mbx -Trustee $assignedEmail -AccessRights SendAs -Confirm:$false -ErrorAction Stop | Out-Null
                Add-ProvisionLog "[Step 6] Granted SendAs on Shared Mailbox '$mbx' to '$assignedEmail'."
                $grpOkCount++
            }
            catch {
                if ($_.Exception.Message -match '(?i)already has the permission') {
                    $grpOkCount++
                    Add-ProvisionLog "[Step 6] '$assignedEmail' already has SendAs on Shared Mailbox '$mbx'."
                }
                else {
                    $script:HasWarnings = $true
                    $grpWarnCount++
                    Add-ProvisionLog "[Step 6] WARNING granting SendAs on Shared Mailbox '$mbx': $($_.Exception.Message)"
                }
            }
        }

        if ($m365Groups.Count -eq 0 -and $distributionLists.Count -eq 0 -and $sharedMailboxes.Count -eq 0) {
            $dqGroupStepStatus = 'skipped'
            $dqGroupStepDetail = 'No M365 Groups, DLs, or Shared Mailboxes requested.'
        }
        elseif ($grpWarnCount -gt 0) {
            $dqGroupStepStatus = 'warning'
            $dqGroupStepDetail = "Applied $grpOkCount membership/permission item(s) with $grpWarnCount warning(s)."
        }
        else {
            $dqGroupStepStatus = 'completed'
            $dqGroupStepDetail = "Applied $grpOkCount group/DL/shared mailbox assignment(s)."
        }
    }

    # 6d. KEITH Engage Community ("The KEITH Team") - Automatic for Licensed Hires (KEITH-Only, NEVER DQ)
    if ($alias -match '(?i)vehicle') {
        $keithEngageStatus = 'SkippedServiceAccount'
        $keithEngageDetail = 'Skipped (Non-human/vehicle account)'
        Add-ProvisionLog "[Step 6d] [KEITH-Only] Skipped KEITH Engage ('$($script:KeithEngageGroupName)') for vehicle alias '$alias'."
    }
    else {
        $hasActiveM365License = $false
        if ($mgConnected -and $mgUser -and $mgUser.Id) {
            try {
                $licCheck = @(Get-MgUserLicenseDetail -UserId $mgUser.Id -ErrorAction SilentlyContinue)
                if ($licCheck.Count -gt 0) { $hasActiveM365License = $true }
            } catch {}
        }
        if (-not $hasActiveM365License -and $verifiedSkuNames -and $verifiedSkuNames.Count -gt 0) {
            $hasActiveM365License = $true
        }

        if (-not $hasActiveM365License) {
            $keithEngageStatus = 'SkippedNoLicense'
            $keithEngageDetail = 'Skipped (No M365 license assigned)'
            Add-ProvisionLog "[Step 6d] [KEITH-Only] Skipped KEITH Engage ('$($script:KeithEngageGroupName)') because '$assignedEmail' has no M365 license."
        }
        else {
            try {
                $addedVia = ''
                $alreadyInEngage = $false
                if ($mgConnected -and $mgUser -and $mgUser.Id) {
                    try {
                        New-MgGroupMember -GroupId $script:KeithEngageGroupId -DirectoryObjectId $mgUser.Id -ErrorAction Stop
                        $addedVia = 'Microsoft Graph'
                    }
                    catch {
                        if ($_.Exception.Message -match '(?i)already exist|already a member') {
                            $alreadyInEngage = $true
                            $addedVia = 'Microsoft Graph'
                        }
                        elseif ($exoConnected) {
                            Add-UnifiedGroupLinks -Identity $script:KeithEngageGroupMail -LinkType Members -Links $assignedEmail -ErrorAction Stop
                            $addedVia = 'Exchange Online'
                        }
                        else {
                            throw
                        }
                    }
                }
                elseif ($exoConnected) {
                    try {
                        Add-UnifiedGroupLinks -Identity $script:KeithEngageGroupMail -LinkType Members -Links $assignedEmail -ErrorAction Stop
                        $addedVia = 'Exchange Online'
                    }
                    catch {
                        if ($_.Exception.Message -match '(?i)already exist|already a member') {
                            $alreadyInEngage = $true
                            $addedVia = 'Exchange Online'
                        }
                        else { throw }
                    }
                }
                else {
                    throw 'Neither Microsoft Graph nor Exchange Online is connected.'
                }

                # Read-back membership verification
                $engageVerified = $false
                if ($mgConnected -and $mgUser -and $mgUser.Id) {
                    for ($vTry = 1; $vTry -le 3; $vTry++) {
                        try {
                            $chkBody = (@{ groupIds = @($script:KeithEngageGroupId) } | ConvertTo-Json -Compress)
                            $chkRes  = Invoke-MgGraphRequest -Method POST -Uri "https://graph.microsoft.com/v1.0/users/$($mgUser.Id)/checkMemberGroups" -Body $chkBody -ContentType 'application/json' -ErrorAction Stop
                            if ($chkRes -and $chkRes.value -contains $script:KeithEngageGroupId) {
                                $engageVerified = $true
                                break
                            }
                        }
                        catch {
                            try {
                                $mOf = @(Get-MgUserMemberOf -UserId $mgUser.Id -All -ErrorAction SilentlyContinue)
                                if ($mOf.Id -contains $script:KeithEngageGroupId) {
                                    $engageVerified = $true
                                    break
                                }
                            } catch {}
                        }
                        if ($vTry -lt 3) { Start-Sleep -Seconds 2 }
                    }
                }

                if ($alreadyInEngage) {
                    $keithEngageStatus = 'AlreadyMember'
                    $keithEngageDetail = if ($engageVerified) { 'Already a Member - Verified ("The KEITH Team")' } else { 'Already a Member ("The KEITH Team")' }
                    Add-ProvisionLog "[Step 6d] [KEITH-Only] '$assignedEmail' is already a member of KEITH Engage ('$($script:KeithEngageGroupName)' | Verified=$engageVerified)."
                }
                else {
                    $keithEngageStatus = 'Added'
                    $keithEngageDetail = if ($engageVerified) { 'Added & Verified ("The KEITH Team")' } else { 'Added ("The KEITH Team" - sync propagating)' }
                    Add-ProvisionLog "[Step 6d] [KEITH-Only] Added '$assignedEmail' to KEITH Engage ('$($script:KeithEngageGroupName)') via $addedVia (Verified=$engageVerified)."
                }
            }
            catch {
                $script:HasWarnings = $true
                $keithEngageStatus = 'Warning'
                $keithEngageDetail = "Warning adding to The KEITH Team: $($_.Exception.Message)"
                Add-ProvisionLog "[Step 6d] [KEITH-Only] WARNING adding '$assignedEmail' to KEITH Engage ('$($script:KeithEngageGroupName)'): $($_.Exception.Message)"
            }
        }
    }

    # Update live portal Step 6 indicator (includes KEITH Engage for KEITH IT visibility)
    $portalGroupStatus = if ($dqGroupStepStatus -eq 'warning' -or $keithEngageStatus -eq 'Warning') {
        'warning'
    } elseif ($dqGroupStepStatus -eq 'completed' -or $keithEngageStatus -in @('Added', 'AlreadyMember')) {
        'completed'
    } else {
        $dqGroupStepStatus
    }
    $portalGroupDetail = if ($dqGroupStepStatus -eq 'skipped' -and $keithEngageStatus -in @('Added', 'AlreadyMember', 'Warning')) {
        "KEITH Engage: $keithEngageDetail"
    } else {
        "$dqGroupStepDetail | KEITH Engage: $keithEngageDetail"
    }
    Set-StepState -Key 'groups' -Status $portalGroupStatus -Detail $portalGroupDetail

    # ==========================================================================
    #  STEP 7: Network Drive Access (AD GPO — Optional, Allowlist + Read-Back Verify)
    # ==========================================================================
    $driveStepStatus = 'skipped'
    $driveStepDetail = 'No additional network drive access requested.'
    $driveAllowMap   = @{
        '07 work authorizations users'        = @{ letter = 'A:'; label = 'FLLAirport';          adGroup = '07 WORK AUTHORIZATIONS Users' }
        'accounting users'                    = @{ letter = 'I:'; label = 'Accounting Data';     adGroup = 'Accounting Users' }
        'accounts payable'                    = @{ letter = 'J:'; label = 'Accounts Payable';    adGroup = 'Accounts Payable' }
        'keith corporate documents'           = @{ letter = 'R:'; label = 'Corporate Documents'; adGroup = 'KEITH Corporate Documents' }
        'home folder users'                   = @{ letter = 'U:'; label = 'Home Folder';         adGroup = 'Home Folder Users' }
        'executive team (private data users)' = @{ letter = 'V:'; label = 'Executive Team';      adGroup = 'Executive Team (Private Data Users)' }
        'keith employee files users'          = @{ letter = 'X:'; label = 'Human Resources';     adGroup = 'KEITH Employee Files Users' }
        'finance users'                       = @{ letter = 'Y:'; label = 'Finance';             adGroup = 'Finance Users' }
        '06 invoicing users ro'               = @{ letter = 'W:'; label = '06 Invoicing (RO)';   adGroup = '06 INVOICING Users RO' }
        '06 invoicing users r-w'              = @{ letter = 'W:'; label = '06 Invoicing (R/W)';  adGroup = '06 INVOICING Users R-W' }
    }
    $noAddDrives   = if ($null -ne $payload.noAdditionalDriveAccess) { [bool]$payload.noAdditionalDriveAccess } elseif ($hrData -and $null -ne $hrData.noAdditionalDriveAccess) { [bool]$hrData.noAdditionalDriveAccess } else { $false }
    $driveApprNote = Get-FirstNonEmptyString @($payload.driveAccessApprovalNote, $(if ($hrData) { $hrData.driveAccessApprovalNote } else { $null }), '')
    $rawDriveReq   = if ($noAddDrives) { @() }
                     elseif ($null -ne $payload.driveAccessGroups) { @($payload.driveAccessGroups) }
                     elseif ($itData -and $null -ne $itData.driveAccessGroups) { @($itData.driveAccessGroups) }
                     elseif ($hrData -and $null -ne $hrData.requestedDrives) { @($hrData.requestedDrives) }
                     else { @() }
    $validDriveSpecs = New-Object 'System.Collections.Generic.List[hashtable]'
    $seenDrvKeys     = @{}
    foreach ($dg in $rawDriveReq) {
        $k = ([string]$dg).Trim().ToLowerInvariant()
        if ($k -and $driveAllowMap.ContainsKey($k) -and -not $seenDrvKeys.ContainsKey($k)) {
            $seenDrvKeys[$k] = $true
            $validDriveSpecs.Add($driveAllowMap[$k])
        }
    }

    if ($noAddDrives -or $validDriveSpecs.Count -eq 0) {
        $driveStepStatus = 'skipped'
        $driveStepDetail = if ($noAddDrives) { 'Opted out: No additional network drive access needed.' } else { 'No additional network drive access requested.' }
        Set-StepState -Key 'drive_access' -Status 'skipped' -Detail $driveStepDetail
        Add-ProvisionLog "[Step 7] Network Drive Access: $driveStepDetail"
    }
    elseif ($isCloudOnly) {
        $driveStepStatus = 'skipped'
        $driveStepDetail = 'Cloud-only account (no on-prem AD user); FS01 network drive groups not applicable.'
        Set-StepState -Key 'drive_access' -Status 'skipped' -Detail $driveStepDetail
        Add-ProvisionLog "[Step 7] Network Drive Access: $driveStepDetail"
    }
    else {
        Set-StepState -Key 'drive_access' -Status 'running' -Detail "Assigning $($validDriveSpecs.Count) allowlisted FS01 drive group(s) & verifying AD read-back..." -CurrentStage 'Step 7: Network Drive Access (AD GPO)'
        try {
            Import-Module ActiveDirectory -ErrorAction Stop
            $adTarget = Get-ADUser -Identity $alias -Properties MemberOf -ErrorAction Stop
            $preDnSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($dn in @($adTarget.MemberOf)) { if ($dn) { [void]$preDnSet.Add([string]$dn) } }

            $expectedDns = New-Object 'System.Collections.Generic.List[hashtable]'
            $addedLabels = New-Object 'System.Collections.Generic.List[string]'
            foreach ($spec in $validDriveSpecs) {
                $grpObj = Get-ADGroup -Identity $spec.adGroup -ErrorAction Stop
                $expectedDns.Add(@{ spec = $spec; dn = [string]$grpObj.DistinguishedName })
                if (-not $preDnSet.Contains([string]$grpObj.DistinguishedName)) {
                    Add-ADGroupMember -Identity $grpObj.DistinguishedName -Members $adTarget.SamAccountName -ErrorAction Stop
                }
                $addedLabels.Add("$($spec.letter) $($spec.label) [$($spec.adGroup)]")
            }

            $postAd    = Get-ADUser -Identity $alias -Properties MemberOf -ErrorAction Stop
            $postDnSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($dn in @($postAd.MemberOf)) { if ($dn) { [void]$postDnSet.Add([string]$dn) } }

            $missingGrps = New-Object 'System.Collections.Generic.List[string]'
            foreach ($ex in $expectedDns) {
                if (-not $postDnSet.Contains($ex.dn)) { $missingGrps.Add("$($ex.spec.letter) $($ex.spec.label)") }
            }

            $driveVerified = ($missingGrps.Count -eq 0)
            try {
                $csvPath = Join-Path $script:LogDir 'DriveAccess-Audit.csv'
                [pscustomobject]@{
                    Timestamp      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                    ExecutedBy     = Get-FirstNonEmptyString @($payload.executedByEmail, 'IT@keithteam.com')
                    EmployeeName   = [string]$employeeName
                    EmployeeEmail  = [string]$assignedEmail
                    SamAccountName = [string]$adTarget.SamAccountName
                    AddedDrives    = ($addedLabels -join '; ')
                    RemovedDrives  = ''
                    ApprovedBy     = if ($driveApprNote) { "Onboarding ($handoffId): $driveApprNote" } else { "Onboarding ($handoffId)" }
                    Notes          = 'Assigned automatically during KEITH Portal Onboarding'
                    Verified       = $driveVerified
                } | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Append -Encoding UTF8
            } catch {}

            if ($driveVerified) {
                $driveStepStatus = 'completed'
                $driveStepDetail = "Verified in AD: $($addedLabels -join ', ')"
                Set-StepState -Key 'drive_access' -Status 'completed' -Detail $driveStepDetail
            } else {
                $driveStepStatus = 'warning'
                $driveStepDetail = "AD read-back missing: $($missingGrps -join ', ') (assigned: $($addedLabels -join ', '))"
                Set-StepState -Key 'drive_access' -Status 'warning' -Detail $driveStepDetail
            }
            Add-ProvisionLog "[Step 7] Network Drive Access: [$driveStepStatus] $driveStepDetail"
        }
        catch {
            $driveStepStatus = 'warning'
            $driveStepDetail = "Non-blocking AD drive warning: $($_.Exception.Message)"
            Set-StepState -Key 'drive_access' -Status 'warning' -Detail $driveStepDetail
            Add-ProvisionLog "[Step 7] WARNING: Network Drive Access failed (non-blocking): $($_.Exception.Message)"
        }
    }
    # ==========================================================================
    #  STEP 8: IT Data Hub (Firebase) Sync & Verify (itdatahub only; non-blocking)
    # ==========================================================================
    $fbSyncStatus = 'skipped'
    $fbSyncDetail = 'Sync-KeithFirebaseDirectory.ps1 not found on KEITH-DC01.'
    $fbSyncScript = 'C:\PS\Sync-KeithFirebaseDirectory.ps1'
    if (Test-Path -LiteralPath $fbSyncScript -PathType Leaf) {
        Set-StepState -Key 'it_data_hub' -Status 'running' -Detail 'Writing new hire to IT Data Hub (Firebase) & running read-back verification...' -CurrentStage 'Step 8: IT Data Hub (Firebase) Sync & Verify'
        try {
            $fbLoc = if ($payload -and $payload.location) { [string]$payload.location }
                     elseif ($hrData -and $hrData.location) { [string]$hrData.location }
                     else { '' }
            $fbMgr      = if ($hrData -and $hrData.supervisorName)  { [string]$hrData.supervisorName }  else { '' }
            $fbMgrEmail = if ($hrData -and $hrData.supervisorEmail) { [string]$hrData.supervisorEmail } else { '' }
            $fbLic      = if ($itData -and $itData.licenseBundle)   { [string]$itData.licenseBundle }
                          elseif ($itData -and $itData.licenseSku)  { [string]$itData.licenseSku }
                          else { '' }
            $fbMfa      = if ($itData -and [bool]$itData.addToNoMfaGroup) { 'No' } else { 'Yes' }
            $fbPhone    = if ($itData -and $itData.teamsPhoneNumber) { [string]$itData.teamsPhoneNumber } else { '' }
            $fbGroups   = @($department, $fbLoc | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)

            $fbParams = @{
                Action            = 'Onboard'
                Email             = [string]$assignedEmail
                DisplayName       = [string]$employeeName
                Title             = [string]$title
                Department        = [string]$department
                Location          = $fbLoc
                Manager           = $fbMgr
                ManagerEmail      = $fbMgrEmail
                StartDate         = [string]$startDate
                TeamsGroups       = $fbGroups
                LicenseTier       = $fbLic
                MfaEnabled        = $fbMfa
                AssignedDate      = (Get-Date).ToString('yyyy-MM-dd')
                PhoneNumber       = $fbPhone
                PhoneSystems      = if ($fbPhone) { 'On' } else { '' }
                AudioConferencing = if ($fbPhone) { 'Off' } else { '' }
            }
            $fbRes = & $fbSyncScript @fbParams
            $fbSyncDetail = if ($fbRes -and $fbRes.summary) { [string]$fbRes.summary }
                            elseif ($fbRes -and $fbRes.logs) { ($fbRes.logs -join ' ; ') }
                            else { "Synced $assignedEmail to IT Data Hub." }
            if ($fbRes -and $fbRes.skipped) {
                $fbSyncStatus = 'skipped'
                Set-StepState -Key 'it_data_hub' -Status 'skipped' -Detail $fbSyncDetail
            } elseif ($fbRes -and $fbRes.verified) {
                $fbSyncStatus = 'completed'
                Set-StepState -Key 'it_data_hub' -Status 'completed' -Detail $fbSyncDetail
            } else {
                $fbSyncStatus = 'warning'
                Set-StepState -Key 'it_data_hub' -Status 'warning' -Detail "Sync completed with verification warning: $fbSyncDetail"
            }
            Add-ProvisionLog "[Step 7] IT Data Hub (Firebase): [$fbSyncStatus] $fbSyncDetail"
        }
        catch {
            $fbSyncStatus = 'warning'
            $fbSyncDetail = "Non-blocking sync warning: $($_.Exception.Message)"
            Set-StepState -Key 'it_data_hub' -Status 'warning' -Detail $fbSyncDetail
            Add-ProvisionLog "[Step 7] WARNING: IT Data Hub (Firebase) sync failed (non-blocking): $($_.Exception.Message)"
        }
    } else {
        Set-StepState -Key 'it_data_hub' -Status 'skipped' -Detail $fbSyncDetail
    }
    # ==========================================================================
    #  STEP 9: Finalize, Audit Log, DQ Completion Email & Cache Refresh
    # ==========================================================================
    Set-StepState -Key 'finalize' -Status 'running' -Detail 'Writing audit log, sending completion email & refreshing caches...' -CurrentStage 'Step 9: Finalizing & Sending Notifications'

    # 7a. Append standard block to C:\PS\KeithNewUserLog.txt
    try {
        $tsLocal = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        $stepSummaryLines = ($script:JobState.steps | ForEach-Object { "  - $($_.label): [$($_.status)] $($_.detail)" }) -join "`r`n"
        $logBlock = @"
======================================================================
KEITH PORTAL ONBOARDING PROVISIONING LOG
Timestamp          : $tsLocal
Handoff ID         : $handoffId
Employee Name      : $employeeName
Email / UPN        : $assignedEmail
Alias              : $alias
Title / Department : $title / $department
Office / Start     : $office / $startDate
License Bundle     : $licenseBundle ($licenseLabel)
Teams Phone        : $(if ($teamsPhoneRaw) { $teamsPhoneRaw } else { 'None' })
M365 Groups        : $(if ($m365Groups.Count -gt 0) { $m365Groups -join ', ' } else { 'None' })
KEITH Engage       : $keithEngageDetail (KEITH-Only)
Network Drives     : $driveStepDetail (KEITH-Only)
IT Data Hub        : $fbSyncDetail (KEITH-Only)
Distribution Lists : $(if ($distributionLists.Count -gt 0) { $distributionLists -join ', ' } else { 'None' })
Shared Mailboxes   : $(if ($sharedMailboxes.Count -gt 0) { $sharedMailboxes -join ', ' } else { 'None' })
Step Outcomes      :
$stepSummaryLines
======================================================================

"@
        [System.IO.File]::AppendAllText($script:NewUserLogPath, $logBlock, [System.Text.UTF8Encoding]::new($false))
        Add-ProvisionLog "[Step 7] Appended audit record to $($script:NewUserLogPath)."
    }
    catch {
        $script:HasWarnings = $true
        Add-ProvisionLog "[Step 7] WARNING writing $($script:NewUserLogPath): $($_.Exception.Message)"
    }

    # 7b. Send ONE polished Dynamic Quest completion email (STRICTLY IT-only CC, NEVER HR)
    $finalStatePreview = if ($script:HasWarnings) { 'CompletedWithWarnings' } else { 'Completed' }
    $dqSent = $false
    try {
        $dqSteps = @(
            foreach ($st in ($script:JobState.steps | Where-Object { $_.key -notin @('finalize', 'it_data_hub', 'drive_access') })) {
                if ($st.key -eq 'groups') {
                    [pscustomobject]@{
                        key       = $st.key
                        label     = $st.label
                        status    = $dqGroupStepStatus
                        detail    = $dqGroupStepDetail
                        updatedAt = $st.updatedAt
                    }
                }
                else {
                    $st
                }
            }
        )
        $finalDqHtml = Add-VerifiedOutputToDqHtml `
            -BaseHtml $dqEmailHtml `
            -HandoffId $handoffId `
            -FinalState $finalStatePreview `
            -Steps $dqSteps

        Send-KeithProvisioningGraphMail `
            -ToAddresses @($script:DqRecipientEmail) `
            -CcAddresses $script:InternalItEmails `
            -Subject "[KEITH Onboarding Completed] $employeeName ($assignedEmail)" `
            -HtmlBody $finalDqHtml
        $dqSent = $true
        Add-ProvisionLog "[Step 7] Sent Dynamic Quest completion email to $($script:DqRecipientEmail) (CC: $($script:InternalItEmails -join ', '))."
    }
    catch {
        $script:HasWarnings = $true
        Add-ProvisionLog "[Step 7] WARNING sending Dynamic Quest completion email: $($_.Exception.Message)"
    }

    # 7b-2. Send Internal IT Verified Onboarding Summary Email + Teams Card (STRICTLY IT only; NEVER DQ or HR)
    try {
        $itStepRows = New-Object 'System.Collections.Generic.List[string]'
        foreach ($st in ($script:JobState.steps | Where-Object { $_.key -ne 'finalize' })) {
            $bg = switch ([string]$st.status) {
                'completed' { '#327864' }
                'warning'   { '#D97706' }
                'failed'    { '#991B1B' }
                'skipped'   { '#536E83' }
                default     { '#4C4256' }
            }
            $lbl = ConvertTo-HtmlSafe ([string]$st.label)
            $res = ([string]$st.status).ToUpperInvariant()
            $det = ConvertTo-HtmlSafe ([string]$st.detail)
            $itStepRows.Add("<tr><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;font-weight:700;color:#4C4256;'>$lbl</td><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;white-space:nowrap;'><span style='display:inline-block;padding:2px 8px;border-radius:10px;background-color:$bg;color:#FFFFFF;font-size:10px;font-weight:700;'>$res</span></td><td style='padding:7px 10px;border-bottom:1px solid #E2E8F0;color:#1F2937;'>$det</td></tr>")
        }
        $itOnbHtml = @"
<div style="background:#F4F3F6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="max-width:740px;margin:0 auto;background:#FFFFFF;border:1px solid #D1D5DB;border-radius:8px;overflow:hidden;">
    <tr><td style="background:#4C4256;padding:16px 22px;border-bottom:4px solid #327864;">
      <div style="font-size:11px;font-weight:700;letter-spacing:0.8px;color:#A0DDCF;text-transform:uppercase;">INTERNAL KEITH IT ONLY — DO NOT FORWARD EXTERNALLY</div>
      <div style="font-size:18px;font-weight:700;color:#FFFFFF;margin-top:4px;">Onboarding Verified Summary: $(ConvertTo-HtmlSafe $employeeName)</div>
      <div style="font-size:12px;color:#E2E8F0;margin-top:4px;">Handoff ID: $(ConvertTo-HtmlSafe $handoffId) · Status: $(ConvertTo-HtmlSafe $finalStatePreview) · Email: $(ConvertTo-HtmlSafe $assignedEmail)</div>
    </td></tr>
    <tr><td style="padding:18px 22px;font-size:13px;color:#1F1B24;">
      <p style="margin-top:0;"><strong>Title / Department:</strong> $(ConvertTo-HtmlSafe $title) · $(ConvertTo-HtmlSafe $department)<br/>
      <strong>Office / Start Date:</strong> $(ConvertTo-HtmlSafe $office) · $(ConvertTo-HtmlSafe $startDate)<br/>
      <strong>License / Teams Phone:</strong> $(ConvertTo-HtmlSafe $licenseLabel) · $(ConvertTo-HtmlSafe $(if ($teamsPhoneRaw) { $teamsPhoneRaw } else { 'None' }))</p>
      <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:12.5px;margin-top:10px;">
        <tr>
          <th align="left" style="padding:8px 10px;background:#4C4256;color:#FFFFFF;">Step</th>
          <th align="left" style="padding:8px 10px;background:#4C4256;color:#FFFFFF;">Status</th>
          <th align="left" style="padding:8px 10px;background:#327864;color:#FFFFFF;">Verified Output</th>
        </tr>
        $($itStepRows -join "`n")
      </table>
    </td></tr>
  </table>
</div>
"@
        Send-KeithProvisioningGraphMail `
            -ToAddresses $script:InternalItEmails `
            -CcAddresses @() `
            -Subject "[KEITH Internal IT] Onboarding Verified Summary - $employeeName ($assignedEmail)" `
            -HtmlBody $itOnbHtml
        Add-ProvisionLog "[Step 8] Sent Internal IT Onboarding Verified Summary email to $($script:InternalItEmails -join ', ')."
    }
    catch {
        Add-ProvisionLog "[Step 8] WARNING sending Internal IT Onboarding Summary email (non-blocking): $($_.Exception.Message)"
    }

    $teamsHelperPath = 'C:\PS\Keith-LifecycleTeams.ps1'
    if (Test-Path -LiteralPath $teamsHelperPath -PathType Leaf) {
        try {
            . $teamsHelperPath
            $onbFacts = @(
                @{ title = 'Employee';              value = "$employeeName ($assignedEmail)" }
                @{ title = 'Role / Dept / Office';  value = "$title | $department | $office" }
                @{ title = 'License / Phone';       value = "$licenseLabel | $(if ($teamsPhoneRaw) { $teamsPhoneRaw } else { 'No Teams Phone' })" }
                @{ title = 'Network Drives';         value = "[$($driveStepStatus.ToUpper())] $driveStepDetail" }
                @{ title = 'IT Data Hub (Firebase)'; value = "[$($fbSyncStatus.ToUpper())] $fbSyncDetail" }
            )
            Send-KeithLifecycleTeamsCard `
                -Title "Onboarding Completed: $employeeName" `
                -Subtitle "Handoff $handoffId | State: $finalStatePreview" `
                -Color $(if ($finalStatePreview -eq 'Completed') { 'Good' } else { 'Warning' }) `
                -Facts $onbFacts `
                -ActionUrl "https://keith-dc01:8765/?tab=it-history" `
                -ActionLabel "View Audit Ledger" | Out-Null
            Add-ProvisionLog "[Step 8] Posted Onboarding Verified Summary card to Teams channel."
        }
        catch {
            Add-ProvisionLog "[Step 8] Teams card warning (non-blocking): $($_.Exception.Message)"
        }
    }
    # 7c. Refresh live portal caches (Export-KeithUsers.ps1 & Export-KeithOnboardOptions.ps1)
    if (Test-Path -LiteralPath $script:ExportUsersScript -PathType Leaf) {
        try {
            & $script:ExportUsersScript | Out-Null
            Add-ProvisionLog "[Step 7] Refreshed directory cache via $($script:ExportUsersScript)."
        }
        catch {
            Add-ProvisionLog "[Step 7] Note running Export-KeithUsers.ps1: $($_.Exception.Message)"
        }
    }
    if (Test-Path -LiteralPath $script:ExportOnboardOptionsScript -PathType Leaf) {
        try {
            & $script:ExportOnboardOptionsScript | Out-Null
            Add-ProvisionLog "[Step 7] Refreshed onboard options cache via $($script:ExportOnboardOptionsScript)."
        }
        catch {
            Add-ProvisionLog "[Step 7] Note running Export-KeithOnboardOptions.ps1: $($_.Exception.Message)"
        }
    }

    # 7d. Finalize job status JSON & submissions.json ledger
    $finalState = if ($script:HasWarnings) { 'CompletedWithWarnings' } else { 'Completed' }
    $completedIso = (Get-Date).ToUniversalTime().ToString('o')
    $finalDetail = if ($dqSent) {
        "Audit logged, DQ email sent (IT CC only), portal caches refreshed ($finalState)."
    } else {
        "Audit logged & caches refreshed; DQ email had warning ($finalState)."
    }

    $script:JobState.state        = $finalState
    $script:JobState.completedAt  = $completedIso
    $script:JobState.currentStage = if ($finalState -eq 'Completed') { 'Provisioning Completed' } else { 'Provisioning Completed with Warnings' }
    Set-StepState -Key 'finalize' -Status $(if ($dqSent) { 'completed' } else { 'warning' }) -Detail $finalDetail

    Update-SubmissionsLedgerRecord -HandoffId $handoffId -Patch @{
        status             = $finalState
        provisioningStatus = $finalState
        completedAt        = $completedIso
        updatedAt          = $completedIso
        dqEmailSent        = $dqSent
        keithEngageStatus  = $keithEngageStatus
        keithEngageDetail  = $keithEngageDetail
        driveAccessStatus  = $driveStepStatus
        driveAccessDetail  = $driveStepDetail
        itDataHubStatus    = $fbSyncStatus
        itDataHubDetail    = $fbSyncDetail
        executionLog       = @($script:LogBuffer.ToArray())
    }

    Add-ProvisionLog "Provisioning finished for $employeeName ($assignedEmail) with state=$finalState."
}
catch {
    $errMsg = $_.Exception.Message
    $failedIso = (Get-Date).ToUniversalTime().ToString('o')
    $script:JobState.state        = 'Failed'
    $script:JobState.completedAt  = $failedIso
    $script:JobState.currentStage = "Failed at $($script:CurrentKey): $errMsg"
    Set-StepState -Key $script:CurrentKey -Status 'failed' -Detail $errMsg
    Add-ProvisionLog "[ERROR] Fatal provisioning failure: $errMsg"

    Update-SubmissionsLedgerRecord -HandoffId $handoffId -Patch @{
        status             = 'Failed'
        provisioningStatus = 'Failed'
        updatedAt          = $failedIso
        executionLog       = @($script:LogBuffer.ToArray())
    }
    throw
}
finally {
    if ($exoConnected)   { try { Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue } catch {} }
    if ($teamsConnected) { try { Disconnect-MicrosoftTeams -ErrorAction SilentlyContinue } catch {} }
    if ($mgConnected)    { try { Disconnect-MgGraph -ErrorAction SilentlyContinue } catch {} }
    if ($transcriptStarted) { try { Stop-Transcript | Out-Null } catch {} }
}
