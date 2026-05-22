import json
import os
from datetime import datetime, timedelta
import random

# 오늘 날짜
today = datetime.now()
date_string = today.strftime('%Y-%m-%d')

# 메뉴 목록
menus = [
    '순살+허니',
    '한마리+간장',
    '한마리+허니갈릭',
    '순살+후라이드/양념',
    '순살+간장',
    '스틱+레드',
    '싱글윙+간장',
    '윙박스+레드',
    '순살+레드',
    '한마리+레드',
    '윙박스+간장',
    '싱글윙+레드',
    '스틱+간장',
    '콤보+간장',
    '콤보+레드',
    '순살+허니갈릭',
    '한마리+후라이드/양념',
]

# 메뉴별 조리 시간 (초)
cook_times = {
    '순살+허니': 450,
    '한마리+간장': 600,
    '한마리+허니갈릭': 600,
    '순살+후라이드/양념': 480,
    '순살+간장': 480,
    '스틱+레드': 1020,
    '싱글윙+간장': 1080,
    '윙박스+레드': 1080,
    '순살+레드': 480,
    '한마리+레드': 600,
    '윙박스+간장': 1080,
    '싱글윙+레드': 1080,
    '스틱+간장': 1020,
    '콤보+간장': 900,
    '콤보+레드': 900,
    '순살+허니갈릭': 480,
    '한마리+후라이드/양념': 660,
}

records = []
total_count = 120  # 100마리 이상

# 시간대별 분산 (6시 ~ 22시)
for i in range(total_count):
    # 랜덤 시간대 (6시 ~ 22시)
    hour = 6 + (i * 17 // total_count) + (i % 3)
    hour = min(max(hour, 6), 22)
    minute = (i * 59 // total_count) % 60
    second = (i * 59) % 60
    
    timestamp = today.replace(hour=hour, minute=minute, second=second)
    
    # 메뉴 선택
    menu_name = menus[i % len(menus)]
    base_cook_time = cook_times.get(menu_name, 600)
    
    # 조리 시간에 약간의 변동 추가
    cook_time = base_cook_time + ((i * 17) % 30) - 15
    
    # 10% 확률로 오버쿡 발생 (5~20초)
    has_overcook = (i + random.randint(0, 9)) % 10 == 0
    overcook_time = random.randint(5, 20) if has_overcook else 0
    
    records.append({
        'timestamp': timestamp.isoformat(),
        'menuName': menu_name,
        'cookTime': cook_time,
        'overcookTime': overcook_time,
    })

# 시간순 정렬
records.sort(key=lambda x: x['timestamp'])

data = {
    'date': date_string,
    'records': records,
}

# 파일 저장 경로 (Windows 앱 데이터 디렉토리)
# 일반적으로: C:\Users\<사용자명>\AppData\Local\flutter_k1_app\production_data
# 또는 프로젝트 루트에 저장
output_dir = 'test_data'
os.makedirs(output_dir, exist_ok=True)
file_path = os.path.join(output_dir, f'production_{date_string}.json')

with open(file_path, 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False, indent=2)

# 통계 출력
menu_counts = {}
total_overcook = 0
for record in records:
    menu_name = record['menuName']
    menu_counts[menu_name] = menu_counts.get(menu_name, 0) + 1
    if record['overcookTime'] > 0:
        total_overcook += 1

print('[OK] 테스트 데이터 생성 완료!')
print(f'파일 경로: {file_path}')
print(f'총 생산량: {len(records)}마리')
print(f'시간대: {records[0]["timestamp"][11:13]}시 ~ {records[-1]["timestamp"][11:13]}시')
print(f'오버쿡 발생: {total_overcook}건')
print('\n메뉴별 생산량:')
sorted_menus = sorted(menu_counts.items(), key=lambda x: x[1], reverse=True)
for menu, count in sorted_menus:
    print(f'  - {menu}: {count}마리')

print(f'\n이 파일을 다음 경로에 복사하세요:')
print(f'   C:\\Users\\<사용자명>\\AppData\\Local\\flutter_k1_app\\production_data\\production_{date_string}.json')
