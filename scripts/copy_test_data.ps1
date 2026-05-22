$appData = [Environment]::GetFolderPath('LocalApplicationData')
$targetDir = Join-Path $appData 'flutter_k1_app\production_data'

if (-not (Test-Path $targetDir)) {
    New-Item -ItemType Directory -Path $targetDir -Force | Out-Null
}

$today = Get-Date -Format 'yyyy-MM-dd'
$sourceFile = Join-Path (Get-Location) "test_data\production_$today.json"
$targetFile = Join-Path $targetDir "production_$today.json"

if (Test-Path $sourceFile) {
    Copy-Item $sourceFile -Destination $targetFile -Force
    Write-Host "파일 복사 완료:"
    Write-Host $targetFile
} else {
    Write-Host "오류: 소스 파일을 찾을 수 없습니다:"
    Write-Host $sourceFile
}
