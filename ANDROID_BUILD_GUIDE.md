# 안드로이드 배포 가이드

## 1. 디버그 APK 빌드 (테스트용)

```bash
flutter build apk --debug
```

생성 위치: `build/app/outputs/flutter-apk/app-debug.apk`

## 2. 릴리즈 APK 빌드 (배포용)

### 기본 릴리즈 빌드 (현재는 디버그 키로 서명됨)

```bash
flutter build apk --release
```

생성 위치: `build/app/outputs/flutter-apk/app-release.apk`

### AAB (Android App Bundle) 빌드 (Google Play 배포용)

```bash
flutter build appbundle --release
```

생성 위치: `build/app/outputs/bundle/release/app-release.aab`

## 3. 서명 설정 (프로덕션 배포용)

### 키스토어 생성

```bash
keytool -genkey -v -keystore ~/upload-keystore.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
```

### 서명 설정 파일 생성

`android/key.properties` 파일 생성:

```properties
storePassword=<키스토어 비밀번호>
keyPassword=<키 비밀번호>
keyAlias=upload
storeFile=<키스토어 파일 경로>
```

### build.gradle.kts 수정

`android/app/build.gradle.kts`의 `buildTypes` 섹션을 다음과 같이 수정:

```kotlin
buildTypes {
    release {
        // key.properties 파일에서 서명 정보 읽기
        val keystoreProperties = Properties()
        val keystorePropertiesFile = rootProject.file("key.properties")
        if (keystorePropertiesFile.exists()) {
            keystoreProperties.load(FileInputStream(keystorePropertiesFile))
        }
        
        signingConfig = signingConfigs.getByName("debug") // 임시로 디버그 키 사용
        // 실제 배포 시에는 아래 주석을 해제하고 서명 설정 사용
        // signingConfig = signingConfigs.create("release") {
        //     keyAlias = keystoreProperties["keyAlias"] as String
        //     keyPassword = keystoreProperties["keyPassword"] as String
        //     storeFile = file(keystoreProperties["storeFile"] as String)
        //     storePassword = keystoreProperties["storePassword"] as String
        // }
    }
}
```

## 4. APK 설치 방법

### ADB를 통한 설치

```bash
flutter install
```

또는

```bash
adb install build/app/outputs/flutter-apk/app-release.apk
```

### 직접 설치

1. APK 파일을 갤럭시 탭으로 전송 (USB, 이메일, 클라우드 등)
2. 갤럭시 탭에서 "알 수 없는 소스" 허용 설정
3. APK 파일 실행하여 설치

## 5. 현재 설정 상태

- ✅ INTERNET 권한 추가됨
- ⚠️ 서명: 디버그 키 사용 중 (프로덕션 배포 시 키스토어 필요)
- ✅ Application ID: `com.example.flutter_k1_app`
- ✅ 앱 이름: "K1 App"

## 6. 빠른 빌드 명령어

### 디버그 APK
```bash
flutter build apk --debug
```

### 릴리즈 APK
```bash
flutter build apk --release
```

### 특정 아키텍처만 빌드 (크기 최적화)
```bash
# ARM64만 (대부분의 최신 기기)
flutter build apk --release --target-platform android-arm64

# ARM32 + ARM64 (모든 기기 지원)
flutter build apk --release --split-per-abi
```

## 참고사항

- 첫 빌드는 시간이 오래 걸릴 수 있습니다 (의존성 다운로드)
- 빌드 전에 `flutter pub get` 실행 권장
- 갤럭시 탭에 직접 설치하려면 "알 수 없는 소스" 허용 필요

