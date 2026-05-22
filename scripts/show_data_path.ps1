$appData = [Environment]::GetFolderPath('LocalApplicationData')
$targetDir = Join-Path $appData 'flutter_k1_app\production_data'

Write-Host "앱 데이터 디렉토리:"
Write-Host $targetDir
Write-Host ""

if (-not (Test-Path $targetDir)) {
    Write-Host "(디렉토리가 없습니다. 앱을 한 번 실행하면 자동으로 생성됩니다.)"
    Write-Host ""
    Write-Host "수동으로 생성하려면:"
    Write-Host "  New-Item -ItemType Directory -Path '$targetDir' -Force"
} else {
    Write-Host "(디렉토리가 존재합니다.)"
    Write-Host ""
    Write-Host "복사할 파일:"
    Write-Host "  test_data\production_2026-01-21.json"
    Write-Host ""
    Write-Host "복사 명령:"
    Write-Host "  Copy-Item 'test_data\production_2026-01-21.json' -Destination '$targetDir\production_2026-01-21.json' -Force"
}
