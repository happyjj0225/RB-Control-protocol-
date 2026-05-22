"""
빌드 전 번들 설정 동기화 스크립트
서버 DB (_global) → assets/config/menu_config.json

사용법: python scripts/sync_config.py
"""
import json
import sqlite3
import sys
from pathlib import Path

BRIDGE_DB = Path(__file__).parent.parent.parent / "AI_Vision_Project" / "bridge" / "data" / "bridge.db"
BUNDLE_CONFIG = Path(__file__).parent.parent / "assets" / "config" / "menu_config.json"


def main():
    if not BRIDGE_DB.exists():
        print(f"[SKIP] Bridge DB not found: {BRIDGE_DB}")
        sys.exit(0)

    # 서버 DB에서 _global 설정 읽기
    db = sqlite3.connect(str(BRIDGE_DB))
    db.row_factory = sqlite3.Row
    row = db.execute(
        "SELECT config_json FROM store_configs WHERE store_id='_global'"
    ).fetchone()
    db.close()

    if not row:
        print("[SKIP] No _global config in server DB")
        sys.exit(0)

    server_config = json.loads(row["config_json"])

    # 번들 파일 읽기
    with open(BUNDLE_CONFIG, "r", encoding="utf-8") as f:
        bundle_config = json.load(f)

    # 변경 사항 추적
    changes = []

    # menuConfig 동기화
    if "menuConfig" in server_config:
        old_menu = bundle_config.get("menuConfig", {})
        new_menu = server_config["menuConfig"]
        for key, val in new_menu.items():
            if old_menu.get(key) != val:
                changes.append(f"  menuConfig[{key}]: {old_menu.get(key, '(없음)')} → {val}")
        for key in old_menu:
            if key not in new_menu:
                changes.append(f"  menuConfig[{key}]: {old_menu[key]} → (삭제)")
        bundle_config["menuConfig"] = new_menu

    # sideConfig 동기화
    if "sideConfig" in server_config:
        old_side = bundle_config.get("sideConfig", {})
        new_side = server_config["sideConfig"]
        for key, val in new_side.items():
            if old_side.get(key) != val:
                changes.append(f"  sideConfig[{key}]: {old_side.get(key, '(없음)')} → {val}")
        for key in old_side:
            if key not in new_side:
                changes.append(f"  sideConfig[{key}]: {old_side[key]} → (삭제)")
        bundle_config["sideConfig"] = new_side

    # globalSettings 동기화
    if "globalSettings" in server_config:
        old_gs = bundle_config.get("globalSettings", {})
        new_gs = server_config["globalSettings"]
        for key, val in new_gs.items():
            if not key.startswith("_") and old_gs.get(key) != val:
                changes.append(f"  globalSettings[{key}]: {old_gs.get(key, '(없음)')} → {val}")
        bundle_config["globalSettings"] = new_gs

    if not changes:
        print("[OK] Bundle config already in sync with server DB")
        return

    # 번들 파일 업데이트
    with open(BUNDLE_CONFIG, "w", encoding="utf-8") as f:
        json.dump(bundle_config, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print(f"[SYNCED] {len(changes)} changes applied:")
    for c in changes:
        print(c)


if __name__ == "__main__":
    main()
