import 'dart:io';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/notification_service.dart';
import '../services/theme_manager.dart';

class MeshReadinessSheet extends StatefulWidget {
  const MeshReadinessSheet({super.key});

  static Future<void> show(BuildContext context) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => const MeshReadinessSheet(),
    );
  }

  static Future<void> checkAndShowIfNeeded(BuildContext context) async {
    if (!Platform.isAndroid) return;
    try {
      final isBt = await NotificationService.instance.isBluetoothOn();
      final isLoc = await NotificationService.instance.isLocationEnabled();
      final isBat = await NotificationService.instance.isBatteryOptimizationIgnored();
      final isPowerSave = await NotificationService.instance.isPowerSaveMode();
      final isService = await NotificationService.instance.isForegroundServiceRunning();
      final prefs = await SharedPreferences.getInstance();
      final isMule = prefs.getBool('is_mule_enabled') ?? true;
      final isRelayReady = isMule && isService;

      bool perms = true;
      try {
        final btScan = await Permission.bluetoothScan.isGranted;
        final btAdv = await Permission.bluetoothAdvertise.isGranted;
        final loc = await Permission.locationWhenInUse.isGranted;
        perms = btScan && btAdv && loc;
      } catch (_) {
        perms = true;
      }

      final isAllGreen = isBt && isLoc && isBat && !isPowerSave && perms && isRelayReady;
      if (!isAllGreen && context.mounted) {
        await show(context);
      }
    } catch (_) {}
  }

  @override
  State<MeshReadinessSheet> createState() => _MeshReadinessSheetState();
}

class _MeshReadinessSheetState extends State<MeshReadinessSheet> with WidgetsBindingObserver {
  bool _isBluetoothOn = false;
  bool _isLocationEnabled = false;
  bool _isBatteryOptimizationIgnored = false;
  bool _isPowerSaveMode = false;
  bool _arePermissionsGranted = false;
  bool _isRelayReady = false;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshAllStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshAllStatus();
    }
  }

  Future<void> _refreshAllStatus() async {
    if (!Platform.isAndroid) {
      if (mounted) setState(() => _isLoading = false);
      return;
    }

    final isBt = await NotificationService.instance.isBluetoothOn();
    final isLoc = await NotificationService.instance.isLocationEnabled();
    final isBat = await NotificationService.instance.isBatteryOptimizationIgnored();
    final isPowerSave = await NotificationService.instance.isPowerSaveMode();
    final isService = await NotificationService.instance.isForegroundServiceRunning();
    final prefs = await SharedPreferences.getInstance();
    final isMule = prefs.getBool('is_mule_enabled') ?? true;
    final isRelayReady = isMule && isService;

    bool perms = true;
    try {
      final btScan = await Permission.bluetoothScan.isGranted;
      final btAdv = await Permission.bluetoothAdvertise.isGranted;
      final loc = await Permission.locationWhenInUse.isGranted;
      bool nearbyWifi = true;
      try {
        nearbyWifi = await Permission.nearbyWifiDevices.isGranted;
      } catch (_) {
        nearbyWifi = true;
      }
      perms = btScan && btAdv && loc && nearbyWifi;
    } catch (_) {
      perms = true;
    }

    if (mounted) {
      setState(() {
        _isBluetoothOn = isBt;
        _isLocationEnabled = isLoc;
        _isBatteryOptimizationIgnored = isBat;
        _isPowerSaveMode = isPowerSave;
        _arePermissionsGranted = perms;
        _isRelayReady = isRelayReady;
        _isLoading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0D1117) : const Color(0xFFFFFFFF),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(
            color: isDark ? Colors.white12 : Colors.black12,
            width: 1.0,
          ),
        ),
      ),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Handle bar
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: isDark ? Colors.white24 : Colors.black26,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Header
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                'Mesh Diagnostics',
                style: GoogleFonts.outfit(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: isDark ? Colors.white : Colors.black,
                ),
              ),
            ),
            const SizedBox(height: 16),

            if (_isLoading)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                ),
              )
            else ...[
              _buildRow(
                title: 'Bluetooth',
                isReady: _isBluetoothOn,
                isDark: isDark,
                actionLabel: 'Enable',
                onAction: () async {
                  await NotificationService.instance.requestEnableBluetooth();
                  await Future.delayed(const Duration(milliseconds: 600));
                  _refreshAllStatus();
                },
              ),
              Divider(color: isDark ? Colors.white10 : Colors.black12, height: 1),
              _buildRow(
                title: 'Location Services',
                isReady: _isLocationEnabled,
                isDark: isDark,
                actionLabel: 'Enable',
                onAction: () async {
                  await NotificationService.instance.openLocationSettings();
                },
              ),
              Divider(color: isDark ? Colors.white10 : Colors.black12, height: 1),
              _buildRow(
                title: 'Battery Optimization Disabled',
                isReady: _isBatteryOptimizationIgnored,
                isDark: isDark,
                actionLabel: 'Disable',
                onAction: () async {
                  await NotificationService.instance.requestIgnoreBatteryOptimization();
                },
              ),
              Divider(color: isDark ? Colors.white10 : Colors.black12, height: 1),
              _buildRow(
                title: 'Power Saving Mode Disabled',
                isReady: !_isPowerSaveMode,
                isDark: isDark,
                actionLabel: 'Disable',
                onAction: () async {
                  await NotificationService.instance.openBatterySaverSettings();
                },
              ),
              Divider(color: isDark ? Colors.white10 : Colors.black12, height: 1),
              _buildRow(
                title: 'System Permissions',
                isReady: _arePermissionsGranted,
                isDark: isDark,
                actionLabel: 'Enable',
                onAction: () async {
                  try {
                    await [
                      Permission.bluetoothScan,
                      Permission.bluetoothAdvertise,
                      Permission.bluetoothConnect,
                      Permission.locationWhenInUse,
                      Permission.nearbyWifiDevices,
                      Permission.notification,
                    ].request();
                    _refreshAllStatus();
                  } catch (_) {}
                },
              ),
              Divider(color: isDark ? Colors.white10 : Colors.black12, height: 1),
              _buildRow(
                title: '24/7 Sleep Reception & Relay',
                isReady: _isRelayReady,
                isDark: isDark,
                actionLabel: 'Enable',
                onAction: () async {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setBool('is_mule_enabled', true);
                  await NotificationService.instance.startMuleService();
                  await Future.delayed(const Duration(milliseconds: 600));
                  _refreshAllStatus();
                },
              ),
            ],
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }

  Widget _buildRow({
    required String title,
    required bool isReady,
    required bool isDark,
    required VoidCallback onAction,
    String actionLabel = 'Enable',
  }) {
    return InkWell(
      onTap: isReady ? null : onAction,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 13.0),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                title,
                style: GoogleFonts.outfit(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: isDark ? Colors.white : Colors.black,
                ),
              ),
            ),
            const SizedBox(width: 12),
            if (isReady)
              Text(
                'Ready',
                style: GoogleFonts.outfit(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF34C759),
                ),
              )
            else
              Text(
                actionLabel,
                style: GoogleFonts.outfit(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: ThemeManager.mutedRed(isDark),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
