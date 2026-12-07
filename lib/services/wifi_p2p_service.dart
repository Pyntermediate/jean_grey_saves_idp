import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'contact_vault.dart';
import 'real_ble_service.dart';

class WfdTransferProgress {
  final int bytesTransferred;
  final int totalBytes;
  final double progressPercent;

  const WfdTransferProgress({
    required this.bytesTransferred,
    required this.totalBytes,
    required this.progressPercent,
  });
}

class WifiP2pService {
  WifiP2pService._privateConstructor();
  static final WifiP2pService instance = WifiP2pService._privateConstructor();

  static const MethodChannel _channel = MethodChannel('com.example.flare/wifi_p2p');
  static const EventChannel _eventChannel = EventChannel('com.example.flare/wifi_p2p_events');

  bool _isInitialized = false;
  bool isHostMode = false;
  bool isClientMode = false;

  StreamSubscription? _eventSub;
  Completer<void>? _clientConnectedCompleter;

  final _connectionStatusController = StreamController<String>.broadcast();
  Stream<String> get connectionStatusStream => _connectionStatusController.stream;

  final _receiveProgressController = StreamController<WfdTransferProgress>.broadcast();
  Stream<WfdTransferProgress> get receiveProgressStream => _receiveProgressController.stream;

  final _sendProgressController = StreamController<WfdTransferProgress>.broadcast();
  Stream<WfdTransferProgress> get sendProgressStream => _sendProgressController.stream;

  final _transferCompleteController = StreamController<String>.broadcast();
  Stream<String> get transferCompleteStream => _transferCompleteController.stream;

  final _sendCompleteController = StreamController<String>.broadcast();
  Stream<String> get sendCompleteStream => _sendCompleteController.stream;

  Future<void> initialize({bool requestPermissions = false}) async {
    if (!_isInitialized) {
      _eventSub = _eventChannel.receiveBroadcastStream().listen((raw) {
        if (raw is! Map) return;
        final type = raw['type']?.toString() ?? '';
        switch (type) {
          case 'STATUS':
            final msg = raw['message']?.toString() ?? '';
            if (msg.isNotEmpty) {
              _connectionStatusController.add(msg);
              if (msg == 'Disconnected.') {
                isHostMode = false;
                isClientMode = false;
                RealBleService.instance.setWifiDirectActive(false);
              }
            }
            break;

          case 'CLIENT_CONNECTED':
            if (_clientConnectedCompleter != null && !_clientConnectedCompleter!.isCompleted) {
              _clientConnectedCompleter!.complete();
            }
            break;

          case 'SEND_PROGRESS':
            final sent = (raw['bytesTransferred'] as num?)?.toInt() ?? 0;
            final total = (raw['totalBytes'] as num?)?.toInt() ?? 0;
            final pct = (raw['progressPercent'] as num?)?.toDouble() ?? 0.0;
            _sendProgressController.add(WfdTransferProgress(
              bytesTransferred: sent,
              totalBytes: total,
              progressPercent: pct,
            ));
            break;

          case 'RECEIVE_PROGRESS':
            final rec = (raw['bytesTransferred'] as num?)?.toInt() ?? 0;
            final total = (raw['totalBytes'] as num?)?.toInt() ?? 0;
            final pct = (raw['progressPercent'] as num?)?.toDouble() ?? 0.0;
            _receiveProgressController.add(WfdTransferProgress(
              bytesTransferred: rec,
              totalBytes: total,
              progressPercent: pct,
            ));
            break;

          case 'SEND_COMPLETE':
            isHostMode = false;
            RealBleService.instance.setWifiDirectActive(false);
            if (_clientConnectedCompleter != null && !_clientConnectedCompleter!.isCompleted) {
              _clientConnectedCompleter!.complete();
            }
            final fileName = raw['fileName']?.toString() ?? '';
            _sendCompleteController.add(fileName);
            break;

          case 'RECEIVE_COMPLETE':
            isClientMode = false;
            RealBleService.instance.setWifiDirectActive(false);
            final filePath = raw['filePath']?.toString() ?? '';
            if (filePath.isNotEmpty) {
              _transferCompleteController.add(filePath);
            }
            break;
        }
      }, onError: (_) {});

      _isInitialized = true;
    }

    if (requestPermissions && Platform.isAndroid) {
      await _ensureRuntimePermissions();
    }
  }

  Future<bool> _ensureRuntimePermissions() async {
    if (!Platform.isAndroid) return true;
    try {
      if (!await Permission.locationWhenInUse.isGranted) {
        await Permission.locationWhenInUse.request();
      }
    } catch (_) {}

    try {
      if (!await Permission.nearbyWifiDevices.isGranted) {
        await Permission.nearbyWifiDevices.request();
      }
    } catch (_) {}

    final locGranted = await Permission.locationWhenInUse.isGranted;
    bool nearbyGranted = true;
    try {
      nearbyGranted = await Permission.nearbyWifiDevices.isGranted;
    } catch (_) {
      nearbyGranted = true;
    }
    return locGranted && nearbyGranted;
  }

  Future<String?> startHosting({required String filePath}) async {
    await initialize(requestPermissions: false);

    final permsOk = await _ensureRuntimePermissions();
    if (!permsOk) {
      return 'ERROR|Please allow Location & Nearby Wi-Fi Devices permissions';
    }

    RealBleService.instance.setWifiDirectActive(true);
    isClientMode = false;
    _clientConnectedCompleter = Completer<void>();

    // Derive deterministic 4-hex tag from persistent identity so Android caches peer approval
    final pubKey = ContactVault.myKeyPair['publicKey'] ?? 'FLARE';
    final hashHex = (RealBleService.instance.consistentHash(pubKey) & 0xFFFF)
        .toRadixString(16)
        .toUpperCase()
        .padLeft(4, '0');

    try {
      final response = await _channel.invokeMethod<String>('startHosting', {
        'filePath': filePath,
        'deviceTag': hashHex,
      });

      if (response != null && response.startsWith('WFD|')) {
        isHostMode = true;
        return response;
      }

      isHostMode = false;
      RealBleService.instance.setWifiDirectActive(false);
      return response ?? 'ERROR|Failed to start Wi-Fi Direct hotspot';
    } catch (e) {
      isHostMode = false;
      RealBleService.instance.setWifiDirectActive(false);
      return 'ERROR|Exception: $e';
    }
  }

  Future<void> waitForClient() async {
    if (!isHostMode) return;
    final completer = _clientConnectedCompleter;
    if (completer == null || completer.isCompleted) return;
    try {
      await completer.future.timeout(const Duration(seconds: 60));
    } catch (_) {
      _connectionStatusController.add('Connection timed out: Peer took too long to connect.');
      throw Exception('Peer failed to join in time.');
    }
  }

  Future<void> sendFile(File file) async {
    // File is already staged directly in native ServerSocket during startHosting()
    // so streaming begins at full hardware speed the instant the peer connects.
  }

  Future<bool> connectToHost(String ssid, String password) async {
    await initialize(requestPermissions: false);

    final permsOk = await _ensureRuntimePermissions();
    if (!permsOk) {
      _connectionStatusController.add('Permission denied: Allow Nearby Wi-Fi & Location.');
      return false;
    }

    RealBleService.instance.setWifiDirectActive(true);
    isHostMode = false;
    isClientMode = true;

    try {
      final dir = await getApplicationDocumentsDirectory();
      final connected = await _channel.invokeMethod<bool>('connectAndReceive', {
        'ssid': ssid,
        'psk': password,
        'saveDir': dir.path,
      });

      if (connected == true) {
        return true;
      } else {
        isClientMode = false;
        RealBleService.instance.setWifiDirectActive(false);
        return false;
      }
    } catch (e) {
      isClientMode = false;
      RealBleService.instance.setWifiDirectActive(false);
      _connectionStatusController.add('Connection error: $e');
      return false;
    }
  }

  void clearStatus() {
    _connectionStatusController.add('Disconnected.');
  }

  Future<void> stop() async {
    isHostMode = false;
    isClientMode = false;
    if (_clientConnectedCompleter != null && !_clientConnectedCompleter!.isCompleted) {
      _clientConnectedCompleter!.completeError(Exception('Stopped'));
    }
    _clientConnectedCompleter = null;
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
    RealBleService.instance.setWifiDirectActive(false);
    _connectionStatusController.add('Disconnected.');
  }

  void dispose() {
    _eventSub?.cancel();
  }
}
