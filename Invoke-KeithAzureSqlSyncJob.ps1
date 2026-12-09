param(
    [string]$HandoffId = '',
    [switch]$ScanLedger,
    [switch]$ReconcileFirebase
)
$ErrorActionPreference = 'Stop'
$logPath = 'C:\PS\Logs\azuresql-sync.log'

function Write-AzSyncLog([string]$Msg) {
    $line = "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] $Msg"
    try { Add-Content -LiteralPath $logPath -Value $line -Encoding UTF8 } catch {}
}

$mutex = New-Object System.Threading.Mutex($false, 'Global\KeithAzureSqlLedgerSyncMutex')
$locked = $false
try {
    try { $locked = $mutex.WaitOne(30000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
    if (-not $locked) {
        Write-AzSyncLog "WARN: Timed out waiting for Global\KeithAzureSqlLedgerSyncMutex."
        exit 0
    }

    . 'C:\PS\Keith-LifecycleAzureSql.ps1'

    if ($HandoffId) {
        $cnt = Sync-KeithSubmissionsLedgerToAzureSql -HandoffId $HandoffId
        Write-AzSyncLog "Synced HandoffId=$HandoffId to Azure SQL (rows=$cnt)."
    } elseif ($ScanLedger) {
        $cnt = Sync-KeithSubmissionsLedgerToAzureSql
        if ($cnt -gt 0) { Write-AzSyncLog "Ledger scan synced $cnt new/updated submission(s) to Azure SQL." }
    }

    if ($ReconcileFirebase -and (Test-Path -LiteralPath 'C:\PS\Invoke-KeithAzureFirebaseReconciler.ps1' -PathType Leaf)) {
        & 'C:\PS\Invoke-KeithAzureFirebaseReconciler.ps1' -TriggerSource $(if ($HandoffId) { "Hook:$HandoffId" } else { 'Hook:LedgerScan' }) | Out-Null
    }
} catch {
    Write-AzSyncLog "ERROR (HandoffId=$HandoffId): $($_.Exception.Message)"
} finally {
    if ($locked) { try { $mutex.ReleaseMutex() } catch {} }
    $mutex.Dispose()
}