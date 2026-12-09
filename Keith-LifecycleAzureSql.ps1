<#
.SYNOPSIS
    Core Azure SQL (KeithPeopleLifecycleDB) ingestion, Live AD Network Drive scanner,
    and strict m365.* vs non_m365.* state engine.
#>
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Get-KeithAzureSqlConnectionString {
    param([string]$VaultJsonPath = 'C:\PS\Vault\keith-azuresql.json')
    if (-not (Test-Path -LiteralPath $VaultJsonPath -PathType Leaf)) {
        throw "Azure SQL vault config not found at $VaultJsonPath"
    }
    $cfg     = (Get-Content -LiteralPath $VaultJsonPath -Raw -Encoding UTF8) | ConvertFrom-Json
    $keyPath = if ($cfg.keyPath) { [string]$cfg.keyPath } else { 'C:\PS\Vault\keith-azuresql.key' }
    $aesKey  = [System.IO.File]::ReadAllBytes($keyPath)
    $secPass = ([string]$cfg.encryptedAppPassword) | ConvertTo-SecureString -Key $aesKey
    $bstr    = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPass)
    try {
        $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
    return "Server=tcp:$($cfg.serverFqdn),1433;Initial Catalog=$($cfg.databaseName);Persist Security Info=False;User ID=$($cfg.appUser);Password=$plain;MultipleActiveResultSets=False;Encrypt=True;TrustServerCertificate=False;Connection Timeout=25;"
}

function Open-KeithAzureSqlConnection {
    param([string]$VaultJsonPath = 'C:\PS\Vault\keith-azuresql.json')
    $cs = Get-KeithAzureSqlConnectionString -VaultJsonPath $VaultJsonPath
    $lastErr = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        try {
            $conn = New-Object System.Data.SqlClient.SqlConnection($cs)
            $conn.Open()
            return $conn
        } catch {
            $lastErr = $_
            Start-Sleep -Milliseconds (400 * $attempt)
        }
    }
    throw "Unable to open Azure SQL connection after 3 attempts: $($lastErr.Exception.Message)"
}

function Set-KeithSqlParam {
    param(
        [Parameter(Mandatory)][System.Data.SqlClient.SqlCommand]$Cmd,
        [Parameter(Mandatory)][string]$Name,
        $Value,
        [int]$MaxLen = 0
    )
    if ($null -eq $Value) {
        [void]$Cmd.Parameters.AddWithValue($Name, [DBNull]::Value)
        return
    }
    if ($Value -is [bool]) {
        [void]$Cmd.Parameters.AddWithValue($Name, [bool]$Value)
        return
    }
    if ($Value -is [int] -or $Value -is [long]) {
        [void]$Cmd.Parameters.AddWithValue($Name, $Value)
        return
    }
    if ($Value -is [datetime]) {
        [void]$Cmd.Parameters.AddWithValue($Name, $Value)
        return
    }
    $s = [string]$Value
    if ($MaxLen -gt 0 -and $s.Length -gt $MaxLen) {
        $s = $s.Substring(0, $MaxLen)
    }
    [void]$Cmd.Parameters.AddWithValue($Name, $s)
}

function Get-KeithDriveAccessCatalogSpecs {
    return @(
        [ordered]@{ id='drive-a';    letter='A:'; label='FLLAirport';                adGroup='07 WORK AUTHORIZATIONS Users';        sensitivity='standard'   },
        [ordered]@{ id='drive-i';    letter='I:'; label='Accounting Data';           adGroup='Accounting Users';                    sensitivity='sensitive'  },
        [ordered]@{ id='drive-j';    letter='J:'; label='Accounts Payable';          adGroup='Accounts Payable';                    sensitivity='sensitive'  },
        [ordered]@{ id='drive-r';    letter='R:'; label='Corporate Documents';       adGroup='KEITH Corporate Documents';           sensitivity='corporate'  },
        [ordered]@{ id='drive-u';    letter='U:'; label='Home Folder';               adGroup='Home Folder Users';                   sensitivity='standard'   },
        [ordered]@{ id='drive-v';    letter='V:'; label='Executive Team';            adGroup='Executive Team (Private Data Users)'; sensitivity='restricted' },
        [ordered]@{ id='drive-x';    letter='X:'; label='Human Resources';           adGroup='KEITH Employee Files Users';          sensitivity='restricted' },
        [ordered]@{ id='drive-y';    letter='Y:'; label='Finance';                   adGroup='Finance Users';                       sensitivity='sensitive'  },
        [ordered]@{ id='drive-w-ro'; letter='W:'; label='06 Invoicing (Read-Only)';  adGroup='06 INVOICING Users RO';               sensitivity='standard'   },
        [ordered]@{ id='drive-w-rw'; letter='W:'; label='06 Invoicing (Read/Write)'; adGroup='06 INVOICING Users R-W';              sensitivity='standard'   }
    )
}

function Get-KeithLiveAdDriveMemberships {
    <#
    .SYNOPSIS
        Live Active Directory check across all 10 portal-managed network drives (A:-Y:).
        Returns hashtable keyed by lowercase email -> @{ DisplayList = @('R: Corporate Documents', ...); Specs = @(...) }
    #>
    Import-Module ActiveDirectory -ErrorAction Stop
    $specs = Get-KeithDriveAccessCatalogSpecs

    $userByDn = @{}
    Get-ADUser -Filter "Enabled -eq 'True'" -Properties UserPrincipalName, mail, Enabled -ErrorAction Stop | ForEach-Object {
        $em = if ($_.UserPrincipalName) { ([string]$_.UserPrincipalName).Trim().ToLowerInvariant() }
              elseif ($_.mail) { ([string]$_.mail).Trim().ToLowerInvariant() }
              else { '' }
        if ($em -match '@') {
            $userByDn[$_.DistinguishedName.ToLowerInvariant()] = $em
        }
    }

    $driveMap = @{}
    foreach ($sp in $specs) {
        $grpName = [string]$sp.adGroup
        $memberDns = New-Object 'System.Collections.Generic.List[string]'
        try {
            $grp = Get-ADGroup -Filter "Name -eq '$grpName'" -Properties Members -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($grp -and $grp.Members) {
                foreach ($dn in $grp.Members) { $memberDns.Add(([string]$dn).ToLowerInvariant()) }
            }
        } catch {}

        foreach ($dnKey in $memberDns) {
            if (-not $userByDn.ContainsKey($dnKey)) { continue }
            $uEmail = $userByDn[$dnKey]
            if (-not $driveMap.ContainsKey($uEmail)) {
                $driveMap[$uEmail] = @{
                    DisplayList = New-Object 'System.Collections.Generic.List[string]'
                    Specs       = New-Object 'System.Collections.Generic.List[object]'
                }
            }
            $dispTag = "$($sp.letter) $($sp.label)"
            if (-not $driveMap[$uEmail].DisplayList.Contains($dispTag)) {
                $driveMap[$uEmail].DisplayList.Add($dispTag)
                $driveMap[$uEmail].Specs.Add($sp)
            }
        }
    }

    $result = @{}
    foreach ($em in $driveMap.Keys) {
        $sortedLabels = @($driveMap[$em].DisplayList | Sort-Object)
        $jsonArr = if ($sortedLabels.Count -gt 0) { (ConvertTo-Json -InputObject @($sortedLabels) -Compress) } else { '[]' }
        $result[$em] = [pscustomobject]@{
            Json        = $jsonArr
            Labels      = $sortedLabels
            Specs       = @($driveMap[$em].Specs.ToArray())
        }
    }
    return $result
}

function Sync-KeithLiveAdDrivesToAzureSql {
    param(
        [System.Data.SqlClient.SqlConnection]$Connection = $null,
        [string]$SingleEmail = ''
    )
    $own = $false
    if (-not $Connection) { $Connection = Open-KeithAzureSqlConnection; $own = $true }
    $updatedUsers = 0
    try {
        $liveMap = Get-KeithLiveAdDriveMemberships

        $curSql = "SELECT n.[EmployeeEmail], ISNULL(n.[ApprovedDriveGroupsJson], '') AS CurJson FROM [non_m365].[EmployeeState] n INNER JOIN [m365].[EmployeeState] m ON m.[EmployeeEmail] = n.[EmployeeEmail] WHERE m.[LifecycleStatus] <> 'Terminated'"
        if ($SingleEmail) { $curSql += " AND n.[EmployeeEmail] = @SingleEmail" }

        $qCmd = $Connection.CreateCommand()
        $qCmd.CommandText = $curSql
        if ($SingleEmail) { Set-KeithSqlParam $qCmd '@SingleEmail' ($SingleEmail.Trim().ToLowerInvariant()) 256 }

        $rdr = $qCmd.ExecuteReader()
        $activeRows = New-Object 'System.Collections.Generic.List[object]'
        while ($rdr.Read()) {
            $activeRows.Add([pscustomobject]@{
                Email   = ([string]$rdr['EmployeeEmail']).Trim().ToLowerInvariant()
                CurJson = [string]$rdr['CurJson']
            })
        }
        $rdr.Close()

        foreach ($row in $activeRows) {
            $em = $row.Email
            $liveEntry = if ($liveMap.ContainsKey($em)) { $liveMap[$em] } else { $null }
            $newJson   = if ($liveEntry) { [string]$liveEntry.Json } else { '[]' }

            if ($row.CurJson -ne $newJson) {
                $tx = $Connection.BeginTransaction()
                try {
                    $uCmd = $Connection.CreateCommand(); $uCmd.Transaction = $tx
                    $uCmd.CommandText = "UPDATE [non_m365].[EmployeeState] SET [ApprovedDriveGroupsJson] = @J, [UpdatedAtUtc] = SYSUTCDATETIME() WHERE [EmployeeEmail] = @E;"
                    Set-KeithSqlParam $uCmd '@J' $newJson
                    Set-KeithSqlParam $uCmd '@E' $em 256
                    [void]$uCmd.ExecuteNonQuery()

                    $dCmd = $Connection.CreateCommand(); $dCmd.Transaction = $tx
                    $dCmd.CommandText = "DELETE FROM [non_m365].[DrivePermissions] WHERE [EmployeeEmail] = @E AND [HandoffId] = 'LIVE-AD-SYNC';"
                    Set-KeithSqlParam $dCmd '@E' $em 256
                    [void]$dCmd.ExecuteNonQuery()

                    if ($liveEntry) {
                        foreach ($sp in $liveEntry.Specs) {
                            $iCmd = $Connection.CreateCommand(); $iCmd.Transaction = $tx
                            $iCmd.CommandText = @"
INSERT INTO [non_m365].[DrivePermissions] ([HandoffId],[EmployeeEmail],[DriveLetter],[DriveLabel],[AdGroupName],[Sensitivity],[ActionTaken],[ApprovalNote])
VALUES ('LIVE-AD-SYNC',@E,@Let,@Lbl,@Grp,@Sens,'LiveADVerified','Verified from live Active Directory group membership');
"@
                            Set-KeithSqlParam $iCmd '@E'    $em 256
                            Set-KeithSqlParam $iCmd '@Let'  ([string]$sp.letter)      16
                            Set-KeithSqlParam $iCmd '@Lbl'  ([string]$sp.label)       128
                            Set-KeithSqlParam $iCmd '@Grp'  ([string]$sp.adGroup)     256
                            Set-KeithSqlParam $iCmd '@Sens' ([string]$sp.sensitivity) 32
                            [void]$iCmd.ExecuteNonQuery()
                        }
                    }

                    $sCmd = $Connection.CreateCommand(); $sCmd.Transaction = $tx
                    $sCmd.CommandText = @"
IF EXISTS (SELECT 1 FROM [sync].[EmployeeSyncStatus] WHERE [EmployeeEmail] = @E)
    UPDATE [sync].[EmployeeSyncStatus] SET [NeedsImmediateSync] = 1, [AllCollectionsVerified] = 0 WHERE [EmployeeEmail] = @E;
ELSE
    INSERT INTO [sync].[EmployeeSyncStatus] ([EmployeeEmail],[NeedsImmediateSync],[AllCollectionsVerified]) VALUES (@E, 1, 0);
"@
                    Set-KeithSqlParam $sCmd '@E' $em 256
                    [void]$sCmd.ExecuteNonQuery()

                    $tx.Commit()
                    $updatedUsers++
                } catch {
                    try { $tx.Rollback() } catch {}
                    throw
                }
            }
        }
    } finally {
        if ($own -and $Connection) { $Connection.Close() }
    }
    return $updatedUsers
}

function ConvertTo-KeithAnswerText {
    param($Val)
    if ($null -eq $Val) { return $null }
    if ($Val -is [bool]) { return $(if ($Val) { 'Yes' } else { 'No' }) }
    if ($Val -is [string]) { return $Val.Trim() }
    if ($Val -is [System.Collections.IEnumerable] -and -not ($Val -is [hashtable]) -and -not ($Val -is [System.Collections.Specialized.OrderedDictionary])) {
        $arr = @($Val)
        if ($arr.Count -eq 0) { return '[]' }
        $first = $arr[0]
        if ($first -is [string] -or $first -is [ValueType]) {
            return (($arr | ForEach-Object { [string]$_ }) -join ', ')
        }
        return (ConvertTo-Json -InputObject $arr -Depth 6 -Compress)
    }
    return (ConvertTo-Json -InputObject $Val -Depth 6 -Compress)
}

function Format-KeithSqlLicenseTier([string]$Lic) {
    if ([string]::IsNullOrWhiteSpace($Lic)) { return $null }
    switch -Regex ($Lic.Trim()) {
        '(?i)StandardAndPhone|standard|O365_BUSINESS_PREMIUM|SPB|business\s*premium' { return 'Microsoft 365 Business Standard' }
        '(?i)BusinessBasic|basic|O365_BUSINESS_ESSENTIALS'                           { return 'Microsoft 365 Business Basic' }
        '(?i)exchange|EXCHANGESTANDARD|plan\s*1'                                     { return 'Exchange Online (Plan 1)' }
        default { return $Lic.Trim() }
    }
}

function Get-KeithSanitizedCertText([string]$RawFax) {
    if ([string]::IsNullOrWhiteSpace($RawFax)) { return $null }
    $t = $RawFax.Trim()
    if ($t -match '\d{3}[\-\.\)\s]\d{3}') { return $null }
    return $t
}

function Get-KeithPropVal($Obj, [string]$PropName) {
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($PropName)) { return $Obj[$PropName] }
        return $null
    }
    $p = $Obj.PSObject.Properties[$PropName]
    if ($p) { return $p.Value }
    return $null
}

function Test-KeithHasProp($Obj, [string]$PropName) {
    if ($null -eq $Obj) { return $false }
    if ($Obj -is [System.Collections.IDictionary]) { return $Obj.Contains($PropName) }
    return ($null -ne $Obj.PSObject.Properties[$PropName])
}

function Add-KeithQuestionEntry {
    param(
        [hashtable]$Bucket,
        [ValidateSet('m365','non_m365')][string]$Domain,
        [string]$EmployeeKey = '',
        [string]$EmployeeEmail = '',
        [string]$Category,
        [string]$Code,
        [string]$Label,
        $Value
    )
    if ($null -eq $Value) { return }
    if ($Code -match '(?i)password|secret|token') {
        $ans = '[REDACTED-IN-VAULT]'
    } else {
        $ans = ConvertTo-KeithAnswerText $Value
    }
    if ([string]::IsNullOrWhiteSpace($ans)) { return }
    $composite = "$Domain|$EmployeeKey|$Code"
    $Bucket[$composite] = [pscustomobject]@{
        Domain        = $Domain
        EmployeeKey   = [string]$EmployeeKey
        EmployeeEmail = if ($EmployeeEmail) { $EmployeeEmail.Trim().ToLowerInvariant() } else { '' }
        Category      = $Category
        QuestionCode  = $Code
        QuestionLabel = $Label
        AnswerText    = $ans
    }
}

function Expand-KeithDynamicLeafQuestions {
    param(
        $Node,
        [string]$Prefix,
        [hashtable]$Bucket,
        [System.Collections.Generic.HashSet[string]]$HandledCodes,
        [string]$EmployeeKey = '',
        [string]$EmployeeEmail = '',
        [int]$Depth = 0
    )
    if ($null -eq $Node -or $Depth -gt 4) { return }
    $skipNames = @(
        'dqEmailHtml','offboardAutoReplyHtml','autoReplyHtmlPreview','executionLog','logs','log',
        'transcriptTail','stages','steps','hrData','itData','changesApplied','beforeSnapshot',
        'afterSnapshot','verificationResults','employees','mobileDevices','startDateHistory'
    )
    $props = @()
    if ($Node -is [System.Collections.IDictionary]) {
        foreach ($k in $Node.Keys) { $props += [pscustomobject]@{ Name = [string]$k; Value = $Node[$k] } }
    } elseif ($Node -is [pscustomobject] -or ($Node.PSObject -and -not ($Node -is [string]) -and -not ($Node -is [ValueType]) -and -not ($Node -is [System.Collections.IEnumerable]))) {
        foreach ($p in $Node.PSObject.Properties) { $props += [pscustomobject]@{ Name = $p.Name; Value = $p.Value } }
    } else {
        return
    }

    foreach ($item in $props) {
        $name = [string]$item.Name
        if ($skipNames -contains $name) { continue }
        $val  = $item.Value
        if ($null -eq $val) { continue }
        $code = if ($Prefix) { "$Prefix.$name" } else { $name }
        if ($HandledCodes.Contains($code) -or $HandledCodes.Contains($name)) { continue }

        $isComplexObj = ($val -is [System.Collections.IDictionary]) -or ($val -is [pscustomobject])
        if ($isComplexObj) {
            Expand-KeithDynamicLeafQuestions -Node $val -Prefix $code -Bucket $Bucket -HandledCodes $HandledCodes -EmployeeKey $EmployeeKey -EmployeeEmail $EmployeeEmail -Depth ($Depth + 1)
            continue
        }

        $domain = if ($code -match '(?i)m365|entra|graph|ad|alias|email|upn|license|mfa|teams|phoneSystems|audioConferencing|calendar|mailbox|delegate|forward|autoReply|supervisor|manager|title|department|cert|engage|leave|targetOu|distribution') {
            'm365'
        } else {
            'non_m365'
        }
        Add-KeithQuestionEntry -Bucket $Bucket -Domain $domain -EmployeeKey $EmployeeKey -EmployeeEmail $EmployeeEmail -Category 'DynamicFormCapture' -Code $code -Label $code -Value $val
    }
}

function Upsert-KeithEmployeeStatesInSql {
    param(
        [Parameter(Mandatory)][System.Data.SqlClient.SqlConnection]$Conn,
        [System.Data.SqlClient.SqlTransaction]$Tx = $null,
        [Parameter(Mandatory)][hashtable]$M365,
        [Parameter(Mandatory)][hashtable]$NonM365,
        [bool]$MarkForImmediateFirebaseSync = $true
    )
    $email = ([string]$M365.EmployeeEmail).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($email) -or $email -notmatch '@') { return }
    $prevEmail = if ($M365.PreviousEmail) { ([string]$M365.PreviousEmail).Trim().ToLowerInvariant() } else { '' }
    if ($prevEmail -eq $email) { $prevEmail = '' }

    if ($prevEmail -and $prevEmail -match '@') {
        $migSql = @"
IF EXISTS (SELECT 1 FROM [m365].[EmployeeState] WHERE [EmployeeEmail] = @PrevEmail)
   AND NOT EXISTS (SELECT 1 FROM [m365].[EmployeeState] WHERE [EmployeeEmail] = @NewEmail)
BEGIN
    UPDATE [m365].[EmployeeState]
    SET [EmployeeEmail] = @NewEmail, [PreviousEmail] = @PrevEmail, [UpdatedAtUtc] = SYSUTCDATETIME()
    WHERE [EmployeeEmail] = @PrevEmail;
END
IF EXISTS (SELECT 1 FROM [non_m365].[EmployeeState] WHERE [EmployeeEmail] = @PrevEmail)
   AND NOT EXISTS (SELECT 1 FROM [non_m365].[EmployeeState] WHERE [EmployeeEmail] = @NewEmail)
BEGIN
    UPDATE [non_m365].[EmployeeState]
    SET [EmployeeEmail] = @NewEmail, [UpdatedAtUtc] = SYSUTCDATETIME()
    WHERE [EmployeeEmail] = @PrevEmail;
END
DELETE FROM [sync].[EmployeeSyncStatus] WHERE [EmployeeEmail] = @PrevEmail;
"@
        $migCmd = $Conn.CreateCommand()
        if ($Tx) { $migCmd.Transaction = $Tx }
        $migCmd.CommandText = $migSql
        Set-KeithSqlParam -Cmd $migCmd -Name '@PrevEmail' -Value $prevEmail -MaxLen 256
        Set-KeithSqlParam -Cmd $migCmd -Name '@NewEmail'  -Value $email     -MaxLen 256
        [void]$migCmd.ExecuteNonQuery()
    }

    $m365Sql = @"
IF EXISTS (SELECT 1 FROM [m365].[EmployeeState] WHERE [EmployeeEmail] = @EmployeeEmail)
BEGIN
    UPDATE [m365].[EmployeeState]
    SET [PreviousEmail]             = COALESCE(NULLIF(@PreviousEmail, ''), [PreviousEmail]),
        [Alias]                     = COALESCE(NULLIF(@Alias, ''), [Alias]),
        [AliasFallbackUsed]         = COALESCE(@AliasFallbackUsed, [AliasFallbackUsed]),
        [EmailCollisionNote]        = COALESCE(NULLIF(@EmailCollisionNote, ''), [EmailCollisionNote]),
        [AccountMode]               = COALESCE(NULLIF(@AccountMode, ''), [AccountMode]),
        [LifecycleStatus]           = COALESCE(NULLIF(@LifecycleStatus, ''), [LifecycleStatus]),
        [DisplayName]               = COALESCE(NULLIF(@DisplayName, ''), [DisplayName]),
        [FirstName]                 = COALESCE(NULLIF(@FirstName, ''), [FirstName]),
        [MiddleName]                = COALESCE(NULLIF(@MiddleName, ''), [MiddleName]),
        [LastName]                  = COALESCE(NULLIF(@LastName, ''), [LastName]),
        [Title]                     = COALESCE(NULLIF(@Title, ''), [Title]),
        [LicensesCerts]             = CASE WHEN @ClearLicensesCerts = 1 THEN '' ELSE COALESCE(NULLIF(@LicensesCerts, ''), [LicensesCerts]) END,
        [Department]                = COALESCE(NULLIF(@Department, ''), [Department]),
        [OfficeLocation]            = COALESCE(NULLIF(@OfficeLocation, ''), [OfficeLocation]),
        [ManagerName]               = COALESCE(NULLIF(@ManagerName, ''), [ManagerName]),
        [ManagerEmail]              = COALESCE(NULLIF(@ManagerEmail, ''), [ManagerEmail]),
        [ManagerAlias]              = COALESCE(NULLIF(@ManagerAlias, ''), [ManagerAlias]),
        [TargetOu]                  = COALESCE(NULLIF(@TargetOu, ''), [TargetOu]),
        [LicenseBundle]             = COALESCE(NULLIF(@LicenseBundle, ''), [LicenseBundle]),
        [LicenseTierFormatted]      = COALESCE(NULLIF(@LicenseTierFormatted, ''), [LicenseTierFormatted]),
        [LicenseOutOfStock]         = COALESCE(@LicenseOutOfStock, [LicenseOutOfStock]),
        [ForceDqLicensePurchase]    = COALESCE(@ForceDqLicensePurchase, [ForceDqLicensePurchase]),
        [LicenseAssignedDate]       = COALESCE(NULLIF(@LicenseAssignedDate, ''), [LicenseAssignedDate]),
        [MfaEnabled]                = COALESCE(NULLIF(@MfaEnabled, ''), [MfaEnabled]),
        [InNoMfaStagingGroup]       = COALESCE(@InNoMfaStagingGroup, [InNoMfaStagingGroup]),
        [TeamsPhoneNumber]          = COALESCE(NULLIF(@TeamsPhoneNumber, ''), [TeamsPhoneNumber]),
        [PhoneSystems]              = COALESCE(NULLIF(@PhoneSystems, ''), [PhoneSystems]),
        [AudioConferencing]         = COALESCE(NULLIF(@AudioConferencing, ''), [AudioConferencing]),
        [TeamsE911Location]         = COALESCE(NULLIF(@TeamsE911Location, ''), [TeamsE911Location]),
        [M365GroupsJson]            = COALESCE(NULLIF(@M365GroupsJson, ''), [M365GroupsJson]),
        [DistributionListsJson]     = COALESCE(NULLIF(@DistributionListsJson, ''), [DistributionListsJson]),
        [IncludeAllSiteStaff]       = COALESCE(@IncludeAllSiteStaff, [IncludeAllSiteStaff]),
        [KeithEngageStatus]         = COALESCE(NULLIF(@KeithEngageStatus, ''), [KeithEngageStatus]),
        [CalendarInviteStatus]      = COALESCE(NULLIF(@CalendarInviteStatus, ''), [CalendarInviteStatus]),
        [CalendarEventId]           = COALESCE(NULLIF(@CalendarEventId, ''), [CalendarEventId]),
        [CalendarStart]             = COALESCE(NULLIF(@CalendarStart, ''), [CalendarStart]),
        [CalendarEnd]               = COALESCE(NULLIF(@CalendarEnd, ''), [CalendarEnd]),
        [OffboardMailboxAction]     = COALESCE(NULLIF(@OffboardMailboxAction, ''), [OffboardMailboxAction]),
        [OffboardForwardTo]         = COALESCE(NULLIF(@OffboardForwardTo, ''), [OffboardForwardTo]),
        [OffboardDelegatesJson]     = COALESCE(NULLIF(@OffboardDelegatesJson, ''), [OffboardDelegatesJson]),
        [OffboardAutoReplyEnabled]  = COALESCE(@OffboardAutoReplyEnabled, [OffboardAutoReplyEnabled]),
        [OffboardReplyContactEmail] = COALESCE(NULLIF(@OffboardReplyContactEmail, ''), [OffboardReplyContactEmail]),
        [SignatureNotes]            = COALESCE(NULLIF(@SignatureNotes, ''), [SignatureNotes]),
        [LastHandoffId]             = COALESCE(NULLIF(@LastHandoffId, ''), [LastHandoffId]),
        [UpdatedAtUtc]              = SYSUTCDATETIME()
    WHERE [EmployeeEmail] = @EmployeeEmail;
END
ELSE
BEGIN
    INSERT INTO [m365].[EmployeeState] (
        [EmployeeEmail],[PreviousEmail],[Alias],[AliasFallbackUsed],[EmailCollisionNote],
        [AccountMode],[LifecycleStatus],[DisplayName],[FirstName],[MiddleName],[LastName],
        [Title],[LicensesCerts],[Department],[OfficeLocation],[ManagerName],[ManagerEmail],[ManagerAlias],
        [TargetOu],[LicenseBundle],[LicenseTierFormatted],[LicenseOutOfStock],[ForceDqLicensePurchase],
        [LicenseAssignedDate],[MfaEnabled],[InNoMfaStagingGroup],[TeamsPhoneNumber],[PhoneSystems],
        [AudioConferencing],[TeamsE911Location],[M365GroupsJson],[DistributionListsJson],[IncludeAllSiteStaff],
        [KeithEngageStatus],[CalendarInviteStatus],[CalendarEventId],[CalendarStart],[CalendarEnd],
        [OffboardMailboxAction],[OffboardForwardTo],[OffboardDelegatesJson],[OffboardAutoReplyEnabled],
        [OffboardReplyContactEmail],[SignatureNotes],[LastHandoffId],[UpdatedAtUtc]
    ) VALUES (
        @EmployeeEmail, NULLIF(@PreviousEmail,''), NULLIF(@Alias,''), ISNULL(@AliasFallbackUsed,0), NULLIF(@EmailCollisionNote,''),
        ISNULL(NULLIF(@AccountMode,''),'Hybrid'), ISNULL(NULLIF(@LifecycleStatus,''),'Active'), NULLIF(@DisplayName,''), NULLIF(@FirstName,''), NULLIF(@MiddleName,''), NULLIF(@LastName,''),
        NULLIF(@Title,''), CASE WHEN @ClearLicensesCerts = 1 THEN '' ELSE NULLIF(@LicensesCerts,'') END, NULLIF(@Department,''), NULLIF(@OfficeLocation,''), NULLIF(@ManagerName,''), NULLIF(@ManagerEmail,''), NULLIF(@ManagerAlias,''),
        NULLIF(@TargetOu,''), NULLIF(@LicenseBundle,''), NULLIF(@LicenseTierFormatted,''), ISNULL(@LicenseOutOfStock,0), ISNULL(@ForceDqLicensePurchase,0),
        NULLIF(@LicenseAssignedDate,''), ISNULL(NULLIF(@MfaEnabled,''),'Yes'), ISNULL(@InNoMfaStagingGroup,0), NULLIF(@TeamsPhoneNumber,''), NULLIF(@PhoneSystems,''),
        NULLIF(@AudioConferencing,''), NULLIF(@TeamsE911Location,''), NULLIF(@M365GroupsJson,''), NULLIF(@DistributionListsJson,''), ISNULL(@IncludeAllSiteStaff,0),
        NULLIF(@KeithEngageStatus,''), NULLIF(@CalendarInviteStatus,''), NULLIF(@CalendarEventId,''), NULLIF(@CalendarStart,''), NULLIF(@CalendarEnd,''),
        NULLIF(@OffboardMailboxAction,''), NULLIF(@OffboardForwardTo,''), NULLIF(@OffboardDelegatesJson,''), @OffboardAutoReplyEnabled,
        NULLIF(@OffboardReplyContactEmail,''), NULLIF(@SignatureNotes,''), NULLIF(@LastHandoffId,''), SYSUTCDATETIME()
    );
END
"@
    $c1 = $Conn.CreateCommand()
    if ($Tx) { $c1.Transaction = $Tx }
    $c1.CommandText = $m365Sql
    Set-KeithSqlParam $c1 '@EmployeeEmail'             $email                          256
    Set-KeithSqlParam $c1 '@PreviousEmail'             $prevEmail                      256
    Set-KeithSqlParam $c1 '@Alias'                     $M365.Alias                     128
    Set-KeithSqlParam $c1 '@AliasFallbackUsed'         $M365.AliasFallbackUsed
    Set-KeithSqlParam $c1 '@EmailCollisionNote'        $M365.EmailCollisionNote        512
    Set-KeithSqlParam $c1 '@AccountMode'               $M365.AccountMode               32
    Set-KeithSqlParam $c1 '@LifecycleStatus'           $M365.LifecycleStatus           32
    Set-KeithSqlParam $c1 '@DisplayName'               $M365.DisplayName               256
    Set-KeithSqlParam $c1 '@FirstName'                 $M365.FirstName                 128
    Set-KeithSqlParam $c1 '@MiddleName'                $M365.MiddleName                128
    Set-KeithSqlParam $c1 '@LastName'                  $M365.LastName                  128
    Set-KeithSqlParam $c1 '@Title'                     $M365.Title                     256
    Set-KeithSqlParam $c1 '@LicensesCerts'             $M365.LicensesCerts             256
    Set-KeithSqlParam $c1 '@ClearLicensesCerts'        ([bool]$M365.ClearLicensesCerts)
    Set-KeithSqlParam $c1 '@Department'                $M365.Department                128
    Set-KeithSqlParam $c1 '@OfficeLocation'            $M365.OfficeLocation            128
    Set-KeithSqlParam $c1 '@ManagerName'               $M365.ManagerName               256
    Set-KeithSqlParam $c1 '@ManagerEmail'              $M365.ManagerEmail              256
    Set-KeithSqlParam $c1 '@ManagerAlias'              $M365.ManagerAlias              128
    Set-KeithSqlParam $c1 '@TargetOu'                  $M365.TargetOu                  512
    Set-KeithSqlParam $c1 '@LicenseBundle'             $M365.LicenseBundle             64
    Set-KeithSqlParam $c1 '@LicenseTierFormatted'      $M365.LicenseTierFormatted      128
    Set-KeithSqlParam $c1 '@LicenseOutOfStock'         $M365.LicenseOutOfStock
    Set-KeithSqlParam $c1 '@ForceDqLicensePurchase'    $M365.ForceDqLicensePurchase
    Set-KeithSqlParam $c1 '@LicenseAssignedDate'       $M365.LicenseAssignedDate       32
    Set-KeithSqlParam $c1 '@MfaEnabled'                $M365.MfaEnabled                16
    Set-KeithSqlParam $c1 '@InNoMfaStagingGroup'       $M365.InNoMfaStagingGroup
    Set-KeithSqlParam $c1 '@TeamsPhoneNumber'          $M365.TeamsPhoneNumber          64
    Set-KeithSqlParam $c1 '@PhoneSystems'              $M365.PhoneSystems              16
    Set-KeithSqlParam $c1 '@AudioConferencing'         $M365.AudioConferencing         16
    Set-KeithSqlParam $c1 '@TeamsE911Location'         $M365.TeamsE911Location         128
    Set-KeithSqlParam $c1 '@M365GroupsJson'            $M365.M365GroupsJson
    Set-KeithSqlParam $c1 '@DistributionListsJson'     $M365.DistributionListsJson
    Set-KeithSqlParam $c1 '@IncludeAllSiteStaff'       $M365.IncludeAllSiteStaff
    Set-KeithSqlParam $c1 '@KeithEngageStatus'         $M365.KeithEngageStatus         64
    Set-KeithSqlParam $c1 '@CalendarInviteStatus'      $M365.CalendarInviteStatus      64
    Set-KeithSqlParam $c1 '@CalendarEventId'           $M365.CalendarEventId           512
    Set-KeithSqlParam $c1 '@CalendarStart'             $M365.CalendarStart             64
    Set-KeithSqlParam $c1 '@CalendarEnd'               $M365.CalendarEnd               64
    Set-KeithSqlParam $c1 '@OffboardMailboxAction'     $M365.OffboardMailboxAction     64
    Set-KeithSqlParam $c1 '@OffboardForwardTo'         $M365.OffboardForwardTo         256
    Set-KeithSqlParam $c1 '@OffboardDelegatesJson'     $M365.OffboardDelegatesJson
    Set-KeithSqlParam $c1 '@OffboardAutoReplyEnabled'  $M365.OffboardAutoReplyEnabled
    Set-KeithSqlParam $c1 '@OffboardReplyContactEmail' $M365.OffboardReplyContactEmail 256
    Set-KeithSqlParam $c1 '@SignatureNotes'            $M365.SignatureNotes
    Set-KeithSqlParam $c1 '@LastHandoffId'             $M365.LastHandoffId             128
    [void]$c1.ExecuteNonQuery()

    $nonSql = @"
IF EXISTS (SELECT 1 FROM [non_m365].[EmployeeState] WHERE [EmployeeEmail] = @EmployeeEmail)
BEGIN
    UPDATE [non_m365].[EmployeeState]
    SET [DisplayName]               = COALESCE(NULLIF(@DisplayName, ''), [DisplayName]),
        [LifecycleStatus]           = COALESCE(NULLIF(@LifecycleStatus, ''), [LifecycleStatus]),
        [EmploymentType]            = COALESCE(NULLIF(@EmploymentType, ''), [EmploymentType]),
        [OrientationMode]           = COALESCE(NULLIF(@OrientationMode, ''), [OrientationMode]),
        [StartDate]                 = COALESCE(NULLIF(@StartDate, ''), [StartDate]),
        [PreviousStartDate]         = COALESCE(NULLIF(@PreviousStartDate, ''), [PreviousStartDate]),
        [OfficeLocation]            = COALESCE(NULLIF(@OfficeLocation, ''), [OfficeLocation]),
        [RemoteWorkLocation]        = COALESCE(NULLIF(@RemoteWorkLocation, ''), [RemoteWorkLocation]),
        [IsFieldCrew]               = COALESCE(NULLIF(@IsFieldCrew, ''), [IsFieldCrew]),
        [PersonalEmail]             = COALESCE(NULLIF(@PersonalEmail, ''), [PersonalEmail]),
        [OfficeFob]                 = COALESCE(NULLIF(@OfficeFob, ''), [OfficeFob]),
        [OfficeKeysJson]            = COALESCE(NULLIF(@OfficeKeysJson, ''), [OfficeKeysJson]),
        [OfficeKeysOtherText]       = COALESCE(NULLIF(@OfficeKeysOtherText, ''), [OfficeKeysOtherText]),
        [ProvideComputer]           = COALESCE(NULLIF(@ProvideComputer, ''), [ProvideComputer]),
        [ProvideComputerDetails]    = COALESCE(NULLIF(@ProvideComputerDetails, ''), [ProvideComputerDetails]),
        [PcAssigned]                = COALESCE(NULLIF(@PcAssigned, ''), [PcAssigned]),
        [ProvideRemoteWorkstation]  = COALESCE(NULLIF(@ProvideRemoteWorkstation, ''), [ProvideRemoteWorkstation]),
        [RemoteWorkstationDetails]  = COALESCE(NULLIF(@RemoteWorkstationDetails, ''), [RemoteWorkstationDetails]),
        [ShippingAddress]           = COALESCE(NULLIF(@ShippingAddress, ''), [ShippingAddress]),
        [OtherEquipmentJson]        = COALESCE(NULLIF(@OtherEquipmentJson, ''), [OtherEquipmentJson]),
        [OtherEquipmentDetails]     = COALESCE(NULLIF(@OtherEquipmentDetails, ''), [OtherEquipmentDetails]),
        [CellPhone]                 = COALESCE(NULLIF(@CellPhone, ''), [CellPhone]),
        [InstallMobileApps]         = COALESCE(NULLIF(@InstallMobileApps, ''), [InstallMobileApps]),
        [MobileDevicesJson]         = COALESCE(NULLIF(@MobileDevicesJson, ''), [MobileDevicesJson]),
        [ExcludeFromKnowBe4]        = COALESCE(@ExcludeFromKnowBe4, [ExcludeFromKnowBe4]),
        [RequestedDrivesJson]       = COALESCE(NULLIF(@RequestedDrivesJson, ''), [RequestedDrivesJson]),
        [ApprovedDriveGroupsJson]   = COALESCE(NULLIF(@ApprovedDriveGroupsJson, ''), [ApprovedDriveGroupsJson]),
        [NoAdditionalDriveAccess]   = COALESCE(@NoAdditionalDriveAccess, [NoAdditionalDriveAccess]),
        [RestrictedDrivesConfirmed] = COALESCE(@RestrictedDrivesConfirmed, [RestrictedDrivesConfirmed]),
        [ItDriveApprovalConfirmed]  = COALESCE(@ItDriveApprovalConfirmed, [ItDriveApprovalConfirmed]),
        [DriveAccessApprovalNote]   = COALESCE(NULLIF(@DriveAccessApprovalNote, ''), [DriveAccessApprovalNote]),
        [OffboardBackupAction]      = COALESCE(NULLIF(@OffboardBackupAction, ''), [OffboardBackupAction]),
        [TransitionNotes]           = COALESCE(NULLIF(@TransitionNotes, ''), [TransitionNotes]),
        [HrNotes]                   = COALESCE(NULLIF(@HrNotes, ''), [HrNotes]),
        [LastHandoffId]             = COALESCE(NULLIF(@LastHandoffId, ''), [LastHandoffId]),
        [UpdatedAtUtc]              = SYSUTCDATETIME()
    WHERE [EmployeeEmail] = @EmployeeEmail;
END
ELSE
BEGIN
    INSERT INTO [non_m365].[EmployeeState] (
        [EmployeeEmail],[DisplayName],[LifecycleStatus],[EmploymentType],[OrientationMode],
        [StartDate],[PreviousStartDate],[OfficeLocation],[RemoteWorkLocation],[IsFieldCrew],
        [PersonalEmail],[OfficeFob],[OfficeKeysJson],[OfficeKeysOtherText],[ProvideComputer],
        [ProvideComputerDetails],[PcAssigned],[ProvideRemoteWorkstation],[RemoteWorkstationDetails],
        [ShippingAddress],[OtherEquipmentJson],[OtherEquipmentDetails],[CellPhone],[InstallMobileApps],
        [MobileDevicesJson],[ExcludeFromKnowBe4],[RequestedDrivesJson],[ApprovedDriveGroupsJson],
        [NoAdditionalDriveAccess],[RestrictedDrivesConfirmed],[ItDriveApprovalConfirmed],
        [DriveAccessApprovalNote],[OffboardBackupAction],[TransitionNotes],[HrNotes],[LastHandoffId],[UpdatedAtUtc]
    ) VALUES (
        @EmployeeEmail, NULLIF(@DisplayName,''), ISNULL(NULLIF(@LifecycleStatus,''),'Active'), NULLIF(@EmploymentType,''), NULLIF(@OrientationMode,''),
        NULLIF(@StartDate,''), NULLIF(@PreviousStartDate,''), NULLIF(@OfficeLocation,''), NULLIF(@RemoteWorkLocation,''), NULLIF(@IsFieldCrew,''),
        NULLIF(@PersonalEmail,''), NULLIF(@OfficeFob,''), NULLIF(@OfficeKeysJson,''), NULLIF(@OfficeKeysOtherText,''), NULLIF(@ProvideComputer,''),
        NULLIF(@ProvideComputerDetails,''), NULLIF(@PcAssigned,''), NULLIF(@ProvideRemoteWorkstation,''), NULLIF(@RemoteWorkstationDetails,''),
        NULLIF(@ShippingAddress,''), NULLIF(@OtherEquipmentJson,''), NULLIF(@OtherEquipmentDetails,''), NULLIF(@CellPhone,''), NULLIF(@InstallMobileApps,''),
        NULLIF(@MobileDevicesJson,''), ISNULL(@ExcludeFromKnowBe4,0), NULLIF(@RequestedDrivesJson,''), NULLIF(@ApprovedDriveGroupsJson,''),
        ISNULL(@NoAdditionalDriveAccess,0), ISNULL(@RestrictedDrivesConfirmed,0), ISNULL(@ItDriveApprovalConfirmed,0),
        NULLIF(@DriveAccessApprovalNote,''), NULLIF(@OffboardBackupAction,''), NULLIF(@TransitionNotes,''), NULLIF(@HrNotes,''), NULLIF(@LastHandoffId,''), SYSUTCDATETIME()
    );
END
"@
    $c2 = $Conn.CreateCommand()
    if ($Tx) { $c2.Transaction = $Tx }
    $c2.CommandText = $nonSql
    Set-KeithSqlParam $c2 '@EmployeeEmail'             $email                               256
    Set-KeithSqlParam $c2 '@DisplayName'               $NonM365.DisplayName                 256
    Set-KeithSqlParam $c2 '@LifecycleStatus'           $NonM365.LifecycleStatus             32
    Set-KeithSqlParam $c2 '@EmploymentType'            $NonM365.EmploymentType              64
    Set-KeithSqlParam $c2 '@OrientationMode'           $NonM365.OrientationMode             32
    Set-KeithSqlParam $c2 '@StartDate'                 $NonM365.StartDate                   32
    Set-KeithSqlParam $c2 '@PreviousStartDate'         $NonM365.PreviousStartDate           32
    Set-KeithSqlParam $c2 '@OfficeLocation'            $NonM365.OfficeLocation              128
    Set-KeithSqlParam $c2 '@RemoteWorkLocation'        $NonM365.RemoteWorkLocation          256
    Set-KeithSqlParam $c2 '@IsFieldCrew'               $NonM365.IsFieldCrew                 16
    Set-KeithSqlParam $c2 '@PersonalEmail'             $NonM365.PersonalEmail               256
    Set-KeithSqlParam $c2 '@OfficeFob'                 $NonM365.OfficeFob                   32
    Set-KeithSqlParam $c2 '@OfficeKeysJson'            $NonM365.OfficeKeysJson
    Set-KeithSqlParam $c2 '@OfficeKeysOtherText'       $NonM365.OfficeKeysOtherText         512
    Set-KeithSqlParam $c2 '@ProvideComputer'           $NonM365.ProvideComputer             32
    Set-KeithSqlParam $c2 '@ProvideComputerDetails'    $NonM365.ProvideComputerDetails      512
    Set-KeithSqlParam $c2 '@PcAssigned'                $NonM365.PcAssigned                  256
    Set-KeithSqlParam $c2 '@ProvideRemoteWorkstation'  $NonM365.ProvideRemoteWorkstation    32
    Set-KeithSqlParam $c2 '@RemoteWorkstationDetails'  $NonM365.RemoteWorkstationDetails    512
    Set-KeithSqlParam $c2 '@ShippingAddress'           $NonM365.ShippingAddress             512
    Set-KeithSqlParam $c2 '@OtherEquipmentJson'        $NonM365.OtherEquipmentJson
    Set-KeithSqlParam $c2 '@OtherEquipmentDetails'     $NonM365.OtherEquipmentDetails       512
    Set-KeithSqlParam $c2 '@CellPhone'                 $NonM365.CellPhone                   64
    Set-KeithSqlParam $c2 '@InstallMobileApps'         $NonM365.InstallMobileApps           16
    Set-KeithSqlParam $c2 '@MobileDevicesJson'         $NonM365.MobileDevicesJson
    Set-KeithSqlParam $c2 '@ExcludeFromKnowBe4'        $NonM365.ExcludeFromKnowBe4
    Set-KeithSqlParam $c2 '@RequestedDrivesJson'       $NonM365.RequestedDrivesJson
    Set-KeithSqlParam $c2 '@ApprovedDriveGroupsJson'   $NonM365.ApprovedDriveGroupsJson
    Set-KeithSqlParam $c2 '@NoAdditionalDriveAccess'   $NonM365.NoAdditionalDriveAccess
    Set-KeithSqlParam $c2 '@RestrictedDrivesConfirmed' $NonM365.RestrictedDrivesConfirmed
    Set-KeithSqlParam $c2 '@ItDriveApprovalConfirmed'  $NonM365.ItDriveApprovalConfirmed
    Set-KeithSqlParam $c2 '@DriveAccessApprovalNote'   $NonM365.DriveAccessApprovalNote
    Set-KeithSqlParam $c2 '@OffboardBackupAction'      $NonM365.OffboardBackupAction        32
    Set-KeithSqlParam $c2 '@TransitionNotes'           $NonM365.TransitionNotes
    Set-KeithSqlParam $c2 '@HrNotes'                   $NonM365.HrNotes
    Set-KeithSqlParam $c2 '@LastHandoffId'             $NonM365.LastHandoffId               128
    [void]$c2.ExecuteNonQuery()

    if ($MarkForImmediateFirebaseSync) {
        $syncSql = @"
IF EXISTS (SELECT 1 FROM [sync].[EmployeeSyncStatus] WHERE [EmployeeEmail] = @Email)
    UPDATE [sync].[EmployeeSyncStatus] SET [NeedsImmediateSync] = 1, [AllCollectionsVerified] = 0 WHERE [EmployeeEmail] = @Email;
ELSE
    INSERT INTO [sync].[EmployeeSyncStatus] ([EmployeeEmail], [NeedsImmediateSync], [AllCollectionsVerified]) VALUES (@Email, 1, 0);
"@
        $c3 = $Conn.CreateCommand()
        if ($Tx) { $c3.Transaction = $Tx }
        $c3.CommandText = $syncSql
        Set-KeithSqlParam $c3 '@Email' $email 256
        [void]$c3.ExecuteNonQuery()
    }
}

function Sync-KeithSubmissionRecordToAzureSql {
    param(
        [Parameter(Mandatory)]$Record,
        [System.Data.SqlClient.SqlConnection]$Connection = $null,
        [string]$LogsDir = 'C:\PS\Logs'
    )
    $handoffId = [string](Get-KeithPropVal $Record 'handoffId')
    if ([string]::IsNullOrWhiteSpace($handoffId)) { $handoffId = [string](Get-KeithPropVal $Record 'jobId') }
    if ([string]::IsNullOrWhiteSpace($handoffId)) { return }

    $ownConn = $false
    if (-not $Connection) { $Connection = Open-KeithAzureSqlConnection; $ownConn = $true }

    try {
        $wfType = [string](Get-KeithPropVal $Record 'workflowType')
        if ([string]::IsNullOrWhiteSpace($wfType)) { $wfType = 'Onboarding' }
        $status = [string](Get-KeithPropVal $Record 'status')
        if ([string]::IsNullOrWhiteSpace($status)) { $status = 'Completed' }
        $provStatus = [string](Get-KeithPropVal $Record 'provisioningStatus')
        $isDryRun   = [bool](Get-KeithPropVal $Record 'isDryRun')

        $payloadObj  = $null
        $payloadPath = Join-Path $LogsDir "lifecycle-payload-$handoffId.json"
        if (Test-Path -LiteralPath $payloadPath -PathType Leaf) {
            try { $payloadObj = ([System.IO.File]::ReadAllText($payloadPath, [System.Text.Encoding]::UTF8)) | ConvertFrom-Json } catch {}
        }

        $batchMode  = [bool](Get-KeithPropVal $Record 'batchMode')
        if (-not $batchMode -and $payloadObj) { $batchMode = [bool](Get-KeithPropVal $payloadObj 'batchMode') }
        $batchCount = if (Get-KeithPropVal $Record 'batchCount') { [int](Get-KeithPropVal $Record 'batchCount') }
                      elseif ($payloadObj -and (Get-KeithPropVal $payloadObj 'employees')) { @($payloadObj.employees).Count }
                      else { 1 }

        $rawEmail = [string](Get-KeithPropVal $Record 'assignedEmail')
        if ([string]::IsNullOrWhiteSpace($rawEmail)) { $rawEmail = [string](Get-KeithPropVal $Record 'proposedEmail') }
        if ([string]::IsNullOrWhiteSpace($rawEmail) -and $payloadObj) { $rawEmail = [string](Get-KeithPropVal $payloadObj 'employeeEmail') }

        $empName  = [string](Get-KeithPropVal $Record 'employeeName')
        $hrData   = Get-KeithPropVal $Record 'hrData'
        $itData   = Get-KeithPropVal $Record 'itData'
        $empAlias = if ($itData -and (Get-KeithPropVal $itData 'alias')) { [string](Get-KeithPropVal $itData 'alias') }
                    elseif ($payloadObj -and (Get-KeithPropVal $payloadObj 'employeeAlias')) { [string](Get-KeithPropVal $payloadObj 'employeeAlias') }
                    elseif ($rawEmail -and $rawEmail -notmatch ',' -and $rawEmail -match '^([^@]+)@') { $Matches[1] }
                    else { '' }

        $actionType = if (Get-KeithPropVal $Record 'offboardAction') { [string](Get-KeithPropVal $Record 'offboardAction') }
                      elseif (Get-KeithPropVal $Record 'leaveAction') { [string](Get-KeithPropVal $Record 'leaveAction') }
                      elseif (Get-KeithPropVal $Record 'changeTypes') { ((@(Get-KeithPropVal $Record 'changeTypes')) -join ',') }
                      else { $wfType }

        $effDate = if (Get-KeithPropVal $Record 'startDate') { [string](Get-KeithPropVal $Record 'startDate') }
                   elseif ($payloadObj -and (Get-KeithPropVal $payloadObj 'effectiveDate')) { [string](Get-KeithPropVal $payloadObj 'effectiveDate') }
                   else { '' }

        $createdAtUtc = [datetime]::UtcNow; $updatedAtUtc = [datetime]::UtcNow; $completedUtc = $null
        try { if (Get-KeithPropVal $Record 'createdAt')   { $createdAtUtc = ([datetime](Get-KeithPropVal $Record 'createdAt')).ToUniversalTime() } } catch {}
        try { if (Get-KeithPropVal $Record 'updatedAt')   { $updatedAtUtc = ([datetime](Get-KeithPropVal $Record 'updatedAt')).ToUniversalTime() } } catch {}
        try { if (Get-KeithPropVal $Record 'completedAt') { $completedUtc = ([datetime](Get-KeithPropVal $Record 'completedAt')).ToUniversalTime() } } catch {}

        $rawCloneJson = (ConvertTo-Json -InputObject $Record -Depth 12 -Compress)
        $rawCloneJson = $rawCloneJson -replace '("tempPassword"\s*:\s*)"[^"]*"', '$1"[REDACTED-IN-VAULT]"'

        $qBucket = @{}
        $handled = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        $singleEmail = if ($rawEmail -notmatch ',') { $rawEmail.Trim().ToLowerInvariant() } else { '' }

        $topMappings = @(
            @{ P='employeeName';            D='m365';     Cat='Identity';   Lbl='Employee Full Name' },
            @{ P='proposedEmail';           D='m365';     Cat='Identity';   Lbl='Proposed KEITH Email' },
            @{ P='assignedEmail';           D='m365';     Cat='Identity';   Lbl='Assigned KEITH Email (UPN)' },
            @{ P='isPrimaryEmailAvailable'; D='m365';     Cat='Identity';   Lbl='Primary Email Available' },
            @{ P='emailCollisionNote';      D='m365';     Cat='Identity';   Lbl='Email Collision Note' },
            @{ P='title';                   D='m365';     Cat='Directory';  Lbl='Job Title' },
            @{ P='department';              D='m365';     Cat='Directory';  Lbl='Department' },
            @{ P='keithEngageStatus';       D='m365';     Cat='Groups';     Lbl='KEITH Engage Group Status' },
            @{ P='keithEngageDetail';       D='m365';     Cat='Groups';     Lbl='KEITH Engage Group Detail' },
            @{ P='calendarStatus';          D='m365';     Cat='Calendar';   Lbl='Orientation Calendar Invite Status' },
            @{ P='calendarSubject';         D='m365';     Cat='Calendar';   Lbl='Calendar Invite Subject' },
            @{ P='calendarStart';           D='m365';     Cat='Calendar';   Lbl='Calendar Start Time' },
            @{ P='calendarEnd';             D='m365';     Cat='Calendar';   Lbl='Calendar End Time' },
            @{ P='calendarLocation';        D='m365';     Cat='Calendar';   Lbl='Calendar Invite Location' },
            @{ P='calendarRequired';        D='m365';     Cat='Calendar';   Lbl='Calendar Required Attendees' },
            @{ P='calendarOptional';        D='m365';     Cat='Calendar';   Lbl='Calendar Optional Attendees' },
            @{ P='calendarRescheduleStatus';D='m365';     Cat='Calendar';   Lbl='Calendar Reschedule Status' },
            @{ P='offboardAction';          D='m365';     Cat='Offboarding';Lbl='Mailbox Disposition (Shared / Delete)' },
            @{ P='offboardDelegates';       D='m365';     Cat='Offboarding';Lbl='Mailbox Delegate Access' },
            @{ P='offboardForwardTo';       D='m365';     Cat='Offboarding';Lbl='Forward Incoming Email To' },
            @{ P='leaveAction';             D='m365';     Cat='TempLeave';  Lbl='Temporary Leave Action (Activate / Restore)' },
            @{ P='changeTypes';             D='m365';     Cat='Profile';    Lbl='Profile Change Categories Selected' },
            @{ P='employmentType';          D='non_m365'; Cat='HR';         Lbl='Employment Type' },
            @{ P='orientationMode';         D='non_m365'; Cat='HR';         Lbl='Orientation Mode (In-Person / Virtual)' },
            @{ P='transitionNotes';         D='non_m365'; Cat='HR';         Lbl='Transition / Operational Notes' },
            @{ P='location';                D='non_m365'; Cat='Facilities'; Lbl='Office Facility Location' },
            @{ P='startDate';               D='non_m365'; Cat='HR';         Lbl='Start / Effective Date' },
            @{ P='previousStartDate';       D='non_m365'; Cat='HR';         Lbl='Previous Start Date' },
            @{ P='installMobileApps';       D='non_m365'; Cat='Mobile';     Lbl='Install Outlook/Teams/Deltek on Personal Phone' },
            @{ P='offboardBackupAction';    D='non_m365'; Cat='Offboarding';Lbl='Backup Retention Action (Retain / Remove)' },
            @{ P='dqEmailSent';             D='non_m365'; Cat='Vendor';     Lbl='DynamicQuest Notification Sent' },
            @{ P='driveAccessStatus';       D='non_m365'; Cat='Drives';     Lbl='Network Drive Provisioning Status' },
            @{ P='driveAccessDetail';       D='non_m365'; Cat='Drives';     Lbl='Network Drive Provisioning Detail' }
        )
        foreach ($m in $topMappings) {
            [void]$handled.Add($m.P)
            if (Test-KeithHasProp $Record $m.P) {
                Add-KeithQuestionEntry -Bucket $qBucket -Domain $m.D -EmployeeKey $singleEmail -EmployeeEmail $singleEmail -Category $m.Cat -Code "record.$($m.P)" -Label $m.Lbl -Value (Get-KeithPropVal $Record $m.P)
            }
        }

        if ($hrData) {
            $hrMappings = @(
                @{ P='firstName';                        D='m365';     Cat='Identity';   Lbl='HR Q: First Name' },
                @{ P='middleName';                       D='m365';     Cat='Identity';   Lbl='HR Q: Middle Name' },
                @{ P='lastName';                         D='m365';     Cat='Identity';   Lbl='HR Q: Last Name' },
                @{ P='professionalTitle';                D='m365';     Cat='Directory';  Lbl='HR Q: Professional Title' },
                @{ P='proposedEmail';                    D='m365';     Cat='Identity';   Lbl='HR Q: Proposed Email' },
                @{ P='isPrimaryEmailAvailable';          D='m365';     Cat='Identity';   Lbl='HR Q: Primary Email Available' },
                @{ P='emailCollisionNote';               D='m365';     Cat='Identity';   Lbl='HR Q: Email Collision Note' },
                @{ P='certifications';                   D='m365';     Cat='Directory';  Lbl='HR Q: Certifications / Licenses (AD Fax)' },
                @{ P='certificationCustomText';          D='m365';     Cat='Directory';  Lbl='HR Q: Custom Certification Text' },
                @{ P='department';                       D='m365';     Cat='Directory';  Lbl='HR Q: Department' },
                @{ P='supervisorName';                   D='m365';     Cat='Directory';  Lbl='HR Q: Supervisor Name' },
                @{ P='supervisorAlias';                  D='m365';     Cat='Directory';  Lbl='HR Q: Supervisor Alias' },
                @{ P='supervisorEmail';                  D='m365';     Cat='Directory';  Lbl='HR Q: Supervisor Email' },
                @{ P='supervisorIsOther';                D='m365';     Cat='Directory';  Lbl='HR Q: Supervisor Is Other' },
                @{ P='supervisorOtherText';              D='m365';     Cat='Directory';  Lbl='HR Q: Supervisor (Other Text)' },
                @{ P='m365Groups';                       D='m365';     Cat='Groups';     Lbl='HR Q: Microsoft 365 Groups' },
                @{ P='m365GroupOtherText';               D='m365';     Cat='Groups';     Lbl='HR Q: M365 Groups (Other Text)' },
                @{ P='distributionLists';                D='m365';     Cat='Groups';     Lbl='HR Q: Distribution Lists' },
                @{ P='employmentType';                   D='non_m365'; Cat='HR';         Lbl='HR Q: Employment Type' },
                @{ P='orientationMode';                  D='non_m365'; Cat='HR';         Lbl='HR Q: Orientation Mode' },
                @{ P='transitionNotes';                  D='non_m365'; Cat='HR';         Lbl='HR Q: Transition Notes' },
                @{ P='startDate';                        D='non_m365'; Cat='HR';         Lbl='HR Q: Start Date' },
                @{ P='location';                         D='non_m365'; Cat='Facilities'; Lbl='HR Q: Office Location' },
                @{ P='locationOtherText';                D='non_m365'; Cat='Facilities'; Lbl='HR Q: Office Location (Other)' },
                @{ P='remoteLocation';                   D='non_m365'; Cat='Facilities'; Lbl='HR Q: Remote Work Location' },
                @{ P='remoteLocationOtherText';          D='non_m365'; Cat='Facilities'; Lbl='HR Q: Remote Work Location (Other)' },
                @{ P='fieldCrew';                        D='non_m365'; Cat='Operations'; Lbl='HR Q: Field Crew Member' },
                @{ P='personalEmail';                    D='non_m365'; Cat='HR';         Lbl='HR Q: Personal Email Address' },
                @{ P='officeFob';                        D='non_m365'; Cat='Facilities'; Lbl='HR Q: Office Fob Required' },
                @{ P='officeKeys';                       D='non_m365'; Cat='Facilities'; Lbl='HR Q: Physical Office Keys' },
                @{ P='officeKeysOtherText';              D='non_m365'; Cat='Facilities'; Lbl='HR Q: Physical Office Keys (Other)' },
                @{ P='provideComputer';                  D='non_m365'; Cat='Hardware';   Lbl='HR Q: Provide Computer / Laptop' },
                @{ P='provideComputerOtherText';         D='non_m365'; Cat='Hardware';   Lbl='HR Q: Computer Requirements / Other' },
                @{ P='provideRemoteWorkstation';         D='non_m365'; Cat='Hardware';   Lbl='HR Q: Provide Remote Workstation Setup' },
                @{ P='provideRemoteWorkstationOtherText';D='non_m365'; Cat='Hardware';   Lbl='HR Q: Remote Workstation Details' },
                @{ P='shippingAddress';                  D='non_m365'; Cat='Shipping';   Lbl='HR Q: Equipment Shipping Address' },
                @{ P='otherEquipment';                   D='non_m365'; Cat='Equipment';  Lbl='HR Q: Other Equipment (Phone / Tablet / Hot Spot)' },
                @{ P='otherEquipmentText';               D='non_m365'; Cat='Equipment';  Lbl='HR Q: Other Equipment Details' },
                @{ P='installMobileApps';                D='non_m365'; Cat='Mobile';     Lbl='HR Q: Install Mobile Apps on Personal Phone' },
                @{ P='excludeFromKnowBe4';               D='non_m365'; Cat='Training';   Lbl='HR Q: Exclude from KnowBe4' },
                @{ P='requestedDrives';                  D='non_m365'; Cat='Drives';     Lbl='HR Q: Requested Network Drives (A:-Y:)' },
                @{ P='noAdditionalDriveAccess';          D='non_m365'; Cat='Drives';     Lbl='HR Q: No Additional Network Drive Access' },
                @{ P='restrictedDrivesConfirmed';        D='non_m365'; Cat='Drives';     Lbl='HR Q: Restricted Drives Leadership Approval Confirmed' },
                @{ P='itDriveApprovalConfirmed';         D='non_m365'; Cat='Drives';     Lbl='HR Q: IT Drive Approval Confirmed' },
                @{ P='driveAccessApprovalNote';          D='non_m365'; Cat='Drives';     Lbl='HR Q: Drive Access Approval Note' },
                @{ P='notes';                            D='non_m365'; Cat='HR';         Lbl='HR Q: Additional Onboarding Notes' }
            )
            foreach ($m in $hrMappings) {
                [void]$handled.Add("hrData.$($m.P)")
                if (Test-KeithHasProp $hrData $m.P) {
                    Add-KeithQuestionEntry -Bucket $qBucket -Domain $m.D -EmployeeKey $singleEmail -EmployeeEmail $singleEmail -Category $m.Cat -Code "hrData.$($m.P)" -Label $m.Lbl -Value (Get-KeithPropVal $hrData $m.P)
                }
            }
            Expand-KeithDynamicLeafQuestions -Node $hrData -Prefix 'hrData' -Bucket $qBucket -HandledCodes $handled -EmployeeKey $singleEmail -EmployeeEmail $singleEmail
        }

        if ($itData) {
            $itMappings = @(
                @{ P='alias';                    D='m365';     Cat='Identity';   Lbl='IT Q: Assigned Alias' },
                @{ P='email';                    D='m365';     Cat='Identity';   Lbl='IT Q: Assigned Email (UPN)' },
                @{ P='aliasFallbackUsed';        D='m365';     Cat='Identity';   Lbl='IT Q: Alias Fallback Rule Used' },
                @{ P='aliasCollisionReason';     D='m365';     Cat='Identity';   Lbl='IT Q: Alias Collision Reason' },
                @{ P='tempPassword';             D='m365';     Cat='Security';   Lbl='IT Q: Temporary Initial Password' },
                @{ P='licenseBundle';            D='m365';     Cat='Licensing';  Lbl='IT Q: M365 License Bundle' },
                @{ P='licenseOutOfStock';        D='m365';     Cat='Licensing';  Lbl='IT Q: License Out of Stock' },
                @{ P='forceDqLicensePurchase';   D='m365';     Cat='Licensing';  Lbl='IT Q: Force DynamicQuest License Purchase' },
                @{ P='teamsPhoneNumber';         D='m365';     Cat='TeamsPhone'; Lbl='IT Q: Assigned Teams Phone Number' },
                @{ P='targetOu';                 D='m365';     Cat='Directory';  Lbl='IT Q: Target Active Directory OU' },
                @{ P='addToNoMfaGroup';          D='m365';     Cat='Security';   Lbl='IT Q: Hold in No-MFA PC Staging Group' },
                @{ P='executionMode';            D='m365';     Cat='Execution';  Lbl='IT Q: Execution Mode' },
                @{ P='scheduledTime';            D='m365';     Cat='Execution';  Lbl='IT Q: Scheduled Execution Time' },
                @{ P='includeAllSiteStaff';      D='m365';     Cat='Groups';     Lbl='IT Q: Include All Site Staff Distribution' },
                @{ P='cellPhone';                D='non_m365'; Cat='Mobile';     Lbl='IT Q: Cell Phone Number' },
                @{ P='mobileDevices';            D='non_m365'; Cat='Mobile';     Lbl='IT Q: Assigned Mobile Device Assets' },
                @{ P='driveAccessGroups';        D='non_m365'; Cat='Drives';     Lbl='IT Q: Approved Network Drive AD Groups' },
                @{ P='noAdditionalDriveAccess';  D='non_m365'; Cat='Drives';     Lbl='IT Q: Confirmed No Additional Drive Access' },
                @{ P='driveAccessApprovalNote';  D='non_m365'; Cat='Drives';     Lbl='IT Q: Drive Access Approval Note' }
            )
            foreach ($m in $itMappings) {
                [void]$handled.Add("itData.$($m.P)")
                if (Test-KeithHasProp $itData $m.P) {
                    Add-KeithQuestionEntry -Bucket $qBucket -Domain $m.D -EmployeeKey $singleEmail -EmployeeEmail $singleEmail -Category $m.Cat -Code "itData.$($m.P)" -Label $m.Lbl -Value (Get-KeithPropVal $itData $m.P)
                }
            }
            Expand-KeithDynamicLeafQuestions -Node $itData -Prefix 'itData' -Bucket $qBucket -HandledCodes $handled -EmployeeKey $singleEmail -EmployeeEmail $singleEmail
        }

        if ($payloadObj) {
            if (Test-KeithHasProp $payloadObj 'changes') {
                $chg = Get-KeithPropVal $payloadObj 'changes'
                Expand-KeithDynamicLeafQuestions -Node $chg -Prefix 'changes' -Bucket $qBucket -HandledCodes $handled -EmployeeKey $singleEmail -EmployeeEmail $singleEmail
            }
            foreach ($pk in @('effectiveDate','signatureNotes','notes','autoReplyMessage','setAutoReply','scheduledStartUtc','scheduledReturnAt','executionMode')) {
                if (Test-KeithHasProp $payloadObj $pk) {
                    $dom = if ($pk -match 'autoReply|signature|scheduledStart|scheduledReturn|executionMode') { 'm365' } else { 'non_m365' }
                    Add-KeithQuestionEntry -Bucket $qBucket -Domain $dom -EmployeeKey $singleEmail -EmployeeEmail $singleEmail -Category 'LifecyclePayload' -Code "payload.$pk" -Label "Lifecycle Q: $pk" -Value (Get-KeithPropVal $payloadObj $pk)
                }
            }
        }

        foreach ($metaSkip in @('handoffId','jobId','workflowType','isDryRun','createdAt','updatedAt','completedAt','submittedByName','submittedByEmail','executedByName','executedByEmail','status','provisioningStatus','batchMode','batchCount','itDataHubStatus','itDataHubDetail')) {
            [void]$handled.Add($metaSkip)
        }
        Expand-KeithDynamicLeafQuestions -Node $Record -Prefix 'record' -Bucket $qBucket -HandledCodes $handled -EmployeeKey $singleEmail -EmployeeEmail $singleEmail

        if ($wfType -eq 'ActivateMFA') {
            Add-KeithQuestionEntry -Bucket $qBucket -Domain 'm365'     -EmployeeKey $singleEmail -EmployeeEmail $singleEmail -Category 'Security' -Code 'nomfa.mfaActivated'    -Label 'Removed from No-MFA Group & MFA Enforced' -Value 'Yes'
            Add-KeithQuestionEntry -Bucket $qBucket -Domain 'non_m365' -EmployeeKey $singleEmail -EmployeeEmail $singleEmail -Category 'Hardware' -Code 'nomfa.pcSetupComplete' -Label 'Internal IT PC Staging Setup Completed'   -Value 'Yes'
        }

        $tx = $Connection.BeginTransaction()
        $emailsForLiveDriveCheck = New-Object 'System.Collections.Generic.List[string]'
        try {
            $evSql = @"
IF EXISTS (SELECT 1 FROM [core].[LifecycleEvents] WHERE [HandoffId] = @HandoffId)
BEGIN
    UPDATE [core].[LifecycleEvents]
    SET [WorkflowType]=@WorkflowType,[ActionType]=@ActionType,[Status]=@Status,[ProvisioningStatus]=@ProvisioningStatus,
        [IsDryRun]=@IsDryRun,[BatchMode]=@BatchMode,[BatchCount]=@BatchCount,[EmployeeEmail]=@EmployeeEmail,
        [EmployeeAlias]=@EmployeeAlias,[EmployeeName]=@EmployeeName,[SubmittedByName]=@SubmittedByName,
        [SubmittedByEmail]=@SubmittedByEmail,[ExecutedByName]=@ExecutedByName,[ExecutedByEmail]=@ExecutedByEmail,
        [EffectiveDate]=@EffectiveDate,[UpdatedAtUtc]=@UpdatedAtUtc,[CompletedAtUtc]=@CompletedAtUtc,[RawPayloadJson]=@RawPayloadJson
    WHERE [HandoffId] = @HandoffId;
END
ELSE
BEGIN
    INSERT INTO [core].[LifecycleEvents] (
        [HandoffId],[WorkflowType],[ActionType],[Status],[ProvisioningStatus],[IsDryRun],
        [BatchMode],[BatchCount],[EmployeeEmail],[EmployeeAlias],[EmployeeName],
        [SubmittedByName],[SubmittedByEmail],[ExecutedByName],[ExecutedByEmail],
        [EffectiveDate],[CreatedAtUtc],[UpdatedAtUtc],[CompletedAtUtc],[RawPayloadJson]
    ) VALUES (
        @HandoffId,@WorkflowType,@ActionType,@Status,@ProvisioningStatus,@IsDryRun,
        @BatchMode,@BatchCount,@EmployeeEmail,@EmployeeAlias,@EmployeeName,
        @SubmittedByName,@SubmittedByEmail,@ExecutedByName,@ExecutedByEmail,
        @EffectiveDate,@CreatedAtUtc,@UpdatedAtUtc,@CompletedAtUtc,@RawPayloadJson
    );
END
"@
            $evCmd = $Connection.CreateCommand(); $evCmd.Transaction = $tx; $evCmd.CommandText = $evSql
            Set-KeithSqlParam $evCmd '@HandoffId'          $handoffId                                       128
            Set-KeithSqlParam $evCmd '@WorkflowType'       $wfType                                          64
            Set-KeithSqlParam $evCmd '@ActionType'         $actionType                                      64
            Set-KeithSqlParam $evCmd '@Status'             $status                                          64
            Set-KeithSqlParam $evCmd '@ProvisioningStatus' $provStatus                                      64
            Set-KeithSqlParam $evCmd '@IsDryRun'           $isDryRun
            Set-KeithSqlParam $evCmd '@BatchMode'          $batchMode
            Set-KeithSqlParam $evCmd '@BatchCount'         $batchCount
            Set-KeithSqlParam $evCmd '@EmployeeEmail'      $rawEmail                                        320
            Set-KeithSqlParam $evCmd '@EmployeeAlias'      $empAlias                                        128
            Set-KeithSqlParam $evCmd '@EmployeeName'       $empName                                         256
            Set-KeithSqlParam $evCmd '@SubmittedByName'    (Get-KeithPropVal $Record 'submittedByName')     256
            Set-KeithSqlParam $evCmd '@SubmittedByEmail'   (Get-KeithPropVal $Record 'submittedByEmail')    320
            Set-KeithSqlParam $evCmd '@ExecutedByName'     (Get-KeithPropVal $Record 'executedByName')      256
            Set-KeithSqlParam $evCmd '@ExecutedByEmail'    (Get-KeithPropVal $Record 'executedByEmail')     320
            Set-KeithSqlParam $evCmd '@EffectiveDate'      $effDate                                         32
            Set-KeithSqlParam $evCmd '@CreatedAtUtc'       $createdAtUtc
            Set-KeithSqlParam $evCmd '@UpdatedAtUtc'       $updatedAtUtc
            Set-KeithSqlParam $evCmd '@CompletedAtUtc'     $completedUtc
            Set-KeithSqlParam $evCmd '@RawPayloadJson'     $rawCloneJson
            [void]$evCmd.ExecuteNonQuery()

            foreach ($q in $qBucket.Values) {
                $tbl = if ($q.Domain -eq 'm365') { '[m365].[EventQuestions]' } else { '[non_m365].[EventQuestions]' }
                $qSql = @"
IF EXISTS (SELECT 1 FROM $tbl WHERE [HandoffId] = @HandoffId AND [EmployeeKey] = @EmpKey AND [QuestionCode] = @Code)
    UPDATE $tbl SET [AnswerText] = @Ans, [QuestionLabel] = @Lbl, [Category] = @Cat, [EmployeeEmail] = @Email, [CapturedAtUtc] = SYSUTCDATETIME()
    WHERE [HandoffId] = @HandoffId AND [EmployeeKey] = @EmpKey AND [QuestionCode] = @Code;
ELSE
    INSERT INTO $tbl ([HandoffId],[WorkflowType],[EmployeeKey],[EmployeeEmail],[Category],[QuestionCode],[QuestionLabel],[AnswerText])
    VALUES (@HandoffId,@Wf,@EmpKey,@Email,@Cat,@Code,@Lbl,@Ans);
"@
                $qCmd = $Connection.CreateCommand(); $qCmd.Transaction = $tx; $qCmd.CommandText = $qSql
                Set-KeithSqlParam $qCmd '@HandoffId' $handoffId       128
                Set-KeithSqlParam $qCmd '@Wf'        $wfType          64
                Set-KeithSqlParam $qCmd '@EmpKey'    $q.EmployeeKey   256
                Set-KeithSqlParam $qCmd '@Email'     $q.EmployeeEmail 256
                Set-KeithSqlParam $qCmd '@Cat'       $q.Category      64
                Set-KeithSqlParam $qCmd '@Code'      $q.QuestionCode  128
                Set-KeithSqlParam $qCmd '@Lbl'       $q.QuestionLabel 256
                Set-KeithSqlParam $qCmd '@Ans'       $q.AnswerText
                [void]$qCmd.ExecuteNonQuery()
            }

            $changesArr = @(Get-KeithPropVal $Record 'changesApplied')
            if ($changesArr.Count -gt 0) {
                $delAud = $Connection.CreateCommand(); $delAud.Transaction = $tx
                $delAud.CommandText = "DELETE FROM [m365].[AttributeAudit] WHERE [HandoffId] = @H;"
                Set-KeithSqlParam $delAud '@H' $handoffId 128
                [void]$delAud.ExecuteNonQuery()

                $verifStr = ((@(Get-KeithPropVal $Record 'verificationResults')) -join '; ')
                foreach ($cr in $changesArr) {
                    if ($null -eq $cr) { continue }
                    $audEmail = if (Get-KeithPropVal $cr 'email') { [string](Get-KeithPropVal $cr 'email') }
                                elseif ($singleEmail) { $singleEmail }
                                else { $rawEmail }
                    $audField = if (Get-KeithPropVal $cr 'field') { [string](Get-KeithPropVal $cr 'field') } else { 'Attribute' }
                    $insAud = $Connection.CreateCommand(); $insAud.Transaction = $tx
                    $insAud.CommandText = @"
INSERT INTO [m365].[AttributeAudit] ([HandoffId],[WorkflowType],[EmployeeEmail],[AttributeName],[BeforeValue],[AfterValue],[VerificationSummary])
VALUES (@H,@Wf,@Em,@Attr,@Bef,@Aft,@Ver);
"@
                    Set-KeithSqlParam $insAud '@H'    $handoffId 128
                    Set-KeithSqlParam $insAud '@Wf'   $wfType    64
                    Set-KeithSqlParam $insAud '@Em'   $audEmail  256
                    Set-KeithSqlParam $insAud '@Attr' $audField  128
                    Set-KeithSqlParam $insAud '@Bef'  ([string](Get-KeithPropVal $cr 'before'))
                    Set-KeithSqlParam $insAud '@Aft'  ([string](Get-KeithPropVal $cr 'after'))
                    Set-KeithSqlParam $insAud '@Ver'  $verifStr  512
                    [void]$insAud.ExecuteNonQuery()
                }
            }

            $isCompletedLive = (-not $isDryRun) -and ($status -in @('Completed', 'CompletedWithWarnings') -or ($wfType -eq 'Onboarding' -and $singleEmail -and (Get-KeithPropVal $Record 'previousStartDate')))
            if ($isCompletedLive) {
                $targetEmails = New-Object 'System.Collections.Generic.List[string]'
                if ($payloadObj -and (Get-KeithPropVal $payloadObj 'employees')) {
                    foreach ($empItem in @(Get-KeithPropVal $payloadObj 'employees')) {
                        $eStr = [string](Get-KeithPropVal $empItem 'email')
                        if ($eStr -match '@') { $targetEmails.Add($eStr.Trim().ToLowerInvariant()) }
                    }
                }
                if ($targetEmails.Count -eq 0 -and $rawEmail) {
                    foreach ($part in ($rawEmail -split ',')) {
                        $trimmed = $part.Trim().ToLowerInvariant()
                        if ($trimmed -match '@') { $targetEmails.Add($trimmed) }
                    }
                }

                $adLoaded = $false
                try { if (Get-Module -ListAvailable -Name ActiveDirectory) { Import-Module ActiveDirectory -ErrorAction SilentlyContinue; $adLoaded = $true } } catch {}

                foreach ($tEmail in ($targetEmails | Select-Object -Unique)) {
                    $emailsForLiveDriveCheck.Add($tEmail)
                    if (-not $batchMode) {
                        $mobArr = @()
                        if ($itData -and (Get-KeithPropVal $itData 'mobileDevices')) { $mobArr = @(Get-KeithPropVal $itData 'mobileDevices') }
                        elseif (Get-KeithPropVal $Record 'mobileDevices') { $mobArr = @(Get-KeithPropVal $Record 'mobileDevices') }
                        if ($mobArr.Count -gt 0) {
                            $dm = $Connection.CreateCommand(); $dm.Transaction = $tx
                            $dm.CommandText = "DELETE FROM [non_m365].[MobileAssets] WHERE [HandoffId] = @H AND [EmployeeEmail] = @E;"
                            Set-KeithSqlParam $dm '@H' $handoffId 128; Set-KeithSqlParam $dm '@E' $tEmail 256
                            [void]$dm.ExecuteNonQuery()
                            foreach ($md in $mobArr) {
                                if (-not $md) { continue }
                                $im = $Connection.CreateCommand(); $im.Transaction = $tx
                                $im.CommandText = @"
INSERT INTO [non_m365].[MobileAssets] ([HandoffId],[EmployeeEmail],[DeviceType],[PhoneNumber],[SimNumber],[Imei],[Manufacturer],[Model])
VALUES (@H,@E,@Dt,@Ph,@Sim,@Im,@Mf,@Mo);
"@
                                Set-KeithSqlParam $im '@H'   $handoffId 128
                                Set-KeithSqlParam $im '@E'   $tEmail    256
                                Set-KeithSqlParam $im '@Dt'  (Get-KeithPropVal $md 'deviceType')   32
                                Set-KeithSqlParam $im '@Ph'  (Get-KeithPropVal $md 'phoneNumber')  64
                                Set-KeithSqlParam $im '@Sim' (Get-KeithPropVal $md 'simNumber')    128
                                Set-KeithSqlParam $im '@Im'  (Get-KeithPropVal $md 'imei')         128
                                Set-KeithSqlParam $im '@Mf'  (Get-KeithPropVal $md 'manufacturer') 128
                                Set-KeithSqlParam $im '@Mo'  (Get-KeithPropVal $md 'model')        128
                                [void]$im.ExecuteNonQuery()
                            }
                        }
                    }

                    $adU = $null; $adMgrName = $null; $adMgrEmail = $null; $adMgrAlias = $null
                    if ($adLoaded -and $wfType -ne 'Offboarding') {
                        try {
                            $adU = Get-ADUser -Filter "UserPrincipalName -eq '$tEmail' -or mail -eq '$tEmail'" -Properties DisplayName,GivenName,Surname,MiddleName,Title,Department,PhysicalDeliveryOfficeName,Manager,Fax,DistinguishedName,Enabled,SamAccountName -ErrorAction SilentlyContinue | Select-Object -First 1
                            if ($adU -and $adU.Manager) {
                                $mObj = Get-ADUser -Identity $adU.Manager -Properties DisplayName,mail,UserPrincipalName,SamAccountName -ErrorAction SilentlyContinue
                                if ($mObj) {
                                    $adMgrName  = [string]$mObj.DisplayName
                                    $adMgrEmail = if ($mObj.mail) { ([string]$mObj.mail).ToLowerInvariant() } else { ([string]$mObj.UserPrincipalName).ToLowerInvariant() }
                                    $adMgrAlias = [string]$mObj.SamAccountName
                                }
                            }
                        } catch {}
                    }

                    $lifeStat = switch ($wfType) {
                        'Offboarding' { 'Terminated' }
                        'TempLeave'   { if ((Get-KeithPropVal $Record 'leaveAction') -eq 'Activate') { 'OnLeave' } else { 'Active' } }
                        default       { 'Active' }
                    }

                    $beforeSnap = Get-KeithPropVal $Record 'beforeSnapshot'
                    $afterSnap  = Get-KeithPropVal $Record 'afterSnapshot'
                    $prevEm     = if (-not $batchMode -and $beforeSnap -and (Get-KeithPropVal $beforeSnap 'email')) { [string](Get-KeithPropVal $beforeSnap 'email') } else { '' }

                    $dispName = if ($adU -and $adU.DisplayName) { [string]$adU.DisplayName }
                                elseif (-not $batchMode -and $afterSnap -and (Get-KeithPropVal $afterSnap 'displayName')) { [string](Get-KeithPropVal $afterSnap 'displayName') }
                                elseif (-not $batchMode -and $empName) { $empName }
                                else { $null }

                    $valTitle = if ($adU -and $adU.Title) { [string]$adU.Title }
                                elseif (-not $batchMode -and $afterSnap -and (Get-KeithPropVal $afterSnap 'title')) { [string](Get-KeithPropVal $afterSnap 'title') }
                                elseif (-not $batchMode -and (Get-KeithPropVal $Record 'title')) { [string](Get-KeithPropVal $Record 'title') }
                                else { $null }

                    $valDept  = if ($adU -and $adU.Department) { [string]$adU.Department }
                                elseif (-not $batchMode -and $afterSnap -and (Get-KeithPropVal $afterSnap 'department')) { [string](Get-KeithPropVal $afterSnap 'department') }
                                elseif (-not $batchMode -and (Get-KeithPropVal $Record 'department')) { [string](Get-KeithPropVal $Record 'department') }
                                else { $null }

                    $recLoc   = [string](Get-KeithPropVal $Record 'location')
                    if ($recLoc -in @('AD & Entra Hybrid','Cloud Only','Multiple')) { $recLoc = '' }
                    $valLoc   = if ($adU -and $adU.PhysicalDeliveryOfficeName) { [string]$adU.PhysicalDeliveryOfficeName }
                                elseif (-not $batchMode -and $afterSnap -and (Get-KeithPropVal $afterSnap 'office')) { [string](Get-KeithPropVal $afterSnap 'office') }
                                elseif (-not $batchMode -and $recLoc) { $recLoc }
                                else { $null }

                    $certsVal = if ($adU) { Get-KeithSanitizedCertText ([string]$adU.Fax) }
                                elseif ($hrData -and (Get-KeithPropVal $hrData 'certifications')) { ((@(Get-KeithPropVal $hrData 'certifications')) -join ', ') }
                                else { $null }
                    $clearCerts = ($wfType -eq 'ProfileChange' -and $adU -and [string]::IsNullOrWhiteSpace([string]$adU.Fax) -and ((@(Get-KeithPropVal $Record 'changeTypes')) -contains 'Licenses'))

                    $licBundle = if ($itData -and (Get-KeithPropVal $itData 'licenseBundle')) { [string](Get-KeithPropVal $itData 'licenseBundle') } else { $null }
                    $licFmt    = Format-KeithSqlLicenseTier $licBundle

                    $inNoMfa = $null; $mfaEn = $null
                    if ($wfType -eq 'ActivateMFA') {
                        $inNoMfa = $false; $mfaEn = 'Yes'
                    } elseif ($itData -and (Test-KeithHasProp $itData 'addToNoMfaGroup')) {
                        $inNoMfa = [bool](Get-KeithPropVal $itData 'addToNoMfaGroup')
                        $mfaEn   = if ($inNoMfa) { 'No' } else { 'Yes' }
                    }

                    $tPhone  = if ($itData -and (Get-KeithPropVal $itData 'teamsPhoneNumber')) { [string](Get-KeithPropVal $itData 'teamsPhoneNumber') } else { $null }
                    $pSys    = if ($wfType -eq 'Offboarding') { 'Off' } elseif ($tPhone -or $licBundle -eq 'StandardAndPhone') { 'On' } else { $null }
                    $audConf = if ($wfType -eq 'Offboarding') { 'Off' } elseif ($pSys -eq 'On') { 'On' } else { $null }

                    $m365State = @{
                        EmployeeEmail             = $tEmail
                        PreviousEmail             = $prevEm
                        Alias                     = if ($adU) { [string]$adU.SamAccountName } elseif (-not $batchMode) { $empAlias } else { $null }
                        AliasFallbackUsed         = if ($itData -and (Test-KeithHasProp $itData 'aliasFallbackUsed')) { [bool](Get-KeithPropVal $itData 'aliasFallbackUsed') } else { $null }
                        EmailCollisionNote        = if (-not $batchMode) { Get-KeithPropVal $Record 'emailCollisionNote' } else { $null }
                        AccountMode               = if ($adU) { 'Hybrid' } else { $null }
                        LifecycleStatus           = $lifeStat
                        DisplayName               = $dispName
                        FirstName                 = if ($adU) { [string]$adU.GivenName } elseif ($hrData) { Get-KeithPropVal $hrData 'firstName' } else { $null }
                        MiddleName                = if ($adU) { [string]$adU.MiddleName } elseif ($hrData) { Get-KeithPropVal $hrData 'middleName' } else { $null }
                        LastName                  = if ($adU) { [string]$adU.Surname } elseif ($hrData) { Get-KeithPropVal $hrData 'lastName' } else { $null }
                        Title                     = $valTitle
                        LicensesCerts             = $certsVal
                        ClearLicensesCerts        = $clearCerts
                        Department                = $valDept
                        OfficeLocation            = $valLoc
                        ManagerName               = if ($adMgrName) { $adMgrName } elseif ($hrData) { Get-KeithPropVal $hrData 'supervisorName' } else { $null }
                        ManagerEmail              = if ($adMgrEmail) { $adMgrEmail } elseif ($hrData) { Get-KeithPropVal $hrData 'supervisorEmail' } else { $null }
                        ManagerAlias              = if ($adMgrAlias) { $adMgrAlias } elseif ($hrData) { Get-KeithPropVal $hrData 'supervisorAlias' } else { $null }
                        TargetOu                  = if ($itData) { Get-KeithPropVal $itData 'targetOu' } else { $null }
                        LicenseBundle             = $licBundle
                        LicenseTierFormatted      = $licFmt
                        LicenseOutOfStock         = if ($itData -and (Test-KeithHasProp $itData 'licenseOutOfStock')) { [bool](Get-KeithPropVal $itData 'licenseOutOfStock') } else { $null }
                        ForceDqLicensePurchase    = if ($itData -and (Test-KeithHasProp $itData 'forceDqLicensePurchase')) { [bool](Get-KeithPropVal $itData 'forceDqLicensePurchase') } else { $null }
                        LicenseAssignedDate       = if ($wfType -eq 'Onboarding' -and $status -in @('Completed','CompletedWithWarnings')) { $updatedAtUtc.ToString('yyyy-MM-dd') } else { $null }
                        MfaEnabled                = $mfaEn
                        InNoMfaStagingGroup       = $inNoMfa
                        TeamsPhoneNumber          = $tPhone
                        PhoneSystems              = $pSys
                        AudioConferencing         = $audConf
                        TeamsE911Location         = $valLoc
                        M365GroupsJson            = if ($hrData -and (Get-KeithPropVal $hrData 'm365Groups')) { ConvertTo-Json -InputObject @((Get-KeithPropVal $hrData 'm365Groups')) -Compress } else { $null }
                        DistributionListsJson     = if ($hrData -and (Get-KeithPropVal $hrData 'distributionLists')) { ConvertTo-Json -InputObject @((Get-KeithPropVal $hrData 'distributionLists')) -Compress } else { $null }
                        IncludeAllSiteStaff       = if ($itData -and (Test-KeithHasProp $itData 'includeAllSiteStaff')) { [bool](Get-KeithPropVal $itData 'includeAllSiteStaff') } else { $null }
                        KeithEngageStatus         = Get-KeithPropVal $Record 'keithEngageStatus'
                        CalendarInviteStatus      = Get-KeithPropVal $Record 'calendarStatus'
                        CalendarEventId           = Get-KeithPropVal $Record 'calendarEventId'
                        CalendarStart             = Get-KeithPropVal $Record 'calendarStart'
                        CalendarEnd               = Get-KeithPropVal $Record 'calendarEnd'
                        OffboardMailboxAction     = Get-KeithPropVal $Record 'offboardAction'
                        OffboardForwardTo         = Get-KeithPropVal $Record 'offboardForwardTo'
                        OffboardDelegatesJson     = if (Get-KeithPropVal $Record 'offboardDelegates') { ConvertTo-Json -InputObject @((Get-KeithPropVal $Record 'offboardDelegates')) -Compress } else { $null }
                        OffboardAutoReplyEnabled  = if (Get-KeithPropVal $Record 'offboardAutoReplyHtml') { $true } else { $null }
                        OffboardReplyContactEmail = $null
                        SignatureNotes            = if ($payloadObj) { Get-KeithPropVal $payloadObj 'signatureNotes' } else { $null }
                        LastHandoffId             = $handoffId
                    }

                    $nonState = @{
                        DisplayName               = $dispName
                        LifecycleStatus           = $lifeStat
                        EmploymentType            = if (-not $batchMode) { $(if (Get-KeithPropVal $Record 'employmentType') { Get-KeithPropVal $Record 'employmentType' } elseif ($hrData) { Get-KeithPropVal $hrData 'employmentType' } else { $null }) } else { $null }
                        OrientationMode           = if (-not $batchMode) { $(if (Get-KeithPropVal $Record 'orientationMode') { Get-KeithPropVal $Record 'orientationMode' } elseif ($hrData) { Get-KeithPropVal $hrData 'orientationMode' } else { $null }) } else { $null }
                        StartDate                 = if (-not $batchMode) { $(if (Get-KeithPropVal $Record 'startDate') { Get-KeithPropVal $Record 'startDate' } elseif ($hrData) { Get-KeithPropVal $hrData 'startDate' } else { $null }) } else { $null }
                        PreviousStartDate         = if (-not $batchMode) { Get-KeithPropVal $Record 'previousStartDate' } else { $null }
                        OfficeLocation            = $valLoc
                        RemoteWorkLocation        = if ($hrData) { Get-KeithPropVal $hrData 'remoteLocation' } else { $null }
                        IsFieldCrew               = if ($hrData) { Get-KeithPropVal $hrData 'fieldCrew' } else { $null }
                        PersonalEmail             = if ($hrData) { Get-KeithPropVal $hrData 'personalEmail' } else { $null }
                        OfficeFob                 = if ($hrData) { Get-KeithPropVal $hrData 'officeFob' } else { $null }
                        OfficeKeysJson            = if ($hrData -and (Get-KeithPropVal $hrData 'officeKeys')) { ConvertTo-Json -InputObject @((Get-KeithPropVal $hrData 'officeKeys')) -Compress } else { $null }
                        OfficeKeysOtherText       = if ($hrData) { Get-KeithPropVal $hrData 'officeKeysOtherText' } else { $null }
                        ProvideComputer           = if ($hrData) { Get-KeithPropVal $hrData 'provideComputer' } else { $null }
                        ProvideComputerDetails    = if ($hrData) { Get-KeithPropVal $hrData 'provideComputerOtherText' } else { $null }
                        PcAssigned                = $null
                        ProvideRemoteWorkstation  = if ($hrData) { Get-KeithPropVal $hrData 'provideRemoteWorkstation' } else { $null }
                        RemoteWorkstationDetails  = if ($hrData) { Get-KeithPropVal $hrData 'provideRemoteWorkstationOtherText' } else { $null }
                        ShippingAddress           = if ($hrData) { Get-KeithPropVal $hrData 'shippingAddress' } else { $null }
                        OtherEquipmentJson        = if ($hrData -and (Get-KeithPropVal $hrData 'otherEquipment')) { ConvertTo-Json -InputObject @((Get-KeithPropVal $hrData 'otherEquipment')) -Compress } else { $null }
                        OtherEquipmentDetails     = if ($hrData) { Get-KeithPropVal $hrData 'otherEquipmentText' } else { $null }
                        CellPhone                 = if ($itData) { Get-KeithPropVal $itData 'cellPhone' } else { $null }
                        InstallMobileApps         = if (-not $batchMode) { $(if (Get-KeithPropVal $Record 'installMobileApps') { Get-KeithPropVal $Record 'installMobileApps' } elseif ($hrData) { Get-KeithPropVal $hrData 'installMobileApps' } else { $null }) } else { $null }
                        MobileDevicesJson         = if ($itData -and (Get-KeithPropVal $itData 'mobileDevices')) { ConvertTo-Json -InputObject @((Get-KeithPropVal $itData 'mobileDevices')) -Depth 5 -Compress } else { $null }
                        ExcludeFromKnowBe4        = if ($hrData -and (Test-KeithHasProp $hrData 'excludeFromKnowBe4')) { [bool](Get-KeithPropVal $hrData 'excludeFromKnowBe4') } else { $null }
                        RequestedDrivesJson       = if ($hrData -and (Get-KeithPropVal $hrData 'requestedDrives')) { ConvertTo-Json -InputObject @((Get-KeithPropVal $hrData 'requestedDrives')) -Compress } else { $null }
                        ApprovedDriveGroupsJson   = $null
                        NoAdditionalDriveAccess   = if ($itData -and (Test-KeithHasProp $itData 'noAdditionalDriveAccess')) { [bool](Get-KeithPropVal $itData 'noAdditionalDriveAccess') } elseif ($hrData -and (Test-KeithHasProp $hrData 'noAdditionalDriveAccess')) { [bool](Get-KeithPropVal $hrData 'noAdditionalDriveAccess') } else { $null }
                        RestrictedDrivesConfirmed = if ($hrData -and (Test-KeithHasProp $hrData 'restrictedDrivesConfirmed')) { [bool](Get-KeithPropVal $hrData 'restrictedDrivesConfirmed') } else { $null }
                        ItDriveApprovalConfirmed  = if ($hrData -and (Test-KeithHasProp $hrData 'itDriveApprovalConfirmed')) { [bool](Get-KeithPropVal $hrData 'itDriveApprovalConfirmed') } else { $null }
                        DriveAccessApprovalNote   = if ($itData -and (Get-KeithPropVal $itData 'driveAccessApprovalNote')) { Get-KeithPropVal $itData 'driveAccessApprovalNote' } elseif ($hrData) { Get-KeithPropVal $hrData 'driveAccessApprovalNote' } else { $null }
                        OffboardBackupAction      = Get-KeithPropVal $Record 'offboardBackupAction'
                        TransitionNotes           = Get-KeithPropVal $Record 'transitionNotes'
                        HrNotes                   = if ($hrData) { Get-KeithPropVal $hrData 'notes' } elseif ($payloadObj) { Get-KeithPropVal $payloadObj 'notes' } else { $null }
                        LastHandoffId             = $handoffId
                    }

                    Upsert-KeithEmployeeStatesInSql -Conn $Connection -Tx $tx -M365 $m365State -NonM365 $nonState -MarkForImmediateFirebaseSync $true
                }
            }

            $tx.Commit()
        } catch {
            try { $tx.Rollback() } catch {}
            throw
        }

        # Live AD drive refresh after commit when DriveAccess or Onboarding completes
        if ($emailsForLiveDriveCheck.Count -gt 0 -and $wfType -in @('DriveAccess','Onboarding')) {
            foreach ($de in ($emailsForLiveDriveCheck | Select-Object -Unique)) {
                try { [void](Sync-KeithLiveAdDrivesToAzureSql -Connection $Connection -SingleEmail $de) } catch {}
            }
        }
    } finally {
        if ($ownConn -and $Connection) { $Connection.Close() }
    }
}

function Sync-KeithSubmissionsLedgerToAzureSql {
    param(
        [string]$SubmissionsPath = 'C:\PS\Logs\submissions.json',
        [string]$HandoffId = '',
        [switch]$ForceAll
    )
    if (-not (Test-Path -LiteralPath $SubmissionsPath -PathType Leaf)) { return 0 }
    $raw = [System.IO.File]::ReadAllText($SubmissionsPath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
    $parsed = $raw | ConvertFrom-Json
    $records = @($parsed | Where-Object { $null -ne $_ })

    $conn = Open-KeithAzureSqlConnection
    $syncedCount = 0
    try {
        $existingMap = @{}
        $cmd = $conn.CreateCommand()
        $cmd.CommandText = "SELECT [HandoffId], [UpdatedAtUtc], [Status], [IsDryRun] FROM [core].[LifecycleEvents];"
        $rdr = $cmd.ExecuteReader()
        while ($rdr.Read()) {
            $existingMap[[string]$rdr['HandoffId']] = [pscustomobject]@{
                UpdatedAtUtc = [datetime]$rdr['UpdatedAtUtc']
                Status       = [string]$rdr['Status']
                IsDryRun     = [bool]$rdr['IsDryRun']
            }
        }
        $rdr.Close()

        $ordered = @($records | Sort-Object {
            try { ([datetime]$_.createdAt).ToUniversalTime() } catch { [datetime]::MinValue }
        })

        $seenIds = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rec in $ordered) {
            $id = if ($rec.handoffId) { [string]$rec.handoffId } elseif ($rec.PSObject.Properties['jobId']) { [string]$rec.jobId } else { '' }
            if ([string]::IsNullOrWhiteSpace($id)) { continue }
            [void]$seenIds.Add($id)
            if ($HandoffId -and $id -ne $HandoffId) { continue }

            $needsSync = $true
            if (-not $ForceAll -and -not $HandoffId -and $existingMap.ContainsKey($id)) {
                $dbRow = $existingMap[$id]
                $recUpd = [datetime]::MinValue
                try { if ($rec.updatedAt) { $recUpd = ([datetime]$rec.updatedAt).ToUniversalTime() } } catch {}
                if ($dbRow.Status -eq [string]$rec.status -and [Math]::Abs(($recUpd - $dbRow.UpdatedAtUtc).TotalSeconds) -lt 2) {
                    $needsSync = $false
                }
            }

            if ($needsSync) {
                Sync-KeithSubmissionRecordToAzureSql -Record $rec -Connection $conn
                $syncedCount++
            }
        }

        if (-not $HandoffId) {
            foreach ($dbId in $existingMap.Keys) {
                if ($dbId -like 'MSFORMS-*') { continue }
                if ($existingMap[$dbId].IsDryRun -and (-not $seenIds.Contains($dbId))) {
                    $delCmd = $conn.CreateCommand()
                    $delCmd.CommandText = @"
DELETE FROM [m365].[EventQuestions]     WHERE [HandoffId] = @H;
DELETE FROM [non_m365].[EventQuestions] WHERE [HandoffId] = @H;
DELETE FROM [m365].[AttributeAudit]     WHERE [HandoffId] = @H;
DELETE FROM [core].[LifecycleEvents]    WHERE [HandoffId] = @H AND [IsDryRun] = 1;
"@
                    Set-KeithSqlParam $delCmd '@H' $dbId 128
                    [void]$delCmd.ExecuteNonQuery()
                }
            }
        }
    } finally {
        $conn.Close()
    }
    return $syncedCount
}