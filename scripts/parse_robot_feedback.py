#!/usr/bin/env python3
"""
로봇 피드백 바이너리 데이터를 numpy로 파싱하는 스크립트
Flutter에서 호출하여 사용
"""
import sys
import json
import numpy as np
import base64

# numpy dtype 구조체 정의 (Python 프로젝트와 동일)
MyType = np.dtype([
    ('len', np.uint16,),
    ('reserve', np.byte, (6, )),
    ('DigitalInputs', np.uint64,),
    ('DigitalOutputs', np.uint64,),
    ('RobotMode', np.uint64,),
    ('TimeStamp', np.uint64,),
    ('RunTime', np.uint64,),
    ('TestValue', np.uint64,),
    ('reserve2', np.byte, (8, )),
    ('SpeedScaling', np.float64,),
    ('reserve3', np.byte, (16, )),
    ('VRobot', np.float64, ),      
    ('IRobot', np.float64,),
    ('ProgramState', np.float64,),
    ('SafetyOIn', np.uint16,),
    ('SafetyOOut', np.uint16,),
    ('reserve4', np.byte, (76, )),
    ('QTarget', np.float64, (6, )),
    ('QDTarget', np.float64, (6, )),
    ('QDDTarget', np.float64, (6, )),
    ('ITarget', np.float64, (6, )),
    ('MTarget', np.float64, (6, )),
    ('QActual', np.float64, (6, )),
    ('QDActual', np.float64, (6, )),
    ('IActual', np.float64, (6, )),
    ('ActualTCPForce', np.float64, (6, )),
    ('ToolVectorActual', np.float64, (6, )),
    ('TCPSpeedActual', np.float64, (6, )),
    ('TCPForce', np.float64, (6, )),
    ('ToolVectorTarget', np.float64, (6, )),
    ('TCPSpeedTarget', np.float64, (6, )),
    ('MotorTemperatures', np.float64, (6, )),
    ('JointModes', np.float64, (6, )),
    ('VActual', np.float64, (6, )),
    ('HandType', np.byte, (4, )),
    ('User', np.byte,),
    ('Tool', np.byte,),
    ('RunQueuedCmd', np.byte,),
    ('PauseCmdFlag', np.byte,),
    ('VelocityRatio', np.byte,),
    ('AccelerationRatio', np.byte,),
    ('reserve5', np.byte, ),
    ('XYZVelocityRatio', np.byte,),
    ('RVelocityRatio', np.byte,),
    ('XYZAccelerationRatio', np.byte,),
    ('RAccelerationRatio', np.byte,),
    ('reserve6', np.byte,(2,)),
    ('BrakeStatus', np.byte,),
    ('EnableStatus', np.byte,),
    ('DragStatus', np.byte,),
    ('RunningStatus', np.byte,),
    ('ErrorStatus', np.byte,),
    ('JogStatusCR', np.byte,),   
    ('CRRobotType', np.byte,),
    ('DragButtonSignal', np.byte,),
    ('EnableButtonSignal', np.byte,),
    ('RecordButtonSignal', np.byte,),
    ('ReappearButtonSignal', np.byte,),
    ('JawButtonSignal', np.byte,),
    ('SixForceOnline', np.byte,),
    ('CollisionState', np.byte,),
    ('ArmApproachState', np.byte,),
    ('J4ApproachState', np.byte,),
    ('J5ApproachState', np.byte,),
    ('J6ApproachState', np.byte,),
    ('reserve7', np.byte, (61, )),
    ('VibrationDisZ', np.float64,),
    ('CurrentCommandId', np.uint64,),
    ('MActual', np.float64, (6, )),
    ('Load', np.float64,),
    ('CenterX', np.float64,),
    ('CenterY', np.float64,),
    ('CenterZ', np.float64,),
    ('UserValue', np.float64, (6, )),
    ('ToolValue', np.float64, (6, )),
    ('reserve8', np.byte, (8, )),
    ('SixForceValue', np.float64, (6, )),
    ('TargetQuaternion', np.float64, (4, )),
    ('ActualQuaternion', np.float64, (4, )),
    ('AutoManualMode', np.uint16, ),
    ('ExportStatus', np.uint16, ),
    ('SafetyState', np.byte, ),
    ('reserve9', np.byte,(19,))
])

def parse_feedback_data(binary_data_base64):
    """바이너리 데이터를 base64로 받아서 파싱"""
    try:
        # base64 디코딩
        binary_data = base64.b64decode(binary_data_base64)
        
        if len(binary_data) < 1440:
            return {"error": f"데이터 크기 부족: {len(binary_data)} bytes (필요: 1440 bytes)"}
        
        # numpy로 파싱
        data = binary_data[0:1440]
        my_type = np.frombuffer(data, dtype=MyType)
        
        # 로봇 모드 텍스트 변환
        robot_mode = my_type['RobotMode'][0]
        robot_modes = {
            1: "초기화",
            2: "브레이크 열림",
            3: "전원 끄기",
            4: "비활성화",
            5: "활성화",
            6: "직접교시 모드",
            7: "실행 모드",
            8: "싱글 모션",
            9: "에러 감지",
            10: "일시정지",
            11: "충돌 감지",
        }
        robot_mode_text = robot_modes.get(robot_mode, f"Unknown({robot_mode})")
        
        # 11가지 상태 중 하나가 수신될 때만 디버그 출력
        if robot_mode in robot_modes:
            print(f"[DEBUG] RobotMode 수신: {robot_mode} ({robot_mode_text})", file=sys.stderr)
        
        # 주요 필드만 JSON으로 반환 (전체 필드는 너무 큼)
        result = {
            "robotMode": int(robot_mode),
            "robotModeText": robot_mode_text,
            "timeStamp": int(my_type['TimeStamp'][0]),
            "runTime": int(my_type['RunTime'][0]),
            "speedScaling": float(my_type['SpeedScaling'][0]),
            "qActual": [float(x) for x in my_type['QActual'][0]],
            "toolVectorActual": [float(x) for x in my_type['ToolVectorActual'][0]],
            "tcpSpeedActual": [float(x) for x in my_type['TCPSpeedActual'][0]],
            "digitalInputs": int(my_type['DigitalInputs'][0]),
            "digitalOutputs": int(my_type['DigitalOutputs'][0]),
            "runningStatus": int(my_type['RunningStatus'][0]),
            "errorStatus": int(my_type['ErrorStatus'][0]),
        }
        
        return result
    except Exception as e:
        return {"error": str(e)}

if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(json.dumps({"error": "바이너리 데이터(base64)가 필요합니다"}))
        sys.exit(1)
    
    binary_data_base64 = sys.argv[1]
    result = parse_feedback_data(binary_data_base64)
    print(json.dumps(result))

