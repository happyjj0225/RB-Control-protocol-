"""음성 파일 볼륨 증폭 스크립트 (+10dB)"""
import subprocess
import os
import glob
import shutil

SOUND_DIR = os.path.join(os.path.dirname(__file__), 'assets', 'sound')
BACKUP_DIR = os.path.join(SOUND_DIR, '_backup_original')
FFMPEG = r'C:\Users\PC\AppData\Local\Microsoft\WinGet\Links\ffmpeg.exe'
BOOST_DB = 15  # dB 증폭량
USE_LIMITER = True  # 클리핑 방지 리미터 사용

def main():
    mp3_files = glob.glob(os.path.join(SOUND_DIR, '*.mp3'))
    # BGM 파일은 제외 (bach_ 등)
    mp3_files = [f for f in mp3_files if not os.path.basename(f).startswith('bach_')]

    if not mp3_files:
        print('MP3 파일 없음')
        return

    # 백업 폴더 생성
    os.makedirs(BACKUP_DIR, exist_ok=True)

    print(f'{len(mp3_files)}개 파일 +{BOOST_DB}dB 증폭 시작')
    success = 0
    for filepath in sorted(mp3_files):
        filename = os.path.basename(filepath)
        backup_path = os.path.join(BACKUP_DIR, filename)
        temp_path = filepath + '.tmp.mp3'

        # 이미 백업이 있으면 원본으로 사용 (재실행 대비)
        if os.path.exists(backup_path):
            source = backup_path
        else:
            shutil.copy2(filepath, backup_path)
            source = backup_path

        try:
            # 리미터: 증폭 후 클리핑(음 깨짐) 방지
            if USE_LIMITER:
                audio_filter = f'volume={BOOST_DB}dB,alimiter=limit=1:attack=5:release=50'
            else:
                audio_filter = f'volume={BOOST_DB}dB'
            result = subprocess.run(
                [FFMPEG, '-y', '-i', source,
                 '-filter:a', audio_filter,
                 '-b:a', '192k', temp_path],
                capture_output=True, text=True, timeout=30
            )
            if result.returncode == 0 and os.path.exists(temp_path):
                shutil.move(temp_path, filepath)
                success += 1
                print(f'  OK: {filename}')
            else:
                print(f'  FAIL: {filename} - {result.stderr[:100]}')
                if os.path.exists(temp_path):
                    os.remove(temp_path)
        except Exception as e:
            print(f'  ERROR: {filename} - {e}')
            if os.path.exists(temp_path):
                os.remove(temp_path)

    print(f'\n완료: {success}/{len(mp3_files)}개 증폭')
    print(f'원본 백업: {BACKUP_DIR}')

if __name__ == '__main__':
    main()
