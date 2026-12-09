$ErrorActionPreference = 'Stop'
$taskName = 'KEITH_AzureSQL_Firebase_Reconciler'

$action   = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\PS\Invoke-KeithAzureFirebaseReconciler.ps1" -TriggerSource "Scheduled5Min"'
$trigger  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 5) -RepetitionDuration (New-TimeSpan -Days 3650)
$principal= New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 4)

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Every 5 minutes: reconciles Azure SQL (KeithPeopleLifecycleDB m365.* & non_m365.* + Live AD Drives) against D''Angelo''s Firebase IT Data Hub.' -Force | Out-Null
Write-Host "  [OK] Registered 5-minute Scheduled Task: $taskName (NT AUTHORITY\SYSTEM)" -ForegroundColor Green