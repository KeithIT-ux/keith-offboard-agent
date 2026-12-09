<#
.SYNOPSIS
    Read-only / live upstream self-healing sweep from Live Active Directory (KEITH-DC01)
    and Microsoft Entra ID (Graph REST cert auth) into Azure SQL (KeithPeopleLifecycleDB).

.DESCRIPTION
    Reconciles KEITH-controlled upstream sources into [m365].[EmployeeState]:
      1. Entra ID "No MFA" group (84a89bcb-0a34-43f8-abba-1bedd3429b7a) -> MfaEnabled, InNoMfaStagingGroup
      2. Entra ID assignedLicenses -> LicenseTierFormatted, PhoneSystems, AudioConferencing
      3. Active Directory (enabled @keithteam.com users) -> DisplayName, Title, Department,
         OfficeLocation, ManagerName, ManagerEmail, LicensesCerts (sanitized AD Fax)
    Never modifies Portal-only Non-M365 fields or Terminated/OnLeave lifecycle states.
    Any changed employee is flagged NeedsImmediateSync=1 so the Firebase reconciler
    pushes and read-back verifies the fix in D'Angelo's IT Data Hub.
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [string]$TriggerSource = 'UpstreamSelfHeal'
)

$ErrorActionPreference = 'Stop'
[System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12

. 'C:\PS\Keith-LifecycleAzureSql.ps1'

function ConvertTo-UpstreamBase64Url {
    param([byte[]]$Bytes)
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-UpstreamGraphAccessToken {
    $certCid = 'f08253c0-3d62-48bd-941d-dd11a5f21188'
    $certTid = '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21'
    $thumbList = New-Object 'System.Collections.Generic.List[string]'
    foreach ($tp in @('0E673ED21A53BA27FFC1691772AD84823E0F2E0C', '4D29BAC84723D2F955A5070DE0A07C427186C90E')) {
        $thumbList.Add($tp)
    }

    $certXmlPath = 'C:\PS\KeithScriptCert.XML'
    if (Test-Path -LiteralPath $certXmlPath -PathType Leaf) {
        try {
            $xmlCfg = Import-Clixml -Path $certXmlPath -ErrorAction Stop
            if ($xmlCfg.thumbprint) {
                $xmlTp = ([string]$xmlCfg.thumbprint).Trim().ToUpperInvariant()
                if ($xmlTp) {
                    if ($thumbList.Contains($xmlTp)) { [void]$thumbList.Remove($xmlTp) }
                    $thumbList.Insert(0, $xmlTp)
                }
            }
            if ($xmlCfg.clientID -and -not [string]::IsNullOrWhiteSpace([string]$xmlCfg.clientID)) { $certCid = ([string]$xmlCfg.clientID).Trim() }
            if ($xmlCfg.tenantID -and -not [string]::IsNullOrWhiteSpace([string]$xmlCfg.tenantID)) { $certTid = ([string]$xmlCfg.tenantID).Trim() }
        } catch {}
    }

    $allCerts = @(Get-ChildItem -Path 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\My' -ErrorAction SilentlyContinue | Where-Object { $_.HasPrivateKey })
    $cert = $null
    foreach ($wantTp in $thumbList) {
        $cert = $allCerts | Where-Object { $_.Thumbprint -ieq $wantTp } | Select-Object -First 1
        if ($cert) { break }
    }
    if (-not $cert) {
        $cert = $allCerts | Where-Object { $_.Subject -match 'KEITH-DC01-Offboard|Keith Onboarding' } | Select-Object -First 1
    }
    if (-not $cert) { throw "No Graph client certificate with private key found in LocalMachine\My or CurrentUser\My." }

    $tokenUrl = "https://login.microsoftonline.com/$certTid/oauth2/v2.0/token"
    $nowSec   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $x5t      = ConvertTo-UpstreamBase64Url -Bytes ($cert.GetCertHash())
    $hdrJson  = (@{ alg = 'RS256'; typ = 'JWT'; x5t = $x5t } | ConvertTo-Json -Compress)
    $payJson  = (@{
        aud = $tokenUrl
        iss = $certCid
        sub = $certCid
        jti = [guid]::NewGuid().ToString()
        nbf = $nowSec - 60
        exp = $nowSec + 600
    } | ConvertTo-Json -Compress)

    $signingInput = "$(ConvertTo-UpstreamBase64Url ([Text.Encoding]::UTF8.GetBytes($hdrJson))).$(ConvertTo-UpstreamBase64Url ([Text.Encoding]::UTF8.GetBytes($payJson)))"
    Add-Type -AssemblyName System.Core -ErrorAction SilentlyContinue
    $rsa = [System.Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
    if (-not $rsa) { throw "RSACertificateExtensions::GetRSAPrivateKey returned null for thumbprint $($cert.Thumbprint)." }
    $sigBytes = $rsa.SignData([Text.Encoding]::UTF8.GetBytes($signingInput), [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $assertion = "$signingInput.$(ConvertTo-UpstreamBase64Url $sigBytes)"

    $resp = Invoke-RestMethod -Method Post -Uri $tokenUrl -ContentType 'application/x-www-form-urlencoded' -TimeoutSec 20 -Body @{
        client_id             = $certCid
        scope                 = 'https://graph.microsoft.com/.default'
        client_assertion_type = 'urn:ietf:params:oauth:client-assertion-type:jwt-bearer'
        client_assertion      = $assertion
        grant_type            = 'client_credentials'
    }
    return [string]$resp.access_token
}

function Get-AllGraphPages {
    param([string]$Url, [hashtable]$Headers)
    $list = New-Object 'System.Collections.Generic.List[object]'
    $next = $Url
    while (-not [string]::IsNullOrWhiteSpace($next)) {
        $resp = Invoke-RestMethod -Method Get -Uri $next -Headers $Headers -TimeoutSec 30
        if ($resp -and $null -ne $resp.value) {
            foreach ($item in @($resp.value)) { $list.Add($item) }
        }
        $nlProp = $resp.PSObject.Properties['@odata.nextLink']
        $next = if ($nlProp -and $nlProp.Value) { [string]$nlProp.Value } else { $null }
    }
    return @($list.ToArray())
}

function Resolve-KeithLicenseTierFromSkus {
    param([string[]]$PartNumbers)
    if (-not $PartNumbers -or $PartNumbers.Count -eq 0) { return '' }
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $PartNumbers) { if ($p) { [void]$set.Add($p) } }

    if ($set.Contains('SPE_E5'))                                                            { return 'Microsoft 365 E5' }
    if ($set.Contains('SPE_E3'))                                                            { return 'Microsoft 365 E3' }
    if ($set.Contains('SPB'))                                                               { return 'Microsoft 365 Business Premium' }
    if ($set.Contains('O365_BUSINESS_PREMIUM') -or $set.Contains('SMB_BUSINESS_PREMIUM'))   { return 'Microsoft 365 Business Standard' }
    if ($set.Contains('O365_BUSINESS_ESSENTIALS') -or $set.Contains('SMB_BUSINESS_ESSENTIALS')) { return 'Microsoft 365 Business Basic' }
    if ($set.Contains('ENTERPRISEPREMIUM'))                                                 { return 'Office 365 E5' }
    if ($set.Contains('ENTERPRISEPACK'))                                                    { return 'Office 365 E3' }
    if ($set.Contains('STANDARDPACK'))                                                      { return 'Office 365 E1' }
    if ($set.Contains('EXCHANGEENTERPRISE'))                                                { return 'Exchange Online (Plan 2)' }
    if ($set.Contains('EXCHANGESTANDARD'))                                                  { return 'Exchange Online (Plan 1)' }
    if ($set.Contains('SPE_F1') -or $set.Contains('Microsoft_365_F3'))                      { return 'Microsoft 365 F3' }
    return ''
}

function Sanitize-KeithAdCerts {
    param([string]$FaxValue)
    if ([string]::IsNullOrWhiteSpace($FaxValue)) { return '' }
    $v = $FaxValue.Trim()
    # Ignore phone/fax numbers
    if ($v -match '^\+?[\d\s\-().]{7,}$' -or $v -match '\d{3}[-.\s)]\d{3}') { return '' }
    return $v
}

# 1. Acquire Graph Token & Fetch Live Entra Data
$token   = Get-UpstreamGraphAccessToken
$gHdr    = @{ Authorization = "Bearer $token"; Accept = 'application/json' }
$noMfaId = '84a89bcb-0a34-43f8-abba-1bedd3429b7a'

$skuMap = @{}
$skusRaw = Get-AllGraphPages -Url 'https://graph.microsoft.com/v1.0/subscribedSkus' -Headers $gHdr
foreach ($sk in $skusRaw) {
    if ($sk.skuId -and $sk.skuPartNumber) { $skuMap[[string]$sk.skuId] = [string]$sk.skuPartNumber }
}

$noMfaSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$noMfaRaw = Get-AllGraphPages -Url "https://graph.microsoft.com/v1.0/groups/$noMfaId/members/microsoft.graph.user?`$select=userPrincipalName,mail&`$top=999" -Headers $gHdr
foreach ($m in $noMfaRaw) {
    if ($m.userPrincipalName) { [void]$noMfaSet.Add(([string]$m.userPrincipalName).Trim().ToLowerInvariant()) }
    if ($m.mail)              { [void]$noMfaSet.Add(([string]$m.mail).Trim().ToLowerInvariant()) }
}

$entraMap = @{}
$entraUsers = Get-AllGraphPages -Url "https://graph.microsoft.com/v1.0/users?`$select=userPrincipalName,mail,accountEnabled,assignedLicenses&`$top=999" -Headers $gHdr
foreach ($eu in $entraUsers) {
    $keys = @()
    if ($eu.mail)              { $keys += ([string]$eu.mail).Trim().ToLowerInvariant() }
    if ($eu.userPrincipalName) { $keys += ([string]$eu.userPrincipalName).Trim().ToLowerInvariant() }
    $parts = New-Object 'System.Collections.Generic.List[string]'
    foreach ($al in @($eu.assignedLicenses)) {
        if ($al.skuId -and $skuMap.ContainsKey([string]$al.skuId)) { $parts.Add($skuMap[[string]$al.skuId]) }
    }
    $partArr  = @($parts.ToArray())
    $hasPhone = (@($partArr | Where-Object { $_ -match '^MCOEV|TEAMS_PHONE|PHONESYSTEM' }).Count -gt 0)
    $hasAudio = (@($partArr | Where-Object { $_ -match 'MCOMEET|AUDIO_CONF' }).Count -gt 0)
    $entry = [pscustomobject]@{
        AccountEnabled    = [bool]$eu.accountEnabled
        PartNumbers       = $partArr
        LicenseTier       = (Resolve-KeithLicenseTierFromSkus -PartNumbers $partArr)
        PhoneSystems      = if ($hasPhone) { 'On' } else { 'Off' }
        AudioConferencing = if ($hasAudio) { 'On' } else { 'Off' }
    }
    foreach ($k in ($keys | Select-Object -Unique)) {
        if ($k -like '*@keithteam.com') { $entraMap[$k] = $entry }
    }
}

# 2. Fetch Live Active Directory Data (KEITH-DC01)
Import-Module ActiveDirectory -ErrorAction Stop
$adUsers = Get-ADUser -Filter "Mail -like '*@keithteam.com' -or UserPrincipalName -like '*@keithteam.com'" -Properties Mail,UserPrincipalName,DisplayName,Title,Department,Office,Manager,FacsimileTelephoneNumber,Enabled
$dnToAd = @{}
$adMap  = @{}
foreach ($au in $adUsers) {
    $dnToAd[[string]$au.DistinguishedName] = $au
    $kList = @()
    if ($au.Mail)              { $kList += ([string]$au.Mail).Trim().ToLowerInvariant() }
    if ($au.UserPrincipalName) { $kList += ([string]$au.UserPrincipalName).Trim().ToLowerInvariant() }
    foreach ($k in ($kList | Select-Object -Unique)) {
        if ($k -like '*@keithteam.com') { $adMap[$k] = $au }
    }
}

# 3. Compare Against Azure SQL [m365].[EmployeeState] (Active non-Terminated staff)
$diffs         = New-Object 'System.Collections.Generic.List[object]'
$disabledWarns = New-Object 'System.Collections.Generic.List[string]'
$updatedEmails = New-Object 'System.Collections.Generic.List[string]'

$conn = Open-KeithAzureSqlConnection
try {
    $sel = $conn.CreateCommand()
    $sel.CommandText = @"
SELECT [EmployeeEmail],[LifecycleStatus],[DisplayName],[Title],[LicensesCerts],[Department],
       [OfficeLocation],[ManagerName],[ManagerEmail],[LicenseTierFormatted],
       [MfaEnabled],[InNoMfaStagingGroup],[PhoneSystems],[AudioConferencing]
FROM [m365].[EmployeeState]
WHERE [LifecycleStatus] <> 'Terminated'
ORDER BY [DisplayName], [EmployeeEmail];
"@
    $rdr = $sel.ExecuteReader()
    $sqlRows = New-Object 'System.Collections.Generic.List[object]'
    while ($rdr.Read()) {
        $sqlRows.Add([pscustomobject]@{
            Email               = ([string]$rdr['EmployeeEmail']).Trim().ToLowerInvariant()
            LifecycleStatus     = [string]$rdr['LifecycleStatus']
            DisplayName         = if ($rdr['DisplayName']          -ne [DBNull]::Value) { ([string]$rdr['DisplayName']).Trim() }          else { '' }
            Title               = if ($rdr['Title']                -ne [DBNull]::Value) { ([string]$rdr['Title']).Trim() }                else { '' }
            LicensesCerts       = if ($rdr['LicensesCerts']        -ne [DBNull]::Value) { ([string]$rdr['LicensesCerts']).Trim() }        else { '' }
            Department          = if ($rdr['Department']           -ne [DBNull]::Value) { ([string]$rdr['Department']).Trim() }           else { '' }
            OfficeLocation      = if ($rdr['OfficeLocation']       -ne [DBNull]::Value) { ([string]$rdr['OfficeLocation']).Trim() }       else { '' }
            ManagerName         = if ($rdr['ManagerName']          -ne [DBNull]::Value) { ([string]$rdr['ManagerName']).Trim() }          else { '' }
            ManagerEmail        = if ($rdr['ManagerEmail']         -ne [DBNull]::Value) { ([string]$rdr['ManagerEmail']).Trim() }         else { '' }
            LicenseTier         = if ($rdr['LicenseTierFormatted'] -ne [DBNull]::Value) { ([string]$rdr['LicenseTierFormatted']).Trim() } else { '' }
            MfaEnabled          = if ($rdr['MfaEnabled']           -ne [DBNull]::Value) { ([string]$rdr['MfaEnabled']).Trim() }           else { '' }
            InNoMfaStagingGroup = if ($rdr['InNoMfaStagingGroup']  -isnot [DBNull])     { [bool]$rdr['InNoMfaStagingGroup'] }             else { $false }
            PhoneSystems        = if ($rdr['PhoneSystems']         -ne [DBNull]::Value) { ([string]$rdr['PhoneSystems']).Trim() }         else { '' }
            AudioConferencing   = if ($rdr['AudioConferencing']    -ne [DBNull]::Value) { ([string]$rdr['AudioConferencing']).Trim() }    else { '' }
        })
    }
    $rdr.Close()

    foreach ($row in $sqlRows) {
        $em = $row.Email
        $ad = if ($adMap.ContainsKey($em))    { $adMap[$em] }    else { $null }
        $en = if ($entraMap.ContainsKey($em)) { $entraMap[$em] } else { $null }

        if ($ad -and (-not $ad.Enabled)) {
            if ($row.LifecycleStatus -eq 'Active') {
                $disabledWarns.Add("$($row.DisplayName) ($em) is Active in SQL but Disabled in AD")
            }
            continue
        }

        $changes = [ordered]@{}

        # A. Live Entra No-MFA Group
        if ($en -and $en.AccountEnabled) {
            $liveInNoMfa = $noMfaSet.Contains($em)
            $liveMfa     = if ($liveInNoMfa) { 'No' } else { 'Yes' }
            if ($row.MfaEnabled -ne $liveMfa -or $row.InNoMfaStagingGroup -ne $liveInNoMfa) {
                $changes['MfaEnabled']          = @{ Old = $row.MfaEnabled; New = $liveMfa; Source = 'Entra:NoMFA' }
                $changes['InNoMfaStagingGroup'] = @{ Old = [string]$row.InNoMfaStagingGroup; New = [string]$liveInNoMfa; Source = 'Entra:NoMFA' }
            }

            # B. Live Entra Licenses
            if ($en.LicenseTier -and $row.LicenseTier -ne $en.LicenseTier) {
                $changes['LicenseTierFormatted'] = @{ Old = $row.LicenseTier; New = $en.LicenseTier; Source = 'Entra:License' }
            }
            if ($row.PhoneSystems -ne $en.PhoneSystems) {
                $changes['PhoneSystems'] = @{ Old = $row.PhoneSystems; New = $en.PhoneSystems; Source = 'Entra:License' }
            }
            if ($row.AudioConferencing -ne $en.AudioConferencing) {
                $changes['AudioConferencing'] = @{ Old = $row.AudioConferencing; New = $en.AudioConferencing; Source = 'Entra:License' }
            }
        }

        # C. Live Active Directory Profile Attributes (non-empty AD values only)
        if ($ad -and $ad.Enabled) {
            $adDisp = if ($ad.DisplayName) { ([string]$ad.DisplayName).Trim() } else { '' }
            $adTitl = if ($ad.Title)       { ([string]$ad.Title).Trim() }       else { '' }
            $adDept = if ($ad.Department)  { ([string]$ad.Department).Trim() }  else { '' }
            $adOff  = if ($ad.Office)      { ([string]$ad.Office).Trim() }      else { '' }
            $adCert = Sanitize-KeithAdCerts ([string]$ad.FacsimileTelephoneNumber)

            $adMgrName = ''; $adMgrMail = ''
            if ($ad.Manager -and $dnToAd.ContainsKey([string]$ad.Manager)) {
                $mObj = $dnToAd[[string]$ad.Manager]
                if ($mObj.DisplayName) { $adMgrName = ([string]$mObj.DisplayName).Trim() }
                if ($mObj.Mail)        { $adMgrMail = ([string]$mObj.Mail).Trim().ToLowerInvariant() }
            }

            if ($adDisp    -and $row.DisplayName    -ne $adDisp)    { $changes['DisplayName']    = @{ Old = $row.DisplayName;    New = $adDisp;    Source = 'AD' } }
            if ($adTitl    -and $row.Title          -ne $adTitl)    { $changes['Title']          = @{ Old = $row.Title;          New = $adTitl;    Source = 'AD' } }
            if ($adDept    -and $row.Department     -ne $adDept)    { $changes['Department']     = @{ Old = $row.Department;     New = $adDept;    Source = 'AD' } }
            if ($adOff     -and $row.OfficeLocation -ne $adOff)     { $changes['OfficeLocation'] = @{ Old = $row.OfficeLocation; New = $adOff;     Source = 'AD' } }
            if ($adMgrName -and $row.ManagerName    -ne $adMgrName) { $changes['ManagerName']    = @{ Old = $row.ManagerName;    New = $adMgrName; Source = 'AD' } }
            if ($adMgrMail -and $row.ManagerEmail   -ne $adMgrMail) { $changes['ManagerEmail']   = @{ Old = $row.ManagerEmail;   New = $adMgrMail; Source = 'AD' } }
            if ($adCert    -and $row.LicensesCerts  -ne $adCert)    { $changes['LicensesCerts']  = @{ Old = $row.LicensesCerts;  New = $adCert;    Source = 'AD' } }
        }

        if ($changes.Count -eq 0) { continue }

        foreach ($colName in $changes.Keys) {
            if ($colName -eq 'InNoMfaStagingGroup') { continue }
            $ch = $changes[$colName]
            $diffs.Add([pscustomobject]@{
                Email  = $em
                Source = $ch.Source
                Field  = $colName
                SqlOld = $ch.Old
                Live   = $ch.New
            })
        }

        if (-not $DryRun) {
            $setClauses = New-Object 'System.Collections.Generic.List[string]'
            $upd = $conn.CreateCommand()
            foreach ($colName in $changes.Keys) {
                $pName = "@p_$colName"
                $setClauses.Add("[$colName] = $pName")
                if ($colName -eq 'InNoMfaStagingGroup') {
                    $bVal = if ($changes[$colName].New -eq 'True') { 1 } else { 0 }
                    [void]$upd.Parameters.Add($pName, [System.Data.SqlDbType]::Bit)
                    $upd.Parameters[$pName].Value = $bVal
                } else {
                    Set-KeithSqlParam $upd $pName ([string]$changes[$colName].New) 512
                }
            }
            $setClauses.Add("[UpdatedAtUtc] = SYSUTCDATETIME()")
            $upd.CommandText = "UPDATE [m365].[EmployeeState] SET $($setClauses -join ', ') WHERE [EmployeeEmail] = @Email;"
            Set-KeithSqlParam $upd '@Email' $em 256
            [void]$upd.ExecuteNonQuery()

            # Flag for immediate Firebase sync
            $flg = $conn.CreateCommand()
            $flg.CommandText = "UPDATE [sync].[EmployeeSyncStatus] SET [NeedsImmediateSync] = 1, [AllCollectionsVerified] = 0 WHERE [EmployeeEmail] = @Email;"
            Set-KeithSqlParam $flg '@Email' $em 256
            [void]$flg.ExecuteNonQuery()

            # Log each repaired attribute in [m365].[AttributeAudit] (visible in Portal Lifecycle DB -> Attribute Audit)
            $shId = "SELFHEAL-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            foreach ($colName in $changes.Keys) {
                if ($colName -eq 'InNoMfaStagingGroup') { continue }
                try {
                    $au = $conn.CreateCommand()
                    $au.CommandText = @"
INSERT INTO [m365].[AttributeAudit]
    ([HandoffId],[WorkflowType],[EmployeeEmail],[AttributeName],[BeforeValue],[AfterValue],[VerificationSummary])
VALUES (@H, 'UpstreamSelfHeal', @E, @A, @B, @N, @V);
"@
                    Set-KeithSqlParam $au '@H' $shId 64
                    Set-KeithSqlParam $au '@E' $em 256
                    Set-KeithSqlParam $au '@A' $colName 128
                    Set-KeithSqlParam $au '@B' ([string]$changes[$colName].Old) 1000
                    Set-KeithSqlParam $au '@N' ([string]$changes[$colName].New) 1000
                    Set-KeithSqlParam $au '@V' ("Auto-healed from $($changes[$colName].Source) ($TriggerSource)") 500
                    [void]$au.ExecuteNonQuery()
                } catch {}
            }

            $updatedEmails.Add($em)
        }
    }
} finally {
    $conn.Close()
}

if ($DryRun) {
    Write-Host "`n  === DRY-RUN UPSTREAM SELF-HEAL DIFF SUMMARY (0 WRITES PERFORMED) ===" -ForegroundColor Yellow
    Write-Host ("    Entra 'No MFA' Group Members Scanned : {0}" -f $noMfaSet.Count) -ForegroundColor Gray
    Write-Host ("    Entra @keithteam.com Users Scanned   : {0}" -f $entraMap.Count) -ForegroundColor Gray
    Write-Host ("    AD @keithteam.com Users Scanned      : {0}" -f $adMap.Count) -ForegroundColor Gray
    Write-Host ("    Total Field Mismatches Detected      : {0}" -f $diffs.Count) -ForegroundColor Cyan

    Write-Host "`n  --- Mismatches Grouped by Field ---" -ForegroundColor Cyan
    $diffs | Group-Object Field | Select-Object Name, Count | Format-Table -AutoSize

    Write-Host "  --- Entra MFA & License Mismatches ---" -ForegroundColor Yellow
    $diffs | Where-Object { $_.Source -like 'Entra:*' } | Format-Table -AutoSize

    Write-Host "  --- Sample AD Profile Mismatches (first 25) ---" -ForegroundColor Yellow
    $diffs | Where-Object { $_.Source -eq 'AD' } | Select-Object -First 25 | Format-Table -AutoSize

    if ($disabledWarns.Count -gt 0) {
        Write-Host "  --- Audit Warning: Active in SQL but Disabled in AD (NOT auto-terminated) ---" -ForegroundColor Magenta
        $disabledWarns | ForEach-Object { Write-Host "    * $_" -ForegroundColor Magenta }
    }
}

if (-not $DryRun) {
    try {
        $tsLog = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        Add-Content -LiteralPath 'C:\PS\Logs\azuresql-firebase-reconciler.log' -Value "[$tsLog] [$TriggerSource] Upstream AD/Entra Self-Heal -> UpdatedUsers=$($updatedEmails.Count), FieldFixes=$($diffs.Count), DisabledInAdWarnings=$($disabledWarns.Count)" -Encoding UTF8
    } catch {}
}

return [ordered]@{
    dryRun          = [bool]$DryRun
    diffCount       = $diffs.Count
    updatedUsers    = $updatedEmails.Count
    disabledInAdCnt = $disabledWarns.Count
}