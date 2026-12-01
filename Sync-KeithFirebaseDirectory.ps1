<#
.SYNOPSIS
    Syncs KEITH People & Access Portal lifecycle events (Onboard, Update, Offboard)
    from KEITH-DC01 into Firebase Firestore IT Data Hub (secret-cortex-083b3) with
    mandatory post-write read-back & HTTP 404 delete verification.

.NOTES
    - Pure PowerShell 5.1 / .NET 4.8 (zero external module dependencies).
    - Scope: ONLY database ai-studio-itdatahub-fe48d499-7b60-475e-ac31-cccf928c369c
      collections: users, terminated_users, m365, teams_phones.
    - Never touches Seating Map DB or pc_specs/softwares/adobe/autodesk/bentley/bluebeam/data_plans.
    - Uses explicit updateMask.fieldPaths on PATCH so pcAssigned, birthDate, advancementRolls stay intact.
    - Offboard uses strict verify-before-delete AND post-delete HTTP 404 verification.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Onboard', 'Update', 'Offboard')][string]$Action,
    [Parameter(Mandatory)][string]$Email,
    [string]$PreviousEmail = '',
    [string]$DisplayName = '',
    [string]$Title = '',
    [string]$Department = '',
    [string]$Location = '',
    [string]$Manager = '',
    [string]$ManagerEmail = '',
    [string]$StartDate = '',
    [string[]]$TeamsGroups = @(),
    [string]$LicenseTier = '',
    [string]$MfaEnabled = 'Yes',
    [string]$AssignedDate = '',
    [string]$PhoneNumber = '',
    [ValidateSet('', 'On', 'Off')][string]$PhoneSystems = '',
    [ValidateSet('', 'On', 'Off')][string]$AudioConferencing = '',
    [ValidateSet('MarkInactive', 'Delete', 'Keep')][string]$OffboardM365Mode = 'MarkInactive',
    [string]$VaultKeyPath = 'C:\PS\Vault\keith-firebase-sa.json',
    [string]$AuditCsvPath = 'C:\PS\Logs\Firebase-Sync-Audit.csv',
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$script:HubDatabaseId = 'ai-studio-itdatahub-fe48d499-7b60-475e-ac31-cccf928c369c'

# --- Hard Exclusion Guardrail (never sync service/admin/shared accounts) ---
$cleanEmail = $Email.Trim().ToLowerInvariant()
$cleanPrev  = if ($PreviousEmail) { $PreviousEmail.Trim().ToLowerInvariant() } else { '' }
$aliasPart  = ($cleanEmail -split '@')[0]

$excludedExact = @('knaadmin@keithteam.com', 'kb4admin@keithteam.com', 'it@keithteam.com', 'admin@keithteam.com')
if ($excludedExact -contains $cleanEmail -or $aliasPart -match '^(crew\d+|svc[-_]|service|shared|room|conf|test)') {
    $skipObj = [ordered]@{
        ok             = $true
        skipped        = $true
        verified       = $true
        reason         = "Protected/non-human account '$cleanEmail' excluded from Firebase IT Data Hub sync."
        summary        = "Skipped protected/non-human account ($cleanEmail)."
        dryRun         = [bool]$DryRun
        actionCount    = 0
        actions        = @()
        verifiedChecks = @()
        logs           = @("[SKIP] Protected/non-human account '$cleanEmail' excluded.")
    }
    return [pscustomobject]$skipObj
}

if (-not (Test-Path -LiteralPath $VaultKeyPath)) {
    throw "Firebase service account key not found at '$VaultKeyPath'."
}
$sa = Get-Content -LiteralPath $VaultKeyPath -Raw | ConvertFrom-Json

# --- Pure .NET PKCS#8 RS256 Signer ---
if (-not ('KeithPkcs8Signer' -as [type])) {
    Add-Type -ReferencedAssemblies 'System.Core' -TypeDefinition '
using System;
using System.IO;
using System.Security.Cryptography;

public static class KeithPkcs8Signer
{
    private static int ReadLength(BinaryReader br)
    {
        int b = br.ReadByte();
        if (b < 0x80) return b;
        int count = b & 0x7F;
        int len = 0;
        for (int i = 0; i < count; i++) len = (len << 8) | br.ReadByte();
        return len;
    }
    private static int ReadTag(BinaryReader br, byte expected)
    {
        byte tag = br.ReadByte();
        if (tag != expected) throw new InvalidDataException("Unexpected ASN.1 tag: 0x" + tag.ToString("X2"));
        return ReadLength(br);
    }
    private static byte[] ReadInteger(BinaryReader br)
    {
        int len = ReadTag(br, 0x02);
        byte[] raw = br.ReadBytes(len);
        int offset = 0;
        while (offset < raw.Length - 1 && raw[offset] == 0x00) offset++;
        if (offset == 0) return raw;
        byte[] trimmed = new byte[raw.Length - offset];
        Buffer.BlockCopy(raw, offset, trimmed, 0, trimmed.Length);
        return trimmed;
    }
    private static byte[] PadLeft(byte[] src, int targetLen)
    {
        if (src.Length == targetLen) return src;
        if (src.Length > targetLen) throw new InvalidDataException("RSA integer exceeds target length.");
        byte[] dst = new byte[targetLen];
        Buffer.BlockCopy(src, 0, dst, targetLen - src.Length, src.Length);
        return dst;
    }
    public static byte[] SignRs256(string pkcs8Pem, byte[] payloadBytes)
    {
        string b64 = pkcs8Pem
            .Replace("-----BEGIN PRIVATE KEY-----", "")
            .Replace("-----END PRIVATE KEY-----", "")
            .Replace("\r", "").Replace("\n", "").Trim();
        byte[] der = Convert.FromBase64String(b64);

        using (MemoryStream ms = new MemoryStream(der))
        using (BinaryReader br = new BinaryReader(ms))
        {
            ReadTag(br, 0x30);
            ReadInteger(br);
            int algLen = ReadTag(br, 0x30);
            br.ReadBytes(algLen);
            ReadTag(br, 0x04);
            ReadTag(br, 0x30);
            ReadInteger(br);

            byte[] mod = ReadInteger(br);
            int modLen  = mod.Length;
            int halfLen = modLen / 2;

            RSAParameters p = new RSAParameters();
            p.Modulus  = mod;
            p.Exponent = ReadInteger(br);
            p.D        = PadLeft(ReadInteger(br), modLen);
            p.P        = PadLeft(ReadInteger(br), halfLen);
            p.Q        = PadLeft(ReadInteger(br), halfLen);
            p.DP       = PadLeft(ReadInteger(br), halfLen);
            p.DQ       = PadLeft(ReadInteger(br), halfLen);
            p.InverseQ = PadLeft(ReadInteger(br), halfLen);

            using (RSACng rsa = new RSACng())
            {
                rsa.ImportParameters(p);
                return rsa.SignData(payloadBytes, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
            }
        }
    }
}
'
}

function ConvertTo-Base64Url([byte[]]$Bytes) {
    return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-FirestoreHeaders {
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $hdrJson = (@{ alg = 'RS256'; typ = 'JWT'; kid = $sa.private_key_id } | ConvertTo-Json -Compress)
    $clmJson = (@{
        iss   = $sa.client_email
        scope = 'https://www.googleapis.com/auth/cloud-platform'
        aud   = $sa.token_uri
        iat   = $now
        exp   = ($now + 3600)
    } | ConvertTo-Json -Compress)

    $unsigned = (ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($hdrJson))) + '.' + (ConvertTo-Base64Url ([Text.Encoding]::UTF8.GetBytes($clmJson)))
    $sigBytes = [KeithPkcs8Signer]::SignRs256($sa.private_key, [Text.Encoding]::UTF8.GetBytes($unsigned))
    $jwt      = $unsigned + '.' + (ConvertTo-Base64Url $sigBytes)

    $tokResp = Invoke-RestMethod -Method Post -Uri $sa.token_uri -ContentType 'application/x-www-form-urlencoded' -Body @{
        grant_type = 'urn:ietf:params:oauth:grant-type:jwt-bearer'
        assertion  = $jwt
    }
    return @{ Authorization = "Bearer $($tokResp.access_token)" }
}

# --- Value Normalizers Matching IT Data Hub Exact Conventions ---
function Format-HubLocation([string]$Loc) {
    if ([string]::IsNullOrWhiteSpace($Loc)) { return '' }
    $t = $Loc.Trim()
    switch -Regex ($t) {
        '(?i)^remote'                  { return 'Remote' }
        '(?i)^pompano'                 { return 'Pompano Beach' }
        '(?i)^orlando'                 { return 'Orlando' }
        '(?i)^west\s*palm|^wpb'        { return 'West Palm Beach' }
        '(?i)^miami'                   { return 'Miami' }
        '(?i)^port\s*st|^psl'          { return 'Port St. Lucie' }
        '(?i)^corp|^hq|^headquarters'  { return 'Corporate Office' }
        default                        { return $t }
    }
}

function Format-HubLicenseTier([string]$Lic) {
    if ([string]::IsNullOrWhiteSpace($Lic)) { return '' }
    $t = $Lic.Trim()
    switch -Regex ($t) {
        '(?i)standard|O365_BUSINESS_PREMIUM|SPB|business\s*premium' { return 'Microsoft 365 Business Standard' }
        '(?i)basic|O365_BUSINESS_ESSENTIALS'                        { return 'Microsoft 365 Business Basic' }
        '(?i)exchange|EXCHANGESTANDARD|plan\s*1'                    { return 'Exchange Online (Plan 1)' }
        default                                                     { return $t }
    }
}

function Format-HubStartDate([string]$Dt) {
    if ([string]::IsNullOrWhiteSpace($Dt)) { return '' }
    try { return ([datetime]$Dt).ToString('M/d/yyyy') } catch { return $Dt.Trim() }
}

function Format-HubIsoDate([string]$Dt) {
    if ([string]::IsNullOrWhiteSpace($Dt)) { return (Get-Date).ToString('yyyy-MM-dd') }
    try { return ([datetime]$Dt).ToString('yyyy-MM-dd') } catch { return (Get-Date).ToString('yyyy-MM-dd') }
}

function ConvertTo-HubTeamsGroupsJson([string[]]$Groups) {
    $clean = @($Groups | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.Trim() } | Select-Object -Unique)
    if ($clean.Count -eq 0) { return '[]' }
    return (ConvertTo-Json -InputObject @($clean) -Compress)
}

function ConvertTo-FsFields([hashtable]$Map) {
    $fs = [ordered]@{}
    foreach ($k in $Map.Keys) {
        $v = $Map[$k]
        if ($null -eq $v) { continue }
        $fs[$k] = @{ stringValue = [string]$v }
    }
    return $fs
}

function Get-FsStringVal($Doc, [string]$Field) {
    if (-not $Doc -or -not $Doc.fields) { return '' }
    $p = $Doc.fields.PSObject.Properties[$Field]
    if (-not $p -or -not $p.Value) { return '' }
    foreach ($t in @('stringValue', 'integerValue', 'doubleValue', 'booleanValue')) {
        $vp = $p.Value.PSObject.Properties[$t]
        if ($vp) { return [string]$vp.Value }
    }
    return ''
}

function Find-FsDocByEmail([hashtable]$Headers, [string]$BaseUrl, [string]$Collection, [string[]]$Emails) {
    $targets = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($em in $Emails) {
        if (-not [string]::IsNullOrWhiteSpace($em)) { [void]$targets.Add($em.Trim().ToLowerInvariant()) }
    }
    $pageToken = $null
    do {
        $uri = "$BaseUrl/${Collection}?pageSize=300"
        if ($pageToken) { $uri += "&pageToken=$([Uri]::EscapeDataString($pageToken))" }
        $resp = Invoke-RestMethod -Method Get -Uri $uri -Headers $Headers
        if ($resp -and $resp.PSObject.Properties['documents'] -and $resp.documents) {
            foreach ($d in $resp.documents) {
                $docEmail = (Get-FsStringVal $d 'email').Trim().ToLowerInvariant()
                if ($docEmail -and $targets.Contains($docEmail)) {
                    return $d
                }
            }
        }
        $pageToken = if ($resp -and $resp.PSObject.Properties['nextPageToken']) { $resp.nextPageToken } else { $null }
    } while ($pageToken)
    return $null
}

function Get-FsDocExact([hashtable]$Headers, [string]$BaseUrl, [string]$Collection, [string]$DocId) {
    $uri = "$BaseUrl/$Collection/$([Uri]::EscapeDataString($DocId))"
    try {
        $doc = Invoke-RestMethod -Method Get -Uri $uri -Headers $Headers -ErrorAction Stop
        return [ordered]@{ exists = $true; statusCode = 200; doc = $doc }
    } catch {
        $code = 0
        try { if ($_.Exception.Response) { $code = [int]$_.Exception.Response.StatusCode } } catch {}
        if ($code -eq 404) {
            return [ordered]@{ exists = $false; statusCode = 404; doc = $null }
        }
        throw
    }
}

function Test-FsDocMatchesFields([hashtable]$Headers, [string]$BaseUrl, [string]$Collection, [string]$DocId, [hashtable]$ExpectedFields) {
    $read = Get-FsDocExact -Headers $Headers -BaseUrl $BaseUrl -Collection $Collection -DocId $DocId
    if (-not $read.exists -or -not $read.doc) {
        return [ordered]@{ ok = $false; detail = "Read-back failed: $Collection/$DocId not found." }
    }
    $mismatches = New-Object 'System.Collections.Generic.List[string]'
    foreach ($k in $ExpectedFields.Keys) {
        $expVal = [string]$ExpectedFields[$k]
        $gotVal = Get-FsStringVal $read.doc $k
        if ($gotVal -ne $expVal) {
            $mismatches.Add("$k (expected='$expVal', got='$gotVal')")
        }
    }
    if ($mismatches.Count -gt 0) {
        return [ordered]@{ ok = $false; detail = "Read-back mismatch on $Collection/${DocId}: $($mismatches -join '; ')" }
    }
    return [ordered]@{ ok = $true; detail = "Verified $Collection/$DocId ($($ExpectedFields.Count) field(s) matched)" }
}

function Invoke-FsCreateDoc([hashtable]$Headers, [string]$BaseUrl, [string]$Collection, [string]$DocId, [hashtable]$FieldsMap) {
    $uri   = "$BaseUrl/${Collection}?documentId=$([Uri]::EscapeDataString($DocId))"
    $body  = ([ordered]@{ fields = (ConvertTo-FsFields $FieldsMap) } | ConvertTo-Json -Depth 8 -Compress)
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    return Invoke-RestMethod -Method Post -Uri $uri -Headers $Headers -ContentType 'application/json; charset=utf-8' -Body $bytes
}

function Invoke-FsPatchDoc([hashtable]$Headers, [string]$BaseUrl, [string]$Collection, [string]$DocId, [hashtable]$FieldsMap) {
    $maskParts = @($FieldsMap.Keys | ForEach-Object { "updateMask.fieldPaths=$([Uri]::EscapeDataString($_))" })
    $uri   = "$BaseUrl/$Collection/$([Uri]::EscapeDataString($DocId))?" + ($maskParts -join '&')
    $body  = ([ordered]@{ fields = (ConvertTo-FsFields $FieldsMap) } | ConvertTo-Json -Depth 8 -Compress)
    $bytes = [Text.Encoding]::UTF8.GetBytes($body)
    return Invoke-RestMethod -Method Patch -Uri $uri -Headers $Headers -ContentType 'application/json; charset=utf-8' -Body $bytes
}

# --- Main Execution ---
$headers = Get-FirestoreHeaders
$baseUrl = "https://firestore.googleapis.com/v1/projects/$($sa.project_id)/databases/$($script:HubDatabaseId)/documents"
$epochMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$searchEmails = @($cleanEmail)
if ($cleanPrev) { $searchEmails += $cleanPrev }

$normLocation = Format-HubLocation $Location
$normLicense  = Format-HubLicenseTier $LicenseTier
$normStart    = Format-HubStartDate $StartDate
$normAssigned = Format-HubIsoDate $AssignedDate
$normGroups   = ConvertTo-HubTeamsGroupsJson $TeamsGroups

$plannedActions = New-Object 'System.Collections.Generic.List[object]'
$verifiedChecks = New-Object 'System.Collections.Generic.List[string]'
$logLines       = New-Object 'System.Collections.Generic.List[string]'
$allVerified    = $true

$existingUser  = Find-FsDocByEmail -Headers $headers -BaseUrl $baseUrl -Collection 'users'        -Emails $searchEmails
$existingM365  = Find-FsDocByEmail -Headers $headers -BaseUrl $baseUrl -Collection 'm365'         -Emails $searchEmails
$existingPhone = Find-FsDocByEmail -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -Emails $searchEmails

if ($Action -eq 'Onboard' -or $Action -eq 'Update') {
    # 1. users collection
    if ($existingUser) {
        $docId = ($existingUser.name -split '/')[-1]
        $patch = [ordered]@{}
        if ($DisplayName)  { $patch['displayName']  = $DisplayName.Trim() }
        if ($cleanEmail)   { $patch['email']        = $cleanEmail }
        if ($Title)        { $patch['title']        = $Title.Trim() }
        if ($Department)   { $patch['department']   = $Department.Trim() }
        if ($normLocation) { $patch['location']     = $normLocation }
        if ($Manager)      { $patch['manager']      = $Manager.Trim() }
        if ($ManagerEmail) { $patch['managerEmail'] = $ManagerEmail.Trim().ToLowerInvariant() }
        if ($normStart)    { $patch['startDate']    = $normStart }
        if ($TeamsGroups -and $TeamsGroups.Count -gt 0) { $patch['teamsGroups'] = $normGroups }
        if ($Action -eq 'Onboard') { $patch['status'] = 'Active' }

        if ($patch.Count -gt 0) {
            $plannedActions.Add([ordered]@{ collection = 'users'; op = 'PATCH'; docId = $docId; fields = $patch })
            if ($DryRun) {
                $logLines.Add("[DRY-RUN] PATCH users/$docId (updateMask preserves pcAssigned/birthDate/advancementRolls)")
                $verifiedChecks.Add("[DRY-RUN] users/$docId ready to PATCH")
            } else {
                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $docId -FieldsMap $patch
                $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $docId -ExpectedFields $patch
                if (-not $chk.ok) { $allVerified = $false }
                $verifiedChecks.Add($chk.detail)
                $logLines.Add("[LIVE] PATCH users/$docId -> $($chk.detail)")
            }
        }
    } else {
        $docId = "usr-portal-$epochMs"
        $newDoc = [ordered]@{
            id               = $docId
            displayName      = if ($DisplayName) { $DisplayName.Trim() } else { $cleanEmail }
            email            = $cleanEmail
            title            = $Title.Trim()
            department       = $Department.Trim()
            location         = $normLocation
            manager          = $Manager.Trim()
            managerEmail     = $ManagerEmail.Trim().ToLowerInvariant()
            startDate        = $normStart
            status           = 'Active'
            teamsGroups      = $normGroups
            pcAssigned       = ''
            advancementRolls = ''
            birthDate        = ''
        }
        $plannedActions.Add([ordered]@{ collection = 'users'; op = 'CREATE'; docId = $docId; fields = $newDoc })
        if ($DryRun) {
            $logLines.Add("[DRY-RUN] CREATE users/$docId")
            $verifiedChecks.Add("[DRY-RUN] users/$docId ready to CREATE")
        } else {
            $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $docId -FieldsMap $newDoc
            $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $docId -ExpectedFields @{ email = $cleanEmail; status = 'Active'; displayName = $newDoc.displayName }
            if (-not $chk.ok) { $allVerified = $false }
            $verifiedChecks.Add($chk.detail)
            $logLines.Add("[LIVE] CREATE users/$docId -> $($chk.detail)")
        }
    }

    # 2. m365 collection
    if ($existingM365) {
        $mDocId = ($existingM365.name -split '/')[-1]
        $mPatch = [ordered]@{}
        if ($DisplayName)  { $mPatch['displayName'] = $DisplayName.Trim() }
        if ($cleanEmail)   { $mPatch['email']       = $cleanEmail }
        if ($Department)   { $mPatch['department']  = $Department.Trim() }
        if ($normLocation) { $mPatch['location']    = $normLocation }
        if ($normLicense)  { $mPatch['licenseTier'] = $normLicense }
        if ($Action -eq 'Onboard') { $mPatch['status'] = 'Active' }
        if ($mPatch.Count -gt 0) {
            $plannedActions.Add([ordered]@{ collection = 'm365'; op = 'PATCH'; docId = $mDocId; fields = $mPatch })
            if ($DryRun) {
                $logLines.Add("[DRY-RUN] PATCH m365/$mDocId")
                $verifiedChecks.Add("[DRY-RUN] m365/$mDocId ready to PATCH")
            } else {
                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId -FieldsMap $mPatch
                $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId -ExpectedFields $mPatch
                if (-not $chk.ok) { $allVerified = $false }
                $verifiedChecks.Add($chk.detail)
                $logLines.Add("[LIVE] PATCH m365/$mDocId -> $($chk.detail)")
            }
        }
    } elseif ($normLicense) {
        $mDocId = "m365-portal-$epochMs"
        $mNew = [ordered]@{
            id           = $mDocId
            displayName  = if ($DisplayName) { $DisplayName.Trim() } else { $cleanEmail }
            email        = $cleanEmail
            department   = $Department.Trim()
            location     = $normLocation
            licenseTier  = $normLicense
            mfaEnabled   = if ($MfaEnabled) { $MfaEnabled } else { 'Yes' }
            assignedDate = $normAssigned
            status       = 'Active'
        }
        $plannedActions.Add([ordered]@{ collection = 'm365'; op = 'CREATE'; docId = $mDocId; fields = $mNew })
        if ($DryRun) {
            $logLines.Add("[DRY-RUN] CREATE m365/$mDocId ($normLicense)")
            $verifiedChecks.Add("[DRY-RUN] m365/$mDocId ready to CREATE ($normLicense)")
        } else {
            $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId -FieldsMap $mNew
            $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId -ExpectedFields @{ email = $cleanEmail; licenseTier = $normLicense; status = 'Active' }
            if (-not $chk.ok) { $allVerified = $false }
            $verifiedChecks.Add($chk.detail)
            $logLines.Add("[LIVE] CREATE m365/$mDocId -> $($chk.detail)")
        }
    }

    # 3. teams_phones collection
    $hasPhoneInput = -not [string]::IsNullOrWhiteSpace($PhoneNumber) -or $PhoneSystems -eq 'On'
    if ($existingPhone) {
        $pDocId = ($existingPhone.name -split '/')[-1]
        $pPatch = [ordered]@{}
        if ($DisplayName)       { $pPatch['displayName']       = $DisplayName.Trim() }
        if ($cleanEmail)        { $pPatch['email']             = $cleanEmail }
        if ($PhoneNumber)       { $pPatch['phoneNumber']       = $PhoneNumber.Trim() }
        if ($PhoneSystems)      { $pPatch['phoneSystems']      = $PhoneSystems }
        if ($AudioConferencing) { $pPatch['audioConferencing'] = $AudioConferencing }
        if ($pPatch.Count -gt 0) {
            $plannedActions.Add([ordered]@{ collection = 'teams_phones'; op = 'PATCH'; docId = $pDocId; fields = $pPatch })
            if ($DryRun) {
                $logLines.Add("[DRY-RUN] PATCH teams_phones/$pDocId")
                $verifiedChecks.Add("[DRY-RUN] teams_phones/$pDocId ready to PATCH")
            } else {
                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $pDocId -FieldsMap $pPatch
                $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $pDocId -ExpectedFields $pPatch
                if (-not $chk.ok) { $allVerified = $false }
                $verifiedChecks.Add($chk.detail)
                $logLines.Add("[LIVE] PATCH teams_phones/$pDocId -> $($chk.detail)")
            }
        }
    } elseif ($hasPhoneInput) {
        $pDocId = "tm-portal-$epochMs"
        $pNew = [ordered]@{
            id                = $pDocId
            displayName       = if ($DisplayName) { $DisplayName.Trim() } else { $cleanEmail }
            email             = $cleanEmail
            phoneNumber       = $PhoneNumber.Trim()
            phoneSystems      = if ($PhoneSystems) { $PhoneSystems } else { 'On' }
            audioConferencing = if ($AudioConferencing) { $AudioConferencing } else { 'Off' }
        }
        $plannedActions.Add([ordered]@{ collection = 'teams_phones'; op = 'CREATE'; docId = $pDocId; fields = $pNew })
        if ($DryRun) {
            $logLines.Add("[DRY-RUN] CREATE teams_phones/$pDocId ($($pNew.phoneNumber))")
            $verifiedChecks.Add("[DRY-RUN] teams_phones/$pDocId ready to CREATE ($($pNew.phoneNumber))")
        } else {
            $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $pDocId -FieldsMap $pNew
            $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $pDocId -ExpectedFields @{ email = $cleanEmail; phoneNumber = $pNew.phoneNumber; phoneSystems = $pNew.phoneSystems }
            if (-not $chk.ok) { $allVerified = $false }
            $verifiedChecks.Add($chk.detail)
            $logLines.Add("[LIVE] CREATE teams_phones/$pDocId -> $($chk.detail)")
        }
    }
}
elseif ($Action -eq 'Offboard') {
    # 1. Move card out of users -> terminated_users (verify write BEFORE delete, AND verify 404 AFTER delete)
    if ($existingUser) {
        $docId = ($existingUser.name -split '/')[-1]
        $copiedFields = [ordered]@{}
        foreach ($prop in $existingUser.fields.PSObject.Properties) {
            $copiedFields[$prop.Name] = Get-FsStringVal $existingUser $prop.Name
        }
        $copiedFields['id']     = $docId
        $copiedFields['status'] = 'Terminated'

        $plannedActions.Add([ordered]@{ collection = 'terminated_users'; op = 'MOVE_CREATE'; docId = $docId; fields = $copiedFields })
        $plannedActions.Add([ordered]@{ collection = 'users'; op = 'MOVE_DELETE_AFTER_VERIFY'; docId = $docId; fields = @{} })

        if ($DryRun) {
            $logLines.Add("[DRY-RUN] MOVE users/$docId -> terminated_users/$docId (status=Terminated, full card preserved incl. pcAssigned='$($copiedFields['pcAssigned'])')")
            $verifiedChecks.Add("[DRY-RUN] Would copy to terminated_users/$docId, verify, delete users/$docId, verify HTTP 404")
        } else {
            $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $docId -FieldsMap $copiedFields
            $chkTerm = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $docId -ExpectedFields @{ email = $cleanEmail; status = 'Terminated' }
            if (-not $chkTerm.ok) {
                throw "Safety stop: terminated_users/$docId read-back failed ($($chkTerm.detail)); refusing to delete users/$docId."
            }
            $verifiedChecks.Add($chkTerm.detail)

            $null = Invoke-RestMethod -Method Delete -Uri "$baseUrl/users/$([Uri]::EscapeDataString($docId))" -Headers $headers
            $chkGone = Get-FsDocExact -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $docId
            if ($chkGone.exists) {
                $allVerified = $false
                $verifiedChecks.Add("VERIFY FAIL: users/$docId still exists after DELETE")
                $logLines.Add("[LIVE] WARNING: users/$docId still present after DELETE")
            } else {
                $verifiedChecks.Add("Verified users/$docId deleted (HTTP 404)")
                $logLines.Add("[LIVE] MOVED users/$docId -> terminated_users/$docId (verified in terminated_users + HTTP 404 in users)")
            }
        }
    } else {
        $existingTerm = Find-FsDocByEmail -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -Emails $searchEmails
        if ($existingTerm) {
            $tId = ($existingTerm.name -split '/')[-1]
            $verifiedChecks.Add("Confirmed already in terminated_users/$tId (absent from users)")
            $logLines.Add("[INFO] User '$cleanEmail' is already in terminated_users/$tId (not in users).")
        } else {
            $docId = "usr-portal-$epochMs"
            $termDoc = [ordered]@{
                id               = $docId
                displayName      = if ($DisplayName) { $DisplayName.Trim() } else { $cleanEmail }
                email            = $cleanEmail
                title            = $Title.Trim()
                department       = $Department.Trim()
                location         = $normLocation
                manager          = $Manager.Trim()
                managerEmail     = $ManagerEmail.Trim().ToLowerInvariant()
                startDate        = $normStart
                status           = 'Terminated'
                teamsGroups      = $normGroups
                pcAssigned       = ''
                advancementRolls = ''
                birthDate        = ''
            }
            $plannedActions.Add([ordered]@{ collection = 'terminated_users'; op = 'CREATE'; docId = $docId; fields = $termDoc })
            if ($DryRun) {
                $logLines.Add("[DRY-RUN] CREATE terminated_users/$docId (not found in users)")
                $verifiedChecks.Add("[DRY-RUN] Would create terminated_users/$docId")
            } else {
                $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $docId -FieldsMap $termDoc
                $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $docId -ExpectedFields @{ email = $cleanEmail; status = 'Terminated' }
                if (-not $chk.ok) { $allVerified = $false }
                $verifiedChecks.Add($chk.detail)
                $logLines.Add("[LIVE] CREATE terminated_users/$docId -> $($chk.detail)")
            }
        }
    }

    # 2. Update m365 on offboarding
    if ($existingM365 -and $OffboardM365Mode -ne 'Keep') {
        $mDocId = ($existingM365.name -split '/')[-1]
        if ($OffboardM365Mode -eq 'Delete') {
            $plannedActions.Add([ordered]@{ collection = 'm365'; op = 'DELETE'; docId = $mDocId; fields = @{} })
            if ($DryRun) { $logLines.Add("[DRY-RUN] DELETE m365/$mDocId") }
            else {
                $null = Invoke-RestMethod -Method Delete -Uri "$baseUrl/m365/$([Uri]::EscapeDataString($mDocId))" -Headers $headers
                $chkGone = Get-FsDocExact -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId
                if ($chkGone.exists) { $allVerified = $false; $verifiedChecks.Add("VERIFY FAIL: m365/$mDocId still present") }
                else { $verifiedChecks.Add("Verified m365/$mDocId deleted (HTTP 404)") }
                $logLines.Add("[LIVE] DELETE m365/$mDocId succeeded")
            }
        } else {
            $mPatch = [ordered]@{ status = 'Terminated' }
            $plannedActions.Add([ordered]@{ collection = 'm365'; op = 'PATCH'; docId = $mDocId; fields = $mPatch })
            if ($DryRun) {
                $logLines.Add("[DRY-RUN] PATCH m365/$mDocId (status=Terminated)")
                $verifiedChecks.Add("[DRY-RUN] Would mark m365/$mDocId Terminated")
            } else {
                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId -FieldsMap $mPatch
                $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mDocId -ExpectedFields $mPatch
                if (-not $chk.ok) { $allVerified = $false }
                $verifiedChecks.Add($chk.detail)
                $logLines.Add("[LIVE] PATCH m365/$mDocId -> $($chk.detail)")
            }
        }
    }

    # 3. Turn off teams_phones on offboarding
    if ($existingPhone) {
        $pDocId = ($existingPhone.name -split '/')[-1]
        $pPatch = [ordered]@{ phoneSystems = 'Off'; audioConferencing = 'Off' }
        $plannedActions.Add([ordered]@{ collection = 'teams_phones'; op = 'PATCH'; docId = $pDocId; fields = $pPatch })
        if ($DryRun) {
            $logLines.Add("[DRY-RUN] PATCH teams_phones/$pDocId (phoneSystems=Off, audioConferencing=Off)")
            $verifiedChecks.Add("[DRY-RUN] Would mark teams_phones/$pDocId Off")
        } else {
            $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $pDocId -FieldsMap $pPatch
            $chk = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $pDocId -ExpectedFields $pPatch
            if (-not $chk.ok) { $allVerified = $false }
            $verifiedChecks.Add($chk.detail)
            $logLines.Add("[LIVE] PATCH teams_phones/$pDocId -> $($chk.detail)")
        }
    }
}

$summaryText = if ($verifiedChecks.Count -gt 0) { $verifiedChecks -join ' ; ' }
               elseif ($logLines.Count -gt 0)   { $logLines -join ' ; ' }
               else                             { "No changes required for $cleanEmail." }

# --- CSV Audit Log (Live runs only) ---
if (-not $DryRun -and $plannedActions.Count -gt 0) {
    $auditDir = Split-Path $AuditCsvPath -Parent
    if (-not (Test-Path -LiteralPath $auditDir)) { New-Item -ItemType Directory -Path $auditDir -Force | Out-Null }
    $summaryOps = ($plannedActions | ForEach-Object { "$($_.op):$($_.collection)/$($_.docId)" }) -join '; '
    [pscustomobject]@{
        Timestamp    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Action       = $Action
        Email        = $cleanEmail
        DisplayName  = $DisplayName
        Operations   = $summaryOps
        Verified     = $allVerified
        DryRun       = $false
    } | Export-Csv -LiteralPath $AuditCsvPath -NoTypeInformation -Append -Encoding UTF8
}

return [pscustomobject][ordered]@{
    ok             = $true
    skipped        = $false
    verified       = $allVerified
    dryRun         = [bool]$DryRun
    action         = $Action
    email          = $cleanEmail
    databaseId     = $script:HubDatabaseId
    actionCount    = $plannedActions.Count
    summary        = $summaryText
    actions        = @($plannedActions.ToArray())
    verifiedChecks = @($verifiedChecks.ToArray())
    logs           = @($logLines.ToArray())
}