param(
    [string]$LegacyFormsXlsxPath = ''
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

. 'C:\PS\Keith-LifecycleAzureSql.ps1'
Import-Module ActiveDirectory -ErrorAction Stop

$Action='Update'; $Email='seed@keithteam.com'; $PreviousEmail=''; $DisplayName=''; $Title=''
$Department=''; $Location=''; $Manager=''; $ManagerEmail=''; $StartDate=''; $TeamsGroups=@()
$LicenseTier=''; $MfaEnabled='Yes'; $AssignedDate=''; $PhoneNumber=''; $PhoneSystems=''
$AudioConferencing=''; $OffboardM365Mode='MarkInactive'
$VaultKeyPath='C:\PS\Vault\keith-firebase-sa.json'; $AuditCsvPath='C:\PS\Logs\Firebase-Sync-Audit.csv'

$fbLines = Get-Content -LiteralPath 'C:\PS\Sync-KeithFirebaseDirectory.ps1'
$sIdx = ($fbLines | Select-String -Pattern '^\[Net\.ServicePointManager\]::SecurityProtocol' | Select-Object -First 1).LineNumber - 1
$eIdx = ($fbLines | Select-String -Pattern '^# --- Main Execution ---' | Select-Object -First 1).LineNumber - 2
. ([ScriptBlock]::Create(($fbLines[$sIdx..$eIdx] -join "`n")))

$headers = Get-FirestoreHeaders
$baseUrl = "https://firestore.googleapis.com/v1/projects/$($sa.project_id)/databases/$($script:HubDatabaseId)/documents"

function Fetch-AllDocs([string]$Col) {
    $list = New-Object 'System.Collections.Generic.List[object]'; $pt = $null
    do {
        $u = "$baseUrl/${Col}?pageSize=300"
        if ($pt) { $u += "&pageToken=$([Uri]::EscapeDataString($pt))" }
        $r = Invoke-RestMethod -Method Get -Uri $u -Headers $headers
        if ($r -and $r.PSObject.Properties['documents'] -and $r.documents) { foreach ($d in $r.documents) { $list.Add($d) } }
        $pt = if ($r -and $r.PSObject.Properties['nextPageToken']) { $r.nextPageToken } else { $null }
    } while ($pt)
    return $list
}

Write-Host "  [1/5] Seeding authoritative M365 + Hardware baseline from Live Firestore & Active Directory..." -ForegroundColor Cyan
$fsUsers  = Fetch-AllDocs 'users'
$fsTerm   = Fetch-AllDocs 'terminated_users'
$fsM365   = Fetch-AllDocs 'm365'
$fsPhones = Fetch-AllDocs 'teams_phones'
$fsPcs    = Fetch-AllDocs 'pc_specs'

$m365Map = @{}; foreach ($d in $fsM365)   { $e = (Get-FsStringVal $d 'email').Trim().ToLowerInvariant(); if ($e) { $m365Map[$e] = $d } }
$phMap   = @{}; foreach ($d in $fsPhones) { $e = (Get-FsStringVal $d 'email').Trim().ToLowerInvariant(); if ($e) { $phMap[$e]   = $d } }
$pcMap   = @{}; foreach ($d in $fsPcs)    { $e = (Get-FsStringVal $d 'email').Trim().ToLowerInvariant(); if ($e) { $pcMap[$e]   = $d } }

$adAll = Get-ADUser -Filter * -Properties DisplayName,GivenName,Surname,MiddleName,Title,Department,PhysicalDeliveryOfficeName,Manager,Fax,UserPrincipalName,mail,SamAccountName,Enabled,DistinguishedName
$adByEmail = @{}; $adByDn = @{}
foreach ($au in $adAll) {
    $adByDn[$au.DistinguishedName] = $au
    foreach ($cand in @($au.UserPrincipalName, $au.mail)) {
        if (-not [string]::IsNullOrWhiteSpace($cand)) {
            $k = $cand.Trim().ToLowerInvariant()
            if (-not $adByEmail.ContainsKey($k)) { $adByEmail[$k] = $au }
        }
    }
}

$conn = Open-KeithAzureSqlConnection
try {
    $seeded = 0
    $activeEmailSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($ud in $fsUsers) {
        $ue = (Get-FsStringVal $ud 'email').Trim().ToLowerInvariant()
        if ($ue -match '@') { [void]$activeEmailSet.Add($ue) }
    }
    foreach ($set in @(
        @{ Docs = $fsTerm;  Status = 'Terminated' },
        @{ Docs = $fsUsers; Status = 'Active' }
    )) {
        foreach ($doc in $set.Docs) {
            $em = (Get-FsStringVal $doc 'email').Trim().ToLowerInvariant()
            if (-not $em -or $em -notmatch '@') { continue }
            if ($set.Status -eq 'Terminated' -and $activeEmailSet.Contains($em)) { continue }

            $au = if ($adByEmail.ContainsKey($em)) { $adByEmail[$em] } else { $null }
            $md = if ($m365Map.ContainsKey($em))   { $m365Map[$em] }   else { $null }
            $pd = if ($phMap.ContainsKey($em))     { $phMap[$em] }     else { $null }
            $cd = if ($pcMap.ContainsKey($em))     { $pcMap[$em] }     else { $null }

            $mgrName  = Get-FsStringVal $doc 'manager'
            $mgrEmail = Get-FsStringVal $doc 'managerEmail'
            $mgrAlias = ''
            if ($au -and $au.Manager -and $adByDn.ContainsKey($au.Manager)) {
                $mObj = $adByDn[$au.Manager]
                if (-not $mgrName)  { $mgrName = [string]$mObj.DisplayName }
                if (-not $mgrEmail) { $mgrEmail = if ($mObj.mail) { ([string]$mObj.mail).ToLowerInvariant() } else { ([string]$mObj.UserPrincipalName).ToLowerInvariant() } }
                $mgrAlias = [string]$mObj.SamAccountName
            }
            $pcVal = Get-FsStringVal $doc 'pcAssigned'
            if (-not $pcVal -and $cd) { $pcVal = Get-FsStringVal $cd 'computerName' }

            $m365Row = @{
                EmployeeEmail        = $em
                Alias                = if ($au) { [string]$au.SamAccountName } elseif ($em -match '^([^@]+)@') { $Matches[1] } else { '' }
                AccountMode          = if ($au) { 'Hybrid' } else { 'CloudOnly' }
                LifecycleStatus      = $set.Status
                DisplayName          = Get-FsStringVal $doc 'displayName'
                FirstName            = if ($au) { [string]$au.GivenName } else { '' }
                MiddleName           = if ($au) { [string]$au.MiddleName } else { '' }
                LastName             = if ($au) { [string]$au.Surname } else { '' }
                Title                = Get-FsStringVal $doc 'title'
                LicensesCerts        = Get-FsStringVal $doc 'licensesCerts'
                Department           = Get-FsStringVal $doc 'department'
                OfficeLocation       = Get-FsStringVal $doc 'location'
                ManagerName          = $mgrName
                ManagerEmail         = $mgrEmail
                ManagerAlias         = $mgrAlias
                TargetOu             = if ($au) { [string]$au.DistinguishedName } else { '' }
                LicenseTierFormatted = if ($md) { Get-FsStringVal $md 'licenseTier' } else { '' }
                LicenseAssignedDate  = if ($md) { Get-FsStringVal $md 'assignedDate' } else { '' }
                MfaEnabled           = if ($md -and (Get-FsStringVal $md 'mfaEnabled')) { Get-FsStringVal $md 'mfaEnabled' } else { 'Yes' }
                InNoMfaStagingGroup  = if ($md -and (Get-FsStringVal $md 'mfaEnabled') -eq 'No') { $true } else { $false }
                TeamsPhoneNumber     = if ($pd) { Get-FsStringVal $pd 'phoneNumber' } else { '' }
                PhoneSystems         = if ($pd) { Get-FsStringVal $pd 'phoneSystems' } else { '' }
                AudioConferencing    = if ($pd) { Get-FsStringVal $pd 'audioConferencing' } else { '' }
                M365GroupsJson       = Get-FsStringVal $doc 'teamsGroups'
                LastHandoffId        = 'BASELINE-SEED'
            }
            $nonRow = @{
                DisplayName    = Get-FsStringVal $doc 'displayName'
                LifecycleStatus= $set.Status
                StartDate      = Get-FsStringVal $doc 'startDate'
                OfficeLocation = Get-FsStringVal $doc 'location'
                PcAssigned     = $pcVal
                LastHandoffId  = 'BASELINE-SEED'
            }

            Upsert-KeithEmployeeStatesInSql -Conn $conn -M365 $m365Row -NonM365 $nonRow -MarkForImmediateFirebaseSync $false
            $seeded++
        }
    }
    Write-Host "    [OK] Seeded $seeded baseline employee records." -ForegroundColor Green

    Write-Host "  [2/5] Scanning LIVE Active Directory Network Drive Memberships (A:, I:, J:, R:, U:, V:, X:, Y:, W:)..." -ForegroundColor Cyan
    $drvSynced = Sync-KeithLiveAdDrivesToAzureSql -Connection $conn
    Write-Host "    [OK] Live AD drive memberships recorded for $drvSynced active employee(s)." -ForegroundColor Green
} finally {
    $conn.Close()
}

if ($LegacyFormsXlsxPath -and (Test-Path -LiteralPath $LegacyFormsXlsxPath -PathType Leaf)) {
    Write-Host "  [3/5] Backfilling Non-M365 ONLY items (Fobs, Keys, Equipment, Remote Setup) for Active Employees..." -ForegroundColor Cyan
    & 'C:\PS\Import-KeithLegacyFormsNonM365.ps1' -XlsxPath $LegacyFormsXlsxPath
} else {
    Write-Host "  [3/5] Skipped MS Forms Non-M365 backfill (no spreadsheet path provided)." -ForegroundColor Yellow
}

Write-Host "  [4/5] Replaying Portal submissions.json (New Portal overrides older Non-M365 values & logs all M365/Non-M365 Q&A)..." -ForegroundColor Cyan
$replayed = Sync-KeithSubmissionsLedgerToAzureSql -ForceAll
Write-Host "    [OK] Replayed $replayed portal workflow submission(s)." -ForegroundColor Green

Write-Host "  [5/5] Pushing & verifying live AD Drives + Non-M365 fields + Portal updates to D'Angelo's Firebase..." -ForegroundColor Cyan
$recResult = & 'C:\PS\Invoke-KeithAzureFirebaseReconciler.ps1' -TriggerSource 'InitialBackfill' -FullAudit
Write-Host ("    [OK] Reconciler Run {0}: Checked={1} | Updated/Verified={2} | Watermark={3}" -f $recResult.runId, $recResult.checked, $recResult.repaired, $recResult.watermark) -ForegroundColor Green