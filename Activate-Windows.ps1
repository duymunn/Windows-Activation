# WINDOWS-ACTIVATION - Standalone
# Tach rieng tu DUYFIX PhoneActivation 2.2.1
# Khong phu thuoc repo DUYFIX cu.

$ErrorActionPreference = 'Stop'
$ApiUrl = 'https://tritran.pitvncommunity.com/api/cid'
$WindowsAppId = '55c92734-d682-4d71-983e-d6ec3f16059f'

function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal(
        [Security.Principal.WindowsIdentity]::GetCurrent()
    )
    return $p.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

function Invoke-Cscript {
    param(
        [string]$Path,
        [string[]]$Arguments
    )

    $out = (& "$env:windir\System32\cscript.exe" //nologo $Path @Arguments 2>&1 | Out-String)

    if ($LASTEXITCODE -ne 0) {
        throw "Windows Script Host error ($LASTEXITCODE): $($out.Trim())"
    }

    return $out
}

function Get-IidFromText {
    param([string]$Text)

    $ids = @(
        foreach ($line in ($Text -split '\r?\n')) {
            $m = [regex]::Match(
                $line,
                '^[ \t]*Installation[ \t]+ID[ \t]*:[ \t]*([0-9][0-9 \-]*)[ \t]*$',
                'IgnoreCase'
            )

            if ($m.Success) {
                $digits = $m.Groups[1].Value -replace '[^0-9]', ''

                if ($digits.Length -ge 45 -and $digits.Length -le 90) {
                    $digits
                }
            }
        }
    ) | Select-Object -Unique

    if (@($ids).Count -ne 1) {
        throw 'Khong doc duoc duy nhat mot Installation ID.'
    }

    $iid = [string]$ids[0]

    if ($iid -notmatch '^[0-9]{45,90}$') {
        throw 'Installation ID khong hop le.'
    }

    return $iid
}

function Start-WindowsActivationServices {
    $items = @(
        @{ Name = 'Winmgmt'; Mode = 'demand' },
        @{ Name = 'LicenseManager'; Mode = 'auto' },
        @{ Name = 'wuauserv'; Mode = 'auto' }
    )

    foreach ($item in $items) {
        $result = & sc.exe config $item.Name start= $item.Mode 2>&1

        if ($LASTEXITCODE -ne 0) {
            throw "Khong the cau hinh dich vu $($item.Name): $result"
        }

        $service = Get-Service -Name $item.Name -ErrorAction Stop

        if ($service.Status -ne 'Running') {
            $result = & net.exe start $item.Name 2>&1
            $service = Get-Service -Name $item.Name -ErrorAction Stop

            if ($service.Status -ne 'Running') {
                throw "Khong the khoi dong dich vu $($item.Name): $result"
            }
        }
    }

    Write-Host '[OK] Winmgmt / LicenseManager / wuauserv'
}

function Request-PhoneCID {
    param([string]$Iid)

    if ($Iid -notmatch '^[0-9]{45,90}$') {
        throw 'IID khong hop le. Khong gui yeu cau CID.'
    }

    Write-Host ''
    Write-Host 'PITVN PHONE ACTIVATION'
    Write-Host 'API Key se duoc yeu cau moi lan chay.'
    Write-Host ''

    if ((Read-Host 'Gui IID may nay den PITVN? Nhap YES') -cne 'YES') {
        throw 'Da huy gui IID.'
    }

    $secureKey = Read-Host 'Nhap PITVN API Key' -AsSecureString

    if ($secureKey.Length -lt 8) {
        throw 'API Key khong hop le.'
    }

    $credential = $null
    $apiKey = $null
    $headers = $null
    $body = $null

    try {
        $credential = [pscredential]::new('pitvn', $secureKey)
        $apiKey = $credential.GetNetworkCredential().Password

        $body = @{ iid = $Iid } | ConvertTo-Json -Compress
        $headers = @{
            Authorization = "Bearer $apiKey"
        }

        Write-Host 'Dang gui yeu cau va cho CID...'

        try {
            $reply = Invoke-RestMethod `
                -Uri $ApiUrl `
                -Method Post `
                -Headers $headers `
                -ContentType 'application/json' `
                -Body $body `
                -TimeoutSec 45 `
                -ErrorAction Stop
        }
        catch {
            $response = $_.Exception.Response

            if ($null -ne $response) {
                throw "PITVN API loi HTTP $([int]$response.StatusCode). Kiem tra API Key, quyen truy cap hoac han muc."
            }

            throw 'Khong the ket noi PITVN API. Kiem tra mang, TLS hoac timeout.'
        }

        $cid = [string]$reply.cid

        if ($cid -notmatch '^(?:[0-9]{48}|[0-9]{54})$') {
            throw 'PITVN khong tra ve CID hop le.'
        }

        Write-Host '[OK] Da nhan CID hop le.' -ForegroundColor Green
        return $cid
    }
    finally {
        $apiKey = $null
        $headers = $null
        $body = $null
        $credential = $null
        $secureKey = $null
    }
}

function Get-WindowsActivationProducts {
    $query = "ApplicationID = '$WindowsAppId' AND PartialProductKey IS NOT NULL"

    return @(
        Get-CimInstance `
            -ClassName SoftwareLicensingProduct `
            -Filter $query `
            -Property @(
                'ID',
                'Name',
                'Description',
                'LicenseStatus',
                'PartialProductKey',
                'LicenseIsAddon'
            ) |
        Where-Object {
            $_.Name -like 'Windows*' -and
            -not $_.LicenseIsAddon
        }
    )
}

function Get-WindowsLicenseState {
    param([string]$ActivationId)

    $license = Get-CimInstance `
        -ClassName SoftwareLicensingProduct `
        -Filter "ID = '$ActivationId'" `
        -Property @('ID', 'LicenseStatus')

    if ($null -eq $license) {
        return $null
    }

    return [int]$license.LicenseStatus
}

function Activate-WindowsRetail {
    Write-Host ''
    Write-Host '====================================' -ForegroundColor Cyan
    Write-Host '       WINDOWS RETAIL ACTIVATION' -ForegroundColor Cyan
    Write-Host '====================================' -ForegroundColor Cyan

    Write-Host '[1/5] Kiem tra giay phep Windows...'

    $products = @(Get-WindowsActivationProducts)

    $activated = @($products | Where-Object {
        $_.LicenseStatus -eq 1
    })

    if ($activated.Count -gt 0) {
        Write-Host "[OK] Windows da kich hoat | Key: $($activated[0].PartialProductKey)" -ForegroundColor Green
        return
    }

    $pending = @($products | Where-Object {
        $_.LicenseStatus -ne 1 -and
        $_.Description -match '(?i)RETAIL' -and
        $_.Description -notmatch '(?i)VOLUME|MAK|KMS'
    })

    if ($pending.Count -eq 0) {
        Write-Host 'Khong tim thay Windows Retail key dang cai dat.'

        $secureKey = Read-Host 'Nhap Windows Retail Product Key' -AsSecureString

        if ($secureKey.Length -eq 0) {
            return
        }

        $credential = [pscredential]::new('product', $secureKey)
        $productKey = $credential.GetNetworkCredential().Password.Trim().ToUpperInvariant()

        if ($productKey -notmatch '^[A-Z0-9]{5}(-[A-Z0-9]{5}){4}$') {
            throw 'Product Key khong dung dinh dang.'
        }

        if ((Read-Host 'Xac nhan cai Product Key? Nhap INSTALL') -cne 'INSTALL') {
            return
        }

        $lastFive = $productKey.Substring(24, 5)

        try {
            $result = Invoke-Cscript `
                -Path "$env:windir\System32\slmgr.vbs" `
                -Arguments @('/ipk', $productKey)

            Write-Host ($result -replace [regex]::Escape($productKey), '[KEY REDACTED]')
        }
        finally {
            $productKey = $null
            $credential = $null
            $secureKey = $null
        }

        $products = @(Get-WindowsActivationProducts)

        $activated = @($products | Where-Object {
            $_.LicenseStatus -eq 1
        })

        if ($activated.Count -gt 0) {
            Write-Host 'Windows da bao LicenseStatus=1.'
            return
        }

        $pending = @($products | Where-Object {
            $_.LicenseStatus -ne 1 -and
            $_.Description -match '(?i)RETAIL' -and
            $_.Description -notmatch '(?i)VOLUME|MAK|KMS'
        })

        $matching = @($pending | Where-Object {
            $_.PartialProductKey -eq $lastFive
        })

        if ($matching.Count -eq 1) {
            $pending = $matching
        }
    }

    if ($pending.Count -ne 1) {
        Write-Host 'Khong xac dinh duoc duy nhat mot Windows Retail license.'
        Write-Host (Invoke-Cscript -Path "$env:windir\System32\slmgr.vbs" -Arguments @('/dli'))
        return
    }

    $target = $pending[0]

    Write-Host "[OK] Windows Retail | Key: $($target.PartialProductKey)" -ForegroundColor Green

    Write-Host '[2/5] Khoi dong dich vu Windows...'
    Start-WindowsActivationServices

    Write-Host '[3/5] Lay Installation ID...'

    $iidOutput = Invoke-Cscript `
        -Path "$env:windir\System32\slmgr.vbs" `
        -Arguments @('/dti')

    $iid = Get-IidFromText -Text $iidOutput

    Write-Host "[OK] IID: $iid"

    Write-Host '[4/5] Gui IID va lay Confirmation ID...'
    $cid = Request-PhoneCID -Iid $iid

    Write-Host '[5/5] Nap CID va xac minh...'

    if ((Read-Host 'Xac nhan nap CID cho license hien tai? Nhap APPLY') -cne 'APPLY') {
        throw 'Da huy nap CID. Khong thay doi giay phep.'
    }

    $atp = Invoke-Cscript `
        -Path "$env:windir\System32\slmgr.vbs" `
        -Arguments @('/atp', $cid)

    if ($atp -match '(?im)^\s*(?:Error:|ERROR CODE:)') {
        Write-Host $atp.Trim()
        return
    }

    $licenseStatus = Get-WindowsLicenseState -ActivationId ([string]$target.ID)

    if ($licenseStatus -ne 1) {
        Write-Host 'Chua Licensed sau CID. Dang thu /ato...'

        $ato = Invoke-Cscript `
            -Path "$env:windir\System32\slmgr.vbs" `
            -Arguments @('/ato')

        if ($ato -match '(?im)^\s*(?:Error:|ERROR CODE:)') {
            Write-Host $ato.Trim()
            return
        }

        $licenseStatus = Get-WindowsLicenseState -ActivationId ([string]$target.ID)
    }

    if ($licenseStatus -eq 1) {
        Write-Host '[SUCCESS] Windows: Licensed' -ForegroundColor Green
    }
    else {
        Write-Host '[NOT LICENSED] Windows chua bao LicenseStatus = 1.'
        Write-Host (Invoke-Cscript -Path "$env:windir\System32\slmgr.vbs" -Arguments @('/dli'))
    }
}

try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor
        [Net.SecurityProtocolType]::Tls12

    if (-not (Test-Admin)) {
        throw 'Hay mo bang Run as administrator.'
    }

    Activate-WindowsRetail
}
catch {
    Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red
}
