<#
.SYNOPSIS
    KEITH People & Access Portal - Offboarding Job Launcher Wrapper for KEITH-DC01.

.DESCRIPTION
    Invoked by Start-KeithOffboardWebhook.ps1 on POST /api/offboard:
      powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\PS\Run-OffboardJob.ps1 -JsonFile "<path>" -JobId "<id>"

    Reads the queued JSON payload, initializes C:\PS\Logs\job-<JobId>.json atomically
    (UTF-8 no BOM), invokes Invoke-KeithOffboard.ps1 with -JobStatusFile, and guarantees
    a fast, clean 'failed' status update if startup or invocation throws.
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$JsonFile,
    [Parameter(Mandatory)][string]$JobId
)

$ErrorActionPreference = 'Stop'
$ConfirmPreference     = 'None'
$ProgressPreference    = 'SilentlyContinue'

try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
} catch {}

$LogDir  = 'C:\PS\Logs'
$LockDir = Join-Path $LogDir 'Locks'
if (-not (Test-Path -LiteralPath $LogDir)) {
    New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
}
if (-not (Test-Path -LiteralPath $LockDir)) {
    New-Item -ItemType Directory -Path $LockDir -Force | Out-Null
}

$SafeJobId  = ($JobId -replace '[^a-zA-Z0-9\-]', '')
if ([string]::IsNullOrWhiteSpace($SafeJobId)) {
    $SafeJobId = [guid]::NewGuid().ToString()
}
$StatusFile = Join-Path $LogDir "job-$SafeJobId.json"
$Utf8NoBom  = [System.Text.UTF8Encoding]::new($false)

function Write-AtomicJobFile {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][object]$Data
    )
    $json = ConvertTo-Json -InputObject $Data -Depth 12
    $tmp  = "$Path.tmp.$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    [System.IO.File]::WriteAllText($tmp, $json, $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function New-InitialOffboardSteps {
    return @(
        [ordered]@{ n = 1; key = 'guardrail_auth';    label = 'Guardrails & Pre-Flight Auth';        status = 'running'; detail = 'Initializing KEITH-DC01 offboarding worker...' }
        [ordered]@{ n = 2; key = 'ad_disable';        label = 'AD Disable, DUO & Token Revoke';      status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 3; key = 'entra_sync';        label = 'ADSync Watch & Cloud Restore';        status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 4; key = 'mailbox_action';    label = 'Shared Mailbox / Action';             status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 5; key = 'sessions_security'; label = 'Block Sign-In & Mobile Wipe';         status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 6; key = 'teams_phone';       label = 'Teams Phone & Voice Policy';          status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 7; key = 'groups_cleanup';    label = 'Security, M365 Groups & DLs';         status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 8; key = 'mail_routing';      label = 'Auto-Reply, Forwarding & Delegates';  status = 'pending'; detail = 'Queued' }
        [ordered]@{ n = 9; key = 'licenses_dq';       label = 'GAL Hide, Licenses & DQ Email';       status = 'pending'; detail = 'Queued' }
    )
}

$nowIso          = (Get-Date).ToUniversalTime().ToString('o')
$tsLocal         = (Get-Date).ToString('HH:mm:ss')
$empAlias        = ''
$empDisplay      = ''
$actionName      = 'ConvertToShared'
$execMode        = 'Immediate'
$activeLockPath  = ''
$ownedActiveLock = $false

try {
    if (-not (Test-Path -LiteralPath $JsonFile -PathType Leaf)) {
        throw "Queued offboarding payload file not found: $JsonFile"
    }

    $rawJson = [System.IO.File]::ReadAllText($JsonFile, [System.Text.Encoding]::UTF8)
    $obj     = $rawJson | ConvertFrom-Json

    if ($obj.employeeAlias)       { $empAlias   = ([string]$obj.employeeAlias).Trim() }
    if ($obj.employeeDisplayName) { $empDisplay = ([string]$obj.employeeDisplayName).Trim() }
    if ($obj.action)              { $actionName = ([string]$obj.action).Trim() }
    if ($obj.executionMode)       { $execMode   = ([string]$obj.executionMode).Trim() }

    $cleanAlias = if ($empAlias -and $empAlias.Contains('@')) { ($empAlias -split '@')[0].Trim() } else { $empAlias }
    $empEmail   = if ($empAlias -and $empAlias.Contains('@')) { $empAlias } elseif ($cleanAlias) { "$cleanAlias@keithteam.com" } else { '' }

    # Per-Employee Active Execution Mutex (skip for CancelScheduled and deferred Scheduled registrations)
    if (($actionName -ne 'CancelScheduled') -and ($execMode -ne 'Scheduled') -and (-not [string]::IsNullOrWhiteSpace($cleanAlias))) {
        $safeAliasLock  = ($cleanAlias.ToLowerInvariant() -replace '[^a-z0-9._\-]', '')
        $activeLockPath = Join-Path $LockDir "active-offboard-$safeAliasLock.lock"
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
                if (($lockPid -gt 0) -and ($lockPid -ne $PID) -and ($lockAgeMin -lt 30)) {
                    $aliveProc = Get-Process -Id $lockPid -ErrorAction SilentlyContinue
                    if ($aliveProc -and ($aliveProc.ProcessName -match '(?i)^powershell')) {
                        throw "Another offboarding job (PID $lockPid, Job $lockJobId) is already actively running for $empEmail. Duplicate execution blocked."
                    }
                }
            }
            catch {
                if ($_.Exception.Message -match 'Duplicate execution blocked') { throw }
            }
        }

        $lockPayload = [ordered]@{
            pid       = $PID
            jobId     = $SafeJobId
            employee  = $empEmail
            startedAt = (Get-Date).ToString('o')
        }
        Write-AtomicJobFile -Path $activeLockPath -Data $lockPayload
        $ownedActiveLock = $true
    }

    $initObj = [ordered]@{
        jobId               = $SafeJobId
        employeeAlias       = $empAlias
        employeeDisplayName = if ($empDisplay) { $empDisplay } else { $empAlias }
        employeeEmail       = $empEmail
        action              = $actionName
        status              = 'running'
        state               = 'Running'
        currentStage        = 'Stage 1/9: Initializing KEITH-DC01 offboarding worker...'
        startedAt           = $nowIso
        updatedAt           = $nowIso
        completedAt         = $null
        dqEmailSent         = $false
        dqTicketText        = ''
        error               = $null
        steps               = New-InitialOffboardSteps
        lines               = @(
            "[$tsLocal] [Stage 1/9] [RUNNING] Initializing KEITH-DC01 offboarding worker for $empAlias ($actionName)..."
        )
    }
    Write-AtomicJobFile -Path $StatusFile -Data $initObj

    # Resolve Invoke-KeithOffboard.ps1 (C:\PS primary, script directory fallback)
    $workerPath = 'C:\PS\Invoke-KeithOffboard.ps1'
    if (-not (Test-Path -LiteralPath $workerPath -PathType Leaf)) {
        $scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
        $fallback  = Join-Path $scriptDir 'Invoke-KeithOffboard.ps1'
        if (Test-Path -LiteralPath $fallback -PathType Leaf) {
            $workerPath = $fallback
        }
    }
    if (-not (Test-Path -LiteralPath $workerPath -PathType Leaf)) {
        throw "Offboarding worker script not found at '$workerPath'."
    }

    $delegates = @()
    if ($null -ne $obj.delegateAliases) {
        $delegates = @($obj.delegateAliases | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { ([string]$_).Trim() })
    }

    $invokeParams = @{
        EmployeeAlias        = $empAlias
        EmployeeDisplayName  = if ($empDisplay) { $empDisplay } else { $empAlias }
        Action               = $actionName
        M365BackupAction     = if ($obj.m365BackupAction) { ([string]$obj.m365BackupAction).Trim() } else { 'Retain' }
        ForwardToAlias       = if ($obj.forwardToAlias) { ([string]$obj.forwardToAlias).Trim() } else { '' }
        DelegateAliases      = $delegates
        SetAutoReply         = [bool]$obj.setAutoReply
        ReplyContactAlias    = if ($obj.replyContactAlias) { ([string]$obj.replyContactAlias).Trim() } else { '' }
        ReplyContactName     = if ($obj.replyContactName) { ([string]$obj.replyContactName).Trim() } else { '' }
        ReplyContactTitle    = if ($obj.replyContactTitle) { ([string]$obj.replyContactTitle).Trim() } else { '' }
        ReplyContactEmail    = if ($obj.replyContactEmail) { ([string]$obj.replyContactEmail).Trim() } else { '' }
        UseCustomAutoReply   = [bool]$obj.useCustomAutoReply
        CustomAutoReply      = if ($obj.customAutoReply) { [string]$obj.customAutoReply } else { '' }
        AutoReplyHtmlPreview = if ($obj.autoReplyHtmlPreview) { [string]$obj.autoReplyHtmlPreview } else { '' }
        ExecutionMode        = $execMode
        ScheduledTime        = if ($obj.scheduledTime) { ([string]$obj.scheduledTime).Trim() } else { '' }
        SubmittedBy          = if ($obj.submittedBy) { ([string]$obj.submittedBy).Trim() } else { 'IT@keithteam.com' }
        JobId                = $SafeJobId
        JobStatusFile        = $StatusFile
        JsonFile             = $JsonFile
    }
    if ($null -ne $obj.forceResendDqEmail -and [bool]$obj.forceResendDqEmail) {
        $invokeParams['ForceResendDqEmail'] = $true
    }

    & $workerPath @invokeParams | Out-Null
}
catch {
    $errMsg = (([string]$_.Exception.Message) -replace '[\r\n]+', ' ').Trim()
    if ([string]::IsNullOrWhiteSpace($errMsg)) { $errMsg = 'Unhandled error in Run-OffboardJob.ps1.' }
    $failIso = (Get-Date).ToUniversalTime().ToString('o')
    $failTs  = (Get-Date).ToString('HH:mm:ss')

    # Only overwrite status file if Invoke-KeithOffboard.ps1 did not already mark it failed
    $alreadyFailed = $false
    if (Test-Path -LiteralPath $StatusFile -PathType Leaf) {
        try {
            $cur = ([System.IO.File]::ReadAllText($StatusFile, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
            if ([string]$cur.status -eq 'failed') { $alreadyFailed = $true }
        } catch {}
    }

    if (-not $alreadyFailed) {
        $failSteps = New-InitialOffboardSteps
        $failSteps[0].status = 'failed'
        $failSteps[0].detail = $errMsg
        $failObj = [ordered]@{
            jobId               = $SafeJobId
            employeeAlias       = $empAlias
            employeeDisplayName = if ($empDisplay) { $empDisplay } else { $empAlias }
            employeeEmail       = if ($empAlias -and $empAlias.Contains('@')) { $empAlias } elseif ($empAlias) { "$empAlias@keithteam.com" } else { '' }
            action              = $actionName
            status              = 'failed'
            state               = 'Failed'
            currentStage        = "Failed: $errMsg"
            startedAt           = $nowIso
            updatedAt           = $failIso
            completedAt         = $failIso
            dqEmailSent         = $false
            dqTicketText        = ''
            error               = $errMsg
            steps               = $failSteps
            lines               = @(
                "[$failTs] [Stage 1/9] [FAILED] $errMsg"
            )
        }
        try { Write-AtomicJobFile -Path $StatusFile -Data $failObj } catch {}
    }
    exit 1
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
    if ($execMode -ne 'Scheduled' -and $JsonFile -and (Test-Path -LiteralPath $JsonFile -PathType Leaf)) {
        try { Remove-Item -LiteralPath $JsonFile -Force -ErrorAction SilentlyContinue } catch {}
    }
}
