param(
    [Parameter(Mandatory)][string]$PayloadPath,
    [Parameter(Mandatory)][string]$JobId,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$CertXml     = "C:\PS\KeithScriptCert.XML"
$LogsDir     = "C:\PS\Logs"
$JobFile     = Join-Path $LogsDir "lifecycle-job-$JobId.json"
$LeaveFile   = Join-Path $LogsDir "temp-leave-state.json"
$SubsFile    = Join-Path $LogsDir "submissions.json"
$VaultLib    = "C:\PS\Keith-CredentialVault.ps1"
$TeamsHelper = "C:\PS\Keith-LifecycleTeams.ps1"
$MailSender  = "IT@keithteam.com"
$ItNotify    = @("IT@keithteam.com", "denglish@keithteam.com", "amorales@keithteam.com", "dbrown@keithteam.com")
$Utf8NoBom   = New-Object System.Text.UTF8Encoding($false)

if (-not (Test-Path -LiteralPath $LogsDir)) { New-Item -ItemType Directory -Path $LogsDir -Force | Out-Null }
$TranscriptPath = Join-Path $LogsDir "lifecycle-transcript-$JobId.log"
try { Start-Transcript -Path $TranscriptPath -Force | Out-Null } catch {}

. $VaultLib

function ConvertTo-HtmlSafe([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function New-RandomLockPassword {
    $chars = "ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#$%*"
    $bytes = New-Object byte[] 24
    $rng   = [System.Security.Cryptography.RNGCryptoServiceProvider]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $bytes) { [void]$sb.Append($chars[$b % $chars.Length]) }
    return "Lk9!$($sb.ToString())7@"
}

function Wait-EntraPasswordHashSync([string]$DistinguishedName, [datetime]$SinceLocal, [int]$TimeoutSeconds = 240) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        $evts = Get-WinEvent -FilterHashtable @{
            LogName      = 'Application'
            ProviderName = 'Directory Synchronization'
            Id           = 657
            StartTime    = $SinceLocal.AddSeconds(-5)
        } -ErrorAction SilentlyContinue
        foreach ($e in $evts) {
            if ($e.Message -like "*$DistinguishedName*" -and $e.Message -match 'Result\s*:\s*Success') {
                return $e.TimeCreated
            }
        }
        Start-Sleep -Seconds 10
    }
    return $null
}

function Load-LeaveRecords {
    if (Test-Path -LiteralPath $LeaveFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($LeaveFile, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) { return @(($raw | ConvertFrom-Json) | ForEach-Object { $_ }) }
        } catch {}
    }
    return @()
}

function Save-LeaveRecords($List) {
    $tmp = "$LeaveFile.tmp"
    [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($List) -Depth 8), $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $LeaveFile -Force
}

function Upsert-SubmissionRecord($Record) {
    $list = @()
    if (Test-Path -LiteralPath $SubsFile) {
        try {
            $raw = [System.IO.File]::ReadAllText($SubsFile, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($raw)) { $list = @(($raw | ConvertFrom-Json) | ForEach-Object { $_ }) }
        } catch { $list = @() }
    }
    $found = $false
    for ($i = 0; $i -lt $list.Count; $i++) {
        if ($list[$i].handoffId -eq $Record.handoffId) { $list[$i] = $Record; $found = $true; break }
    }
    if (-not $found) { $list = @($Record) + @($list) }
    $tmp = "$SubsFile.tmp"
    [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($list) -Depth 10), $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $SubsFile -Force

    try {
        $syncId = if ($Record -is [System.Collections.IDictionary]) { [string]$Record['handoffId'] } else { [string]$Record.handoffId }
        if ($syncId -and (Test-Path -LiteralPath 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -PathType Leaf)) {
            & 'C:\PS\Invoke-KeithAzureSqlSyncJob.ps1' -HandoffId $syncId -ReconcileFirebase
        }
    } catch {}
}

if (-not (Test-Path -LiteralPath $PayloadPath)) { throw "Payload not found: $PayloadPath" }
$payload = ([System.IO.File]::ReadAllText($PayloadPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json
if ($payload.isDryRun -eq $true) { $DryRun = $true }
$action = ([string]$payload.action).Trim()
if ($action -notin @("Activate", "Restore")) { throw "Invalid Temp Leave action '$action'." }

$stageDefs = if ($action -eq "Activate") {
    @(
        [ordered]@{ id = "vault";    label = "Pre-Flight & Original Password Vault Check"; status = "running"; detail = "Verifying vaulted original password..." },
        [ordered]@{ id = "ad_lock";  label = "Lock On-Premises AD Password"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "m365_phs"; label = "Verify M365 Password Sync (Event 657)"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "revoke";   label = "Revoke M365 Sessions & Optional OOO"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "notify";   label = "Update Leave State, IT Email & Teams"; status = "pending"; detail = "Waiting..." }
    )
} else {
    @(
        [ordered]@{ id = "vault";    label = "Decrypt Vaulted Original Password"; status = "running"; detail = "Loading original encrypted credential..." },
        [ordered]@{ id = "ad_rest";  label = "Restore Original AD Password & Verify Login"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "m365_phs"; label = "Verify M365 Password Restore (Event 657)"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "ooo_clr";  label = "Clear Temporary Leave Auto-Reply"; status = "pending"; detail = "Waiting..." },
        [ordered]@{ id = "notify";   label = "Mark Returned, IT Email & Teams Alert"; status = "pending"; detail = "Waiting..." }
    )
}

$JobState = [ordered]@{
    jobId               = $JobId
    workflowType        = "TempLeave"
    action              = $action
    isDryRun            = [bool]$DryRun
    state               = "Running"
    percent             = 5
    activeStage         = 0
    employeeName        = [string]$payload.employeeName
    email               = [string]$payload.employeeEmail
    startedAt           = (Get-Date).ToUniversalTime().ToString("o")
    updatedAt           = (Get-Date).ToUniversalTime().ToString("o")
    completedAt         = $null
    error               = $null
    verificationResults = @()
    stages              = $stageDefs
    logs                = @()
}

function Save-JobState {
    $JobState.updatedAt = (Get-Date).ToUniversalTime().ToString("o")
    $tmp = "$JobFile.tmp"
    [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $JobState -Depth 8), $Utf8NoBom)
    Move-Item -LiteralPath $tmp -Destination $JobFile -Force
}

function Add-JobLog([string]$Msg) {
    $line = "[$(Get-Date -Format 'HH:mm:ss')] $Msg"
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

try {
    $targetAlias = ([string]$payload.employeeAlias).Trim().ToLower()
    $targetEmail = ([string]$payload.employeeEmail).Trim().ToLower()
    if (-not $targetAlias -and $targetEmail -match '^([^@]+)@') { $targetAlias = $Matches[1].ToLower() }

    Add-JobLog "Starting Temp Leave [$action] ($JobId) for $($payload.employeeName) ($targetEmail) | DryRun=$DryRun"

    Import-Module ActiveDirectory -ErrorAction Stop
    $adUser = Get-ADUser -Filter "SamAccountName -eq '$targetAlias' -or UserPrincipalName -eq '$targetEmail' -or mail -eq '$targetEmail'" `
        -Properties DisplayName,DistinguishedName,UserPrincipalName,Title,Department,PhysicalDeliveryOfficeName,PasswordLastSet |
        Select-Object -First 1
    if (-not $adUser) { throw "AD user '$targetEmail' not found." }

    $cert = Import-Clixml -Path $CertXml -ErrorAction Stop
    Connect-MgGraph -ClientId $cert.clientID -TenantId $cert.tenantID -CertificateThumbprint $cert.thumbprint -NoWelcome -ErrorAction Stop
    $mgUser = Get-MgUser -UserId $adUser.UserPrincipalName -Property Id,DisplayName,UserPrincipalName -ErrorAction Stop

    if ($action -eq "Activate") {
        # STAGE 1: Vault Check
        $hasVault = Test-KeithVaultHasUser -Alias $targetAlias
        if (-not $hasVault) {
            if ($payload.PSObject.Properties['currentPassword'] -and -not [string]::IsNullOrWhiteSpace([string]$payload.currentPassword)) {
                if ($DryRun) {
                    $validNow = Test-KeithAdPassword -SamAccountName $adUser.SamAccountName -PlainPassword ([string]$payload.currentPassword)
                    if (-not $validNow) { throw "Provided current password failed AD validation." }
                    Add-JobLog "[Stage 1] [DRY-RUN] Verified provided password against AD (not written to vault)."
                } else {
                    Save-KeithVaultPassword -Alias $targetAlias -SamAccountName $adUser.SamAccountName `
                        -PlainPassword ([string]$payload.currentPassword) -UpdatedBy ([string]$payload.submittedByEmail) `
                        -Source "TempLeavePreFreeze" -VerifyAgainstAD | Out-Null
                    Add-JobLog "[Stage 1] Verified & DPAPI-encrypted original password for '$targetAlias'."
                }
            } else {
                throw "Original password for '$targetAlias' is not yet in the DPAPI Vault. IT must verify and seed it once before activating Temp Leave."
            }
        } else {
            Add-JobLog "[Stage 1] Confirmed DPAPI-encrypted original password exists in vault for '$targetAlias'."
        }
        Set-Stage 0 "completed" "Original password confirmed in DPAPI Vault." 20

        # STAGE 2: Lock AD Password
        Set-Stage 1 "running" "Applying temporary 24-character lock password in Active Directory..." 32
        $resetTime = Get-Date
        if ($DryRun) {
            Add-JobLog "[Stage 2] [DRY-RUN] Would reset AD password for '$($adUser.SamAccountName)' to random lock string."
            Set-Stage 1 "completed" "[DRY-RUN] Simulated AD password lock." 45
        } else {
            $lockSec = ConvertTo-SecureString (New-RandomLockPassword) -AsPlainText -Force
            Set-ADAccountPassword -Identity $adUser.SamAccountName -Reset -NewPassword $lockSec -ErrorAction Stop
            $JobState.verificationResults = @($JobState.verificationResults) + "AD Password Locked"
            Set-Stage 1 "completed" "AD password locked (account kept Enabled for mail/licensing)." 45
            Add-JobLog "[Stage 2] AD password locked for '$($adUser.SamAccountName)'."
        }

        # STAGE 3: Verify M365 PHS (Event ID 657)
        Set-Stage 2 "running" "Waiting for Entra Connect Password Hash Sync (Event ID 657)..." 55
        if ($DryRun) {
            Add-JobLog "[Stage 3] [DRY-RUN] Would wait for Event ID 657 confirmation."
            Set-Stage 2 "completed" "[DRY-RUN] Simulated M365 PHS lock check." 70
        } else {
            $syncTime = Wait-EntraPasswordHashSync -DistinguishedName $adUser.DistinguishedName -SinceLocal $resetTime -TimeoutSeconds 240
            if ($syncTime) {
                $JobState.verificationResults = @($JobState.verificationResults) + "Entra PHS Verified (Event 657)"
                Set-Stage 2 "completed" "M365 password lock verified via Event 657 ($($syncTime.ToString('HH:mm:ss')))." 70
                Add-JobLog "[Stage 3] Entra Connect Event ID 657 confirmed lock sync at $($syncTime.ToString('HH:mm:ss'))."
            } else {
                Add-JobLog "[Stage 3] Event 657 did not log within 240s; triggering fallback Delta sync."
                Import-Module ADSync -ErrorAction SilentlyContinue
                try { Start-ADSyncSyncCycle -PolicyType Delta -ErrorAction SilentlyContinue | Out-Null } catch {}
                Set-Stage 2 "completed" "AD locked; M365 PHS sync triggered." 70
            }
        }

        # STAGE 4: Revoke M365 Sessions & Optional OOO
        Set-Stage 3 "running" "Revoking all active Microsoft 365 sign-in sessions..." 78
        if ($DryRun) {
            Add-JobLog "[Stage 4] [DRY-RUN] Would invoke Revoke-MgUserSignInSession for $($mgUser.Id)."
            Set-Stage 3 "completed" "[DRY-RUN] Simulated M365 session revocation." 88
        } else {
            Revoke-MgUserSignInSession -UserId $mgUser.Id -ErrorAction Stop | Out-Null
            $JobState.verificationResults = @($JobState.verificationResults) + "M365 Sessions Revoked"
            Add-JobLog "[Stage 4] Revoked all M365 refresh tokens & active sessions for $($adUser.UserPrincipalName)."

            if ($payload.setAutoReply -eq $true -and -not [string]::IsNullOrWhiteSpace([string]$payload.autoReplyMessage)) {
                try {
                    Connect-ExchangeOnline -AppId $cert.clientID -CertificateThumbprint $cert.thumbprint -Organization "keithteam.com" -ShowBanner:$false -ErrorAction Stop
                    Set-MailboxAutoReplyConfiguration -Identity $adUser.UserPrincipalName -AutoReplyState Enabled `
                        -InternalMessage ([string]$payload.autoReplyMessage) -ExternalMessage ([string]$payload.autoReplyMessage) -ExternalAudience All -ErrorAction Stop
                    $JobState.verificationResults = @($JobState.verificationResults) + "Temp Leave OOO Enabled"
                    Add-JobLog "[Stage 4] Enabled Exchange Out-of-Office auto-reply."
                    Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
                } catch {
                    Add-JobLog "[Stage 4] Exchange OOO warning: $($_.Exception.Message)"
                }
            }
            Set-Stage 3 "completed" "M365 sessions revoked across all apps/devices." 88
        }

        # STAGE 5: Persist Active Leave State + Notify
        Set-Stage 4 "running" "Updating Active Leave ledger and notifying IT & Teams..." 94
        if (-not $DryRun) {
            $leaves = @(Load-LeaveRecords | Where-Object { $_.alias -ne $targetAlias -or $_.status -ne 'Active' })
            $leaveRec = [ordered]@{
                leaveId          = $JobId
                alias            = $targetAlias
                samAccountName   = [string]$adUser.SamAccountName
                employeeName     = [string]$adUser.DisplayName
                email            = [string]$adUser.UserPrincipalName
                title            = [string]$adUser.Title
                department       = [string]$adUser.Department
                office           = [string]$adUser.PhysicalDeliveryOfficeName
                status           = "Active"
                activatedAt      = (Get-Date).ToUniversalTime().ToString("o")
                activatedByName  = [string]$payload.submittedByName
                activatedByEmail = [string]$payload.submittedByEmail
                scheduledReturnAt= [string]$payload.scheduledReturnAt
                reasonNotes      = [string]$payload.notes
                oooEnabledByTool = [bool]$payload.setAutoReply
                returnedAt       = $null
                returnedByEmail  = $null
            }
            Save-LeaveRecords (@($leaveRec) + @($leaves))

            $retLabel = if ($payload.scheduledReturnAt) { [string]$payload.scheduledReturnAt } else { "Manual / Early Return" }
            $emailHtml = @"
<div style="background:#f4f3f6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="max-width:700px;margin:0 auto;background:#fff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <tr><td style="background:#4C4256;padding:16px 22px;border-bottom:4px solid #FC8473;">
      <div style="font-size:17px;font-weight:700;color:#fff;">KEITH Temporary Leave Activated — Access Frozen</div>
      <div style="font-size:12px;color:#A0DDCF;margin-top:4px;">Leave ID: $(ConvertTo-HtmlSafe $JobId) · Initiated by: $(ConvertTo-HtmlSafe ([string]$payload.submittedByName))</div>
    </td></tr>
    <tr><td style="padding:18px 22px;font-size:13px;color:#1f1b24;">
      <p><strong>Employee:</strong> $(ConvertTo-HtmlSafe ([string]$adUser.DisplayName)) (<code>$(ConvertTo-HtmlSafe $adUser.UserPrincipalName)</code>)<br/>
      <strong>Scheduled Return:</strong> $(ConvertTo-HtmlSafe $retLabel)<br/>
      <strong>Actions Verified:</strong> $(ConvertTo-HtmlSafe ($JobState.verificationResults -join ' | '))</p>
      <p style="color:#4C4256;">Original password is safely vaulted (DPAPI-encrypted) on KEITH-DC01 for 1-click scheduled or early restoration.</p>
    </td></tr>
  </table>
</div>
"@
            $recips = @($ItNotify + $(if ($payload.submittedByEmail) { @([string]$payload.submittedByEmail) } else { @() })) | Select-Object -Unique | ForEach-Object { @{ emailAddress = @{ address = $_ } } }
            Send-MgUserMail -UserId $MailSender -BodyParameter @{
                Message = @{ Subject = "Temporary Leave Activated: $($adUser.DisplayName) [$JobId]"; Body = @{ ContentType = "HTML"; Content = $emailHtml }; ToRecipients = @($recips) }
                SaveToSentItems = $true
            } -ErrorAction Stop
            Add-JobLog "[Stage 5] Sent IT/HR Temporary Leave activation email."

            if (Test-Path -LiteralPath $TeamsHelper) {
                try {
                    . $TeamsHelper
                    Send-KeithLifecycleTeamsCard -Title "Temporary Leave Activated: $($adUser.DisplayName)" `
                        -Subtitle "AD & M365 passwords locked and all sessions revoked ($($payload.submittedByName))" `
                        -Color "Attention" -Facts @(
                            @{ title = "Employee"; value = "$($adUser.DisplayName) ($($adUser.UserPrincipalName))" },
                            @{ title = "Scheduled Return"; value = $retLabel },
                            @{ title = "Verification"; value = ($JobState.verificationResults -join ', ') }
                        ) -ActionUrl "https://keith-dc01:8765/?tab=temp-leave" -ActionLabel "Open Temporary Leave" | Out-Null
                    Add-JobLog "[Stage 5] Posted Temporary Leave activation card to Teams."
                } catch { Add-JobLog "[Stage 5] Teams card warning: $($_.Exception.Message)" }
            }
        }
    }
    else {
        # ======================================================================
        # ACTION = RESTORE (Scheduled Return OR 1-Click Early Return)
        # ======================================================================
        $origPwd = Get-KeithVaultPassword -Alias $targetAlias
        Set-Stage 0 "completed" "Decrypted original password from DPAPI Vault in memory." 20
        Add-JobLog "[Stage 1] Retrieved original DPAPI-vaulted password for '$targetAlias'."

        Set-Stage 1 "running" "Restoring original password in Active Directory and verifying authentication..." 35
        $resetTime = Get-Date
        if ($DryRun) {
            Add-JobLog "[Stage 2] [DRY-RUN] Would restore vaulted original AD password for '$($adUser.SamAccountName)'."
            Set-Stage 1 "completed" "[DRY-RUN] Simulated original password restore." 50
        } else {
            $origSec = ConvertTo-SecureString $origPwd -AsPlainText -Force
            Set-ADAccountPassword -Identity $adUser.SamAccountName -Reset -NewPassword $origSec -ErrorAction Stop
            Start-Sleep -Seconds 2
            $authOk = Test-KeithAdPassword -SamAccountName $adUser.SamAccountName -PlainPassword $origPwd
            $origPwd = $null
            if (-not $authOk) { throw "Restored password failed post-restore AD login verification!" }
            $JobState.verificationResults = @($JobState.verificationResults) + "Original AD Password Restored & Login Verified"
            Set-Stage 1 "completed" "Original AD password restored and login-verified 100%." 50
            Add-JobLog "[Stage 2] Original AD password restored and verified via ValidateCredentials."
        }

        Set-Stage 2 "running" "Waiting for Entra Connect Password Hash Sync (Event ID 657)..." 62
        if ($DryRun) {
            Add-JobLog "[Stage 3] [DRY-RUN] Would verify Event ID 657 for restored password."
            Set-Stage 2 "completed" "[DRY-RUN] Simulated M365 password restore sync." 75
        } else {
            $syncTime = Wait-EntraPasswordHashSync -DistinguishedName $adUser.DistinguishedName -SinceLocal $resetTime -TimeoutSeconds 240
            if ($syncTime) {
                $JobState.verificationResults = @($JobState.verificationResults) + "M365 Password Restored (Event 657)"
                Set-Stage 2 "completed" "M365 original password verified via Event 657 ($($syncTime.ToString('HH:mm:ss')))." 75
                Add-JobLog "[Stage 3] Entra Connect Event ID 657 confirmed restored password at $($syncTime.ToString('HH:mm:ss'))."
            } else {
                Set-Stage 2 "completed" "AD restored; M365 PHS sync in progress." 75
                Add-JobLog "[Stage 3] Event 657 pending beyond 240s; PHS will finalize automatically."
            }
        }

        Set-Stage 3 "running" "Checking if temporary leave auto-reply needs to be cleared..." 82
        $allLeaves = @(Load-LeaveRecords)
        $activeLeave = $allLeaves | Where-Object { $_.alias -eq $targetAlias -and $_.status -eq 'Active' } | Select-Object -First 1
        if (-not $DryRun -and $activeLeave -and $activeLeave.oooEnabledByTool -eq $true) {
            try {
                Connect-ExchangeOnline -AppId $cert.clientID -CertificateThumbprint $cert.thumbprint -Organization "keithteam.com" -ShowBanner:$false -ErrorAction Stop
                Set-MailboxAutoReplyConfiguration -Identity $adUser.UserPrincipalName -AutoReplyState Disabled -ErrorAction Stop
                $JobState.verificationResults = @($JobState.verificationResults) + "Temp Leave OOO Disabled"
                Add-JobLog "[Stage 4] Cleared temporary Exchange Out-of-Office auto-reply."
                Disconnect-ExchangeOnline -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
            } catch { Add-JobLog "[Stage 4] Exchange OOO clear warning: $($_.Exception.Message)" }
        }
        Set-Stage 3 "completed" "Auto-reply cleanup complete." 90

        Set-Stage 4 "running" "Updating leave status and sending IT/Teams return confirmations..." 95
        if (-not $DryRun) {
            foreach ($rec in $allLeaves) {
                if ($rec.alias -eq $targetAlias -and $rec.status -eq 'Active') {
                    $rec.status          = "Returned"
                    $rec.returnedAt      = (Get-Date).ToUniversalTime().ToString("o")
                    $rec.returnedByEmail = [string]$payload.submittedByEmail
                }
            }
            Save-LeaveRecords $allLeaves

            $earlyTag = if ($payload.isEarlyReturn -eq $true) { " (Early Return)" } else { "" }
            $emailHtml = @"
<div style="background:#f4f3f6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table width="100%" cellpadding="0" cellspacing="0" style="max-width:700px;margin:0 auto;background:#fff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <tr><td style="background:#327864;padding:16px 22px;border-bottom:4px solid #4C4256;">
      <div style="font-size:17px;font-weight:700;color:#fff;">KEITH Temporary Leave Ended$earlyTag — Original Access Restored</div>
      <div style="font-size:12px;color:#A0DDCF;margin-top:4px;">Job ID: $(ConvertTo-HtmlSafe $JobId) · Restored by: $(ConvertTo-HtmlSafe ([string]$payload.submittedByName))</div>
    </td></tr>
    <tr><td style="padding:18px 22px;font-size:13px;color:#1f1b24;">
      <p><strong>Employee:</strong> $(ConvertTo-HtmlSafe ([string]$adUser.DisplayName)) (<code>$(ConvertTo-HtmlSafe $adUser.UserPrincipalName)</code>)<br/>
      <strong>Actions Verified:</strong> $(ConvertTo-HtmlSafe ($JobState.verificationResults -join ' | '))</p>
      <p style="color:#327864;font-weight:700;">Their original AD & Microsoft 365 password is live again.</p>
    </td></tr>
  </table>
</div>
"@
            $recips = @($ItNotify + $(if ($payload.submittedByEmail) { @([string]$payload.submittedByEmail) } else { @() })) | Select-Object -Unique | ForEach-Object { @{ emailAddress = @{ address = $_ } } }
            Send-MgUserMail -UserId $MailSender -BodyParameter @{
                Message = @{ Subject = "Temporary Leave Restored$earlyTag`: $($adUser.DisplayName) [$JobId]"; Body = @{ ContentType = "HTML"; Content = $emailHtml }; ToRecipients = @($recips) }
                SaveToSentItems = $true
            } -ErrorAction Stop
            Add-JobLog "[Stage 5] Sent IT/HR return confirmation email."

            if (Test-Path -LiteralPath $TeamsHelper) {
                try {
                    . $TeamsHelper
                    Send-KeithLifecycleTeamsCard -Title "Temporary Leave Restored$earlyTag`: $($adUser.DisplayName)" `
                        -Subtitle "Original AD & M365 password restored and verified ($($payload.submittedByName))" `
                        -Color "Good" -Facts @(
                            @{ title = "Employee"; value = "$($adUser.DisplayName) ($($adUser.UserPrincipalName))" },
                            @{ title = "Verification"; value = ($JobState.verificationResults -join ', ') }
                        ) -ActionUrl "https://keith-dc01:8765/?tab=it-history" -ActionLabel "View Audit Ledger" | Out-Null
                    Add-JobLog "[Stage 5] Posted return confirmation card to Teams."
                } catch { Add-JobLog "[Stage 5] Teams card warning: $($_.Exception.Message)" }
            }
        }
    }

    Upsert-SubmissionRecord ([ordered]@{
        handoffId          = $JobId
        workflowType       = "TempLeave"
        leaveAction        = $action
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
        employeeName       = [string]$adUser.DisplayName
        assignedEmail      = [string]$adUser.UserPrincipalName
        title              = [string]$adUser.Title
        department         = [string]$adUser.Department
        location           = [string]$adUser.PhysicalDeliveryOfficeName
        startDate          = $(if ($payload.scheduledReturnAt) { [string]$payload.scheduledReturnAt } else { (Get-Date -Format 'yyyy-MM-dd') })
        verificationResults= @($JobState.verificationResults)
        executionLog       = @($JobState.logs)
    })

    $JobState.state       = "Completed"
    $JobState.completedAt = (Get-Date).ToUniversalTime().ToString("o")
    Set-Stage 4 "completed" "All stages verified and IT/Teams notified." 100
    Add-JobLog "Temp Leave [$action] $JobId finished with state=Completed."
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
    Add-JobLog "FATAL ERROR: $errMsg"
    Save-JobState
    exit 1
}
finally {
    try { Stop-Transcript | Out-Null } catch {}
}