#!/usr/bin/env python3
"""
로봇 피드백 바이너리 데이터를 numpy로 파싱하는 서버
Flutter에서 지속적으로 연결하여 사용
"""
import socket
import json
import numpy as np
import base64
import sys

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

def parse_feedback_data(binary_data):
    """바이너리 데이터를 파싱 (LED 표시에 필요한 robotMode만 파싱)"""
    try:
        if len(binary_data) < 1440:
            return {"error": f"데이터 크기 부족: {len(binary_data)} bytes (필요: 1440 bytes)"}
        
        # LED 표시에 필요한 RobotMode 필드만 파싱 (최적화)
        # RobotMode는 offset 16 (len 2 + reserve 6 + DigitalInputs 8 = 16)에 위치
        # 하지만 numpy dtype을 사용하면 자동으로 계산됨
        # 최적화: 전체 구조체를 파싱하지 않고 RobotMode만 읽기
        data = binary_data[0:1440]
        my_type = np.frombuffer(data, dtype=MyType)
        
        # 로봇 모드만 읽기 (LED 표시에 필요)
        robot_mode = int(my_type['RobotMode'][0])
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
        
        # ProgramState 파싱 (Script running status)
        program_state = float(my_type['ProgramState'][0])
        
        # RunTime 파싱 (로봇 부팅 후 경과 시간, 초 단위)
        run_time = int(my_type['RunTime'][0])
        
        # ErrorStatus 파싱 (로봇 경보 상태, 0=없음, 1=있음)
        error_status = int(my_type['ErrorStatus'][0])
        
        # LED 표시에 필요한 필드와 ProgramState, RunTime, ErrorStatus 반환
        result = {
            "robotMode": robot_mode,
            "robotModeText": robot_mode_text,
            "programState": program_state,
            "runTime": run_time,
            "errorStatus": error_status,
        }
        
        return result
    except Exception as e:
        return {"error": str(e)}

def main():
    # 포트 번호 (기본값: 8888)
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8888
    
    # 소켓 서버 생성
    server_socket = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server_socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server_socket.bind(('localhost', port))
    server_socket.listen(1)
    
    print(f"로봇 피드백 파싱 서버 시작: localhost:{port}")
    
    while True:
        try:
            client_socket, address = server_socket.accept()
            print(f"클라이언트 연결: {address}")
            
            while True:
                # 데이터 수신 (길이 + 데이터)
                # 먼저 4바이트로 데이터 길이 수신
                length_data = client_socket.recv(4)
                if len(length_data) < 4:
                    break
                
                data_length = int.from_bytes(length_data, byteorder='big')
                
                # 실제 데이터 수신
                binary_data = b''
                while len(binary_data) < data_length:
                    chunk = client_socket.recv(data_length - len(binary_data))
                    if not chunk:
                        break
                    binary_data += chunk
                
                if len(binary_data) < data_length:
                    break
                
                # 파싱
                result = parse_feedback_data(binary_data)
                
                # JSON으로 응답
                response = json.dumps(result).encode('utf-8')
                response_length = len(response).to_bytes(4, byteorder='big')
                
                # 응답 전송 (길이 + 데이터)
                client_socket.sendall(response_length + response)
                
        except Exception as e:
            print(f"오류 발생: {e}")
            try:
                client_socket.close()
            except:
                pass
            continue

if __name__ == "__main__":
    main()

