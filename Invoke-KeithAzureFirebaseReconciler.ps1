<#
.SYNOPSIS
    Self-healing Azure SQL -> D'Angelo Firebase (ai-studio-itdatahub) Reconciler.
    Watches Azure SQL CHANGE_TRACKING across m365.* & non_m365.*, runs live AD Network Drive
    membership verification, pushes/heals both existing fields and new non_m365 fields
    (networkDrives, officeFob, officeKeys, provideComputer, provideRemoteWorkstation,
    remoteLocation, otherEquipment, fieldCrew, installMobileApps, orientationMode),
    verifies read-back, and logs every repair to sync.ReconciliationLog.
#>
param(
    [string]$TriggerSource = 'ScheduledTask',
    [switch]$FullAudit,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$logPath = 'C:\PS\Logs\azuresql-firebase-reconciler.log'
function Write-RecLog([string]$Msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$TriggerSource] $Msg"
    try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 } catch {}
}

function Convert-JsonArrayToFlatList([string]$RawJson) {
    if ([string]::IsNullOrWhiteSpace($RawJson) -or $RawJson -eq '[]') { return '' }
    $t = $RawJson.Trim()
    if ($t.StartsWith('[')) {
        try {
            $arr = @($t | ConvertFrom-Json)
            return (($arr | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() }) -join ', ')
        } catch { return $t }
    }
    return $t
}

$mutex = New-Object System.Threading.Mutex($false, 'Global\KeithAzureFirebaseReconcilerMutex')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(25000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) {
        Write-RecLog "Skipped: another reconciler instance holds Global\KeithAzureFirebaseReconcilerMutex."
        return
    }

    . 'C:\PS\Keith-LifecycleAzureSql.ps1'

    try {
        $caughtUp = Sync-KeithSubmissionsLedgerToAzureSql
        if ($caughtUp -gt 0) { Write-RecLog "Caught up $caughtUp ledger record(s) into Azure SQL." }
    } catch {
        Write-RecLog "Ledger catch-up warning: $($_.Exception.Message)"
    }

    $Action='Update'; $Email='reconciler@keithteam.com'; $PreviousEmail=''; $DisplayName=''; $Title=''
    $Department=''; $Location=''; $Manager=''; $ManagerEmail=''; $StartDate=''; $TeamsGroups=@()
    $LicenseTier=''; $MfaEnabled='Yes'; $AssignedDate=''; $PhoneNumber=''; $PhoneSystems=''
    $AudioConferencing=''; $OffboardM365Mode='MarkInactive'
    $VaultKeyPath='C:\PS\Vault\keith-firebase-sa.json'; $AuditCsvPath='C:\PS\Logs\Firebase-Sync-Audit.csv'

    $fbLines = Get-Content -LiteralPath 'C:\PS\Sync-KeithFirebaseDirectory.ps1'
    $sIdx = ($fbLines | Select-String -Pattern '^\[Net\.ServicePointManager\]::SecurityProtocol' | Select-Object -First 1).LineNumber - 1
    $eIdx = ($fbLines | Select-String -Pattern '^# --- Main Execution ---' | Select-Object -First 1).LineNumber - 2
    . ([ScriptBlock]::Create(($fbLines[$sIdx..$eIdx] -join "`n")))

    $conn = Open-KeithAzureSqlConnection
    try {
        $wmCmd = $conn.CreateCommand()
        $wmCmd.CommandText = @"
SELECT ISNULL(CHANGE_TRACKING_CURRENT_VERSION(), 0) AS CurVer,
       ISNULL((SELECT TOP 1 [LastSyncVersion]  FROM [sync].[Watermark] WHERE [TargetSystem] = 'Firebase_ITDataHub'), 0) AS LastVer,
       (SELECT TOP 1 [LastFullAuditUtc] FROM [sync].[Watermark] WHERE [TargetSystem] = 'Firebase_ITDataHub') AS LastFullUtc;
"@
        $wmRdr = $wmCmd.ExecuteReader()
        $curVer = [long]0; $lastVer = [long]0; $lastFullUtc = $null
        if ($wmRdr.Read()) {
            $curVer  = [long]$wmRdr['CurVer']
            $lastVer = [long]$wmRdr['LastVer']
            if ($wmRdr['LastFullUtc'] -ne [DBNull]::Value) { $lastFullUtc = [datetime]$wmRdr['LastFullUtc'] }
        }
        $wmRdr.Close()

        $runPeriodicFull = [bool]$FullAudit
        if (-not $runPeriodicFull) {
            if (-not $lastFullUtc -or (([datetime]::UtcNow - $lastFullUtc).TotalMinutes -ge 30)) {
                $runPeriodicFull = $true
            }
        }

        # Live Upstream AD + Entra ID (No MFA / Licenses / Profile) Self-Heal during FullAudit
    if (Test-Path -LiteralPath 'C:\PS\Sync-KeithUpstreamDirectoryToAzureSql.ps1' -PathType Leaf) {
        try {
            $null = & 'C:\PS\Sync-KeithUpstreamDirectoryToAzureSql.ps1' -TriggerSource $TriggerSource
        } catch {
            try {
                Add-Content -LiteralPath 'C:\PS\Logs\azuresql-firebase-reconciler.log' -Value "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$TriggerSource] Upstream AD/Entra Self-Heal warning: $($_.Exception.Message)" -Encoding UTF8
            } catch {}
        }
    }

    # Live AD Network Drive Sweep during FullAudit (detects even direct ADUC group changes!)
        if ($runPeriodicFull -and -not $DryRun) {
            try {
                $drvChanges = Sync-KeithLiveAdDrivesToAzureSql -Connection $conn
                if ($drvChanges -gt 0) {
                    Write-RecLog "Live AD Drive Check updated $drvChanges active employee(s) in non_m365.EmployeeState."
                }
            } catch {
                Write-RecLog "Live AD Drive Check warning: $($_.Exception.Message)"
            }
        }

        # Refresh CurVer after potential drive sync updates
        $verCmd = $conn.CreateCommand()
        $verCmd.CommandText = "SELECT ISNULL(CHANGE_TRACKING_CURRENT_VERSION(), 0);"
        $curVer = [long]$verCmd.ExecuteScalar()

        $minCmd = $conn.CreateCommand()
        $minCmd.CommandText = "SELECT ISNULL(CHANGE_TRACKING_MIN_VALID_VERSION(OBJECT_ID('m365.EmployeeState')), 0);"
        $minValid = [long]$minCmd.ExecuteScalar()
        if ($lastVer -lt $minValid) { $lastVer = $minValid; $runPeriodicFull = $true }

        $qSql = @"
;WITH ChangedEmails AS (
    SELECT [EmployeeEmail] FROM CHANGETABLE(CHANGES [m365].[EmployeeState], @LastVer) AS CT1
    UNION
    SELECT [EmployeeEmail] FROM CHANGETABLE(CHANGES [non_m365].[EmployeeState], @LastVer) AS CT2
    UNION
    SELECT [EmployeeEmail] FROM [sync].[EmployeeSyncStatus] WHERE [NeedsImmediateSync] = 1 OR [AllCollectionsVerified] = 0
    UNION
    SELECT [EmployeeEmail] FROM [m365].[EmployeeState] WHERE @RunFull = 1 AND [LifecycleStatus] <> 'Terminated'
)
SELECT
    m.[EmployeeEmail], m.[PreviousEmail], m.[LifecycleStatus], m.[DisplayName], m.[Title],
    m.[LicensesCerts], m.[Department], m.[OfficeLocation] AS M365Office, m.[ManagerName], m.[ManagerEmail],
    m.[LicenseTierFormatted], m.[LicenseAssignedDate], m.[MfaEnabled], m.[InNoMfaStagingGroup],
    m.[TeamsPhoneNumber], m.[PhoneSystems], m.[AudioConferencing], m.[M365GroupsJson], m.[LastHandoffId],
    n.[StartDate], n.[OfficeLocation] AS NonM365Office, n.[PcAssigned],
    n.[OfficeFob], n.[OfficeKeysJson], n.[OfficeKeysOtherText], n.[ProvideComputer], n.[ProvideComputerDetails],
    n.[ProvideRemoteWorkstation], n.[RemoteWorkstationDetails], n.[RemoteWorkLocation],
    n.[OtherEquipmentJson], n.[OtherEquipmentDetails], n.[IsFieldCrew], n.[InstallMobileApps],
    n.[EmploymentType], n.[OrientationMode], n.[ApprovedDriveGroupsJson]
FROM [m365].[EmployeeState] m
LEFT JOIN [non_m365].[EmployeeState] n ON n.[EmployeeEmail] = m.[EmployeeEmail]
INNER JOIN ChangedEmails ce ON ce.[EmployeeEmail] = m.[EmployeeEmail];
"@
        $qCmd = $conn.CreateCommand(); $qCmd.CommandText = $qSql
        Set-KeithSqlParam $qCmd '@LastVer' $lastVer
        Set-KeithSqlParam $qCmd '@RunFull' ([int]$(if ($runPeriodicFull) { 1 } else { 0 }))
        $rdr = $qCmd.ExecuteReader()
        $targets = New-Object 'System.Collections.Generic.List[object]'
        while ($rdr.Read()) {
            $keysFlat = Convert-JsonArrayToFlatList $(if ($rdr['OfficeKeysJson'] -ne [DBNull]::Value) { [string]$rdr['OfficeKeysJson'] } else { '' })
            if ($rdr['OfficeKeysOtherText'] -ne [DBNull]::Value -and [string]$rdr['OfficeKeysOtherText']) {
                $keysFlat = if ($keysFlat) { "$keysFlat ($($rdr['OfficeKeysOtherText']))" } else { [string]$rdr['OfficeKeysOtherText'] }
            }
            $eqFlat = if ($rdr['OtherEquipmentDetails'] -ne [DBNull]::Value -and [string]$rdr['OtherEquipmentDetails']) { [string]$rdr['OtherEquipmentDetails'] }
                      else { Convert-JsonArrayToFlatList $(if ($rdr['OtherEquipmentJson'] -ne [DBNull]::Value) { [string]$rdr['OtherEquipmentJson'] } else { '' }) }

            $targets.Add([pscustomobject]@{
                EmployeeEmail            = [string]$rdr['EmployeeEmail']
                PreviousEmail            = if ($rdr['PreviousEmail'] -ne [DBNull]::Value) { [string]$rdr['PreviousEmail'] } else { '' }
                LifecycleStatus          = [string]$rdr['LifecycleStatus']
                DisplayName              = if ($rdr['DisplayName'] -ne [DBNull]::Value) { [string]$rdr['DisplayName'] } else { '' }
                Title                    = if ($rdr['Title'] -ne [DBNull]::Value) { [string]$rdr['Title'] } else { '' }
                LicensesCerts            = if ($rdr['LicensesCerts'] -ne [DBNull]::Value) { [string]$rdr['LicensesCerts'] } else { '' }
                Department               = if ($rdr['Department'] -ne [DBNull]::Value) { [string]$rdr['Department'] } else { '' }
                OfficeLocation           = if ($rdr['M365Office'] -ne [DBNull]::Value -and [string]$rdr['M365Office']) { [string]$rdr['M365Office'] } elseif ($rdr['NonM365Office'] -ne [DBNull]::Value) { [string]$rdr['NonM365Office'] } else { '' }
                ManagerName              = if ($rdr['ManagerName'] -ne [DBNull]::Value) { [string]$rdr['ManagerName'] } else { '' }
                ManagerEmail             = if ($rdr['ManagerEmail'] -ne [DBNull]::Value) { [string]$rdr['ManagerEmail'] } else { '' }
                LicenseTierFormatted     = if ($rdr['LicenseTierFormatted'] -ne [DBNull]::Value) { [string]$rdr['LicenseTierFormatted'] } else { '' }
                LicenseAssignedDate      = if ($rdr['LicenseAssignedDate'] -ne [DBNull]::Value) { [string]$rdr['LicenseAssignedDate'] } else { '' }
                MfaEnabled               = if ($rdr['InNoMfaStagingGroup'] -ne [DBNull]::Value -and [bool]$rdr['InNoMfaStagingGroup']) { 'No' } elseif ($rdr['MfaEnabled'] -ne [DBNull]::Value -and [string]$rdr['MfaEnabled']) { [string]$rdr['MfaEnabled'] } else { 'Yes' }
                TeamsPhoneNumber         = if ($rdr['TeamsPhoneNumber'] -ne [DBNull]::Value) { [string]$rdr['TeamsPhoneNumber'] } else { '' }
                PhoneSystems             = if ($rdr['PhoneSystems'] -ne [DBNull]::Value) { [string]$rdr['PhoneSystems'] } else { '' }
                AudioConferencing        = if ($rdr['AudioConferencing'] -ne [DBNull]::Value) { [string]$rdr['AudioConferencing'] } else { '' }
                M365GroupsJson           = if ($rdr['M365GroupsJson'] -ne [DBNull]::Value) { [string]$rdr['M365GroupsJson'] } else { '' }
                StartDate                = if ($rdr['StartDate'] -ne [DBNull]::Value) { [string]$rdr['StartDate'] } else { '' }
                PcAssigned               = if ($rdr['PcAssigned'] -ne [DBNull]::Value) { [string]$rdr['PcAssigned'] } else { '' }
                OfficeFob                = if ($rdr['OfficeFob'] -ne [DBNull]::Value) { [string]$rdr['OfficeFob'] } else { '' }
                OfficeKeys               = $keysFlat
                ProvideComputer          = if ($rdr['ProvideComputer'] -ne [DBNull]::Value) { [string]$rdr['ProvideComputer'] } else { '' }
                ProvideRemoteWorkstation = if ($rdr['ProvideRemoteWorkstation'] -ne [DBNull]::Value) { [string]$rdr['ProvideRemoteWorkstation'] } else { '' }
                RemoteLocation           = if ($rdr['RemoteWorkLocation'] -ne [DBNull]::Value) { [string]$rdr['RemoteWorkLocation'] } else { '' }
                OtherEquipment           = $eqFlat
                FieldCrew                = if ($rdr['IsFieldCrew'] -ne [DBNull]::Value) { [string]$rdr['IsFieldCrew'] } else { '' }
                InstallMobileApps        = if ($rdr['InstallMobileApps'] -ne [DBNull]::Value) { [string]$rdr['InstallMobileApps'] } else { '' }
                EmploymentType           = if ($rdr['EmploymentType'] -ne [DBNull]::Value) { [string]$rdr['EmploymentType'] } else { '' }
                OrientationMode          = if ($rdr['OrientationMode'] -ne [DBNull]::Value) { [string]$rdr['OrientationMode'] } else { '' }
                NetworkDrivesJson        = if ($rdr['ApprovedDriveGroupsJson'] -ne [DBNull]::Value -and [string]$rdr['ApprovedDriveGroupsJson']) { [string]$rdr['ApprovedDriveGroupsJson'] } else { '[]' }
                LastHandoffId            = if ($rdr['LastHandoffId'] -ne [DBNull]::Value) { [string]$rdr['LastHandoffId'] } else { '' }
            })
        }
        $rdr.Close()

        $runId = "REC-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        if ($targets.Count -eq 0) {
            $upWm = $conn.CreateCommand()
            $upWm.CommandText = "UPDATE [sync].[Watermark] SET [LastSyncVersion] = @V, [LastRunUtc] = SYSUTCDATETIME(), [LastStatus] = 'Idle (0 changes)' WHERE [TargetSystem] = 'Firebase_ITDataHub';"
            Set-KeithSqlParam $upWm '@V' $curVer
            [void]$upWm.ExecuteNonQuery()
            return [pscustomobject]@{ ok = $true; checked = 0; repaired = 0; runId = $runId; watermark = $curVer }
        }

        $headers = Get-FirestoreHeaders
        $baseUrl = "https://firestore.googleapis.com/v1/projects/$($sa.project_id)/databases/$($script:HubDatabaseId)/documents"

        function Get-CollectionEmailIndex([string]$ColName) {
            $idx = @{}; $pt = $null
            do {
                $u = "$baseUrl/${ColName}?pageSize=300"
                if ($pt) { $u += "&pageToken=$([Uri]::EscapeDataString($pt))" }
                $r = Invoke-RestMethod -Method Get -Uri $u -Headers $headers
                if ($r -and $r.PSObject.Properties['documents'] -and $r.documents) {
                    foreach ($d in $r.documents) {
                        $em = (Get-FsStringVal $d 'email').Trim().ToLowerInvariant()
                        if ($em -and (-not $idx.ContainsKey($em))) { $idx[$em] = $d }
                    }
                }
                $pt = if ($r -and $r.PSObject.Properties['nextPageToken']) { $r.nextPageToken } else { $null }
            } while ($pt)
            return $idx
        }

        $colMaps = @{
            users            = Get-CollectionEmailIndex 'users'
            terminated_users = Get-CollectionEmailIndex 'terminated_users'
            m365             = Get-CollectionEmailIndex 'm365'
            teams_phones     = Get-CollectionEmailIndex 'teams_phones'
            pc_specs         = Get-CollectionEmailIndex 'pc_specs'
            knowbe4          = Get-CollectionEmailIndex 'knowbe4'
            adobe            = Get-CollectionEmailIndex 'adobe'
            autodesk         = Get-CollectionEmailIndex 'autodesk'
            bentley          = Get-CollectionEmailIndex 'bentley'
            bluebeam         = Get-CollectionEmailIndex 'bluebeam'
        }

        function Resolve-CachedDoc([string]$ColName, [string]$Em, [string]$PrevEm) {
            $m = $colMaps[$ColName]
            if ($Em -and $m.ContainsKey($Em)) { return $m[$Em] }
            if ($PrevEm -and $m.ContainsKey($PrevEm)) { return $m[$PrevEm] }
            return $null
        }

        function Write-ReconcileAuditRow([string]$Em, [string]$Col, [string]$DocId, [string]$Op, [hashtable]$BeforeMap, [hashtable]$AfterMap, [bool]$Ver) {
            $lc = $conn.CreateCommand()
            $lc.CommandText = @"
INSERT INTO [sync].[ReconciliationLog] ([RunId],[TriggerSource],[EmployeeEmail],[FirestoreCollection],[FirestoreDocId],[Operation],[DriftBeforeJson],[PatchedAfterJson],[VerifiedReadBack])
VALUES (@R,@T,@E,@C,@D,@O,@B,@A,@V);
"@
            Set-KeithSqlParam $lc '@R' $runId         64
            Set-KeithSqlParam $lc '@T' $TriggerSource 64
            Set-KeithSqlParam $lc '@E' $Em            256
            Set-KeithSqlParam $lc '@C' $Col           64
            Set-KeithSqlParam $lc '@D' $DocId         128
            Set-KeithSqlParam $lc '@O' $Op            32
            Set-KeithSqlParam $lc '@B' (ConvertTo-Json -InputObject $BeforeMap -Compress)
            Set-KeithSqlParam $lc '@A' (ConvertTo-Json -InputObject $AfterMap  -Compress)
            Set-KeithSqlParam $lc '@V' $Ver
            [void]$lc.ExecuteNonQuery()
        }

        $repairedTotal = 0

        foreach ($emp in $targets) {
            $em     = $emp.EmployeeEmail.Trim().ToLowerInvariant()
            $prevEm = if ($emp.PreviousEmail) { $emp.PreviousEmail.Trim().ToLowerInvariant() } else { '' }
            $empOk  = $true; $empErr = ''
            $checks = New-Object 'System.Collections.Generic.List[string]'
            $epoch  = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()

            try {
                $normLoc   = Format-HubLocation $emp.OfficeLocation
                $normLic   = Format-HubLicenseTier $emp.LicenseTierFormatted
                $normStart = Format-HubStartDate $emp.StartDate

                $uDoc = Resolve-CachedDoc 'users'            $em $prevEm
                $xDoc = Resolve-CachedDoc 'terminated_users' $em $prevEm
                $mDoc = Resolve-CachedDoc 'm365'             $em $prevEm
                $pDoc = Resolve-CachedDoc 'teams_phones'     $em $prevEm

                if ($emp.LifecycleStatus -eq 'Terminated') {
                    if ($uDoc) {
                        $uId = ($uDoc.name -split '/')[-1]
                        $copyMap = [ordered]@{}
                        foreach ($fp in $uDoc.fields.PSObject.Properties) { $copyMap[$fp.Name] = Get-FsStringVal $uDoc $fp.Name }
                        $copyMap['id']     = $uId
                        $copyMap['email']  = $em
                        $copyMap['status'] = 'Terminated'
                        if (-not $DryRun) {
                            $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $uId -FieldsMap $copyMap
                            $chkT = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $uId -ExpectedFields @{ email = $em; status = 'Terminated' }
                            if (-not $chkT.ok) { throw "Safety stop: terminated_users/$uId verify failed." }
                            $null = Invoke-RestMethod -Method Delete -Uri "$baseUrl/users/$([Uri]::EscapeDataString($uId))" -Headers $headers
                            $gone = Get-FsDocExact -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $uId
                            $verMove = (-not $gone.exists)
                            if (-not $verMove) { $empOk = $false }
                            Write-ReconcileAuditRow $em 'users->terminated_users' $uId 'MOVE_TERMINATED' @{ collection = 'users' } @{ collection = 'terminated_users'; status = 'Terminated' } $verMove
                            $repairedTotal++
                        }
                        $checks.Add("terminated_users/$uId:Moved")
                    } elseif ($xDoc) {
                        $xId = ($xDoc.name -split '/')[-1]
                        if ((Get-FsStringVal $xDoc 'status') -ne 'Terminated') {
                            if (-not $DryRun) {
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $xId -FieldsMap @{ status = 'Terminated' }
                                $chkX = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'terminated_users' -DocId $xId -ExpectedFields @{ status = 'Terminated' }
                                if (-not $chkX.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em 'terminated_users' $xId 'PATCH_DRIFT' @{ status = (Get-FsStringVal $xDoc 'status') } @{ status = 'Terminated' } ([bool]$chkX.ok)
                                $repairedTotal++
                            }
                        }
                        $checks.Add("terminated_users/$xId:OK")
                    }

                    if ($mDoc) {
                        $mId = ($mDoc.name -split '/')[-1]
                        if ((Get-FsStringVal $mDoc 'status') -ne 'Terminated') {
                            if (-not $DryRun) {
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mId -FieldsMap @{ status = 'Terminated' }
                                $chkM = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mId -ExpectedFields @{ status = 'Terminated' }
                                if (-not $chkM.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em 'm365' $mId 'PATCH_DRIFT' @{ status = (Get-FsStringVal $mDoc 'status') } @{ status = 'Terminated' } ([bool]$chkM.ok)
                                $repairedTotal++
                            }
                        }
                        $checks.Add("m365/$mId:Terminated")
                    }

                    if ($pDoc) {
                        $phoneDocId = ($pDoc.name -split '/')[-1]
                        if ((Get-FsStringVal $pDoc 'phoneSystems') -ne 'Off' -or (Get-FsStringVal $pDoc 'audioConferencing') -ne 'Off') {
                            if (-not $DryRun) {
                                $pFix = [ordered]@{ phoneSystems = 'Off'; audioConferencing = 'Off' }
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $phoneDocId -FieldsMap $pFix
                                $chkP = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $phoneDocId -ExpectedFields $pFix
                                if (-not $chkP.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em 'teams_phones' $phoneDocId 'PATCH_DRIFT' @{ phoneSystems = (Get-FsStringVal $pDoc 'phoneSystems') } $pFix ([bool]$chkP.ok)
                                $repairedTotal++
                            }
                        }
                        $checks.Add("teams_phones/$phoneDocId:Off")
                    }
                } else {
                    # --- ACTIVE / ON-LEAVE ENFORCEMENT (Existing + New Non-M365 + Live AD Drives) ---
                    if ($uDoc) {
                        $uId = ($uDoc.name -split '/')[-1]
                        $desiredU = [ordered]@{
                            email         = $em
                            networkDrives = $emp.NetworkDrivesJson
                        }
                        if ($emp.DisplayName)  { $desiredU['displayName']  = $emp.DisplayName.Trim() }
                        if ($emp.Title)        { $desiredU['title']        = $emp.Title.Trim() }
                        if ($emp.Department)   { $desiredU['department']   = $emp.Department.Trim() }
                        if ($normLoc)          { $desiredU['location']     = $normLoc }
                        if ($emp.ManagerName)  { $desiredU['manager']      = $emp.ManagerName.Trim() }
                        if ($emp.ManagerEmail) { $desiredU['managerEmail'] = $emp.ManagerEmail.Trim().ToLowerInvariant() }
                        if ($emp.LicensesCerts){ $desiredU['licensesCerts']= $emp.LicensesCerts.Trim() }
                        if ($normStart)        { $desiredU['startDate']    = $normStart }
                        if ($emp.PcAssigned)   { $desiredU['pcAssigned']   = $emp.PcAssigned.Trim() }
                        if ($emp.M365GroupsJson -and $emp.M365GroupsJson -ne '[]') { $desiredU['teamsGroups'] = $emp.M365GroupsJson }

                        # New Non-M365 Fields: enforce when SQL has value; initialize key to '' if missing on card
                        $nonM365FieldMap = [ordered]@{
                            officeFob                = $emp.OfficeFob.Trim()
                            officeKeys               = $emp.OfficeKeys.Trim()
                            provideComputer          = $emp.ProvideComputer.Trim()
                            provideRemoteWorkstation = $emp.ProvideRemoteWorkstation.Trim()
                            remoteLocation           = $emp.RemoteLocation.Trim()
                            otherEquipment           = $emp.OtherEquipment.Trim()
                            fieldCrew                = $emp.FieldCrew.Trim()
                            installMobileApps        = $emp.InstallMobileApps.Trim()
                            employmentType           = $emp.EmploymentType.Trim()
                            orientationMode          = $emp.OrientationMode.Trim()
                        }
                        foreach ($nk in $nonM365FieldMap.Keys) {
                            $nVal = [string]$nonM365FieldMap[$nk]
                            $propExists = ($null -ne $uDoc.fields.PSObject.Properties[$nk])
                            if ($nVal) {
                                $desiredU[$nk] = $nVal
                            } elseif (-not $propExists) {
                                $desiredU[$nk] = ''
                            }
                        }

                        $driftBefore = [ordered]@{}; $driftPatch = [ordered]@{}
                        foreach ($k in $desiredU.Keys) {
                            $propExists = ($null -ne $uDoc.fields.PSObject.Properties[$k])
                            $got = Get-FsStringVal $uDoc $k
                            $exp = [string]$desiredU[$k]
                            if ((-not $propExists) -or ($got -ne $exp)) {
                                $driftBefore[$k] = $(if ($propExists) { $got } else { '<missing>' })
                                $driftPatch[$k]  = $exp
                            }
                        }

                        if ($driftPatch.Count -gt 0) {
                            if (-not $DryRun) {
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $uId -FieldsMap $driftPatch
                                $chkU = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $uId -ExpectedFields $driftPatch
                                if (-not $chkU.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em 'users' $uId 'PATCH_DRIFT' $driftBefore $driftPatch ([bool]$chkU.ok)
                                $repairedTotal++
                            }
                            $checks.Add("users/$uId:Repaired($($driftPatch.Count))")
                        } else {
                            $checks.Add("users/$uId:InSync")
                        }
                    } elseif ($emp.LastHandoffId -and $emp.LastHandoffId -ne 'BASELINE-SEED') {
                        $uId = "usr-portal-$epoch"
                        $newU = [ordered]@{
                            id                       = $uId
                            displayName              = if ($emp.DisplayName) { $emp.DisplayName.Trim() } else { $em }
                            email                    = $em
                            title                    = $emp.Title.Trim()
                            department               = $emp.Department.Trim()
                            location                 = $normLoc
                            manager                  = $emp.ManagerName.Trim()
                            managerEmail             = $emp.ManagerEmail.Trim().ToLowerInvariant()
                            licensesCerts            = $emp.LicensesCerts.Trim()
                            startDate                = $normStart
                            status                   = 'Active'
                            teamsGroups              = if ($emp.M365GroupsJson) { $emp.M365GroupsJson } else { '[]' }
                            pcAssigned               = $emp.PcAssigned.Trim()
                            networkDrives            = $emp.NetworkDrivesJson
                            officeFob                = $emp.OfficeFob.Trim()
                            officeKeys               = $emp.OfficeKeys.Trim()
                            provideComputer          = $emp.ProvideComputer.Trim()
                            provideRemoteWorkstation = $emp.ProvideRemoteWorkstation.Trim()
                            remoteLocation           = $emp.RemoteLocation.Trim()
                            otherEquipment           = $emp.OtherEquipment.Trim()
                            fieldCrew                = $emp.FieldCrew.Trim()
                            installMobileApps        = $emp.InstallMobileApps.Trim()
                            employmentType           = $emp.EmploymentType.Trim()
                            orientationMode          = $emp.OrientationMode.Trim()
                            advancementRolls         = ''
                            birthDate                = ''
                        }
                        if (-not $DryRun) {
                            $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $uId -FieldsMap $newU
                            $chkU = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'users' -DocId $uId -ExpectedFields @{ email = $em; status = 'Active' }
                            if (-not $chkU.ok) { $empOk = $false }
                            Write-ReconcileAuditRow $em 'users' $uId 'CREATE_MISSING' @{} $newU ([bool]$chkU.ok)
                            $repairedTotal++
                        }
                        $checks.Add("users/$uId:Created")
                    }

                    if ($mDoc) {
                        $mId = ($mDoc.name -split '/')[-1]
                        $desiredM = [ordered]@{ email = $em; status = 'Active' }
                        if ($emp.DisplayName) { $desiredM['displayName'] = $emp.DisplayName.Trim() }
                        if ($emp.Department)  { $desiredM['department']  = $emp.Department.Trim() }
                        if ($normLoc)         { $desiredM['location']    = $normLoc }
                        if ($normLic)         { $desiredM['licenseTier'] = $normLic }
                        if ($emp.MfaEnabled)  { $desiredM['mfaEnabled']  = $emp.MfaEnabled }

                        $mBefore = [ordered]@{}; $mPatch = [ordered]@{}
                        foreach ($k in $desiredM.Keys) {
                            $got = Get-FsStringVal $mDoc $k; $exp = [string]$desiredM[$k]
                            if ($got -ne $exp) { $mBefore[$k] = $got; $mPatch[$k] = $exp }
                        }
                        if ($mPatch.Count -gt 0) {
                            if (-not $DryRun) {
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mId -FieldsMap $mPatch
                                $chkM = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mId -ExpectedFields $mPatch
                                if (-not $chkM.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em 'm365' $mId 'PATCH_DRIFT' $mBefore $mPatch ([bool]$chkM.ok)
                                $repairedTotal++
                            }
                            $checks.Add("m365/$mId:Repaired($($mPatch.Count))")
                        } else {
                            $checks.Add("m365/$mId:InSync")
                        }
                    } elseif ($normLic -and $emp.LastHandoffId -and $emp.LastHandoffId -ne 'BASELINE-SEED') {
                        $mId = "m365-portal-$epoch"
                        $newM = [ordered]@{
                            id           = $mId
                            displayName  = if ($emp.DisplayName) { $emp.DisplayName.Trim() } else { $em }
                            email        = $em
                            department   = $emp.Department.Trim()
                            location     = $normLoc
                            licenseTier  = $normLic
                            mfaEnabled   = if ($emp.MfaEnabled) { $emp.MfaEnabled } else { 'Yes' }
                            assignedDate = Format-HubIsoDate $emp.LicenseAssignedDate
                            status       = 'Active'
                        }
                        if (-not $DryRun) {
                            $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mId -FieldsMap $newM
                            $chkM = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'm365' -DocId $mId -ExpectedFields @{ email = $em; licenseTier = $normLic; status = 'Active' }
                            if (-not $chkM.ok) { $empOk = $false }
                            Write-ReconcileAuditRow $em 'm365' $mId 'CREATE_MISSING' @{} $newM ([bool]$chkM.ok)
                            $repairedTotal++
                        }
                        $checks.Add("m365/$mId:Created")
                    }

                    if ($pDoc) {
                        $phoneDocId = ($pDoc.name -split '/')[-1]
                        $desiredP = [ordered]@{ email = $em }
                        if ($emp.DisplayName)       { $desiredP['displayName']       = $emp.DisplayName.Trim() }
                        if ($emp.TeamsPhoneNumber)  { $desiredP['phoneNumber']       = $emp.TeamsPhoneNumber.Trim() }
                        if ($emp.PhoneSystems)      { $desiredP['phoneSystems']      = $emp.PhoneSystems }
                        if ($emp.AudioConferencing) { $desiredP['audioConferencing'] = $emp.AudioConferencing }

                        $pBefore = [ordered]@{}; $pPatch = [ordered]@{}
                        foreach ($k in $desiredP.Keys) {
                            $got = Get-FsStringVal $pDoc $k; $exp = [string]$desiredP[$k]
                            if ($got -ne $exp) { $pBefore[$k] = $got; $pPatch[$k] = $exp }
                        }
                        if ($pPatch.Count -gt 0) {
                            if (-not $DryRun) {
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $phoneDocId -FieldsMap $pPatch
                                $chkP = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $phoneDocId -ExpectedFields $pPatch
                                if (-not $chkP.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em 'teams_phones' $phoneDocId 'PATCH_DRIFT' $pBefore $pPatch ([bool]$chkP.ok)
                                $repairedTotal++
                            }
                            $checks.Add("teams_phones/$phoneDocId:Repaired($($pPatch.Count))")
                        } else {
                            $checks.Add("teams_phones/$phoneDocId:InSync")
                        }
                    } elseif (($emp.TeamsPhoneNumber -or $emp.PhoneSystems -eq 'On') -and $emp.LastHandoffId -and $emp.LastHandoffId -ne 'BASELINE-SEED') {
                        $phoneDocId = "tm-portal-$epoch"
                        $newP = [ordered]@{
                            id                = $phoneDocId
                            displayName       = if ($emp.DisplayName) { $emp.DisplayName.Trim() } else { $em }
                            email             = $em
                            phoneNumber       = $emp.TeamsPhoneNumber.Trim()
                            phoneSystems      = if ($emp.PhoneSystems) { $emp.PhoneSystems } else { 'On' }
                            audioConferencing = if ($emp.AudioConferencing) { $emp.AudioConferencing } else { 'Off' }
                        }
                        if (-not $DryRun) {
                            $null = Invoke-FsCreateDoc -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $phoneDocId -FieldsMap $newP
                            $chkP = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection 'teams_phones' -DocId $phoneDocId -ExpectedFields @{ email = $em; phoneSystems = $newP.phoneSystems }
                            if (-not $chkP.ok) { $empOk = $false }
                            Write-ReconcileAuditRow $em 'teams_phones' $phoneDocId 'CREATE_MISSING' @{} $newP ([bool]$chkP.ok)
                            $repairedTotal++
                        }
                        $checks.Add("teams_phones/$phoneDocId:Created")
                    }

                    foreach ($secCol in @('pc_specs','knowbe4','adobe','autodesk','bentley','bluebeam')) {
                        $sDoc = Resolve-CachedDoc $secCol $em $prevEm
                        if (-not $sDoc) { continue }
                        $sId = ($sDoc.name -split '/')[-1]
                        $sDesired = [ordered]@{ email = $em }
                        if ($secCol -eq 'pc_specs') {
                            if ($emp.DisplayName) { $sDesired['assignedTo'] = $emp.DisplayName.Trim() }
                            if ($normLoc)         { $sDesired['location']   = $normLoc }
                        } elseif ($secCol -eq 'bluebeam') {
                            if ($emp.DisplayName) { $sDesired['displayName'] = $emp.DisplayName.Trim(); $sDesired['fullName'] = $emp.DisplayName.Trim() }
                            if ($emp.Department)  { $sDesired['department']  = $emp.Department.Trim() }
                        } else {
                            if ($emp.DisplayName) { $sDesired['displayName'] = $emp.DisplayName.Trim() }
                            if ($emp.Department)  { $sDesired['department']  = $emp.Department.Trim() }
                            if ($normLoc)         { $sDesired['location']    = $normLoc }
                        }
                        $sBefore = [ordered]@{}; $sPatch = [ordered]@{}
                        foreach ($sk in $sDesired.Keys) {
                            if ($null -eq $sDoc.fields.PSObject.Properties[$sk]) { continue }
                            $got = Get-FsStringVal $sDoc $sk; $exp = [string]$sDesired[$sk]
                            if ($got -ne $exp) { $sBefore[$sk] = $got; $sPatch[$sk] = $exp }
                        }
                        if ($sPatch.Count -gt 0) {
                            if (-not $DryRun) {
                                $null = Invoke-FsPatchDoc -Headers $headers -BaseUrl $baseUrl -Collection $secCol -DocId $sId -FieldsMap $sPatch
                                $chkS = Test-FsDocMatchesFields -Headers $headers -BaseUrl $baseUrl -Collection $secCol -DocId $sId -ExpectedFields $sPatch
                                if (-not $chkS.ok) { $empOk = $false }
                                Write-ReconcileAuditRow $em $secCol $sId 'PATCH_DRIFT' $sBefore $sPatch ([bool]$chkS.ok)
                                $repairedTotal++
                            }
                            $checks.Add("${secCol}/${sId}:Repaired($($sPatch.Count))")
                        }
                    }
                }
            } catch {
                $empOk = $false; $empErr = $_.Exception.Message
                Write-RecLog "ERROR reconciling ${em}: $empErr"
            }

            if (-not $DryRun) {
                $stCmd = $conn.CreateCommand()
                $stCmd.CommandText = @"
IF EXISTS (SELECT 1 FROM [sync].[EmployeeSyncStatus] WHERE [EmployeeEmail] = @E)
    UPDATE [sync].[EmployeeSyncStatus]
    SET [NeedsImmediateSync]=CASE WHEN @Ok=1 THEN 0 ELSE 1 END,[LastSyncedSqlVersion]=@V,
        [AllCollectionsVerified]=@Ok,[CollectionsSummary]=@Sum,[LastVerifiedUtc]=SYSUTCDATETIME(),[LastError]=NULLIF(@Err,'')
    WHERE [EmployeeEmail] = @E;
ELSE
    INSERT INTO [sync].[EmployeeSyncStatus] ([EmployeeEmail],[NeedsImmediateSync],[LastSyncedSqlVersion],[AllCollectionsVerified],[CollectionsSummary],[LastVerifiedUtc],[LastError])
    VALUES (@E, CASE WHEN @Ok=1 THEN 0 ELSE 1 END, @V, @Ok, @Sum, SYSUTCDATETIME(), NULLIF(@Err,''));
"@
                Set-KeithSqlParam $stCmd '@E'   $em 256
                Set-KeithSqlParam $stCmd '@Ok'  ([bool]$empOk)
                Set-KeithSqlParam $stCmd '@V'   $curVer
                Set-KeithSqlParam $stCmd '@Sum' ($checks -join ' ; ')
                Set-KeithSqlParam $stCmd '@Err' $empErr
                [void]$stCmd.ExecuteNonQuery()
            }
        }

        if (-not $DryRun) {
            $wmUpd = $conn.CreateCommand()
            $wmUpd.CommandText = @"
UPDATE [sync].[Watermark]
SET [LastSyncVersion]  = @V,
    [LastFullAuditUtc] = CASE WHEN @Full = 1 THEN SYSUTCDATETIME() ELSE [LastFullAuditUtc] END,
    [LastRunUtc]       = SYSUTCDATETIME(),
    [LastStatus]       = @St
WHERE [TargetSystem] = 'Firebase_ITDataHub';
"@
            Set-KeithSqlParam $wmUpd '@V'    $curVer
            Set-KeithSqlParam $wmUpd '@Full' ([int]$(if ($runPeriodicFull) { 1 } else { 0 }))
            Set-KeithSqlParam $wmUpd '@St'   ("Checked=$($targets.Count), Repaired=$repairedTotal ($runId)") 256
            [void]$wmUpd.ExecuteNonQuery()
        }

        Write-RecLog "Completed $runId -> Checked=$($targets.Count), Repaired=$repairedTotal (FullAudit=$runPeriodicFull, Watermark=$curVer)."
        return [pscustomobject]@{ ok = $true; checked = $targets.Count; repaired = $repairedTotal; runId = $runId; watermark = $curVer }
    } finally {
        $conn.Close()
    }
} finally {
    if ($locked) { try { $mutex.ReleaseMutex() } catch {} }
    $mutex.Dispose()
}