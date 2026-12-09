param(
    [Parameter(Mandatory)][string]$PayloadPath,
    [Parameter(Mandatory)][string]$JobId,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$CertXml     = "C:\PS\KeithScriptCert.XML"
$LogsDir     = "C:\PS\Logs"
$JobFile     = Join-Path $LogsDir "lifecycle-job-$JobId.json"
$SubsFile    = Join-Path $LogsDir "submissions.json"
$TeamsHelper = "C:\PS\Keith-LifecycleTeams.ps1"
$MailSender  = "IT@keithteam.com"
$ItNotify    = @("IT@keithteam.com", "denglish@keithteam.com", "amorales@keithteam.com", "dbrown@keithteam.com")
$Utf8NoBom   = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $LogsDir)) { New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null }
$TranscriptPath = Join-Path $LogsDir "lifecycle-transcript-$JobId.log"
try { Start-Transcript -Path $TranscriptPath -Force | Out-Null } catch {}

function ConvertTo-HtmlSafe([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function Normalize-KeithOffice([string]$Office) {
    if ([string]::IsNullOrWhiteSpace($Office)) { return "" }
    switch ($Office.Trim().ToLower()) {
        "corporate office" { return "Pompano Beach" }
        "pompano beach"    { return "Pompano Beach" }
        "west palm"        { return "West Palm Beach" }
        "west palm beach"  { return "West Palm Beach" }
        "port st. lucie"   { return "Port Saint Lucie" }
        "port saint lucie" { return "Port Saint Lucie" }
        "miami"            { return "Miami" }
        "orlando"          { return "Orlando" }
        "remote"           { return "Remote" }
        default            { return $Office.Trim() }
    }
}

function Get-KeithTeamsLisDescription([string]$NormalizedOffice) {
    switch ($NormalizedOffice) {
        "Pompano Beach"   { return "Keith Pompano" }
        "Miami"           { return "Miami Office" }
        "Orlando"         { return "Orlando Office" }
        "West Palm Beach" { return "West Palm Beach Office" }
        "Port Saint Lucie" { return "Port Saint Lucie Office" }
        "Remote"          { return "Remote" }
        default           { return "" }
    }
}

$JobState = [ordered]@{
    jobId               = $JobId
    workflowType        = "ProfileChange"
    isDryRun            = [bool]$DryRun
    state               = "Running"
    percent             = 5
    activeStage         = 0
    employeeName        = ""
    email               = ""
    startedAt           = (Get-Date).ToUniversalTime().ToString("o")
    updatedAt           = (Get-Date).ToUniversalTime().ToString("o")
    completedAt         = $null
    error               = $null
    beforeSnapshot      = [ordered]@{}
    afterSnapshot       = [ordered]@{}
    changesApplied      = @()
    verificationResults = @()
    stages              = @(
        [ordered]@{ id = "preflight"; label = "Pre-Flight & Snapshot"; status = "running"; detail = "Loading payload and capturing current AD/M365 state..." },
        [ordered]@{ id = "ad_write";  label = "Active Directory Write & Read-Back"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "entra_sync";label = "Entra Delta Sync & Cloud Verification"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "m365_align";label = "Teams E911, Groups & Alias Sync"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "it_data_hub"; label = "IT Data Hub (Firebase) Sync & Verify"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "notify";    label = "Directory Cache, IT Email & Teams Alert"; status = "pending"; detail = "Waiting..." }
    )
    logs                = @()
}

function Save-JobState {
    $JobState.updatedAt = (Get-Date).ToUniversalTime().ToString("o")
    $json = ConvertTo-Json -InputObject $JobState -Depth 8
    $tmp  = "$JobFile.tmp"
    [System.IO.File]::WriteAllText($tmp, $json, $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $JobFile -Force
}

function Add-JobLog([string]$Msg) {
    $ts = Get-Date -Format "HH:mm:ss"
    $line = "[$ts] $Msg"
    $JobState.logs = @($JobState.logs) + $line
    Write-Host $line
    Save-JobState
}

function Set-Stage([int]$Idx, [string]$Status, [string]$Detail, [int]$Percent) {
    $JobState.stages[$Idx].status = $Status
    if ($Detail) { $JobState.stages[$Idx].detail = $Detail }
    if ($Status -eq "running") { $JobState.activeStage = $Idx }
    if ($Percent -ge 0) { $JobState.percent = $Percent }
    Save-JobState
}

function Upsert-SubmissionRecord($Record) {
    $list = @()
    if (Test-Path -LiteralPath $SubsFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($SubsFile, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json
                $list = @($parsed)
            }
        } catch { $list = @() }
    }
    $found = $false
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($list[$i].handoffId -eq $Record.handoffId) {
            $list[$i] = $Record
            $found = $true
            break
        }
    }
    if (-not $found) { $list = @($Record) + @($list) }
    $tmp = "$SubsFile.tmp"
    $json = ConvertTo-Json -InputObject @($list) -Depth 10
    [System.IO.File]::WriteAllText($tmp, $json, $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $SubsFile -Force

    try {
        $syncId = if ($Record -is [System.Collections.IDictionary]) { [string]$Record['handoffId'] } else { [string]$Record.handoffId }
        if ($syncId -and (Test-Path -LiteralPath 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -PathType Leaf)) {
            & 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -HandoffId $syncId -ReconcileFirebase
        }
    } catch {}
}

try {
    if (-not (Test-Path -LiteralPath $PayloadPath)) { throw "Payload not found: $PayloadPath" }
    $payload = ([System.IO.File]::ReadAllText($PayloadPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
    if ($payload.isDryRun -eq $true) { $DryRun = $true; $JobState.isDryRun = $true }

    $batchInputList = @()
    if ($payload.PSObject.Properties['employees'] -and $payload.employees) {
        $batchInputList = @($payload.employees | Where-Object { $_ -and (-not [string]::IsNullOrWhiteSpace([string]$_.email) -or -not [string]::IsNullOrWhiteSpace([string]$_.alias)) })
    }
    $isBatchMode = (($payload.PSObject.Properties['batchMode'] -and $payload.batchMode -eq $true) -or ($batchInputList.Count -gt 1))

    if ($isBatchMode) {
        if ($batchInputList.Count -eq 0) { throw "Batch profile change payload contains no employees." }
        $JobState.employeeName = if ($payload.employeeName) { [string]$payload.employeeName } else { "Group Update ($($batchInputList.Count) Employees)" }
        $JobState.email        = "$($batchInputList.Count) employees"
        Add-JobLog "Starting GROUP Profile Change ($JobId) for $($batchInputList.Count) employee(s) | DryRun=$DryRun"

        Import-Module ActiveDirectory -ErrorAction Stop
        $cert = Import-Clixml -Path $CertXml -ErrorAction Stop
        Connect-MgGraph -ClientId $cert.clientID -TenantId $cert.tenantID -CertificateThumbprint $cert.thumbprint -NoWelcome -ErrorAction Stop

        $changes       = $payload.changes
        $changeTypes   = @($payload.changeTypes)
        $wantTitle     = ($changes.PSObject.Properties['title'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.title))
        $newTitleVal   = if ($wantTitle) { ([string]$changes.title).Trim() } else { "" }
        $wantDept      = ($changes.PSObject.Properties['department'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.department))
        $newDeptVal    = if ($wantDept) { ([string]$changes.department).Trim() } else { "" }
        $wantOffice    = ($changes.PSObject.Properties['office'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.office))
        $normOffice    = if ($wantOffice) { Normalize-KeithOffice ([string]$changes.office) } else { "" }
        $wantSup       = ($changes.PSObject.Properties['supervisorEmail'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.supervisorEmail))
        $supEmail      = if ($wantSup) { ([string]$changes.supervisorEmail).Trim().ToLower() } else { "" }
        $wantNote      = ($changes.PSObject.Properties['signatureNotes'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.signatureNotes))
        $noteVal       = if ($wantNote) { ([string]$changes.signatureNotes).Trim() } else { "" }

        if (-not ($wantTitle -or $wantDept -or $wantOffice -or $wantSup -or $wantNote)) {
            throw "No shared attribute changes detected in batch payload."
        }

        $supAd   = $null
        $supMg   = $null
        $supName = ""
        if ($wantSup) {
            $supAlias = ($supEmail -split '@')[0]
            $supAdSafeEm = $supEmail.Replace("'", "''")
            $supAdSafeAl = $supAlias.Replace("'", "''")
            $supAd = Get-ADUser -Filter "UserPrincipalName -eq '$supAdSafeEm' -or mail -eq '$supAdSafeEm' -or SamAccountName -eq '$supAdSafeAl'" -Properties DisplayName,Enabled | Where-Object { $_.Enabled -eq $true } | Select-Object -First 1
            if (-not $supAd) {
                $supAd = Get-ADUser -Filter "UserPrincipalName -eq '$supAdSafeEm' -or mail -eq '$supAdSafeEm' -or SamAccountName -eq '$supAdSafeAl'" -Properties DisplayName,Enabled | Select-Object -First 1
            }
            $supMg = Get-MgUser -UserId $supEmail -Property Id,DisplayName,UserPrincipalName,Mail -ErrorAction Stop
            $supName = if ($supMg -and $supMg.DisplayName) { [string]$supMg.DisplayName } elseif ($supAd) { [string]$supAd.DisplayName } else { $supEmail }
            Add-JobLog "[Stage 1] Verified target supervisor: $supName ($supEmail) | AD=$([bool]$supAd) | GraphId=$($supMg.Id)"
        }

        $batchItems = New-Object 'System.Collections.Generic.List[object]'
        $allDiffRows = New-Object 'System.Collections.Generic.List[object]'
        $idxEmp = 0
        foreach ($emp in $batchInputList) {
            $idxEmp++
            $eEmail = ([string]$emp.email).Trim().ToLower()
            $eAlias = ([string]$emp.alias).Trim().ToLower()
            if (-not $eAlias -and $eEmail -match '^([^@]+)@') { $eAlias = $Matches[1].ToLower() }
            $eLabel = if ($emp.name) { [string]$emp.name } else { $eEmail }

            Set-Stage 0 "running" "Pre-flighting $idxEmp/$($batchInputList.Count): $eLabel..." ([Math]::Min(18, 5 + [int](($idxEmp / $batchInputList.Count) * 12)))

            $mgU = $null
            if ($eEmail) {
                try {
                    $mgU = Get-MgUser -UserId $eEmail -Property Id,DisplayName,JobTitle,Department,OfficeLocation,Mail,UserPrincipalName,AccountEnabled,OnPremisesSyncEnabled,OnPremisesSamAccountName -ErrorAction Stop
                } catch {}
            }
            $safeAl = $eAlias.Replace("'", "''")
            $safeEm = $eEmail.Replace("'", "''")
            $adU = Get-ADUser -Filter "SamAccountName -eq '$safeAl' -or UserPrincipalName -eq '$safeEm' -or mail -eq '$safeEm'" `
                -Properties Enabled,DisplayName,Title,Department,PhysicalDeliveryOfficeName,Manager,mail,UserPrincipalName,ObjectGUID |
                Select-Object -First 1

            $acctMode = "Missing"
            if ($mgU -and $mgU.OnPremisesSyncEnabled -eq $false -and $mgU.AccountEnabled -eq $true) {
                $acctMode = "CloudOnly"
            } elseif ($adU -and $adU.Enabled -eq $true) {
                $acctMode = "Hybrid"
            } elseif ($mgU -and $mgU.AccountEnabled -eq $true) {
                $acctMode = "CloudOnly"
            }

            if ($acctMode -eq "Missing") {
                Add-JobLog "[Stage 1] SKIP $eLabel ($eEmail): No active AD or Entra ID account found."
                $batchItems.Add([pscustomobject]@{
                    DisplayName = $eLabel; Email = $eEmail; Alias = $eAlias; AccountMode = "Missing"; Status = "Skipped"
                    StatusNote = "Active account not found"; AdGuid = $null; MgId = $null; AdSplat = @{}; MgBody = @{}
                    SetManager = $false; NewTitle = ""; NewDept = ""; NewOffice = ""; NewMgrName = ""; Diffs = @()
                    CloudVerified = $true
                })
                continue
            }

            $dispName = if ($mgU -and $mgU.DisplayName) { [string]$mgU.DisplayName } elseif ($adU) { [string]$adU.DisplayName } else { $eLabel }
            $upn      = if ($mgU -and $mgU.UserPrincipalName) { [string]$mgU.UserPrincipalName } elseif ($adU) { [string]$adU.UserPrincipalName } else { $eEmail }

            $curTitle  = if ($acctMode -eq "Hybrid" -and $adU) { [string]$adU.Title } else { [string]$mgU.JobTitle }
            $curDept   = if ($acctMode -eq "Hybrid" -and $adU) { [string]$adU.Department } else { [string]$mgU.Department }
            $curOffice = if ($acctMode -eq "Hybrid" -and $adU) { [string]$adU.PhysicalDeliveryOfficeName } else { [string]$mgU.OfficeLocation }
            $curMgrName = ""
            $curMgrId   = ""
            $curMgrDn   = ""
            if ($acctMode -eq "Hybrid" -and $adU -and $adU.Manager) {
                $curMgrDn = [string]$adU.Manager
                try { $curMgrName = (Get-ADUser -Identity $adU.Manager -Properties DisplayName).DisplayName } catch { $curMgrName = $curMgrDn }
            }
            if ($mgU) {
                try {
                    $mRef = Get-MgUserManager -UserId $mgU.Id -ErrorAction Stop
                    if ($mRef -and $mRef.Id) {
                        $curMgrId = [string]$mRef.Id
                        if (-not $curMgrName) {
                            $mObj = Get-MgUser -UserId $mRef.Id -Property DisplayName -ErrorAction SilentlyContinue
                            if ($mObj) { $curMgrName = [string]$mObj.DisplayName }
                        }
                    }
                } catch {}
            }

            $adSplat  = @{}
            $mgBody   = @{}
            $setMgr   = $false
            $empDiffs = @()

            if ($wantTitle -and $newTitleVal -ne $curTitle) {
                $adSplat['Title']    = $newTitleVal
                $mgBody['jobTitle']  = $newTitleVal
                $empDiffs += [ordered]@{ field = "$dispName — Title"; shortField = 'Title'; before = $curTitle; after = $newTitleVal }
            }
            if ($wantDept -and $newDeptVal -ne $curDept) {
                $adSplat['Department'] = $newDeptVal
                $mgBody['department']  = $newDeptVal
                $empDiffs += [ordered]@{ field = "$dispName — Department"; shortField = 'Department'; before = $curDept; after = $newDeptVal }
            }
            if ($wantOffice -and (Normalize-KeithOffice $curOffice) -ne $normOffice) {
                $adSplat['Office']         = $normOffice
                $mgBody['officeLocation']  = $normOffice
                $empDiffs += [ordered]@{ field = "$dispName — Office"; shortField = 'Office Location'; before = $curOffice; after = $normOffice }
            }
            if ($wantSup) {
                if ($upn.ToLower() -eq $supEmail.ToLower()) {
                    Add-JobLog "[Stage 1] SKIP Supervisor on ${dispName}: employee cannot report to themselves."
                } elseif (($acctMode -eq "Hybrid" -and $supAd -and $curMgrDn -eq [string]$supAd.DistinguishedName -and $curMgrId -eq [string]$supMg.Id) -or ($acctMode -eq "CloudOnly" -and $curMgrId -eq [string]$supMg.Id)) {
                    Add-JobLog "[Stage 1] $dispName already reports to $supName."
                } else {
                    if ($acctMode -eq "Hybrid") {
                        if (-not $supAd) { throw "Target supervisor '$supEmail' has no Active Directory account for Hybrid user '$dispName'." }
                        $adSplat['Manager'] = [string]$supAd.DistinguishedName
                    }
                    $setMgr = $true
                    $empDiffs += [ordered]@{ field = "$dispName — Supervisor"; shortField = 'Supervisor (Manager)'; before = $(if ($curMgrName) { $curMgrName } else { '(Not Set)' }); after = "$supName ($supEmail)" }
                }
            }
            if ($wantNote) {
                $empDiffs += [ordered]@{ field = "$dispName — Note"; shortField = 'Note'; before = '-'; after = $noteVal }
            }

            if ($empDiffs.Count -eq 0) {
                $batchItems.Add([pscustomobject]@{
                    DisplayName = $dispName; Email = $upn; Alias = $eAlias; AccountMode = $acctMode; Status = "Skipped"
                    StatusNote = "Already matches target"; AdGuid = $(if ($adU) { $adU.ObjectGUID } else { $null })
                    MgId = $(if ($mgU) { $mgU.Id } else { $null }); AdSplat = @{}; MgBody = @{}; SetManager = $false
                    NewTitle = $curTitle; NewDept = $curDept; NewOffice = $curOffice; NewMgrName = $curMgrName; Diffs = @()
                    CloudVerified = $true
                })
                continue
            }

            foreach ($d in $empDiffs) { $allDiffRows.Add($d) }
            $batchItems.Add([pscustomobject]@{
                DisplayName   = $dispName
                Email         = $upn
                Alias         = $eAlias
                AccountMode   = $acctMode
                Status        = "Queued"
                StatusNote    = "Ready"
                AdGuid        = $(if ($adU) { $adU.ObjectGUID } else { $null })
                MgId          = $(if ($mgU) { $mgU.Id } else { $null })
                AdSplat       = $adSplat
                MgBody        = $mgBody
                SetManager    = $setMgr
                NewTitle      = $(if ($adSplat.ContainsKey('Title')) { $adSplat['Title'] } else { $curTitle })
                NewDept       = $(if ($adSplat.ContainsKey('Department')) { $adSplat['Department'] } else { $curDept })
                NewOffice     = $(if ($adSplat.ContainsKey('Office')) { $adSplat['Office'] } else { $curOffice })
                NewMgrName    = $(if ($setMgr) { $supName } else { $curMgrName })
                Diffs         = $empDiffs
                CloudVerified = $false
            })
        }

        $queuedItems = @($batchItems | Where-Object { $_.Status -eq 'Queued' })
        $hybridItems = @($queuedItems | Where-Object { $_.AccountMode -eq 'Hybrid' -and $_.AdSplat.Count -gt 0 })
        $cloudItems  = @($queuedItems | Where-Object { $_.AccountMode -eq 'CloudOnly' })
        $skippedItems= @($batchItems | Where-Object { $_.Status -eq 'Skipped' })

        $JobState['changesApplied'] = [object[]]$allDiffRows.ToArray()
        Set-Stage 0 "completed" "Pre-flight complete: $($queuedItems.Count) queued ($($hybridItems.Count) Hybrid AD, $($cloudItems.Count) Cloud-Only), $($skippedItems.Count) skipped." 20
        Add-JobLog "[Stage 1] Batch pre-flight complete: $($queuedItems.Count) queued ($($hybridItems.Count) Hybrid, $($cloudItems.Count) Cloud-Only), $($skippedItems.Count) skipped."

        if ($queuedItems.Count -eq 0) {
            Set-Stage 1 "completed" "No AD updates required (all selected employees already match)." 45
            Set-Stage 2 "completed" "No Entra ID sync required." 72
            Set-Stage 3 "completed" "No Teams E911 updates required." 88
            Set-Stage 4 "completed" "No IT Data Hub updates required." 92
            $JobState.state       = "Completed"
            $JobState.completedAt = (Get-Date).ToUniversalTime().ToString("o")
            Set-Stage 5 "completed" "All $($batchItems.Count) selected employee(s) already match the target profile values." 100
            Add-JobLog "Batch job $JobId finished with 0 required changes."
            return
        }

        # STAGE 2: Active Directory Batch Write & Read-Back Verification (Hybrid Users Only)
        Set-Stage 1 "running" "Updating $($hybridItems.Count) Hybrid Active Directory user(s)..." 25
        if ($DryRun) {
            foreach ($h in $hybridItems) {
                Add-JobLog "[Stage 2] [DRY-RUN] Would update AD for $($h.DisplayName) ($($h.Alias)): $($h.AdSplat.Keys -join ', ')"
            }
            foreach ($c in $cloudItems) {
                Add-JobLog "[Stage 2] [DRY-RUN] Cloud-Only user $($c.DisplayName) — skipping on-prem AD (will update directly in M365)."
            }
            Set-Stage 1 "completed" "[DRY-RUN] Simulated AD write for $($hybridItems.Count) Hybrid user(s) ($($cloudItems.Count) Cloud-Only deferred)." 45
        } else {
            $adDone = 0
            foreach ($h in $hybridItems) {
                $adDone++
                $splatCopy = @{}
                foreach ($k in $h.AdSplat.Keys) { $splatCopy[$k] = $h.AdSplat[$k] }
                Set-ADUser -Identity $h.AdGuid @splatCopy -ErrorAction Stop
                $pct = 25 + [int](($adDone / [Math]::Max(1, $hybridItems.Count)) * 14)
                Set-Stage 1 "running" "AD updated $adDone/$($hybridItems.Count): $($h.DisplayName)..." $pct
                Add-JobLog "[Stage 2] Updated AD for $($h.DisplayName) ($($h.Alias)): $($splatCopy.Keys -join ', ')."
            }
            foreach ($c in $cloudItems) {
                Add-JobLog "[Stage 2] Cloud-Only user $($c.DisplayName) ($($c.Email)) — skipped on-prem AD safely."
            }
            if ($hybridItems.Count -gt 0) {
                Start-Sleep -Seconds 2
                foreach ($h in $hybridItems) {
                    $vAd = Get-ADUser -Identity $h.AdGuid -Properties Title,Department,PhysicalDeliveryOfficeName,Manager
                    if ($h.AdSplat.ContainsKey('Title')      -and $vAd.Title -ne $h.AdSplat['Title'])                       { throw "AD verify mismatch (Title) for $($h.DisplayName)" }
                    if ($h.AdSplat.ContainsKey('Department') -and $vAd.Department -ne $h.AdSplat['Department'])             { throw "AD verify mismatch (Department) for $($h.DisplayName)" }
                    if ($h.AdSplat.ContainsKey('Office')     -and $vAd.PhysicalDeliveryOfficeName -ne $h.AdSplat['Office']) { throw "AD verify mismatch (Office) for $($h.DisplayName)" }
                    if ($h.AdSplat.ContainsKey('Manager')    -and $vAd.Manager -ne $h.AdSplat['Manager'])                   { throw "AD verify mismatch (Manager) for $($h.DisplayName)" }
                }
                $JobState.verificationResults = @($JobState.verificationResults) + "AD Read-Back Verified ($($hybridItems.Count)/$($hybridItems.Count) Hybrid)"
            }
            Set-Stage 1 "completed" "AD updated & verified for $($hybridItems.Count) Hybrid user(s) ($($cloudItems.Count) Cloud-Only routed to Graph)." 45
        }

        # STAGE 3: Cloud-Only Direct Graph Updates + Single Entra Connect Delta Sync + Batch Cloud Verification
        Set-Stage 2 "running" "Applying Cloud-Only updates & running single Entra Delta Sync..." 50
        if ($DryRun) {
            foreach ($c in $cloudItems) {
                Add-JobLog "[Stage 3] [DRY-RUN] Would update Cloud-Only user $($c.DisplayName) directly in Entra ID."
            }
            if ($hybridItems.Count -gt 0) {
                Add-JobLog "[Stage 3] [DRY-RUN] Would run 1x Start-ADSyncSyncCycle -PolicyType Delta and verify all $($queuedItems.Count) user(s) in M365."
            }
            Set-Stage 2 "completed" "[DRY-RUN] Simulated single Entra Delta Sync & cloud verification for $($queuedItems.Count) user(s)." 72
        } else {
            # 3a. Direct Graph writes for Cloud-Only users
            foreach ($c in $cloudItems) {
                if (-not $c.MgId) { continue }
                if ($c.MgBody.Count -gt 0) {
                    Update-MgUser -UserId $c.MgId -BodyParameter $c.MgBody -ErrorAction Stop
                }
                if ($c.SetManager -and $supMg) {
                    Set-MgUserManagerByRef -UserId $c.MgId -BodyParameter @{ '@odata.id' = "https://graph.microsoft.com/v1.0/users/$($supMg.Id)" } -ErrorAction Stop
                }
                Add-JobLog "[Stage 3] Updated Cloud-Only user directly in Entra ID: $($c.DisplayName)."
            }

            # 3b. Trigger ONE Entra Connect Delta Sync for all Hybrid users
            if ($hybridItems.Count -gt 0) {
                Import-Module ADSync -ErrorAction SilentlyContinue
                for ($s = 1; $s -le 4; $s++) {
                    try {
                        Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop | Out-Null
                        Add-JobLog "[Stage 3] Triggered single Start-ADSyncSyncCycle -PolicyType Delta for $($hybridItems.Count) Hybrid user(s)."
                        break
                    } catch {
                        Add-JobLog "[Stage 3] Sync busy (attempt $s/4): $($_.Exception.Message)"
                        Start-Sleep -Seconds 15
                    }
                }
            }

            # 3c. Poll & verify every queued user in Entra ID (including Manager ref)
            $verifyPool = @($queuedItems | Where-Object { $_.MgId -and ($_.MgBody.Count -gt 0 -or $_.SetManager) })
            $allCloudOk = $false
            for ($attempt = 1; $attempt -le 14; $attempt++) {
                if ($attempt -gt 1 -or $hybridItems.Count -gt 0) { Start-Sleep -Seconds 15 } else { Start-Sleep -Seconds 3 }
                $verifiedNow = 0
                $pendingNames = @()
                foreach ($item in $verifyPool) {
                    if ($item.CloudVerified) { $verifiedNow++; continue }
                    $mgNow = Get-MgUser -UserId $item.MgId -Property Id,JobTitle,Department,OfficeLocation -ErrorAction Stop
                    $mismatches = @()
                    if ($item.MgBody.ContainsKey('jobTitle')       -and [string]$mgNow.JobTitle -ne $item.MgBody['jobTitle'])             { $mismatches += "Title" }
                    if ($item.MgBody.ContainsKey('department')     -and [string]$mgNow.Department -ne $item.MgBody['department'])         { $mismatches += "Dept" }
                    if ($item.MgBody.ContainsKey('officeLocation') -and [string]$mgNow.OfficeLocation -ne $item.MgBody['officeLocation']) { $mismatches += "Office" }
                    if ($item.SetManager -and $supMg) {
                        $curMId = ""
                        try { $curMId = [string](Get-MgUserManager -UserId $item.MgId -ErrorAction Stop).Id } catch {}
                        if ($curMId -ne [string]$supMg.Id) { $mismatches += "Manager" }
                    }
                    if ($mismatches.Count -eq 0) {
                        $item.CloudVerified = $true
                        $item.Status        = "Verified"
                        $item.StatusNote    = "Verified in AD & M365"
                        $verifiedNow++
                    } else {
                        $pendingNames += "$($item.DisplayName) ($($mismatches -join '/'))"
                    }
                }
                $pct = 52 + [int](($verifiedNow / [Math]::Max(1, $verifyPool.Count)) * 18)
                Set-Stage 2 "running" "Entra ID verified $verifiedNow/$($verifyPool.Count) (poll $attempt/14)..." $pct
                if ($verifiedNow -eq $verifyPool.Count) {
                    $allCloudOk = $true
                    Add-JobLog "[Stage 3] All $($verifyPool.Count) user(s) 100% verified in Entra ID on attempt $attempt/14."
                    break
                }
                Add-JobLog "[Stage 3] Waiting for Entra sync ($verifiedNow/$($verifyPool.Count) verified, attempt $attempt/14; pending: $($pendingNames -join ', '))..."
            }
            if ($allCloudOk) {
                $JobState.verificationResults = @($JobState.verificationResults) + "Entra ID Cloud Verified ($($verifyPool.Count)/$($verifyPool.Count))"
                Set-Stage 2 "completed" "Entra ID cloud attributes 100% verified for all $($verifyPool.Count) user(s)." 72
            } else {
                $verCnt = @($verifyPool | Where-Object { $_.CloudVerified }).Count
                foreach ($p in ($verifyPool | Where-Object { -not $_.CloudVerified })) {
                    $p.Status     = "SyncPending"
                    $p.StatusNote = "AD written; Entra propagation pending"
                }
                $JobState.verificationResults = @($JobState.verificationResults) + "Entra ID Verified $verCnt/$($verifyPool.Count) (remaining propagating)"
                Set-Stage 2 "warning" "Verified $verCnt/$($verifyPool.Count) in Entra ID; remaining changes written in AD and propagating." 72
            }
        }

        # STAGE 4: Teams E911 Emergency Location Sync (Batch on Office Transfer)
        Set-Stage 3 "running" "Checking Teams Operator Connect E911 location alignment..." 80
        if ($wantOffice) {
            $lisDesc = Get-KeithTeamsLisDescription $normOffice
            if ($DryRun) {
                Add-JobLog "[Stage 4] [DRY-RUN] Would check & update Teams E911 LocationId to '$lisDesc' for $($queuedItems.Count) user(s)."
                Set-Stage 3 "completed" "[DRY-RUN] Simulated Teams E911 batch check ('$lisDesc')." 88
            } elseif ($lisDesc) {
                try {
                    Connect-MicrosoftTeams -ApplicationId $cert.clientID -TenantId $cert.tenantID -CertificateThumbprint $cert.thumbprint -ErrorAction Stop | Out-Null
                    $lisLoc = Get-CsOnlineLisLocation -Description $lisDesc -ErrorAction Stop | Select-Object -First 1
                    $e911Updated = 0
                    if ($lisLoc) {
                        foreach ($item in $queuedItems) {
                            $phoneAssign = Get-CsPhoneNumberAssignment -AssignedPstnTargetId $item.Email -ErrorAction SilentlyContinue | Select-Object -First 1
                            if ($phoneAssign -and $phoneAssign.TelephoneNumber) {
                                Set-CsPhoneNumberAssignment -Identity $item.Email -PhoneNumber $phoneAssign.TelephoneNumber -PhoneNumberType OperatorConnect -LocationId $lisLoc.LocationId -ErrorAction Stop
                                $e911Updated++
                                Add-JobLog "[Stage 4] Updated Teams E911 for $($item.DisplayName) ($($phoneAssign.TelephoneNumber)) -> '$lisDesc'."
                            }
                        }
                    }
                    try { Disconnect-MicrosoftTeams -Confirm:$false -ErrorAction SilentlyContinue } catch {}
                    $JobState.verificationResults = @($JobState.verificationResults) + "Teams E911 Updated ($e911Updated phone line(s) -> $lisDesc)"
                    Set-Stage 3 "completed" "Teams E911 aligned for $e911Updated assigned phone line(s) ($lisDesc)." 88
                } catch {
                    Add-JobLog "[Stage 4] Teams E911 batch warning: $($_.Exception.Message)"
                    Set-Stage 3 "warning" "Teams E911 warning: $($_.Exception.Message)" 88
                }
            } else {
                Set-Stage 3 "completed" "No mapped Teams LIS location for '$normOffice' (skipped)." 88
            }
        } else {
            Add-JobLog "[Stage 4] Office unchanged; Teams E911 update not required."
            Set-Stage 3 "completed" "No office transfer requested (E911 unchanged)." 88
        }

        # STAGE 5: IT Data Hub (Firebase) Batch Sync & Verify (non-blocking)
        Set-Stage 4 "running" "Syncing $($queuedItems.Count) profile(s) to IT Data Hub (Firebase)..." 90
        $fbSyncStatus = "completed"
        $fbSyncDetail = "Sync-KeithFirebaseDirectory.ps1 not found."
        $fbSyncScript = "C:\PS\Sync-KeithFirebaseDirectory.ps1"
        if (Test-Path -LiteralPath $fbSyncScript -PathType Leaf) {
            $fbOk = 0; $fbWarn = 0; $fbIdx = 0
            foreach ($item in $queuedItems) {
                $fbIdx++
                try {
                    if ([string]::IsNullOrWhiteSpace($fbMgrEm) -and $adUser.Manager) {
                try {
                    $curMgrAd = Get-ADUser -Identity $adUser.Manager -Properties mail,UserPrincipalName -ErrorAction SilentlyContinue
                    if ($curMgrAd) {
                        $fbMgrEm = if ($curMgrAd.mail) { [string]$curMgrAd.mail } else { [string]$curMgrAd.UserPrincipalName }
                    }
                } catch {}
            }
            Add-JobLog "[Stage 5] Sending to IT Data Hub -> Name='$fbName' | Title='$fbTitle' | Dept='$fbDept' | Loc='$fbLoc' | Mgr='$fbMgr'"
            $fbRes = & $fbSyncScript `
                        -Action 'Update' `
                        -Email ([string]$item.Email) `
                        -PreviousEmail ([string]$item.Email) `
                        -DisplayName ([string]$item.DisplayName) `
                        -Title ([string]$item.NewTitle) `
                        -Department ([string]$item.NewDept) `
                        -Location ([string]$item.NewOffice) `
                        -Manager ([string]$item.NewMgrName) `
                        -ManagerEmail $(if ($item.SetManager) { $supEmail } else { '' }) `
                        -DryRun:$DryRun
                    if ($DryRun -or ($fbRes -and ($fbRes.verified -or $fbRes.skipped))) { $fbOk++ } else { $fbWarn++ }
                } catch {
                    $fbWarn++
                    Add-JobLog "[Stage 5] Firebase warning for $($item.DisplayName): $($_.Exception.Message)"
                }
                Set-Stage 4 "running" "IT Data Hub synced $fbIdx/$($queuedItems.Count)..." 91
            }
            $fbSyncDetail = if ($DryRun) { "[DRY-RUN] Simulated IT Data Hub sync for $($queuedItems.Count) employee(s)." } else { "Synced $fbOk/$($queuedItems.Count) employee(s) to IT Data Hub ($fbWarn warning(s))." }
            if ($fbWarn -gt 0 -and -not $DryRun) {
                $fbSyncStatus = "warning"
                Set-Stage 4 "warning" $fbSyncDetail 92
            } else {
                Set-Stage 4 "completed" $fbSyncDetail 92
            }
            $JobState.verificationResults = @($JobState.verificationResults) + "IT Data Hub (Firebase): $fbOk/$($queuedItems.Count)"
            Add-JobLog "[Stage 5] $fbSyncDetail"
        } else {
            Set-Stage 4 "completed" $fbSyncDetail 92
        }

        # STAGE 6: Directory Cache Refresh, Consolidated Email, Teams Card & Audit Ledger
        Set-Stage 5 "running" "Refreshing directory cache and sending consolidated IT/Teams receipt..." 96
        if (-not $DryRun) {
            if (Test-Path -LiteralPath "C:\PS\Export-KeithUsers.ps1") {
                try {
                    & "C:\PS\Export-KeithUsers.ps1" | Out-Null
                    Add-JobLog "[Stage 6] Refreshed C:\PS\users.json directory cache."
                } catch {
                    Add-JobLog "[Stage 6] Directory cache refresh warning: $($_.Exception.Message)"
                }
            }

            $rowsHtml = ($batchItems | ForEach-Object {
                $item = $_
                $modeTag = if ($item.AccountMode -eq 'CloudOnly') { 'Cloud-Only' } elseif ($item.AccountMode -eq 'Hybrid') { 'Hybrid AD' } else { $item.AccountMode }
                if ($item.Diffs.Count -eq 0) {
                    "<tr><td style='padding:7px 10px;border:1px solid #e5e7eb;font-weight:700;color:#4C4256;'>$(ConvertTo-HtmlSafe $item.DisplayName)</td>" +
                    "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#6b7280;'>$modeTag</td>" +
                    "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#6b7280;'>—</td>" +
                    "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#6b7280;'>—</td>" +
                    "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#6b7280;'>$(ConvertTo-HtmlSafe $item.StatusNote)</td></tr>"
                } else {
                    ($item.Diffs | ForEach-Object {
                        "<tr><td style='padding:7px 10px;border:1px solid #e5e7eb;font-weight:700;color:#4C4256;'>$(ConvertTo-HtmlSafe $item.DisplayName)</td>" +
                        "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#6b7280;'>$modeTag</td>" +
                        "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#4C4256;font-weight:600;'>$(ConvertTo-HtmlSafe $_.shortField)</td>" +
                        "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#6b7280;'>$(ConvertTo-HtmlSafe $(if ($_.before) { $_.before } else { '(Blank)' }))</td>" +
                        "<td style='padding:7px 10px;border:1px solid #e5e7eb;color:#327864;font-weight:700;'>$(ConvertTo-HtmlSafe $_.after)</td></tr>"
                    }) -join "`n"
                }
            }) -join "`n"

            $fbBadgeColor = if ($fbSyncStatus -eq "completed") { "#327864" } else { "#D97706" }
            $emailHtml = @"
<div style="background:#f4f3f6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="max-width:780px;margin:0 auto;background:#ffffff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <tr><td style="background:#4C4256;padding:16px 22px;border-bottom:4px solid #327864;">
      <div style="font-size:17px;font-weight:700;color:#ffffff;">KEITH Group Profile Change — Verified & Completed ($($queuedItems.Count) Employees)</div>
      <div style="font-size:12px;color:#A0DDCF;margin-top:4px;">Job ID: $(ConvertTo-HtmlSafe $JobId) · Submitted by: $(ConvertTo-HtmlSafe ([string]$payload.submittedByName)) ($(ConvertTo-HtmlSafe ([string]$payload.submittedByEmail)))</div>
    </td></tr>
    <tr><td style="padding:18px 22px;font-size:13px;color:#1f1b24;">
      <p style="margin-top:0;"><strong>Scope:</strong> $($queuedItems.Count) updated ($($hybridItems.Count) Hybrid AD, $($cloudItems.Count) Cloud-Only), $($skippedItems.Count) skipped<br/>
      <strong>Change Type(s):</strong> $(ConvertTo-HtmlSafe ($changeTypes -join ', ')) · <strong>Effective Date:</strong> $(ConvertTo-HtmlSafe ([string]$payload.effectiveDate))<br/>
      <strong>Verified:</strong> $(ConvertTo-HtmlSafe ($JobState.verificationResults -join ' | '))</p>
      <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:12px;margin-top:12px;">
        <tr>
          <th align="left" style="padding:8px 10px;background:#4C4256;color:#fff;border:1px solid #e5e7eb;">Employee</th>
          <th align="left" style="padding:8px 10px;background:#4C4256;color:#fff;border:1px solid #e5e7eb;">Account</th>
          <th align="left" style="padding:8px 10px;background:#4C4256;color:#fff;border:1px solid #e5e7eb;">Attribute</th>
          <th align="left" style="padding:8px 10px;background:#4C4256;color:#fff;border:1px solid #e5e7eb;">Before</th>
          <th align="left" style="padding:8px 10px;background:#327864;color:#fff;border:1px solid #e5e7eb;">After (Verified)</th>
        </tr>
        $rowsHtml
        <tr><td colspan="3" style="padding:8px 10px;border:1px solid #e5e7eb;font-weight:700;color:#4C4256;">IT Data Hub (Firebase)</td><td colspan="2" style="padding:8px 10px;border:1px solid #e5e7eb;font-weight:700;color:$fbBadgeColor;">$(ConvertTo-HtmlSafe $fbSyncDetail)</td></tr>
      </table>
    </td></tr>
  </table>
</div>
"@
            $recips = New-Object 'System.Collections.Generic.List[object]'
            $seen = @{}
            $allEmails = @($ItNotify)
            if ($payload.submittedByEmail) { $allEmails += ([string]$payload.submittedByEmail).Trim() }
            foreach ($em in $allEmails) {
                if ($em -and -not $seen.ContainsKey($em.ToLower())) {
                    $seen[$em.ToLower()] = $true
                    $recips.Add(@{ emailAddress = @{ address = $em } })
                }
            }
            $mailParams = @{
                Message = @{
                    Subject      = "Group Profile Change Completed: $($queuedItems.Count) Employees ($($changeTypes -join ', ')) [$JobId]"
                    Body         = @{ ContentType = "HTML"; Content = $emailHtml }
                    ToRecipients = $recips.ToArray()
                }
                SaveToSentItems = $true
            }
            Send-MgUserMail -UserId $MailSender -BodyParameter $mailParams -ErrorAction Stop
            Add-JobLog "[Stage 6] Sent consolidated IT confirmation email to $($seen.Keys -join ', ')."

            if (Test-Path -LiteralPath $TeamsHelper) {
                try {
                    . $TeamsHelper
                    $empListText = ($queuedItems | ForEach-Object { $_.DisplayName }) -join ', '
                    $summaryFacts = @(
                        @{ title = "Employees Updated"; value = "$($queuedItems.Count) ($empListText)" },
                        @{ title = "Change Type(s)"; value = ($changeTypes -join ', ') }
                    )
                    if ($wantSup)    { $summaryFacts += @{ title = "New Supervisor"; value = "$supName ($supEmail)" } }
                    if ($wantDept)   { $summaryFacts += @{ title = "New Department"; value = $newDeptVal } }
                    if ($wantOffice) { $summaryFacts += @{ title = "New Office"; value = $normOffice } }
                    if ($wantTitle)  { $summaryFacts += @{ title = "New Title"; value = $newTitleVal } }
                    $summaryFacts += @{ title = "IT Data Hub (Firebase)"; value = $fbSyncDetail }
                    Send-KeithLifecycleTeamsCard -Title "Group Profile Change Completed ($($queuedItems.Count) Employees)" `
                        -Subtitle "Verified in AD & M365 by KEITH Portal ($($payload.submittedByName))" `
                        -Color "Good" -Facts $summaryFacts -ActionUrl "https://keith-dc01:8765/?tab=it-history" -ActionLabel "View Audit Ledger" | Out-Null
                    Add-JobLog "[Stage 6] Posted consolidated confirmation card to Teams channel."
                } catch {
                    Add-JobLog "[Stage 6] Teams card warning: $($_.Exception.Message)"
                }
            }
        } else {
            Add-JobLog "[Stage 6] [DRY-RUN] Skipped live cache refresh, email, and Teams post."
        }

        $ledgerRec = [ordered]@{
            handoffId          = $JobId
            workflowType       = "ProfileChange"
            batchMode          = $true
            batchCount         = $queuedItems.Count
            isDryRun           = [bool]$DryRun
            createdAt          = $JobState.startedAt
            updatedAt          = (Get-Date).ToUniversalTime().ToString("o")
            completedAt        = (Get-Date).ToUniversalTime().ToString("o")
            submittedByName    = [string]$payload.submittedByName
            submittedByEmail   = [string]$payload.submittedByEmail
            executedByName     = [string]$payload.executedByName
            executedByEmail    = [string]$payload.executedByEmail
            status             = "Completed"
            provisioningStatus = "Completed"
            employeeName       = $JobState.employeeName
            assignedEmail      = (($queuedItems | ForEach-Object { $_.Email }) -join ', ')
            title              = $(if ($wantTitle) { $newTitleVal } else { "Batch ($($queuedItems.Count) Employees)" })
            department         = $(if ($wantDept) { $newDeptVal } else { "Multiple" })
            location           = $(if ($wantOffice) { $normOffice } else { "Multiple" })
            startDate          = [string]$payload.effectiveDate
            changeTypes        = @($changeTypes)
            changesApplied     = [object[]]$allDiffRows.ToArray()
            verificationResults= @($JobState.verificationResults)
            itDataHubStatus    = $fbSyncStatus
            itDataHubDetail    = $fbSyncDetail
            executionLog       = @($JobState.logs)
        }
        Upsert-SubmissionRecord $ledgerRec

        $JobState.state       = "Completed"
        $JobState.completedAt = (Get-Date).ToUniversalTime().ToString("o")
        Set-Stage 5 "completed" "Batch complete: $($queuedItems.Count) updated & verified, IT/Teams notified." 100
        Add-JobLog "Group Profile Change $JobId finished with state=Completed."
        return
    }

    $targetAlias = ([string]$payload.employeeAlias).Trim().ToLower()
    $targetEmail = ([string]$payload.employeeEmail).Trim().ToLower()
    if (-not $targetAlias -and $targetEmail -match '^([^@]+)@') { $targetAlias = $Matches[1].ToLower() }
    $JobState.employeeName = [string]$payload.employeeName
    $JobState.email        = $targetEmail
    Add-JobLog "Starting Profile Change ($JobId) for $($payload.employeeName) ($targetEmail) | DryRun=$DryRun"

    Import-Module ActiveDirectory -ErrorAction Stop
    $adUser = Get-ADUser -Filter "SamAccountName -eq '$targetAlias' -or UserPrincipalName -eq '$targetEmail' -or mail -eq '$targetEmail'" `
        -Properties DisplayName,GivenName,Surname,Title,Fax,Department,PhysicalDeliveryOfficeName,Manager,mail,UserPrincipalName,ObjectGUID |
        Select-Object -First 1
    if (-not $adUser) { throw "Active Directory user not found for '$targetEmail' / '$targetAlias'." }

    $cert = Import-Clixml -Path $CertXml -ErrorAction Stop
    Connect-MgGraph -ClientId $cert.clientID -TenantId $cert.tenantID -CertificateThumbprint $cert.thumbprint -NoWelcome -ErrorAction Stop
    $mgUser = Get-MgUser -UserId $adUser.UserPrincipalName -Property Id,DisplayName,GivenName,Surname,JobTitle,Department,OfficeLocation,FaxNumber,Mail,UserPrincipalName -ErrorAction Stop

    $curMgrName = ""
    if ($adUser.Manager) {
        try { $curMgrName = (Get-ADUser -Identity $adUser.Manager -Properties DisplayName).DisplayName } catch { $curMgrName = [string]$adUser.Manager }
    }

    $JobState.beforeSnapshot = [ordered]@{
        samAccountName = [string]$adUser.SamAccountName
        displayName    = [string]$adUser.DisplayName
        givenName      = [string]$adUser.GivenName
        surname        = [string]$adUser.Surname
        title          = [string]$adUser.Title
        fax            = [string]$adUser.Fax
        department     = [string]$adUser.Department
        office         = [string]$adUser.PhysicalDeliveryOfficeName
        managerName    = $curMgrName
        managerDn      = [string]$adUser.Manager
        email          = [string]$adUser.UserPrincipalName
    }

    # Determine requested changes
    $changes = $payload.changes
    $changeTypes = @($payload.changeTypes)
    $adSplat     = @{}
    $clearAttrs  = @()
    $diffRows    = @()
    $targetUpn   = [string]$adUser.UserPrincipalName
    $newMgrDn    = $null
    $newMgrName  = $curMgrName
    $normOffice  = ""
    $officeChanged = $false
    $nameChanged   = $false

    if ($changes.PSObject.Properties['title'] -and $null -ne $changes.title -and ($changeTypes -contains 'Title Change' -or $changes.title -ne $adUser.Title)) {
        $newTitle = ([string]$changes.title).Trim()
        if ($newTitle) {
            $adSplat['Title'] = $newTitle
            $diffRows += [ordered]@{ field = 'Title'; before = [string]$adUser.Title; after = $newTitle }
        }
    }

    if ($changes.PSObject.Properties['fax'] -and $null -ne $changes.fax -and ($changeTypes -contains 'Licenses / Certs' -or $changeTypes -contains 'Signature Change' -or $changes.fax -ne [string]$adUser.Fax)) {
        $newFax = ([string]$changes.fax).Trim()
        if ([string]::IsNullOrWhiteSpace($newFax)) {
            $clearAttrs += 'facsimileTelephoneNumber'
        } else {
            $adSplat['Fax'] = $newFax
        }
        $diffRows += [ordered]@{ field = 'Licenses / Certs (Fax)'; before = [string]$adUser.Fax; after = $(if ($newFax) { $newFax } else { '(Cleared)' }) }
    }

    if ($changes.PSObject.Properties['department'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.department) -and ($changeTypes -contains 'Department Transfer' -or $changes.department -ne $adUser.Department)) {
        $newDept = ([string]$changes.department).Trim()
        $adSplat['Department'] = $newDept
        $diffRows += [ordered]@{ field = 'Department'; before = [string]$adUser.Department; after = $newDept }
    }

    if ($changes.PSObject.Properties['office'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.office) -and ($changeTypes -contains 'Office Transfer' -or (Normalize-KeithOffice $changes.office) -ne (Normalize-KeithOffice $adUser.PhysicalDeliveryOfficeName))) {
        $normOffice = Normalize-KeithOffice ([string]$changes.office)
        $adSplat['Office'] = $normOffice
        $officeChanged = $true
        $diffRows += [ordered]@{ field = 'Office Location'; before = [string]$adUser.PhysicalDeliveryOfficeName; after = $normOffice }
    }

    if ($changes.PSObject.Properties['supervisorEmail'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.supervisorEmail)) {
        $supEmail = ([string]$changes.supervisorEmail).Trim().ToLower()
        $supAlias = ($supEmail -split '@')[0]
        $supAd = Get-ADUser -Filter "UserPrincipalName -eq '$supEmail' -or mail -eq '$supEmail' -or SamAccountName -eq '$supAlias'" -Properties DisplayName | Select-Object -First 1
        if (-not $supAd) { throw "New supervisor '$supEmail' could not be resolved in Active Directory." }
        $newMgrDn   = [string]$supAd.DistinguishedName
        $newMgrName = [string]$supAd.DisplayName
        $adSplat['Manager'] = $newMgrDn
        $diffRows += [ordered]@{ field = 'Supervisor (Manager)'; before = $curMgrName; after = "$newMgrName ($supEmail)" }
    }

    $newFirst = if ($changes.PSObject.Properties['firstName'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.firstName)) { ([string]$changes.firstName).Trim() } else { [string]$adUser.GivenName }
    $newLast  = if ($changes.PSObject.Properties['lastName']  -and -not [string]::IsNullOrWhiteSpace([string]$changes.lastName))  { ([string]$changes.lastName).Trim() }  else { [string]$adUser.Surname }
    if ($newFirst -ne [string]$adUser.GivenName -or $newLast -ne [string]$adUser.Surname) {
        $nameChanged = $true
        $newDisplay  = "$newFirst $newLast".Trim()
        if ($newFirst -ne [string]$adUser.GivenName) {
            $adSplat['GivenName'] = $newFirst
            $diffRows += [ordered]@{ field = 'First Name'; before = [string]$adUser.GivenName; after = $newFirst }
        }
        if ($newLast -ne [string]$adUser.Surname) {
            $adSplat['Surname'] = $newLast
            $diffRows += [ordered]@{ field = 'Last Name'; before = [string]$adUser.Surname; after = $newLast }
        }
        $adSplat['DisplayName'] = $newDisplay
        $diffRows += [ordered]@{ field = 'Display Name'; before = [string]$adUser.DisplayName; after = $newDisplay }
    }

    if ($changes.PSObject.Properties['signatureNotes'] -and -not [string]::IsNullOrWhiteSpace([string]$changes.signatureNotes)) {
        $diffRows += [ordered]@{ field = 'Signature Note'; before = '-'; after = ([string]$changes.signatureNotes).Trim() }
    }

    if ($diffRows.Count -eq 0) { throw "No attribute changes detected in payload." }
    $JobState.changesApplied = @($diffRows)
    Set-Stage 0 "completed" "Snapshot captured ($($diffRows.Count) change(s) staged)." 20
    Add-JobLog "[Stage 1] Snapshot captured for $($adUser.SamAccountName). Changes queued: $($diffRows.Count)."

    # ==========================================================================
    # STAGE 2: Active Directory Write & Read-Back Verification
    # ==========================================================================
    Set-Stage 1 "running" "Applying updates to Active Directory and verifying read-back..." 30
    if ($DryRun) {
        Add-JobLog "[Stage 2] [DRY-RUN] Would apply AD updates: $((@($adSplat.Keys) + $clearAttrs) -join ', ')."
        Set-Stage 1 "completed" "[DRY-RUN] Simulated AD write & read-back." 45
    } else {
        if ($adSplat.Count -gt 0) {
            Set-ADUser -Identity $adUser.ObjectGUID @adSplat -ErrorAction Stop
        }
        if ($clearAttrs.Count -gt 0) {
            Set-ADUser -Identity $adUser.ObjectGUID -Clear $clearAttrs -ErrorAction Stop
        }
        if ($nameChanged -and $adSplat['DisplayName']) {
            try {
                Rename-ADObject -Identity $adUser.ObjectGUID -NewName $adSplat['DisplayName'] -ErrorAction Stop
                Add-JobLog "[Stage 2] Renamed AD object CN to '$($adSplat['DisplayName'])'."
            } catch {
                Add-JobLog "[Stage 2] CN rename note (non-fatal): $($_.Exception.Message)"
            }
        }

        # Immediate Read-Back Verification
        Start-Sleep -Seconds 2
        $verifyAd = Get-ADUser -Identity $adUser.ObjectGUID -Properties DisplayName,GivenName,Surname,Title,Fax,Department,PhysicalDeliveryOfficeName,Manager,UserPrincipalName
        $adChecks = @()
        if ($adSplat.ContainsKey('Title')      -and $verifyAd.Title -ne $adSplat['Title'])                          { throw "AD verify mismatch on Title" }
        if ($adSplat.ContainsKey('Department') -and $verifyAd.Department -ne $adSplat['Department'])                { throw "AD verify mismatch on Department" }
        if ($adSplat.ContainsKey('Office')     -and $verifyAd.PhysicalDeliveryOfficeName -ne $adSplat['Office'])    { throw "AD verify mismatch on Office" }
        if ($adSplat.ContainsKey('Fax')        -and $verifyAd.Fax -ne $adSplat['Fax'])                              { throw "AD verify mismatch on Fax" }
        if ($clearAttrs -contains 'facsimileTelephoneNumber' -and -not [string]::IsNullOrEmpty($verifyAd.Fax))     { throw "AD verify mismatch: Fax was not cleared" }
        if ($adSplat.ContainsKey('Manager')    -and $verifyAd.Manager -ne $adSplat['Manager'])                      { throw "AD verify mismatch on Manager" }
        if ($adSplat.ContainsKey('GivenName')  -and $verifyAd.GivenName -ne $adSplat['GivenName'])                  { throw "AD verify mismatch on GivenName" }
        if ($adSplat.ContainsKey('Surname')    -and $verifyAd.Surname -ne $adSplat['Surname'])                      { throw "AD verify mismatch on Surname" }

        $JobState.verificationResults = @($JobState.verificationResults) + "AD Read-Back Verified (100% match)"
        Set-Stage 1 "completed" "AD updated and 100% verified via read-back." 45
        Add-JobLog "[Stage 2] Active Directory write & read-back verification passed."
    }

    # ==========================================================================
    # STAGE 3: Entra Connect Delta Sync & M365 Cloud Verification Loop
    # ==========================================================================
    Set-Stage 2 "running" "Triggering Entra Connect Delta Sync and polling Microsoft 365..." 55
    if ($DryRun) {
        Add-JobLog "[Stage 3] [DRY-RUN] Would run Start-ADSyncSyncCycle -PolicyType Delta and poll Get-MgUser."
        Set-Stage 2 "completed" "[DRY-RUN] Simulated Entra ID sync & cloud verification." 70
    } else {
        Import-Module ADSync -ErrorAction SilentlyContinue
        $syncTriggered = $false
        for ($s = 1; $s -le 4; $s++) {
            try {
                Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction Stop | Out-Null
                $syncTriggered = $true
                Add-JobLog "[Stage 3] Triggered Start-ADSyncSyncCycle -PolicyType Delta."
                break
            } catch {
                Add-JobLog "[Stage 3] Sync busy (attempt $s/4): $($_.Exception.Message)"
                Start-Sleep -Seconds 15
            }
        }

        $cloudVerified = $false
        $lastMismatch  = ""
        for ($attempt = 1; $attempt -le 14; $attempt++) {
            Start-Sleep -Seconds 15
            $mgNow = Get-MgUser -UserId $mgUser.Id -Property Id,DisplayName,GivenName,Surname,JobTitle,Department,OfficeLocation,FaxNumber -ErrorAction Stop
            $mismatches = @()
            if ($adSplat.ContainsKey('Title')      -and [string]$mgNow.JobTitle -ne $adSplat['Title'])              { $mismatches += "JobTitle" }
            if ($adSplat.ContainsKey('Department') -and [string]$mgNow.Department -ne $adSplat['Department'])       { $mismatches += "Department" }
            if ($adSplat.ContainsKey('Office')     -and [string]$mgNow.OfficeLocation -ne $adSplat['Office'])       { $mismatches += "OfficeLocation" }
            if ($adSplat.ContainsKey('Fax')        -and [string]$mgNow.FaxNumber -ne $adSplat['Fax'])               { $mismatches += "FaxNumber" }
            if ($clearAttrs -contains 'facsimileTelephoneNumber' -and -not [string]::IsNullOrEmpty($mgNow.FaxNumber)) { $mismatches += "FaxNumber(clear)" }
            if ($adSplat.ContainsKey('DisplayName')-and [string]$mgNow.DisplayName -ne $adSplat['DisplayName'])     { $mismatches += "DisplayName" }

            if ($mismatches.Count -eq 0) {
                $cloudVerified = $true
                Add-JobLog "[Stage 3] Entra ID cloud attributes 100% verified on attempt $attempt/14."
                break
            }
            $lastMismatch = $mismatches -join ", "
            Add-JobLog "[Stage 3] Waiting for Entra sync (attempt $attempt/14; pending: $lastMismatch)..."
        }
        if (-not $cloudVerified) {
            throw "Entra ID cloud verification timed out waiting on: $lastMismatch"
        }
        $JobState.verificationResults = @($JobState.verificationResults) + "Entra ID Cloud Read-Back Verified"
        Set-Stage 2 "completed" "Microsoft 365 / Entra ID attributes 100% synced and verified." 72
    }

    # ==========================================================================
    # STAGE 4: Teams E911 Emergency Location Sync (on Office Transfer)
    # ==========================================================================
    Set-Stage 3 "running" "Checking Teams Operator Connect E911 location alignment..." 80
    if ($officeChanged) {
        $lisDesc = Get-KeithTeamsLisDescription $normOffice
        if ($DryRun) {
            Add-JobLog "[Stage 4] [DRY-RUN] Would update Teams E911 LocationId to '$lisDesc' for $targetUpn."
            Set-Stage 3 "completed" "[DRY-RUN] Simulated Teams E911 update ('$lisDesc')." 88
        } elseif ($lisDesc) {
            try {
                Connect-MicrosoftTeams -ApplicationId $cert.clientID -TenantId $cert.tenantID -CertificateThumbprint $cert.thumbprint -ErrorAction Stop | Out-Null
                $phoneAssign = Get-CsPhoneNumberAssignment -AssignedPstnTargetId $targetUpn -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($phoneAssign -and $phoneAssign.TelephoneNumber) {
                    $lisLoc = Get-CsOnlineLisLocation -Description $lisDesc -ErrorAction Stop | Select-Object -First 1
                    if (-not $lisLoc) { throw "Teams LIS Location '$lisDesc' not found." }
                    Set-CsPhoneNumberAssignment -Identity $targetUpn -PhoneNumber $phoneAssign.TelephoneNumber -PhoneNumberType OperatorConnect -LocationId $lisLoc.LocationId -ErrorAction Stop
                    Start-Sleep -Seconds 3
                    $phoneVerify = Get-CsPhoneNumberAssignment -AssignedPstnTargetId $targetUpn -ErrorAction SilentlyContinue | Select-Object -First 1
                    if ($phoneVerify -and ([string]$phoneVerify.LocationId -eq [string]$lisLoc.LocationId)) {
                        $JobState.verificationResults = @($JobState.verificationResults) + "Teams E911 Verified ($lisDesc)"
                        Add-JobLog "[Stage 4] Updated & verified Teams E911 ($($phoneAssign.TelephoneNumber)) -> '$lisDesc'."
                    } else {
                        Add-JobLog "[Stage 4] Teams E911 assigned to '$lisDesc' (propagation pending)."
                    }
                } else {
                    Add-JobLog "[Stage 4] No Teams Operator Connect phone line assigned to $targetUpn (E911 skipped)."
                }
                try { Disconnect-MicrosoftTeams -Confirm:$false -ErrorAction SilentlyContinue } catch {}
                Set-Stage 3 "completed" "Teams E911 alignment completed ($lisDesc)." 88
            } catch {
                throw "Teams E911 update failed: $($_.Exception.Message)"
            }
        } else {
            Add-JobLog "[Stage 4] Custom office '$normOffice' has no mapped Teams LIS location; skipped."
            Set-Stage 3 "completed" "No mapped Teams LIS location for '$normOffice' (skipped)." 88
        }
    } else {
        Add-JobLog "[Stage 4] Office unchanged; Teams E911 update not required."
        Set-Stage 3 "completed" "No office transfer requested (E911 unchanged)." 88
    }

    # ==========================================================================
    # STAGE 5: Directory Cache Refresh, Audit Ledger & IT/Teams Confirmation
    # ==========================================================================
    # Populate afterSnapshot BEFORE Stage 5 so IT Data Hub (Firebase) receives all updated fields
    $JobState.afterSnapshot = [ordered]@{
        samAccountName = [string]$adUser.SamAccountName
        displayName    = $(if ($adSplat.ContainsKey('DisplayName')) { $adSplat['DisplayName'] } else { [string]$adUser.DisplayName })
        givenName      = $newFirst
        surname        = $newLast
        title          = $(if ($adSplat.ContainsKey('Title')) { $adSplat['Title'] } else { [string]$adUser.Title })
        fax            = $(if ($clearAttrs -contains 'facsimileTelephoneNumber') { "" } elseif ($adSplat.ContainsKey('Fax')) { $adSplat['Fax'] } else { [string]$adUser.Fax })
        department     = $(if ($adSplat.ContainsKey('Department')) { $adSplat['Department'] } else { [string]$adUser.Department })
        office         = $(if ($adSplat.ContainsKey('Office')) { $adSplat['Office'] } else { [string]$adUser.PhysicalDeliveryOfficeName })
        managerName    = $newMgrName
        email          = $targetUpn
    }

    # Stage 5 (idx 4): IT Data Hub (Firebase) Sync & Verify (non-blocking)
    Set-Stage 4 "running" "Syncing verified profile update to IT Data Hub (Firebase) & verifying read-back..." 90
    $fbSyncStatus   = "skipped"
    $fbSyncDetail   = "Sync-KeithFirebaseDirectory.ps1 not found."
    $fbEmailRowHtml = ""
    $fbSyncScript   = "C:\PS\Sync-KeithFirebaseDirectory.ps1"
    if (Test-Path -LiteralPath $fbSyncScript -PathType Leaf) {
        try {
            $fbPrevEmail = if ($JobState.beforeSnapshot -and $JobState.beforeSnapshot['email']) { [string]$JobState.beforeSnapshot['email'] }
                           elseif ($payload -and $payload.employeeEmail) { [string]$payload.employeeEmail }
                           else { '' }
            $fbName  = if ($JobState.afterSnapshot -and $JobState.afterSnapshot['displayName']) { [string]$JobState.afterSnapshot['displayName'] } else { [string]$payload.employeeName }
            $fbTitle = if ($JobState.afterSnapshot -and $JobState.afterSnapshot['title']) { [string]$JobState.afterSnapshot['title'] } else { '' }
            $fbDept  = if ($JobState.afterSnapshot -and $JobState.afterSnapshot['department']) { [string]$JobState.afterSnapshot['department'] } else { '' }
            $fbLoc   = if ($JobState.afterSnapshot -and $JobState.afterSnapshot['office']) { [string]$JobState.afterSnapshot['office'] } else { '' }
            $fbMgr   = if ($JobState.afterSnapshot -and $JobState.afterSnapshot['managerName']) { [string]$JobState.afterSnapshot['managerName'] } else { '' }
            $fbMgrEm = if ($payload -and $payload.changes -and $payload.changes.PSObject.Properties['supervisorEmail'] -and $payload.changes.supervisorEmail) { [string]$payload.changes.supervisorEmail }
                       elseif ($payload -and $payload.newSupervisorEmail) { [string]$payload.newSupervisorEmail }
                       elseif ($payload -and $payload.supervisorEmail) { [string]$payload.supervisorEmail }
                       else { '' }

            $fbRes = & $fbSyncScript `
                -Action 'Update' `
                -Email ([string]$targetUpn) `
                -PreviousEmail $fbPrevEmail `
                -DisplayName $fbName `
                -Title $fbTitle `
                -Department $fbDept `
                -Location $fbLoc `
                -Manager $fbMgr `
                -ManagerEmail $fbMgrEm `
                -DryRun:$DryRun

            $fbSyncDetail = if ($fbRes -and $fbRes.summary) { [string]$fbRes.summary }
                            elseif ($fbRes -and $fbRes.logs) { ($fbRes.logs -join ' ; ') }
                            else { "Synced $targetUpn to IT Data Hub." }
            if ($DryRun) {
                $fbSyncStatus = "completed"
                $dryLabel = if ($fbSyncDetail -match '^\[DRY-RUN\]') { $fbSyncDetail } else { "[DRY-RUN] $fbSyncDetail" }
                Set-Stage 4 "completed" $dryLabel 92
            } elseif ($fbRes -and ($fbRes.verified -or $fbRes.skipped)) {
                $fbSyncStatus = "completed"
                Set-Stage 4 "completed" $fbSyncDetail 92
                $JobState.verificationResults = @($JobState.verificationResults) + "IT Data Hub (Firebase): Verified"
            } else {
                $fbSyncStatus = "warning"
                Set-Stage 4 "warning" "Sync warning (non-blocking): $fbSyncDetail" 92
                $JobState.verificationResults = @($JobState.verificationResults) + "IT Data Hub (Firebase): Warning"
            }
            Add-JobLog "[Stage 5] IT Data Hub (Firebase): [$fbSyncStatus] $fbSyncDetail"
        } catch {
            $fbSyncStatus = "warning"
            $fbSyncDetail = "Non-blocking sync warning: $($_.Exception.Message)"
            Set-Stage 4 "warning" $fbSyncDetail 92
            Add-JobLog "[Stage 5] IT Data Hub (Firebase) warning (non-blocking): $($_.Exception.Message)"
        }
    } else {
        Set-Stage 4 "completed" $fbSyncDetail 92
    }
    $fbBadgeColor = if ($fbSyncStatus -eq "completed") { "#327864" } else { "#D97706" }
    $fbEmailRowHtml = "<tr><td style=`"padding:8px 12px;border:1px solid #e5e7eb;font-weight:700;color:#4C4256;`">IT Data Hub (Firebase)</td><td style=`"padding:8px 12px;border:1px solid #e5e7eb;color:#6b7280;`">Auto-Sync (itdatahub)</td><td style=`"padding:8px 12px;border:1px solid #e5e7eb;font-weight:700;color:$fbBadgeColor;`">$(ConvertTo-HtmlSafe $fbSyncDetail)</td></tr>"
    Set-Stage 5 "running" "Refreshing portal cache and sending IT/Teams confirmations..." 96

    if (-not $DryRun) {
        if (Test-Path -LiteralPath "C:\PS\Export-KeithUsers.ps1") {
            try {
                & "C:\PS\Export-KeithUsers.ps1" | Out-Null
                Add-JobLog "[Stage 5] Refreshed C:\PS\users.json directory cache."
            } catch {
                Add-JobLog "[Stage 5] Directory cache refresh warning: $($_.Exception.Message)"
            }
        }

        # Build Branded IT Confirmation Email
        $rowsHtml = ($diffRows | ForEach-Object {
            "<tr><td style='padding:7px 12px;border:1px solid #e5e7eb;background:#f8fafc;color:#4C4256;font-weight:700;'>$(ConvertTo-HtmlSafe $_.field)</td>" +
            "<td style='padding:7px 12px;border:1px solid #e5e7eb;color:#6b7280;'>$(ConvertTo-HtmlSafe $(if ($_.before) { $_.before } else { '(Blank)' }))</td>" +
            "<td style='padding:7px 12px;border:1px solid #e5e7eb;color:#327864;font-weight:700;'>$(ConvertTo-HtmlSafe $_.after)</td></tr>"
        }) -join "`n"

        $emailHtml = @"
<div style="background:#f4f3f6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="max-width:720px;margin:0 auto;background:#ffffff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <tr><td style="background:#4C4256;padding:16px 22px;border-bottom:4px solid #327864;">
      <div style="font-size:17px;font-weight:700;color:#ffffff;">KEITH Employee Profile Change — Verified & Completed</div>
      <div style="font-size:12px;color:#A0DDCF;margin-top:4px;">Job ID: $(ConvertTo-HtmlSafe $JobId) · Submitted by: $(ConvertTo-HtmlSafe ([string]$payload.submittedByName)) ($(ConvertTo-HtmlSafe ([string]$payload.submittedByEmail)))</div>
    </td></tr>
    <tr><td style="padding:18px 22px;font-size:13px;color:#1f1b24;">
      <p style="margin-top:0;"><strong>Employee:</strong> $(ConvertTo-HtmlSafe ([string]$payload.employeeName)) (<code>$(ConvertTo-HtmlSafe $targetUpn)</code>)<br/>
      <strong>Effective Date:</strong> $(ConvertTo-HtmlSafe ([string]$payload.effectiveDate)) · <strong>Verified:</strong> $(ConvertTo-HtmlSafe ($JobState.verificationResults -join ' | '))</p>
      <table width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse;font-size:12.5px;margin-top:12px;">
        <tr>
          <th align="left" style="padding:8px 12px;background:#4C4256;color:#fff;border:1px solid #e5e7eb;">Attribute</th>
          <th align="left" style="padding:8px 12px;background:#4C4256;color:#fff;border:1px solid #e5e7eb;">Before</th>
          <th align="left" style="padding:8px 12px;background:#327864;color:#fff;border:1px solid #e5e7eb;">After (Verified)</th>
        </tr>
        $rowsHtml
        $fbEmailRowHtml
      </table>
    </td></tr>
  </table>
</div>
"@
        $recips = New-Object 'System.Collections.Generic.List[object]'
        $seen = @{}
        $allEmails = @($ItNotify)
        if ($payload.submittedByEmail) { $allEmails += ([string]$payload.submittedByEmail).Trim() }
        foreach ($em in $allEmails) {
            if ($em -and -not $seen.ContainsKey($em.ToLower())) {
                $seen[$em.ToLower()] = $true
                $recips.Add(@{ emailAddress = @{ address = $em } })
            }
        }
        $mailParams = @{
            Message = @{
                Subject      = "Profile Change Completed: $($payload.employeeName) [$JobId]"
                Body         = @{ ContentType = "HTML"; Content = $emailHtml }
                ToRecipients = $recips.ToArray()
            }
            SaveToSentItems = $true
        }
        Send-MgUserMail -UserId $MailSender -BodyParameter $mailParams -ErrorAction Stop
        Add-JobLog "[Stage 5] Sent IT confirmation email to $($seen.Keys -join ', ')."

        if (Test-Path -LiteralPath $TeamsHelper) {
            try {
                . $TeamsHelper
                $summaryFacts = @($diffRows | ForEach-Object { @{ title = $_.field; value = "$($_.before) -> $($_.after)" } })
                $summaryFacts += @{ title = "IT Data Hub (Firebase)"; value = $fbSyncDetail }
                Send-KeithLifecycleTeamsCard -Title "Profile Change Completed: $($payload.employeeName)" `
                    -Subtitle "Verified in AD & M365 by KEITH Portal ($($payload.submittedByName))" `
                    -Color "Good" -Facts $summaryFacts -ActionUrl "https://keith-dc01:8765/?tab=it-history" -ActionLabel "View Audit Ledger" | Out-Null
                Add-JobLog "[Stage 5] Posted confirmation card to Teams channel."
            } catch {
                Add-JobLog "[Stage 5] Teams card warning: $($_.Exception.Message)"
            }
        }
    } else {
        Add-JobLog "[Stage 5] [DRY-RUN] Skipped live cache refresh, email, and Teams post."
    }

    # Write Audit Ledger Entry
    $ledgerRec = [ordered]@{
        handoffId          = $JobId
        workflowType       = "ProfileChange"
        isDryRun           = [bool]$DryRun
        createdAt          = $JobState.startedAt
        updatedAt          = (Get-Date).ToUniversalTime().ToString("o")
        completedAt        = (Get-Date).ToUniversalTime().ToString("o")
        submittedByName    = [string]$payload.submittedByName
        submittedByEmail   = [string]$payload.submittedByEmail
        executedByName     = [string]$payload.executedByName
        executedByEmail    = [string]$payload.executedByEmail
        status             = "Completed"
        provisioningStatus = "Completed"
        employeeName       = [string]$payload.employeeName
        assignedEmail      = $targetUpn
        title              = $JobState.afterSnapshot.title
        department         = $JobState.afterSnapshot.department
        location           = $JobState.afterSnapshot.office
        startDate          = [string]$payload.effectiveDate
        changeTypes        = @($changeTypes)
        beforeSnapshot     = $JobState.beforeSnapshot
        afterSnapshot      = $JobState.afterSnapshot
        changesApplied     = @($diffRows)
        verificationResults= @($JobState.verificationResults)
        itDataHubStatus    = $fbSyncStatus
        itDataHubDetail    = $fbSyncDetail
        executionLog       = @($JobState.logs)
    }
    Upsert-SubmissionRecord $ledgerRec

    $JobState.state       = "Completed"
    $JobState.completedAt = (Get-Date).ToUniversalTime().ToString("o")
    Set-Stage 5 "completed" "All stages verified (incl. IT Data Hub) and IT/Teams notified." 100
    Add-JobLog "Profile Change $JobId finished with state=Completed."
}
catch {
    $errMsg = $_.Exception.Message
    $JobState.state = "Failed"
    $JobState.error = $errMsg
    $idx = $JobState.activeStage
    if ($idx -ge 0 -and $idx -lt $JobState.stages.Count) {
        $JobState.stages[$idx].status = "error"
        $JobState.stages[$idx].detail = $errMsg
    }
    Add-JobLog "FATAL ERROR (L$($_.InvocationInfo.ScriptLineNumber)): $errMsg"
    Save-JobState
    exit 1
}
finally {
    try { Stop-Transcript | Out-Null } catch {}
}