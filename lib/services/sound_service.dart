import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

class SoundService {
  // 싱글톤 인스턴스
  static SoundService? _instance;
  static SoundService get instance {
    _instance ??= SoundService._internal();
    return _instance!;
  }

  SoundService._internal() {
    _initPlayerListener();
    _configureAudioContext();
    _initBgmMonitoring();
  }

  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _bgmPlayer = AudioPlayer(); // BGM 전용 플레이어
  final Map<String, bool> _playingSounds = {}; // 각 음성별 재생 상태 추적
  StreamSubscription? _playerCompleteSubscription;
  StreamSubscription? _bgmStateSubscription; // BGM 상태 모니터링
  Timer? _bgmMonitorTimer; // BGM 상태 주기적 체크
  String? _currentPlayingCommand; // 현재 재생 중인 음성 명령어
  Timer? _bgmRestoreTimer; // BGM 복원 안전 타이머
  bool _isVoicePlaying = false; // 음성 재생 중 여부

  // BGM 설정
  bool _isBgmEnabled = false;
  double _bgmVolume = 0.5; // 기본 BGM 볼륨 (0.0 ~ 1.0)
  double _bgmDuckVolume = 0.15; // 안내음성 재생 시 BGM 볼륨
  String _currentBgmFile = 'sound/bach_concerto3_afarcry.MP3'; // 기본 BGM 파일

  // 안내음성 설정
  double _voiceVolume = 1.0; // 안내음성 볼륨 (0.0 ~ 1.0, 기본값은 최대)
  bool _settingsLoaded = false;

  // 음성 파일 매핑 (파이썬 프로젝트와 동일)
  final Map<String, String> _soundMapping = {
    'INPUT': 'sound/input_voice.mp3',
    'OUTPUT': 'sound/output_voice.mp3',
    'SUB_TIMER_START': 'sound/sub_timer_start.mp3',
    'SUB_TIMER_STOP': 'sound/sub_timer_stop.mp3',
    'SUB_TIMER_FINISHED': 'sound/sub_timer_finished.mp3',
    'EMERGENCY_STOP': 'sound/emergency_stop_voice.mp3',
    'EMERGENCY_RELEASE': 'sound/emergency_stop_release_voice.mp3',
    'PRE_FRYER_TRANSFER': 'sound/transfer_to_basket_1_voice.mp3',
    'PRE_FRYER_COMPLETE': 'sound/pre_fryer_complete.mp3',
    'OUTPUT_COMPLETE': 'sound/output_complete.mp3',
    'OUTPUT_START_1': 'sound/output_start_1.mp3',
    'OUTPUT_START_2': 'sound/output_start_2.mp3',
    'OUTPUT_START_3': 'sound/output_start_3.mp3',
    'OUTPUT_START_4': 'sound/output_start_4.mp3',
    'OUTPUT_START_5': 'sound/output_start_5.mp3',
    'OUTPUT_START_6': 'sound/output_start_6.mp3',
    'MOVE_2_START': 'sound/move_2_start.mp3',
    'MOVE_3_START': 'sound/move_3_start.mp3',
    'MOVE_4_START': 'sound/move_4_start.mp3',
    'MOVE_5_START': 'sound/move_5_start.mp3',
    'MOVE_6_START': 'sound/move_6_start.mp3',
    'TRAY_1_REMOVE': 'sound/slot1_empty_basket.mp3', // 1번 완료트레이 비워주세요
    'TRAY_2_REMOVE': 'sound/slot2_empty_basket.mp3', // 2번 완료트레이 비워주세요
    'SEPARATE': 'sound/separate.mp3', // 제품을 분리해주세요
    'MOVE_B1': 'sound/move_b1.mp3', // 1번 바스켓으로 옮겨주세요
    'BEEP': 'sound/beep.mp3', // 비프음 (사이드 완료 등)
  };

  // ========== 오디오 컨텍스트 설정 ==========

  void _configureAudioContext() {
    // BGM: 오디오 포커스 확보 (시스템이 자동으로 덕킹하지 않도록)
    final bgmContext = AudioContext(
      android: AudioContextAndroid(
        isSpeakerphoneOn: false,
        audioMode: AndroidAudioMode.normal,
        stayAwake: true,
        contentType: AndroidContentType.music,
        usageType: AndroidUsageType.media,
        audioFocus: AndroidAudioFocus.gain, // 오디오 포커스 확보 (자동 덕킹 방지)
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: {AVAudioSessionOptions.mixWithOthers},
      ),
    );

    // 음성: 오디오 포커스 없이 재생 → BGM 포커스를 뺏지 않음
    // media 타입으로 설정하여 볼륨이 더 크게 들리도록 함
    final voiceContext = AudioContext(
      android: AudioContextAndroid(
        isSpeakerphoneOn: false,
        audioMode: AndroidAudioMode.normal,
        stayAwake: false,
        contentType:
            AndroidContentType.music, // sonification → music으로 변경 (볼륨 증가)
        usageType: AndroidUsageType
            .media, // assistanceSonification → media로 변경 (볼륨 증가)
        audioFocus: AndroidAudioFocus.none, // 포커스 요청 안 함 (BGM 포커스 유지)
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: {AVAudioSessionOptions.mixWithOthers},
      ),
    );

    _bgmPlayer.setAudioContext(bgmContext);
    _audioPlayer.setAudioContext(voiceContext);
    debugPrint('[SOUND] 오디오 컨텍스트 설정 완료 (BGM: gain, 음성: none)');
  }

  // BGM 상태 모니터링 초기화 (Android에서 일시정지 방지)
  void _initBgmMonitoring() {
    // BGM 플레이어 상태 변화 감지 (상태 변화가 있을 때만 처리)
    _bgmStateSubscription = _bgmPlayer.onPlayerStateChanged.listen((
      PlayerState state,
    ) {
      if (_isBgmEnabled && !_isVoicePlaying) {
        // 음성 재생 중이 아닐 때 BGM이 일시정지되면 재개
        if (state == PlayerState.paused || state == PlayerState.stopped) {
          debugPrint('[BGM] 상태 변화 감지: BGM이 일시정지됨 (상태: $state) - 자동 재개 시도');
          _restoreBgmPlayback();
        }
      }
    });

    // 주기적 모니터링은 제거 (상태 변화 리스너만 사용하여 불필요한 볼륨 변경 방지)
    // 모니터링 타이머는 제거하여 볼륨이 갑자기 변경되는 버그 방지
  }

  // BGM 재생 복원 (일시정지/정지된 경우에만)
  Future<void> _restoreBgmPlayback() async {
    if (!_isBgmEnabled) return;

    try {
      final state = _bgmPlayer.state;
      // playing 상태에서는 아무것도 하지 않음 (볼륨 변경 방지)
      if (state == PlayerState.playing) {
        return;
      }

      if (state == PlayerState.paused) {
        await _bgmPlayer.resume();
        await _bgmPlayer.setVolume(
          _isVoicePlaying ? _bgmDuckVolume : _bgmVolume,
        );
        debugPrint(
          '[BGM] 모니터링: BGM 재개 완료 (볼륨: ${_isVoicePlaying ? _bgmDuckVolume : _bgmVolume})',
        );
      } else if (state == PlayerState.stopped) {
        // 완전히 정지된 경우에만 다시 시작
        await _bgmPlayer.setReleaseMode(ReleaseMode.loop);
        await _bgmPlayer.setVolume(
          _isVoicePlaying ? _bgmDuckVolume : _bgmVolume,
        );
        await _bgmPlayer.play(AssetSource(_currentBgmFile));
        debugPrint(
          '[BGM] 모니터링: BGM 재시작 완료 (볼륨: ${_isVoicePlaying ? _bgmDuckVolume : _bgmVolume})',
        );
      }
    } catch (e) {
      debugPrint('[BGM] 모니터링: 재생 복원 실패: $e');
    }
  }

  // ========== 리스너 ==========

  void _initPlayerListener() {
    _playerCompleteSubscription = _audioPlayer.onPlayerComplete.listen((_) {
      _handleSoundComplete();
    });
  }

  void _handleSoundComplete() {
    _bgmRestoreTimer?.cancel();
    _isVoicePlaying = false;
    if (_currentPlayingCommand != null) {
      final command = _currentPlayingCommand!;
      _playingSounds[command] = false;
      _currentPlayingCommand = null;
      debugPrint('[SOUND_DEBUG] 음성 파일 재생 완료: $command');
    }
    // 모든 재생 상태 초기화 (혹시 남아있는 것 방지)
    _playingSounds.clear();
    // BGM 볼륨 복원 (약간의 지연을 두어 Android 오디오 포커스 문제 방지)
    Future.delayed(const Duration(milliseconds: 100), () {
      _restoreBgm();
    });
  }

  // ========== BGM 관련 메서드 ==========

  Future<void> startBgm({String? bgmFile}) async {
    if (bgmFile != null) {
      _currentBgmFile = bgmFile;
    }

    try {
      await _bgmPlayer.setReleaseMode(ReleaseMode.loop);
      await _bgmPlayer.setVolume(_bgmVolume);
      await _bgmPlayer.play(AssetSource(_currentBgmFile));
      _isBgmEnabled = true;
      debugPrint('[BGM] 배경음악 시작: $_currentBgmFile (볼륨: $_bgmVolume)');
    } catch (e) {
      debugPrint('[BGM] 배경음악 시작 실패: $e');
    }
  }

  Future<void> stopBgm() async {
    try {
      _isBgmEnabled = false; // stop() 전에 플래그 해제 (모니터링 리스너가 재시작하지 않도록)
      await _bgmPlayer.stop();
      debugPrint('[BGM] 배경음악 정지');
    } catch (e) {
      debugPrint('[BGM] 배경음악 정지 실패: $e');
    }
  }

  Future<void> pauseBgm() async {
    try {
      await _bgmPlayer.pause();
      debugPrint('[BGM] 배경음악 일시정지');
    } catch (e) {
      debugPrint('[BGM] 배경음악 일시정지 실패: $e');
    }
  }

  Future<void> resumeBgm() async {
    try {
      await _bgmPlayer.resume();
      debugPrint('[BGM] 배경음악 재개');
    } catch (e) {
      debugPrint('[BGM] 배경음악 재개 실패: $e');
    }
  }

  Future<void> setBgmVolume(double volume) async {
    _bgmVolume = volume.clamp(0.0, 1.0);
    if (_isBgmEnabled) {
      await _bgmPlayer.setVolume(_bgmVolume);
    }
    debugPrint('[BGM] 볼륨 설정: $_bgmVolume');
  }

  void setBgmDuckVolume(double volume) {
    _bgmDuckVolume = volume.clamp(0.0, 1.0);
  }

  bool get isBgmEnabled => _isBgmEnabled;
  double get bgmVolume => _bgmVolume;
  double get voiceVolume => _voiceVolume;

  Future<File> _getSoundConfigFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/sound_config.json');
  }

  Future<void> loadSettings() async {
    if (_settingsLoaded) return;
    try {
      final file = await _getSoundConfigFile();
      if (await file.exists()) {
        final json =
            jsonDecode(await file.readAsString()) as Map<String, dynamic>;
        _voiceVolume =
            (json['voiceVolume'] as num?)?.toDouble().clamp(0.0, 1.0) ?? 1.0;
        await _audioPlayer.setVolume(_voiceVolume);
        debugPrint('[SOUND] 안내음성 볼륨 로드: $_voiceVolume');
      }
    } catch (e) {
      debugPrint('[SOUND] 안내음성 설정 로드 실패: $e');
    } finally {
      _settingsLoaded = true;
    }
  }

  // 안내음성 볼륨 설정
  Future<void> setVoiceVolume(double volume) async {
    _voiceVolume = volume.clamp(0.0, 1.0);
    await _audioPlayer.setVolume(_voiceVolume);
    try {
      final file = await _getSoundConfigFile();
      await file.writeAsString(jsonEncode({'voiceVolume': _voiceVolume}));
    } catch (e) {
      debugPrint('[SOUND] 안내음성 설정 저장 실패: $e');
    }
    debugPrint('[SOUND] 안내음성 볼륨 설정: $_voiceVolume');
  }

  // BGM 볼륨 낮추기 (수동 덕킹 - OS 개입 없이 직접 볼륨 제어)
  Future<void> _duckBgm() async {
    if (_isBgmEnabled) {
      try {
        _isVoicePlaying = true;
        // BGM이 일시정지되어 있으면 재개
        final state = _bgmPlayer.state;
        if (state == PlayerState.paused || state == PlayerState.stopped) {
          await _restoreBgmPlayback();
        }
        // playing 상태일 때만 볼륨 변경
        if (state == PlayerState.playing) {
          await _bgmPlayer.setVolume(_bgmDuckVolume);
          debugPrint('[BGM] 덕킹: $_bgmVolume → $_bgmDuckVolume');
        }
      } catch (e) {
        debugPrint('[BGM] 덕킹 실패: $e');
      }
    }
  }

  // BGM 볼륨 복원
  Future<void> _restoreBgm() async {
    if (_isBgmEnabled) {
      try {
        _isVoicePlaying = false;
        final state = _bgmPlayer.state;
        // playing 상태일 때만 볼륨 복원 (일시정지/정지 상태에서는 복원하지 않음)
        if (state == PlayerState.playing) {
          await _bgmPlayer.setVolume(_bgmVolume);
          debugPrint('[BGM] 복원: → $_bgmVolume');
        }
        // 일시정지/정지 상태는 상태 변화 리스너가 처리
      } catch (e) {
        debugPrint('[BGM] 복원 실패: $e');
      }
    }
  }

  // ========== 음성 재생 ==========

  Future<void> playSound(String command) async {
    if (command.isEmpty) {
      debugPrint('[SOUND_DEBUG] 명령어가 비어있습니다 - 소리 재생 불가');
      return;
    }

    if (_playingSounds[command] == true) {
      debugPrint('[SOUND_DEBUG] 이미 재생 중인 음성: $command');
      return;
    }

    final soundFile = _soundMapping[command];
    if (soundFile == null) {
      debugPrint('[SOUND_DEBUG] 알 수 없는 명령어: $command - 소리 재생 불가');
      return;
    }

    try {
      // 이전 음성이 재생 중이었으면 상태 정리
      if (_currentPlayingCommand != null) {
        _playingSounds[_currentPlayingCommand!] = false;
      }
      _bgmRestoreTimer?.cancel();

      _playingSounds[command] = true;
      _currentPlayingCommand = command;
      _isVoicePlaying = true;
      debugPrint('[SOUND_DEBUG] 음성 재생 시도: 명령어=$command, 파일=$soundFile');

      // BGM 볼륨 낮추기 (수동 덕킹)
      await _duckBgm();

      // 안내음성 볼륨 설정
      await _audioPlayer.setVolume(_voiceVolume);
      await _audioPlayer.play(AssetSource(soundFile));
      debugPrint('[SOUND_DEBUG] 음성 파일 재생 시작: $soundFile (볼륨: $_voiceVolume)');

      // 안전 타이머: 5초 후에도 onPlayerComplete가 안 오면 강제 복원
      _bgmRestoreTimer = Timer(const Duration(seconds: 5), () {
        debugPrint('[BGM] 안전 타이머: 음성 완료 이벤트 미수신 → BGM 복원');
        _playingSounds.clear();
        _currentPlayingCommand = null;
        _restoreBgm();
      });
    } catch (e) {
      debugPrint('[SOUND_DEBUG] 소리 재생 실패: $e');
      debugPrint('[SOUND_DEBUG] 파일 경로: $soundFile');
      _playingSounds[command] = false;
      _currentPlayingCommand = null;
      _isVoicePlaying = false;
      await _restoreBgm();
    }
  }

  // 제품 분리 안내 음성 (초벌 30초 메뉴 전용)
  Future<void> playSeparateProduct() async {
    await playSound('SEPARATE');
  }

  // 1번 바스켓으로 옮기기 안내 음성 (초벌 30초 메뉴 - 딜레이 팝업)
  Future<void> playMoveToBasket1() async {
    await playSound('MOVE_B1');
  }

  // 초벌 완료 음성 재생 (기존 호환성 유지)
  Future<void> playPreFryerComplete() async {
    await playSound('PRE_FRYER_COMPLETE');
  }

  // 꺼내기 시작 음성 재생 (바스켓 번호: 1~6)
  Future<void> playOutputStart(int basketNumber) async {
    if (basketNumber >= 1 && basketNumber <= 6) {
      await playSound('OUTPUT_START_$basketNumber');
    }
  }

  // 비프음 재생 (2초만)
  Future<void> playBeep() async {
    final player = AudioPlayer();
    await player.setVolume(_voiceVolume);
    await player.setSource(AssetSource('sound/beep.mp3'));
    await player.resume();
    Future.delayed(const Duration(seconds: 2), () {
      player.stop();
      player.dispose();
    });
  }

  // 조리완료 음성 재생
  Future<void> playOutputComplete() async {
    await playSound('OUTPUT_COMPLETE');
  }

  // 이동 시작 음성 재생 (바스켓 번호: 2~6)
  Future<void> playMoveStart(int basketNumber) async {
    if (basketNumber >= 2 && basketNumber <= 6) {
      await playSound('MOVE_${basketNumber}_START');
    }
  }

  // 비상정지 음성 재생
  Future<void> playEmergencyStop() async {
    await playSound('EMERGENCY_STOP');
  }

  // 비상정지 해제 음성 재생
  Future<void> playEmergencyRelease() async {
    await playSound('EMERGENCY_RELEASE');
  }

  // 리소스 정리
  void dispose() {
    _playerCompleteSubscription?.cancel();
    _bgmStateSubscription?.cancel();
    _bgmMonitorTimer?.cancel();
    _bgmRestoreTimer?.cancel();
    _audioPlayer.dispose();
    _bgmPlayer.dispose();
  }
}
