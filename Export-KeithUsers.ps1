$CertXml   = "C:\PS\KeithScriptCert.XML"
$VaultPath = "C:\PS\Vault\temp-leave-vault.json"
$Domain    = "keithteam.com"
$Map       = @{}

$ProtectedAliases = @(
  "constructionservices","crew01","crew02","crew03","crew04","crew05","crew06",
  "crew07","crew08","crew09","crew10","crew11","crew12","crew13","crew14",
  "crew15","crew16","crew17","crew18","crew19","crew20","crew21","crew22",
  "crew23","crew24","dq.admin","keithdrones","keithfrontdeskpompano",
  "inspector1","inspector2","inspector3","inspector4","inspector5","inspector6",
  "it","marketing","confmiamibeacha","orlandoconf","breakrooma","breakroomb",
  "confpompanobeacha","confpompanobeachb","confpompanobeachc","proposals",
  "keithscans","wpbconf","knowbe4admin","laipad","pcreports","peeralerts",
  "pompanobackroom","surveytrimble","keithengage","alexoffice","gregoffice","lageneral","confftl","employeeloungewp","fieldftl","kb4admin","mom","sue guest","sueguest","trainingroom","wellnessroom"
)

# Load vaulted alias index ONLY (boolean presence check; never decrypts secrets)
$VaultAliases = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
if (Test-Path -LiteralPath $VaultPath) {
  try {
    $vRaw = [System.IO.File]::ReadAllText($VaultPath, [System.Text.Encoding]::UTF8)
    $vObj = $vRaw | ConvertFrom-Json -ErrorAction Stop
    if ($vObj -and $vObj.PSObject.Properties) {
      foreach ($prop in $vObj.PSObject.Properties) {
        if ($prop.Value -and $prop.Value.cipherBase64) {
          [void]$VaultAliases.Add($prop.Name.ToLower())
        }
      }
    }
  } catch {}
}

Import-Module ActiveDirectory -ErrorAction SilentlyContinue
$ADUsers = @(Get-ADUser -Filter "Enabled -eq 'true'" -Properties DisplayName,GivenName,Surname,Mail,UserPrincipalName,Title,Department,PhysicalDeliveryOfficeName,Fax,Manager -EA 0)

# Build fast O(1) DistinguishedName -> Supervisor Name/Email map
$DnLookup = @{}
foreach ($u in $ADUsers) {
  if ($u.DistinguishedName) {
    $mMail = if ($u.Mail) { $u.Mail.Trim().ToLower() } elseif ($u.UserPrincipalName) { $u.UserPrincipalName.Trim().ToLower() } else { "" }
    $DnLookup[$u.DistinguishedName] = [pscustomobject]@{
      name  = if ($u.DisplayName) { $u.DisplayName.Trim() } else { $u.Name }
      email = $mMail
    }
  }
}

foreach ($u in $ADUsers) {
  if ($u.DistinguishedName -like "*OU=Disabled Users*") { continue }
  $mail = if ($u.Mail) { $u.Mail.Trim() } else { $u.UserPrincipalName }
  if ($mail -notlike "*@$Domain") { continue }
  if ($u.PhysicalDeliveryOfficeName -eq "Disabled") { continue }
  $alias = ($mail -split "@")[0].ToLower()
  if ($ProtectedAliases -contains $alias -or $alias -match "^(crew|inspector)\d+$" -or $alias -like "*vehicle*") { continue }

  $mgrDn    = if ($u.Manager) { [string]$u.Manager } else { "" }
  $mgrName  = ""
  $mgrEmail = ""
  if ($mgrDn) {
    if ($DnLookup.ContainsKey($mgrDn)) {
      $mgrName  = $DnLookup[$mgrDn].name
      $mgrEmail = $DnLookup[$mgrDn].email
    } elseif ($mgrDn -match '^CN=([^,]+),') {
      $mgrName = $Matches[1]
    }
  }

  $disp = if ($u.DisplayName) { $u.DisplayName.Trim() } else { $u.Name }
  $Map[$alias] = [ordered]@{
    alias              = $alias
    samAccountName     = [string]$u.SamAccountName
    name               = $disp
    displayName        = $disp
    givenName          = if ($u.GivenName) { $u.GivenName.Trim() } else { "" }
    surname            = if ($u.Surname) { $u.Surname.Trim() } else { "" }
    email              = "$alias@$Domain"
    title              = if ($u.Title) { $u.Title.Trim() } else { "Staff" }
    department         = if ($u.Department) { $u.Department.Trim() } else { "KEITH" }
    office             = if ($u.PhysicalDeliveryOfficeName) { $u.PhysicalDeliveryOfficeName.Trim() } else { "" }
    fax                = if ($u.Fax) { $u.Fax.Trim() } else { "" }
    managerName        = $mgrName
    managerEmail       = $mgrEmail
    managerDn          = $mgrDn
    distinguishedName  = [string]$u.DistinguishedName
    entraId            = ""
    hasVaultedPassword = $VaultAliases.Contains($alias)
    source             = "AD"
  }
}

try {
  $c = Import-Clixml -Path $CertXml -EA Stop
  Connect-MgGraph -ClientId $c.clientID -TenantId $c.tenantID -CertificateThumbprint $c.thumbprint -NoWelcome -EA Stop
  $MgUsers = Get-MgUser -Filter "accountEnabled eq true and userType eq 'Member'" -All -Property Id,DisplayName,GivenName,Surname,Mail,UserPrincipalName,JobTitle,Department,OfficeLocation,FaxNumber,AssignedLicenses -EA Stop
  foreach ($m in $MgUsers) {
    if (-not $m.AssignedLicenses -or $m.AssignedLicenses.Count -eq 0) { continue }
    if ($m.OfficeLocation -eq "Disabled") { continue }
    $mail = if ($m.Mail) { $m.Mail.Trim() } else { $m.UserPrincipalName }
    if ($mail -notlike "*@$Domain") { continue }
    $alias = ($mail -split "@")[0].ToLower()
    if ($ProtectedAliases -contains $alias -or $alias -match "^(crew|inspector)\d+$" -or $alias -like "*vehicle*") { continue }

    if ($Map.ContainsKey($alias)) {
      $Map[$alias].entraId = [string]$m.Id
      if (-not $Map[$alias].office -and $m.OfficeLocation) { $Map[$alias].office = $m.OfficeLocation.Trim() }
      if (-not $Map[$alias].fax -and $m.FaxNumber) { $Map[$alias].fax = $m.FaxNumber.Trim() }
    } else {
      $disp = if ($m.DisplayName) { $m.DisplayName.Trim() } else { $alias }
      $Map[$alias] = [ordered]@{
        alias              = $alias
        samAccountName     = $alias
        name               = $disp
        displayName        = $disp
        givenName          = if ($m.GivenName) { $m.GivenName.Trim() } else { "" }
        surname            = if ($m.Surname) { $m.Surname.Trim() } else { "" }
        email              = "$alias@$Domain"
        title              = if ($m.JobTitle) { $m.JobTitle.Trim() } else { "Staff" }
        department         = if ($m.Department) { $m.Department.Trim() } else { "KEITH" }
        office             = if ($m.OfficeLocation) { $m.OfficeLocation.Trim() } else { "" }
        fax                = if ($m.FaxNumber) { $m.FaxNumber.Trim() } else { "" }
        managerName        = ""
        managerEmail       = ""
        managerDn          = ""
        distinguishedName  = ""
        entraId            = [string]$m.Id
        hasVaultedPassword = $VaultAliases.Contains($alias)
        source             = "EntraCloud"
      }
    }
  }
} catch {}

$List = @($Map.Values | ForEach-Object { [pscustomobject]$_ } | Sort-Object name)
$Json = ConvertTo-Json -InputObject $List -Depth 4
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText("C:\PS\users.json", $Json, $Utf8NoBom)
Write-Output "Exported $($List.Count) active human KEITH employees to C:\PS\users.json (with Fax/Certs, Office, Manager & Vault flags)"