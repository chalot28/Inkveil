# SafeNote Installer Build Script
Write-Host "================================" -ForegroundColor Cyan
Write-Host "SafeNote Installer Builder" -ForegroundColor Cyan
Write-Host "================================" -ForegroundColor Cyan
Write-Host ""

# Find Inno Setup
$innoSetupPaths = @(
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe",
    "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
    "C:\Program Files\Inno Setup 6\ISCC.exe",
    "C:\Program Files (x86)\Inno Setup 5\ISCC.exe",
    "C:\Program Files\Inno Setup 5\ISCC.exe"
)

$isccPath = $null
foreach ($path in $innoSetupPaths) {
    if (Test-Path $path) {
        $isccPath = $path
        break
    }
}

if ($null -eq $isccPath) {
    Write-Host "ERROR: Khong tim thay Inno Setup!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Vui long:" -ForegroundColor Yellow
    Write-Host "1. Tai Inno Setup tu: https://jrsoftware.org/isdl.php" -ForegroundColor Yellow
    Write-Host "2. Cai dat Inno Setup" -ForegroundColor Yellow
    Write-Host "3. Chay lai script nay" -ForegroundColor Yellow
    exit 1
}

Write-Host "Tim thay Inno Setup: $isccPath" -ForegroundColor Green
Write-Host ""

# Check exe file
$exePath = "..\build\windows\x64\runner\Release\note_app.exe"
if (-not (Test-Path $exePath)) {
    Write-Host "ERROR: File exe chua duoc build!" -ForegroundColor Red
    Write-Host ""
    Write-Host "Vui long chay lenh sau truoc:" -ForegroundColor Yellow
    Write-Host "  flutter build windows --release" -ForegroundColor Cyan
    exit 1
}

Write-Host "Tim thay file exe: $exePath" -ForegroundColor Green
Write-Host ""

# Check script
$issScript = "installer_script.iss"
if (-not (Test-Path $issScript)) {
    Write-Host "ERROR: Khong tim thay file $issScript!" -ForegroundColor Red
    exit 1
}

Write-Host "Tim thay script: $issScript" -ForegroundColor Green
Write-Host ""

# Build installer
Write-Host "Dang tao file cai dat..." -ForegroundColor Yellow
Write-Host ""

& $isccPath $issScript

if ($LASTEXITCODE -eq 0) {
    Write-Host ""
    Write-Host "================================" -ForegroundColor Green
    Write-Host "TAO INSTALLER THANH CONG!" -ForegroundColor Green
    Write-Host "================================" -ForegroundColor Green
    Write-Host ""
    Write-Host "File cai dat da duoc tao tai:" -ForegroundColor Cyan
    Write-Host "  .\SafeNoteSetup.exe" -ForegroundColor White
    Write-Host ""
    
    if (Test-Path ".\SafeNoteSetup.exe") {
        $fileInfo = Get-Item ".\SafeNoteSetup.exe"
        $sizeInMB = [math]::Round($fileInfo.Length / 1MB, 2)
        Write-Host "Kich thuoc: $sizeInMB MB" -ForegroundColor Gray
        Write-Host "Ngay tao: $($fileInfo.LastWriteTime)" -ForegroundColor Gray
    }
}
else {
    Write-Host ""
    Write-Host "TAO INSTALLER THAT BAI!" -ForegroundColor Red
    Write-Host "Vui long kiem tra loi o tren." -ForegroundColor Yellow
    exit 1
}
