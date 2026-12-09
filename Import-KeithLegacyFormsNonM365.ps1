<#
.SYNOPSIS
    Reads Onboarding IT Request(1-198).xlsx natively (no Excel COM required) and extracts
    ONLY Non-M365 physical/equipment items (Columns 15-25) for currently ACTIVE employees.
    HARD-BLOCKS all M365, Supervisor, Title, Department, Starting Date, Location, Group, and Drive columns.
#>
param(
    [Parameter(Mandatory)][string]$XlsxPath,
    [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
Import-Module ActiveDirectory -ErrorAction Stop
. 'C:\PS\Keith-LifecycleAzureSql.ps1'

function Convert-ColRefToIndex([string]$CellRef) {
    $letters = ($CellRef.ToUpperInvariant() -replace '[^A-Z]', '')
    $idx = 0
    foreach ($ch in $letters.ToCharArray()) {
        $idx = ($idx * 26) + ([int][char]$ch - [int][char]'A' + 1)
    }
    return ($idx - 1)
}

function Format-CleanOfficeKeys([string]$RawKeys) {
    if ([string]::IsNullOrWhiteSpace($RawKeys)) { return '' }
    $parts = @($RawKeys -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $norm = New-Object 'System.Collections.Generic.List[string]'
    foreach ($p in $parts) {
        switch -Regex ($p) {
            '(?i)^no\s*key'        { $v = 'No Key' }
            '(?i)^port\s*saint|^port\s*st' { $v = 'Port St. Lucie' }
            '(?i)^west\s*palm'     { $v = 'West Palm' }
            '(?i)^miami'           { $v = 'Miami' }
            '(?i)^orlando'         { $v = 'Orlando' }
            '(?i)^corp'            { $v = 'Corporate Office' }
            default                { $v = $p }
        }
        if (-not $norm.Contains($v)) { $norm.Add($v) }
    }
    if ($norm.Count -eq 0) { return '' }
    return (ConvertTo-Json -InputObject @($norm.ToArray()) -Compress)
}

function Format-CleanEquipment([string]$RawEq) {
    if ([string]::IsNullOrWhiteSpace($RawEq)) { return '' }
    $t = $RawEq.Trim()
    if ($t -match '^(?i)not\s*applicable$|^n/?a$') { return 'Not Applicable' }
    return $t
}

# 1. Build Active Employee Lookup from Live Enabled AD Accounts + Live AD Drives
$liveDriveMap = Get-KeithLiveAdDriveMemberships
$activeByFull = @{}
$activeByNoMid = @{}

Get-ADUser -Filter "Enabled -eq 'True'" -Properties DisplayName,GivenName,Surname,UserPrincipalName,mail,Enabled | ForEach-Object {
    $em = if ($_.UserPrincipalName) { ([string]$_.UserPrincipalName).Trim().ToLowerInvariant() }
          elseif ($_.mail) { ([string]$_.mail).Trim().ToLowerInvariant() }
          else { '' }
    if ($em -notmatch '@keithteam\.com$') { return }

    $disp = ([string]$_.DisplayName -replace '\s+', ' ').Trim()
    $gn   = ([string]$_.GivenName   -replace '\s+', ' ').Trim()
    $sn   = ([string]$_.Surname     -replace '\s+', ' ').Trim()

    if ($disp) { $activeByFull[$disp.ToLowerInvariant()] = @{ Email = $em; DisplayName = $disp } }
    if ($gn -and $sn) {
        $gnFirst = ($gn -split '\s+')[0]
        $k1 = "$gn $sn".ToLowerInvariant()
        $k2 = "$gnFirst $sn".ToLowerInvariant()
        if (-not $activeByFull.ContainsKey($k1))  { $activeByFull[$k1]  = @{ Email = $em; DisplayName = $(if ($disp) { $disp } else { "$gn $sn" }) } }
        if (-not $activeByNoMid.ContainsKey($k2)) { $activeByNoMid[$k2] = @{ Email = $em; DisplayName = $(if ($disp) { $disp } else { "$gn $sn" }) } }
    }
}

# 2. Parse .xlsx OpenXML natively (HARD-BLOCKING Columns 03-05 and 08-14)
$zip = [System.IO.Compression.ZipFile]::OpenRead($XlsxPath)
$parsedRows = New-Object 'System.Collections.Generic.List[object]'
try {
    $ssEntry = $zip.Entries | Where-Object { $_.FullName -eq 'xl/sharedStrings.xml' } | Select-Object -First 1
    $shEntry = $zip.Entries | Where-Object { $_.FullName -eq 'xl/worksheets/sheet1.xml' } | Select-Object -First 1

    $sr1 = New-Object System.IO.StreamReader($ssEntry.Open(), [System.Text.Encoding]::UTF8)
    [xml]$ssXml = $sr1.ReadToEnd(); $sr1.Close()

    $nsMgr = New-Object System.Xml.XmlNamespaceManager($ssXml.NameTable)
    $nsMgr.AddNamespace('m', 'http://schemas.openxmlformats.org/spreadsheetml/2006/main')

    $sharedStrings = New-Object 'System.Collections.Generic.List[string]'
    foreach ($si in $ssXml.SelectNodes('//m:si', $nsMgr)) {
        $sb = New-Object System.Text.StringBuilder
        foreach ($tn in $si.SelectNodes('.//m:t', $nsMgr)) { [void]$sb.Append($tn.InnerText) }
        $sharedStrings.Add($sb.ToString())
    }

    $sr2 = New-Object System.IO.StreamReader($shEntry.Open(), [System.Text.Encoding]::UTF8)
    [xml]$shXml = $sr2.ReadToEnd(); $sr2.Close()
    $nsMgr2 = New-Object System.Xml.XmlNamespaceManager($shXml.NameTable)
    $nsMgr2.AddNamespace('m', 'http://schemas.openxmlformats.org/spreadsheetml/2006/main')

    $xmlRows = $shXml.SelectNodes('//m:sheetData/m:row', $nsMgr2)
    $excludedIds = @(4, 24, 91, 92, 98, 132, 133)

    for ($rIdx = 1; $rIdx -lt $xmlRows.Count; $rIdx++) {
        $rowNode = $xmlRows[$rIdx]
        $cells = @{}
        foreach ($c in $rowNode.SelectNodes('m:c', $nsMgr2)) {
            $colIdx = Convert-ColRefToIndex ([string]$c.GetAttribute('r'))
            $vNode  = $c.SelectSingleNode('m:v', $nsMgr2)
            if (-not $vNode) { continue }
            $rawV = [string]$vNode.InnerText
            $cType = [string]$c.GetAttribute('t')
            $cells[$colIdx] = if ($cType -eq 's') { $sharedStrings[[int]$rawV] } else { $rawV }
        }

        $formId = 0
        if ($cells.ContainsKey(0)) { [void][int]::TryParse([string]$cells[0], [ref]$formId) }
        if ($excludedIds -contains $formId) { continue }

        $fName = if ($cells.ContainsKey(6)) { ([string]$cells[6] -replace '\s+', ' ').Trim() } else { '' }
        $lName = if ($cells.ContainsKey(7)) { ([string]$cells[7] -replace '\s+', ' ').Trim() } else { '' }
        $fullName = "$fName $lName".Trim()
        if ([string]::IsNullOrWhiteSpace($fullName) -or $fullName -match '(?i)^test\b') { continue }

        $compOa = 0.0
        if ($cells.ContainsKey(2)) { [void][double]::TryParse([string]$cells[2], [ref]$compOa) }

        # NOTE: Columns 3,4,5,8,9,10,11,12,13,14 (M365, Title, Certs, StartDate, Dept, Supervisor, Groups, Location) are INTENTIONALLY NEVER READ.
        $parsedRows.Add([pscustomobject]@{
            FormId                   = $formId
            CompletionOrder          = $compOa
            FullNameKey              = $fullName.ToLowerInvariant()
            NoMidNameKey             = ("$(($fName -split '\s+')[0]) $lName").Trim().ToLowerInvariant()
            FormEmployeeName         = $fullName
            OfficeFob                = if ($cells.ContainsKey(15)) { ([string]$cells[15]).Trim() } else { '' }
            OfficeKeysRaw            = if ($cells.ContainsKey(16)) { ([string]$cells[16]).Trim() } else { '' }
            OfficeKeysJson           = if ($cells.ContainsKey(16)) { Format-CleanOfficeKeys ([string]$cells[16]) } else { '' }
            IsFieldCrew              = if ($cells.ContainsKey(17)) { ([string]$cells[17]).Trim() } else { '' }
            PersonalEmail            = if ($cells.ContainsKey(18)) { ([string]$cells[18]).Trim() } else { '' }
            RemoteWorkLocation       = if ($cells.ContainsKey(19)) { ([string]$cells[19]).Trim() } else { '' }
            ProvideComputer          = if ($cells.ContainsKey(20)) { ([string]$cells[20]).Trim() } else { '' }
            ProvideRemoteWorkstation = if ($cells.ContainsKey(21)) { ([string]$cells[21]).Trim() } else { '' }
            ShippingAddress          = if ($cells.ContainsKey(22)) { ([string]$cells[22]).Trim() } else { '' }
            OtherEquipmentDetails    = if ($cells.ContainsKey(23)) { Format-CleanEquipment ([string]$cells[23]) } else { '' }
            InstallMobileApps        = if ($cells.ContainsKey(24)) { ([string]$cells[24]).Trim() } else { '' }
            HrNotes                  = if ($cells.ContainsKey(25)) { ([string]$cells[25]).Trim() } else { '' }
        })
    }
} finally {
    $zip.Dispose()
}

# 3. Deduplicate returning hires by latest CompletionOrder & match ONLY currently Active AD employees
$latestByPerson = @{}
foreach ($r in ($parsedRows | Sort-Object CompletionOrder)) {
    $latestByPerson[$r.FullNameKey] = $r
}

$matchedActive = New-Object 'System.Collections.Generic.List[object]'
$skippedFormer = New-Object 'System.Collections.Generic.List[string]'

foreach ($k in ($latestByPerson.Keys | Sort-Object)) {
    $row = $latestByPerson[$k]
    $adHit = if ($activeByFull.ContainsKey($row.FullNameKey)) { $activeByFull[$row.FullNameKey] }
             elseif ($activeByNoMid.ContainsKey($row.NoMidNameKey)) { $activeByNoMid[$row.NoMidNameKey] }
             else { $null }

    if (-not $adHit) {
        $skippedFormer.Add("$($row.FormEmployeeName) (FormID $($row.FormId))")
        continue
    }

    $em = $adHit.Email
    $drvInfo = if ($liveDriveMap.ContainsKey($em)) { ($liveDriveMap[$em].Labels -join ', ') } else { '(Standard GPO Drives Only)' }

    $matchedActive.Add([pscustomobject]@{
        Email                    = $em
        DisplayName              = $adHit.DisplayName
        FormId                   = $row.FormId
        OfficeFob                = $row.OfficeFob
        OfficeKeysRaw            = $row.OfficeKeysRaw
        OfficeKeysJson           = $row.OfficeKeysJson
        IsFieldCrew              = $row.IsFieldCrew
        PersonalEmail            = $row.PersonalEmail
        RemoteWorkLocation       = $row.RemoteWorkLocation
        ProvideComputer          = $row.ProvideComputer
        ProvideRemoteWorkstation = $row.ProvideRemoteWorkstation
        ShippingAddress          = $row.ShippingAddress
        OtherEquipmentDetails    = $row.OtherEquipmentDetails
        InstallMobileApps        = $row.InstallMobileApps
        HrNotes                  = $row.HrNotes
        LiveAdDrives             = $drvInfo
    })
}

Write-Host "  --- MS Forms Non-M365 Active-Only Filter & Live AD Drive Audit ---" -ForegroundColor Cyan
Write-Host "    M365 / Supervisor / Title / Dept / Drive Columns Read from Excel : 0 (HARD-BLOCKED)" -ForegroundColor Green
Write-Host ("    Total Enabled @keithteam.com AD Accounts Scanned                : {0}" -f $activeByFull.Count) -ForegroundColor Gray
Write-Host ("    Active Employees with Group-Controlled Network Drives (A:-Y:)   : {0}" -f $liveDriveMap.Count) -ForegroundColor Green
Write-Host ("    Unique Valid Hires in Spreadsheet (excl. 7 IT test rows)        : {0}" -f $latestByPerson.Count) -ForegroundColor Gray
Write-Host ("    MATCHED Currently Active Employees (Non-M365 items to backfill) : {0}" -f $matchedActive.Count) -ForegroundColor Green
Write-Host ("    SKIPPED Inactive / Former / Future Unprovisioned Hires          : {0}" -f $skippedFormer.Count) -ForegroundColor Yellow

if ($DryRun) {
    Write-Host "`n  --- Sample Matched Active Employees (Live AD Drives + Non-M365 Excel Items) ---" -ForegroundColor Yellow
    $matchedActive |
        Where-Object { $_.OfficeFob -or $_.OfficeKeysRaw -or ($_.OtherEquipmentDetails -and $_.OtherEquipmentDetails -ne 'Not Applicable') -or $_.RemoteWorkLocation } |
        Select-Object -First 15 DisplayName, Email, OfficeFob, OfficeKeysRaw, ProvideRemoteWorkstation, OtherEquipmentDetails, LiveAdDrives |
        Format-Table -AutoSize
    return [pscustomobject]@{ dryRun = $true; activeMatched = $matchedActive.Count; skippedFormer = $skippedFormer.Count; liveDriveUsers = $liveDriveMap.Count }
}

# 4. Live Write: Fill-Blanks ONLY in non_m365.EmployeeState + non_m365.EventQuestions (NEVER touches m365.*)
$conn = Open-KeithAzureSqlConnection
$written = 0
try {
    foreach ($m in $matchedActive) {
        $hid = "MSFORMS-NONM365-$($m.FormId)"
        $tx = $conn.BeginTransaction()
        try {
            $uSql = @"
IF EXISTS (SELECT 1 FROM [non_m365].[EmployeeState] WHERE [EmployeeEmail] = @E)
BEGIN
    UPDATE [non_m365].[EmployeeState]
    SET [OfficeFob]                = COALESCE(NULLIF([OfficeFob], ''),                NULLIF(@Fob, '')),
        [OfficeKeysJson]           = COALESCE(NULLIF([OfficeKeysJson], ''),           NULLIF(@KeysJson, '')),
        [IsFieldCrew]              = COALESCE(NULLIF([IsFieldCrew], ''),              NULLIF(@Crew, '')),
        [PersonalEmail]            = COALESCE(NULLIF([PersonalEmail], ''),            NULLIF(@PersEm, '')),
        [RemoteWorkLocation]       = COALESCE(NULLIF([RemoteWorkLocation], ''),       NULLIF(@RemLoc, '')),
        [ProvideComputer]          = COALESCE(NULLIF([ProvideComputer], ''),          NULLIF(@Comp, '')),
        [ProvideRemoteWorkstation] = COALESCE(NULLIF([ProvideRemoteWorkstation], ''), NULLIF(@RemWs, '')),
        [ShippingAddress]          = COALESCE(NULLIF([ShippingAddress], ''),          NULLIF(@Ship, '')),
        [OtherEquipmentDetails]    = COALESCE(NULLIF([OtherEquipmentDetails], ''),    NULLIF(@OtherEq, '')),
        [InstallMobileApps]        = COALESCE(NULLIF([InstallMobileApps], ''),        NULLIF(@MobApps, '')),
        [HrNotes]                  = COALESCE(NULLIF([HrNotes], ''),                  NULLIF(@Notes, '')),
        [UpdatedAtUtc]             = SYSUTCDATETIME()
    WHERE [EmployeeEmail] = @E;
END
"@
            $cmd = $conn.CreateCommand(); $cmd.Transaction = $tx; $cmd.CommandText = $uSql
            Set-KeithSqlParam $cmd '@E'        $m.Email                    256
            Set-KeithSqlParam $cmd '@Fob'      $m.OfficeFob                32
            Set-KeithSqlParam $cmd '@KeysJson' $m.OfficeKeysJson
            Set-KeithSqlParam $cmd '@Crew'     $m.IsFieldCrew              16
            Set-KeithSqlParam $cmd '@PersEm'   $m.PersonalEmail            256
            Set-KeithSqlParam $cmd '@RemLoc'   $m.RemoteWorkLocation       256
            Set-KeithSqlParam $cmd '@Comp'     $m.ProvideComputer          32
            Set-KeithSqlParam $cmd '@RemWs'    $m.ProvideRemoteWorkstation 32
            Set-KeithSqlParam $cmd '@Ship'     $m.ShippingAddress          512
            Set-KeithSqlParam $cmd '@OtherEq'  $m.OtherEquipmentDetails    512
            Set-KeithSqlParam $cmd '@MobApps'  $m.InstallMobileApps        16
            Set-KeithSqlParam $cmd '@Notes'    $m.HrNotes
            [void]$cmd.ExecuteNonQuery()

            $qPairs = @(
                @{ C='msforms.officeFob';                Cat='Facilities'; L='MS Forms Non-M365: Office Fob';                V=$m.OfficeFob },
                @{ C='msforms.officeKeys';               Cat='Facilities'; L='MS Forms Non-M365: Office Keys';               V=$m.OfficeKeysRaw },
                @{ C='msforms.fieldCrew';                Cat='Operations'; L='MS Forms Non-M365: Field Crew';                V=$m.IsFieldCrew },
                @{ C='msforms.personalEmail';            Cat='HR';         L='MS Forms Non-M365: Personal Email';            V=$m.PersonalEmail },
                @{ C='msforms.remoteLocation';           Cat='Facilities'; L='MS Forms Non-M365: Specify Remote Location';   V=$m.RemoteWorkLocation },
                @{ C='msforms.provideComputer';          Cat='Hardware';   L='MS Forms Non-M365: Provide Computer';          V=$m.ProvideComputer },
                @{ C='msforms.provideRemoteWorkstation'; Cat='Hardware';   L='MS Forms Non-M365: Provide Remote Workstation';V=$m.ProvideRemoteWorkstation },
                @{ C='msforms.shippingAddress';          Cat='Shipping';   L='MS Forms Non-M365: Equipment Shipping Address';V=$m.ShippingAddress },
                @{ C='msforms.otherEquipment';           Cat='Equipment';  L='MS Forms Non-M365: Other Equipment Assigned';  V=$m.OtherEquipmentDetails },
                @{ C='msforms.installMobileApps';        Cat='Mobile';     L='MS Forms Non-M365: Install Apps Personal Phone';V=$m.InstallMobileApps },
                @{ C='msforms.notes';                    Cat='HR';         L='MS Forms Non-M365: Notes';                     V=$m.HrNotes }
            )
            foreach ($qp in $qPairs) {
                if ([string]::IsNullOrWhiteSpace([string]$qp.V)) { continue }
                $qc = $conn.CreateCommand(); $qc.Transaction = $tx
                $qc.CommandText = @"
IF NOT EXISTS (SELECT 1 FROM [non_m365].[EventQuestions] WHERE [HandoffId]=@H AND [EmployeeKey]=@E AND [QuestionCode]=@C)
    INSERT INTO [non_m365].[EventQuestions] ([HandoffId],[WorkflowType],[EmployeeKey],[EmployeeEmail],[Category],[QuestionCode],[QuestionLabel],[AnswerText])
    VALUES (@H,'LegacyFormsNonM365',@E,@E,@Cat,@C,@L,@V);
"@
                Set-KeithSqlParam $qc '@H'   $hid   128
                Set-KeithSqlParam $qc '@E'   $m.Email 256
                Set-KeithSqlParam $qc '@Cat' $qp.Cat 64
                Set-KeithSqlParam $qc '@C'   $qp.C   128
                Set-KeithSqlParam $qc '@L'   $qp.L   256
                Set-KeithSqlParam $qc '@V'   ([string]$qp.V)
                [void]$qc.ExecuteNonQuery()
            }

            $sc = $conn.CreateCommand(); $sc.Transaction = $tx
            $sc.CommandText = @"
IF EXISTS (SELECT 1 FROM [sync].[EmployeeSyncStatus] WHERE [EmployeeEmail] = @E)
    UPDATE [sync].[EmployeeSyncStatus] SET [NeedsImmediateSync] = 1, [AllCollectionsVerified] = 0 WHERE [EmployeeEmail] = @E;
ELSE
    INSERT INTO [sync].[EmployeeSyncStatus] ([EmployeeEmail],[NeedsImmediateSync],[AllCollectionsVerified]) VALUES (@E, 1, 0);
"@
            Set-KeithSqlParam $sc '@E' $m.Email 256
            [void]$sc.ExecuteNonQuery()

            $tx.Commit()
            $written++
        } catch {
            try { $tx.Rollback() } catch {}
            throw
        }
    }
} finally {
    $conn.Close()
}
Write-Host "    [OK] Backfilled Non-M365 items into non_m365.* for $written active employee(s) (0 M365 fields touched)." -ForegroundColor Green