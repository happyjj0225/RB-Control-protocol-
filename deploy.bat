@echo off
chcp 65001 >nul
echo ========================================
echo   K1 Tablet 배포 스크립트
echo ========================================
echo.

echo [1/4] 서버 메뉴 설정 동기화...
python scripts/sync_config.py
if %ERRORLEVEL% neq 0 (
    echo 설정 동기화 실패!
    pause
    exit /b 1
)
echo.

echo [2/4] APK 빌드...
call C:\flutter\bin\flutter.bat build apk --release
if %ERRORLEVEL% neq 0 (
    echo APK 빌드 실패!
    pause
    exit /b 1
)
echo.

echo [3/4] 태블릿에 설치...
adb install -r build\app\outputs\flutter-apk\app-release.apk
if %ERRORLEVEL% neq 0 (
    echo APK 설치 실패!
    pause
    exit /b 1
)
echo.

echo [4/4] 앱 재시작...
adb shell am force-stop com.kyochon.k1_tablet_v2
adb shell am start -n com.kyochon.k1_tablet_v2/.MainActivity
echo.

echo ========================================
echo   배포 완료!
echo ========================================
pause
