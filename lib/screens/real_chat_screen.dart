import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import '../utils/profile_helper.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/models.dart';
import '../services/contact_vault.dart';
import '../services/file_saver/file_saver.dart';
import '../services/real_ble_service.dart';
import '../services/theme_manager.dart';
import '../services/wifi_p2p_service.dart';

class ChatMessageItem {
  final String id;
  final String sender;
  final String text;
  final String? fileName;
  final int? fileSizeKb;
  final Uint8List? fileBytes;
  final String? filePath;
  final DateTime time;
  final bool isMe;
  final bool isEncrypted;
  final bool isSos;
  final String? transferSpeed;
  final bool isDelivered;
  final bool isSeen;
  final int hopCount;
  final bool isLongRange;

  ChatMessageItem({
    required this.id,
    required this.sender,
    required this.text,
    this.fileName,
    this.fileSizeKb,
    this.fileBytes,
    this.filePath,
    required this.time,
    required this.isMe,
    this.isEncrypted = false,
    this.isSos = false,
    this.transferSpeed,
    this.isDelivered = false,
    this.isSeen = true,
    this.hopCount = 0,
    this.isLongRange = false,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'sender': sender,
    'text': text,
    'fileName': fileName,
    'fileSizeKb': fileSizeKb,
    'filePath': filePath,
    'time': time.toIso8601String(),
    'isMe': isMe,
    'isEncrypted': isEncrypted,
    'isSos': isSos,
    'transferSpeed': transferSpeed,
    'isDelivered': isDelivered,
    'isSeen': isSeen,
    'hopCount': hopCount,
    'isLongRange': isLongRange,
  };

  factory ChatMessageItem.fromJson(Map<String, dynamic> json) => ChatMessageItem(
    id: json['id'],
    sender: json['sender'],
    text: json['text'],
    fileName: json['fileName'],
    fileSizeKb: json['fileSizeKb'],
    filePath: json['filePath'],
    time: DateTime.parse(json['time']),
    isMe: json['isMe'],
    isEncrypted: json['isEncrypted'] ?? false,
    isSos: json['isSos'] ?? false,
    transferSpeed: json['transferSpeed'],
    isDelivered: json['isDelivered'] ?? false,
    isSeen: json['isSeen'] ?? true,
    hopCount: (json['hopCount'] as num?)?.toInt() ?? 0,
    isLongRange: (json['isLongRange'] as bool?) ?? false,
  );

  ChatMessageItem copyWith({
    String? id,
    String? sender,
    String? text,
    String? fileName,
    int? fileSizeKb,
    Uint8List? fileBytes,
    String? filePath,
    DateTime? time,
    bool? isMe,
    bool? isEncrypted,
    bool? isSos,
    String? transferSpeed,
    bool? isDelivered,
    bool? isSeen,
    int? hopCount,
    bool? isLongRange,
  }) => ChatMessageItem(
    id: id ?? this.id,
    sender: sender ?? this.sender,
    text: text ?? this.text,
    fileName: fileName ?? this.fileName,
    fileSizeKb: fileSizeKb ?? this.fileSizeKb,
    fileBytes: fileBytes ?? this.fileBytes,
    filePath: filePath ?? this.filePath,
    time: time ?? this.time,
    isMe: isMe ?? this.isMe,
    isEncrypted: isEncrypted ?? this.isEncrypted,
    isSos: isSos ?? this.isSos,
    transferSpeed: transferSpeed ?? this.transferSpeed,
    isDelivered: isDelivered ?? this.isDelivered,
    isSeen: isSeen ?? this.isSeen,
    hopCount: hopCount ?? this.hopCount,
    isLongRange: isLongRange ?? this.isLongRange,
  );

  bool get isImage {
    if (fileName == null) return false;
    final ext = fileName!.toLowerCase();
    return ext.endsWith('.jpg') ||
        ext.endsWith('.jpeg') ||
        ext.endsWith('.png') ||
        ext.endsWith('.webp') ||
        ext.endsWith('.gif');
  }
}

class RealChatScreen extends StatefulWidget {
  const RealChatScreen({super.key});

  static final ValueNotifier<bool> isChatOpenNotifier = ValueNotifier<bool>(false);

  @override
  State<RealChatScreen> createState() => _RealChatScreenState();
}

class _RealChatScreenState extends State<RealChatScreen>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  @override
  bool get wantKeepAlive => true;

  final _ble = RealBleService.instance;
  final TextEditingController _msgController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final AnimationController _chatTransitionController;
  late final Animation<double> _chatTransitionCurve;
  String? _pressedContactId;
  static final Map<String, DateTime> _syncPromptCooldowns = {};
  static final Set<String> _rejectedSyncKeys = {};
  static bool _isSyncDialogShowing = false;

  String _selectedContactId = 'broadcast';
  String? _attachedFileName;
  int? _attachedFileSizeKb;
  Uint8List? _attachedFileBytes;
  String? _attachedFilePath;
  bool _isSending = false;
  String? _pendingWfdMessage;
  String? _pendingWfdSenderId; // Keep track of who sent the pending file

  final List<ChatMessageItem> _messages = [];
  Map<String, String> _lastMessages = {};
  Map<String, DateTime> _lastMessageTimes = {};
  Map<String, int> _unreadCounts = {};

  Timer? _inAppNotifyDebounceTimer;
  int _inAppNotifyTotalCount = 0;
  final Set<String> _inAppNotifySenders = {};
  
  StreamSubscription? _sub;
  StreamSubscription? _transferCompleteSub;
  StreamSubscription? _sentFilesSub;
  StreamSubscription? _historySub;
  StreamSubscription? _peerSub;
  StreamSubscription? _txSub;
  List<String> _unknownPeerIds = [];

  Future<void> _loadLastMessages() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final newMap = <String, String>{};
      final newTimeMap = <String, DateTime>{};
      final newUnreadMap = <String, int>{};
      
      final broadcastSaved = prefs.getStringList('chat_broadcast') ?? [];
      if (broadcastSaved.isNotEmpty) {
        try {
          final list = broadcastSaved.map((e) => ChatMessageItem.fromJson(jsonDecode(e))).toList();
          final lastMsg = list.last;
          final prefix = lastMsg.isMe ? 'You: ' : '${lastMsg.sender}: ';
          final content = lastMsg.text.isNotEmpty ? lastMsg.text : (lastMsg.fileName != null ? '[Attachment]' : '');
          newMap['broadcast'] = '$prefix$content';
          newTimeMap['broadcast'] = lastMsg.time;
          final unread = list.where((m) => !m.isMe && !m.isSeen).length;
          newUnreadMap['broadcast'] = unread;
        } catch (_) {}
      }
      
      for (final c in ContactVault.contacts) {
        final saved = prefs.getStringList('chat_${c.id}') ?? [];
        if (saved.isNotEmpty) {
          try {
            final list = saved.map((e) => ChatMessageItem.fromJson(jsonDecode(e))).toList();
            final lastMsg = list.last;
            final prefix = lastMsg.isMe ? 'You: ' : '${lastMsg.sender}: ';
            final content = lastMsg.text.isNotEmpty ? lastMsg.text : (lastMsg.fileName != null ? '[Attachment]' : '');
            newMap[c.id] = '$prefix$content';
            newTimeMap[c.id] = lastMsg.time;
            final unread = list.where((m) => !m.isMe && !m.isSeen).length;
            newUnreadMap[c.id] = unread;
          } catch (_) {}
        }
      }

      final List<String> unknownIds = [];
      final allPeerKeys = prefs.getKeys().where((k) => k.startsWith('chat_peer_')).toList();
      for (final key in allPeerKeys) {
        final peerId = key.substring(5); // e.g. 'peer_1234'
        final pHash = int.tryParse(peerId.substring(5)) ?? 0;
        final alreadyInContacts = ContactVault.contacts.any((c) =>
            ContactVault.matchesSender(c, pHash));
        
        final saved = prefs.getStringList(key) ?? [];
        if (saved.isNotEmpty) {
          if (!alreadyInContacts) {
            unknownIds.add(peerId);
          }
          try {
            final list = saved.map((e) => ChatMessageItem.fromJson(jsonDecode(e))).toList();
            final lastMsg = list.last;
            final prefix = lastMsg.isMe ? 'You: ' : '${lastMsg.sender}: ';
            final content = lastMsg.text.isNotEmpty ? lastMsg.text : (lastMsg.fileName != null ? '[Attachment]' : '');
            newMap[peerId] = '$prefix$content';
            newTimeMap[peerId] = lastMsg.time;
            final unread = list.where((m) => !m.isMe && !m.isSeen).length;
            newUnreadMap[peerId] = unread;
          } catch (_) {}
        }
      }

      unknownIds.sort((a, b) {
        final ta = newTimeMap[a];
        final tb = newTimeMap[b];
        if (ta == null && tb == null) return 0;
        if (ta == null) return 1;
        if (tb == null) return -1;
        return tb.compareTo(ta);
      });

      if (mounted) {
        setState(() {
          _lastMessages = newMap;
          _lastMessageTimes = newTimeMap;
          _unreadCounts = newUnreadMap;
          _unknownPeerIds = unknownIds;
        });
      }
    } catch (_) {}
  }

  String _formatConversationTime(DateTime time) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDay = DateTime(time.year, time.month, time.day);
    final diffDays = today.difference(msgDay).inDays;
    if (diffDays <= 0) {
      return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    } else if (diffDays == 1) {
      return 'Yesterday';
    } else if (diffDays < 7) {
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      return days[time.weekday - 1];
    } else {
      return '${time.day.toString().padLeft(2, '0')}/${time.month.toString().padLeft(2, '0')}';
    }
  }

  Future<void> _markConversationAsSeen(String contactId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('chat_$contactId') ?? [];
      if (saved.isNotEmpty) {
        bool modified = false;
        final updatedList = <String>[];
        for (final raw in saved) {
          try {
            final item = ChatMessageItem.fromJson(jsonDecode(raw));
            if (!item.isMe && !item.isSeen) {
              updatedList.add(jsonEncode(item.copyWith(isSeen: true).toJson()));
              modified = true;
            } else {
              updatedList.add(raw);
            }
          } catch (_) {
            updatedList.add(raw);
          }
        }
        if (modified) {
          await prefs.setStringList('chat_$contactId', updatedList);
        }
      }
      if (mounted) {
        setState(() {
          _unreadCounts[contactId] = 0;
          if (_selectedContactId == contactId) {
            for (int i = 0; i < _messages.length; i++) {
              if (!_messages[i].isMe && !_messages[i].isSeen) {
                _messages[i] = _messages[i].copyWith(isSeen: true);
              }
            }
          }
        });
      }
    } catch (e) {
      debugPrint("Error marking conversation as seen: $e");
    }
  }

  void _triggerDebouncedInAppNotification(String senderName) {
    _inAppNotifyTotalCount++;
    _inAppNotifySenders.add(senderName);

    _inAppNotifyDebounceTimer?.cancel();
    _inAppNotifyDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;

      final count = _inAppNotifyTotalCount;
      final sendersList = _inAppNotifySenders.toList();
      _inAppNotifyTotalCount = 0;
      _inAppNotifySenders.clear();

      if (count == 0) return;

      String notificationText;
      if (sendersList.length == 1) {
        final sender = sendersList.first;
        if (count == 1) {
          notificationText = 'New message from $sender';
        } else {
          notificationText = '$count new messages from $sender';
        }
      } else {
        final senderSummary = sendersList.join(', ');
        notificationText = '$count new messages from $senderSummary';
      }

      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(notificationText, style: GoogleFonts.outfit(fontWeight: FontWeight.w600)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    });
  }

  Future<void> _loadMessages() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList('chat_$_selectedContactId') ?? [];
      if (mounted) {
        setState(() {
          _messages.clear();
          _messages.addAll(saved.map((e) => ChatMessageItem.fromJson(jsonDecode(e))));
        });
        _scrollToBottom();
      }
      _markConversationAsSeen(_selectedContactId);
    } catch (e) {
      debugPrint("Error loading messages: $e");
    }
  }

  Future<void> _clearChatHistory() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        return AlertDialog(
          backgroundColor: Theme.of(ctx).cardColor,
          title: Text('Clear chat history?', style: GoogleFonts.outfit(fontWeight: FontWeight.bold, fontSize: 18)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('Cancel', style: TextStyle(color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: ThemeManager.mutedRed(isDark)),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Clear', style: TextStyle(color: Colors.white)),
            ),
          ],
        );
      },
    );

    if (confirm != true) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('chat_$_selectedContactId');
    if (mounted) {
      setState(() {
        _messages.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Local chat history cleared for this conversation.'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  Future<void> _promptAddUnknownContact(String peerId) async {
    final pHash = int.tryParse(peerId.substring(5)) ?? 0;
    final hexStr = pHash.toRadixString(16).toUpperCase();
    final prefs = await SharedPreferences.getInstance();

    // Start fast 0x4B public-key discovery immediately while the user types the contact name
    final Future<String?> keyDiscoveryFuture = _ble.ensurePeerPublicKey(pHash, timeoutMs: 950);

    String editName = '';
    if (!mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) {
        final dialogIsDark = Theme.of(ctx).brightness == Brightness.dark;
        final dullBlue = ThemeManager.dullBlue(dialogIsDark);
        return AlertDialog(
          title: Text('Save as Contact', style: GoogleFonts.outfit(fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Assign a name for Peer #$hexStr to save them to your contact vault and establish verified two-way messaging.',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                autofocus: true,
                onChanged: (val) => editName = val,
                decoration: InputDecoration(
                  labelText: 'Contact Name',
                  hintText: 'e.g. Alice, Bob',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: dullBlue, width: 1.5),
                  ),
                ),
                textCapitalization: TextCapitalization.words,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: dullBlue,
                foregroundColor: Colors.white,
              ),
              onPressed: () async {
                String? resolvedKey = _ble.resolveRealPeerPubKey(pHash) ?? await keyDiscoveryFuture;
                if (resolvedKey == null || resolvedKey.isEmpty || ContactVault.isSyntheticKey(resolvedKey)) {
                  final stored = prefs.getString('unknown_pubkey_$pHash');
                  if (stored != null && stored.isNotEmpty && !ContactVault.isSyntheticKey(stored)) {
                    resolvedKey = stored;
                  }
                }

                String finalPubKey;
                if (resolvedKey != null && resolvedKey.isNotEmpty && !ContactVault.isSyntheticKey(resolvedKey)) {
                  finalPubKey = resolvedKey.toUpperCase().startsWith('PUB_KEY_')
                      ? resolvedKey.toUpperCase()
                      : 'PUB_KEY_${resolvedKey.toUpperCase()}';
                } else {
                  finalPubKey = ContactVault.generateKeyForHash(pHash).toUpperCase();
                }

                final cleanName = editName.trim().isEmpty ? 'Contact #$hexStr' : editName.trim();
                final newContactId = 'CONTACT_${DateTime.now().millisecondsSinceEpoch}';
                final newContact = ContactKey(
                  id: newContactId,
                  name: cleanName,
                  phoneNumber: '',
                  publicKey: finalPubKey,
                  isAppInstalled: true,
                  lastSynced: DateTime.now(),
                );

                await ContactVault.addContact(newContact);

                // Migrate messages from chat_peer_$pHash to chat_$newContactId
                final oldKey = 'chat_$peerId';
                final newKey = 'chat_$newContactId';
                final oldMsgs = prefs.getStringList(oldKey) ?? [];
                if (oldMsgs.isNotEmpty) {
                  await prefs.setStringList(newKey, oldMsgs);
                  await prefs.remove(oldKey);
                }

                // Decrypt any stashed messages from this peer now that they are a saved contact
                if (!ContactVault.isSyntheticKey(finalPubKey)) {
                  await _ble.decryptStashedMessagesForPeer(pHash, explicitPeerKey: finalPubKey);
                } else {
                  _ble.requestPeerPublicKeyIfNeeded(pHash);
                }

                // Share our verified public key back to the peer so both sides have real keys
                _ble.sendKeyExchangePacket(targetHash: pHash, subType: 2);

                if (ctx.mounted) Navigator.pop(ctx);

                if (mounted) {
                  setState(() {
                    _selectedContactId = newContactId;
                  });
                  _loadMessages();
                  _loadLastMessages();
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Saved "$cleanName" to contacts!'),
                      backgroundColor: ThemeManager.accentGreen,
                    ),
                  );
                }
              },
              child: const Text('Save Contact'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _saveMessages() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_messages.length > 30) {
        _messages.removeRange(0, _messages.length - 30);
      }
      final toSave = _messages.map((e) => jsonEncode(e.toJson())).toList();
      await prefs.setStringList('chat_$_selectedContactId', toSave);
      
      // Update the last message text and timestamp in memory
      if (_messages.isNotEmpty) {
        final lastMsg = _messages.last;
        final prefix = lastMsg.isMe ? 'You: ' : '${lastMsg.sender}: ';
        final content = lastMsg.text.isNotEmpty ? lastMsg.text : (lastMsg.fileName != null ? '[Attachment]' : '');
        _lastMessages[_selectedContactId] = '$prefix$content';
        _lastMessageTimes[_selectedContactId] = lastMsg.time;
      }
    } catch (_) {}
  }

  void _onContactsChanged() {
    _loadLastMessages();
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _chatTransitionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
      reverseDuration: const Duration(milliseconds: 240),
    );
    _chatTransitionCurve = CurvedAnimation(
      parent: _chatTransitionController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _ble.init();
    WifiP2pService.instance.initialize(requestPermissions: false);
    
    ContactVault.updateNotifier.addListener(_onContactsChanged);
    
    ContactVault.init().then((_) {
      _loadLastMessages();
      if (mounted) setState(() {});
    });

    _loadMessages();

    _historySub = RealBleService.messageHistoryNotifier.stream.listen((_) {
      if (mounted) {
        _loadMessages();
        _loadLastMessages();
      }
    });

    _peerSub = _ble.peerStream.listen((_) {
      if (mounted) setState(() {});
    });

    _txSub = _ble.activeTxStream.listen((_) {
      if (mounted) setState(() {});
    });

    // Listen for incoming Wi-Fi Direct files
    _transferCompleteSub = WifiP2pService.instance.transferCompleteStream.listen((filePath) async {
      if (!mounted) return;
      try {
        final file = File(filePath);
        if (!await file.exists()) return;
        final fileSize = await file.length();
        final sizeKb = (fileSize > 0) ? (fileSize / 1024).round() : 1;
        final rawFileName = filePath.split(RegExp(r'[/\\]')).last;
        final fileName = rawFileName.replaceFirst(RegExp(r'^\d+_'), '');
        final senderId = _pendingWfdSenderId ?? _selectedContactId;

        final chatItem = ChatMessageItem(
          id: 'WFD_${DateTime.now().millisecondsSinceEpoch}',
          sender: 'Direct Transfer',
          text: _pendingWfdMessage ?? 'Secured File Received',
          fileName: fileName,
          fileSizeKb: sizeKb,
          filePath: filePath,
          time: DateTime.now(),
          isMe: false,
          isEncrypted: true,
          transferSpeed: 'Wi-Fi Direct (High Speed)',
        );
        _pendingWfdMessage = null; // Reset for next file

        final bool isViewingThisChat = _isChatOpen && (senderId == _selectedContactId);
        if (isViewingThisChat) {
          setState(() {
            _messages.add(chatItem.copyWith(isSeen: true));
          });
          _saveMessages();
          _scrollToBottom();
        } else {
          // Save to background storage silently
          final prefs = await SharedPreferences.getInstance();
          final targetKey = 'chat_$senderId';
          final existingJson = prefs.getStringList(targetKey) ?? [];
          existingJson.add(jsonEncode(chatItem.copyWith(isSeen: false).toJson()));
          if (existingJson.length > 30) {
            existingJson.removeRange(0, existingJson.length - 30);
          }
          await prefs.setStringList(targetKey, existingJson);
          _loadLastMessages();

          if (mounted) {
            _triggerDebouncedInAppNotification('Direct Transfer');
          }
        }
        _pendingWfdSenderId = null; // Reset

        // Teardown hotspot locally
        await WifiP2pService.instance.stop();
        if (mounted) {
          setState(() {
            _isSending = false;
          });
        }
      } catch (e) {
        debugPrint("File save error: $e");
      }
    });

    _sentFilesSub = WifiP2pService.instance.sendCompleteStream.listen((_) async {
      if (mounted) {
        setState(() => _isSending = false);
      }
    });

    // Listen for incoming physical packets
    _sub = _ble.packetStream.listen((packet) async {
      if (!mounted) return;
      String text = packet.decryptedPayload;
      
      // Strip chat / SOS header if present
      if (text.startsWith('CHAT|')) {
        text = text.substring(5);
      }
      if (text.startsWith('SOS|')) {
        text = text.substring(4);
      }
      
      // Ignore packets sent by ourselves (already added to UI manually)
      final myPubKey = ContactVault.myKeyPair['publicKey'];
      if (myPubKey != null) {
        final myHash = (RealBleService.instance.consistentHash(myPubKey) & 0xFFFF);
        if (packet.senderHash == myHash) return;
      }
      
      // Determine the logical channel for this packet
      String? packetContactId;
      String senderName = "Unknown Peer";
      
      // Always attempt to resolve the sender from our Contact Vault (even for broadcasts)
      for (final c in ContactVault.contacts) {
        if (ContactVault.matchesSender(c, packet.senderHash)) {
          packetContactId = c.id;
          senderName = c.name;
          break;
        }
      }

      // If this is a private message from an unknown peer, allocate an ephemeral peer channel
      // and remember the sender's public key if supplied
      if (packetContactId == null && packet.mode == MessageMode.privateE2ee) {
        packetContactId = 'peer_${packet.senderHash}';
        senderName = 'Unknown (#${packet.senderHash.toRadixString(16).toUpperCase()})';
        if (packet.senderPubKey != null && packet.senderPubKey!.isNotEmpty) {
          SharedPreferences.getInstance().then((p) {
            p.setString('unknown_pubkey_${packet.senderHash}', packet.senderPubKey!);
          });
        }
      }

      // Intercept Delivery ACK first before any auto-reply or tab assignment!
      if (text.startsWith("__ACK__:")) {
        final ackIdStr = text.substring(8).trim();
        final ackInt = int.tryParse(ackIdStr);
        final myPubKey = ContactVault.myKeyPair['publicKey'];
        final myHash = myPubKey != null ? (RealBleService.instance.consistentHash(myPubKey) & 0xFFFF) : 0;

        bool matchesAck(String id) {
          if (id == ackIdStr) return true;
          final parts = id.split('_');
          if (parts.length >= 2) {
            if (parts[1] == ackIdStr) return true;
            if (ackInt != null && int.tryParse(parts[1]) == ackInt) return true;
          }
          if (parts.length >= 3 && parts[1] == 'SOS') {
            if (parts[2] == ackIdStr) return true;
            if (ackInt != null && int.tryParse(parts[2]) == ackInt) return true;
          }
          if (id == 'PKT_${ackIdStr}_$myHash' || id == 'PKT_SOS_${ackIdStr}_$myHash') return true;
          return false;
        }

        bool updated = false;
        for (int i = 0; i < _messages.length; i++) {
          if (matchesAck(_messages[i].id)) {
            final verifiedHops = packet.hopCount > 0 ? packet.hopCount : _messages[i].hopCount;
            _messages[i] = _messages[i].copyWith(
              isDelivered: true,
              hopCount: verifiedHops,
            );
            updated = true;
          }
        }
        
        if (updated) {
          if (mounted) setState(() {});
          _saveMessages();
        }

        // Also ALWAYS update all chat_* keys in background SharedPreferences storage
        final prefs = await SharedPreferences.getInstance();
        final allKeys = prefs.getKeys().where((k) => k.startsWith('chat_')).toList();
        for (final key in allKeys) {
          final existingJson = prefs.getStringList(key) ?? [];
          bool keyFound = false;
          final updatedJson = existingJson.map((jsonStr) {
            try {
              final map = jsonDecode(jsonStr);
              final id = map['id']?.toString() ?? '';
              if (matchesAck(id) &&
                  (map['isDelivered'] != true ||
                      (packet.hopCount > 0 && (map['hopCount'] ?? 0) != packet.hopCount))) {
                map['isDelivered'] = true;
                if (packet.hopCount > 0) {
                  map['hopCount'] = packet.hopCount;
                }
                keyFound = true;
                return jsonEncode(map);
              }
            } catch (_) {}
            return jsonStr;
          }).toList();
          if (keyFound) {
            await prefs.setStringList(key, updatedJson);
          }
        }
        return;
      }

      // Check if it belongs to the CURRENT open tab
      // Private goes to the specific contact tab. Broadcast goes to the broadcast tab.
      bool isForCurrentTab = false;
      if (_isChatOpen) {
        if (packet.mode == MessageMode.privateE2ee) {
          isForCurrentTab = (packetContactId == _selectedContactId);
        } else {
          isForCurrentTab = (_selectedContactId == 'broadcast');
        }
      }

      // Auto-reply with an ACK to confirm delivery for both private and broadcast messages!
      final isAck = text.startsWith('__ACK__:');
      if (!isAck) {
        final myPubKey = ContactVault.myKeyPair['publicKey'];
        final myHash = myPubKey != null ? (RealBleService.instance.consistentHash(myPubKey) & 0xFFFF) : 0;

        if (packet.senderHash != myHash) {
          int msgId = 1;
          final parts = packet.packetId.split('_');
          if (parts.length >= 3 && parts[1] == 'SOS') {
            msgId = int.tryParse(parts[2]) ?? 1;
          } else if (parts.length >= 2) {
            msgId = int.tryParse(parts[1]) ?? 1;
          }

          // Piggyback onto periodic heartbeat (redundant backup ACK every 4s)
          _ble.recordLastReceivedMsgId(msgId);
        }
      }

      // Intercept Contact Sync
      if (text.startsWith("CONTACT_SYNC|") || text.startsWith("SYNC|")) {
        final parts = text.split('|');
        if (parts.length >= 3) {
          final peerName = parts[1].trim();
          var peerPubKey = parts[2].trim().replaceAll('\u0000', '');
          
          if (!peerPubKey.startsWith('PUB_KEY_')) {
            peerPubKey = 'PUB_KEY_$peerPubKey';
          }
          
          final cleanPeerKey = peerPubKey.toUpperCase();
          final myKey = (ContactVault.myKeyPair['publicKey'] ?? '').trim().replaceAll('\u0000', '').toUpperCase();
          
          // 1. Strictly ignore our own auto sync request
          if (myKey.isNotEmpty && cleanPeerKey == myKey) return;
          
          // 2. Ignore if user previously rejected this contact
          if (_rejectedSyncKeys.contains(cleanPeerKey)) return;

          // 3. Ignore if contact is already saved with an official custom name (show feedback instead of silence)
          final existing = ContactVault.contacts.where((c) => c.publicKey.trim().toUpperCase() == cleanPeerKey).firstOrNull;
          if (existing != null && existing.name != 'Nearby Peer' && existing.name != 'Nearby User' && existing.name != 'Unknown Peer') {
            if (mounted) {
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Contact "${existing.name}" is already synced & connected.'),
                  backgroundColor: ThemeManager.accentGreen,
                  duration: const Duration(seconds: 3),
                ),
              );
            }
            return;
          }

          // 4. Rate-limit dialog to once per 20 seconds, and do not stack dialogs
          if (_isSyncDialogShowing) return;
          final now = DateTime.now();
          final lastPrompt = _syncPromptCooldowns[cleanPeerKey];
          if (lastPrompt != null && now.difference(lastPrompt).inSeconds < 20) {
            return;
          }
          _syncPromptCooldowns[cleanPeerKey] = now;
          _isSyncDialogShowing = true;

          if (mounted) {
            String editName = peerName.isEmpty ? 'Nearby User' : peerName;
            showDialog(
              context: context,
              barrierDismissible: true,
              builder: (ctx) {
                return StatefulBuilder(
                  builder: (context, setDialogState) {
                    return AlertDialog(
                      title: const Text('Incoming Contact Sync'),
                      content: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'A nearby device is sharing their contact card with you.',
                            style: TextStyle(fontSize: 13),
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            initialValue: editName,
                            onChanged: (val) => editName = val,
                            decoration: InputDecoration(
                              labelText: 'Contact Name:',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            textCapitalization: TextCapitalization.words,
                          ),
                        ],
                      ),
                      actions: [
                        TextButton(
                          onPressed: () {
                            _rejectedSyncKeys.add(cleanPeerKey);
                            Navigator.pop(ctx);
                          }, 
                          child: const Text('Dismiss', style: TextStyle(color: Colors.grey))
                        ),
                        FilledButton(
                          onPressed: () async {
                            final finalName = editName.trim().isEmpty ? 'Nearby User' : editName.trim();
                            final exists = ContactVault.contacts.any((c) => c.publicKey.trim().toUpperCase() == cleanPeerKey);
                            if (exists) {
                              await ContactVault.renameContact(cleanPeerKey, finalName);
                            } else {
                              await ContactVault.addContact(ContactKey(
                                id: 'SYNC_${DateTime.now().millisecondsSinceEpoch}',
                                name: finalName,
                                phoneNumber: '',
                                publicKey: cleanPeerKey,
                                isAppInstalled: true,
                                lastSynced: DateTime.now(),
                              ));
                            }
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Saved contact: $finalName'),
                                  backgroundColor: ThemeManager.accentGreen,
                                ),
                              );
                              setState(() {});
                            }
                            if (ctx.mounted) Navigator.pop(ctx);

                            // Send our contact card back so sender also receives our card
                            RealBleService.instance.sendReciprocalSyncCard();
                          },
                          child: const Text('Save Contact'),
                        ),
                      ],
                    );
                  },
                );
              }
            ).whenComplete(() {
              _isSyncDialogShowing = false;
            });
          } else {
            _isSyncDialogShowing = false;
          }
        }
        return;
      }

      // Intercept Wi-Fi Direct Handshake
      if (text.startsWith("WFD|")) {
        final parts = text.split('|');
        if (parts.length >= 3) {
          final ssid = parts[1];
          final psk = parts[2];
          if (parts.length > 3) {
            _pendingWfdMessage = parts.sublist(3).join('|');
          } else {
            _pendingWfdMessage = null;
          }
          final actualTargetId = (packet.mode == MessageMode.privateE2ee) ? packetContactId : 'broadcast';
          _pendingWfdSenderId = actualTargetId ?? 'broadcast'; // Track which channel the file belongs to!
          final connected = await WifiP2pService.instance.connectToHost(ssid, psk);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  connected
                      ? 'Connected to high-speed file transfer...'
                      : 'Could not connect to peer Wi-Fi Direct hotspot.',
                ),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        }
        return;
      }

      final chatItem = ChatMessageItem(
        id: packet.packetId,
        sender: senderName,
        text: text,
        time: packet.receivedTime,
        isMe: false,
        isEncrypted: packet.mode == MessageMode.privateE2ee,
        isSos: packet.mode == MessageMode.publicSos || packet.mode == MessageMode.hybridSos,
        isDelivered: true,
        isSeen: isForCurrentTab,
        hopCount: packet.hopCount,
        isLongRange: packet.phyMode == BlePhyMode.leCodedS8,
      );

      bool isSameMessage(String existingId, String newId) {
        if (existingId == newId) return true;
        if ((existingId.startsWith('PKT_GPS_') && newId.startsWith('PKT_SOS_')) ||
            (existingId.startsWith('PKT_SOS_') && newId.startsWith('PKT_GPS_'))) {
          final p1 = existingId.split('_');
          final p2 = newId.split('_');
          if (p1.length >= 4 && p2.length >= 4) {
            return p1[2] == p2[2] && p1[3] == p2[3];
          }
        }
        return false;
      }

      if (isForCurrentTab) {
        // If message already exists with this packetId or matching msgId, update it (e.g. SOS note replacing short beacon text)
        final existingIdx = _messages.indexWhere((m) => isSameMessage(m.id, packet.packetId));
        if (existingIdx != -1) {
          if (text.length > _messages[existingIdx].text.length) {
            _messages[existingIdx] = _messages[existingIdx].copyWith(text: text, id: packet.packetId);
            setState(() {});
            _saveMessages();
          }
          return;
        }

        setState(() {
          _messages.add(chatItem);
        });
        _saveMessages();
        _scrollToBottom();
      } else {
        // Save to background storage silently
        final prefs = await SharedPreferences.getInstance();
        final actualTargetId = (packet.mode == MessageMode.privateE2ee) ? packetContactId : 'broadcast';
        final targetKey = 'chat_$actualTargetId';
        final existingJson = prefs.getStringList(targetKey) ?? [];

        // Check if message with this id or matching msgId is already in storage
        bool found = false;
        final updatedJson = existingJson.map((jsonStr) {
          try {
            final map = jsonDecode(jsonStr);
            final oldId = map['id']?.toString() ?? '';
            if (isSameMessage(oldId, packet.packetId)) {
              found = true;
              final oldText = map['text']?.toString() ?? '';
              if (text.length > oldText.length) {
                map['text'] = text;
                map['id'] = packet.packetId;
                return jsonEncode(map);
              }
            }
          } catch (_) {}
          return jsonStr;
        }).toList();

        if (found) {
          await prefs.setStringList(targetKey, updatedJson);
          return;
        }

        existingJson.add(jsonEncode(chatItem.toJson()));
        if (existingJson.length > 30) {
          existingJson.removeRange(0, existingJson.length - 30);
        }
        await prefs.setStringList(targetKey, existingJson);
        _loadLastMessages();
        
        // Notify User with debounced consolidation
        if (mounted) {
          final alertSender = (packet.mode == MessageMode.publicSos || (packet.mode == MessageMode.publicChat && packetContactId == null))
              ? 'Broadcast'
              : senderName;
          _triggerDebouncedInAppNotification(alertSender);
        }
      }
    });
  }

  @override
  void dispose() {
    _chatTransitionController.dispose();
    _inAppNotifyDebounceTimer?.cancel();
    ContactVault.updateNotifier.removeListener(_onContactsChanged);
    _msgController.dispose();
    _scrollController.dispose();
    _sub?.cancel();
    _transferCompleteSub?.cancel();
    _sentFilesSub?.cancel();
    _historySub?.cancel();
    _peerSub?.cancel();
    _txSub?.cancel();
    _updateActiveChatTarget(null);
    super.dispose();
  }

  void _updateActiveChatTarget(String? id) {
    if (id == null || id == 'broadcast') {
      _ble.setActiveChatTarget(0);
      return;
    }
    int targetHash = 0;
    final c = ContactVault.getById(id);
    if (c != null && c.publicKey.isNotEmpty) {
      targetHash = ContactVault.getContactHash(c);
    } else if (id.startsWith('peer_')) {
      targetHash = int.tryParse(id.substring(5)) ?? 0;
    }
    _ble.setActiveChatTarget(targetHash);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients && _scrollController.offset > 0) {
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _sendMessage() async {
    if (_isSending) return;
    String text = _msgController.text.trim();
    if (text.isEmpty && _attachedFileName == null) return;

    setState(() => _isSending = true);

    final contact = ContactVault.getById(_selectedContactId);
    final isPrivate = (contact?.isAppInstalled ?? false) || _selectedContactId.startsWith('peer_');
    final mode = isPrivate ? MessageMode.privateE2ee : MessageMode.publicChat;

    if (!isPrivate) {
      final hasProfile = await ProfileHelper.ensureProfileName(context);
      if (!hasProfile) {
        setState(() => _isSending = false);
        return;
      }
    }

    final currentFilePath = _attachedFilePath;
    final currentFileName = _attachedFileName;
    final currentFileSizeKb = _attachedFileSizeKb;
    final currentFileBytes = _attachedFileBytes;


    try {
      String? msgId;
      final shouldWifiDirect = currentFilePath != null;

      if (shouldWifiDirect) {
        // 1. Setup 2.4 GHz Wi-Fi Direct Host & Stage File Immediately
        final handshake = await WifiP2pService.instance.startHosting(filePath: currentFilePath);
        if (handshake != null && handshake.startsWith("WFD|")) {
          final payload = text.isNotEmpty ? "$handshake|$text" : handshake;
          final result = await _ble.broadcastChatMessage(
            mode: mode,
            text: payload,
            phy: _ble.activePhyMode,
            targetContactId: isPrivate ? _selectedContactId : null,
          );
          
          if (result != null && !result.startsWith('PKT_')) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                content: Text('BLE WFD Broadcast Error: $result'),
                behavior: SnackBarBehavior.floating,
                margin: const EdgeInsets.only(bottom: 80, left: 16, right: 16),
                duration: const Duration(seconds: 10),
              ));
              setState(() => _isSending = false);
            }
            await WifiP2pService.instance.stop();
            return;
          }
          if (result != null && result.startsWith('PKT_')) {
            msgId = result;
          }
          
          final handshakeParts = handshake.split('|');
          final targetSsid = handshakeParts.length >= 2 ? handshakeParts[1] : "Wi-Fi Direct";

          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('Waiting for peer to join $targetSsid...'),
              behavior: SnackBarBehavior.floating,
              margin: const EdgeInsets.only(bottom: 80, left: 16, right: 16),
              duration: const Duration(seconds: 10),
            ));
          }
          
          try {
            await WifiP2pService.instance.waitForClient();
            // Stage the file on the Wi-Fi local server
            await WifiP2pService.instance.sendFile(File(currentFilePath));
            
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text('File beaming...'),
                behavior: SnackBarBehavior.floating,
                margin: EdgeInsets.only(bottom: 80, left: 16, right: 16),
              ));
            }
          } catch (e) {
            await WifiP2pService.instance.stop();
            if (mounted) setState(() => _isSending = false);
            return;
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('Failed: ${handshake?.replaceAll("ERROR|", "") ?? "Unknown Error"}'),
              behavior: SnackBarBehavior.floating,
              margin: const EdgeInsets.only(bottom: 80, left: 16, right: 16),
            ));
            setState(() => _isSending = false);
          }
          return;
        }
      } else {
        // Fast & Silent Bluetooth Mesh Text Message
        final result = await _ble.broadcastChatMessage(
          mode: mode,
          text: text,
          phy: _ble.activePhyMode,
          targetContactId: isPrivate ? _selectedContactId : null,
        );
        if (result != null && result.startsWith('PKT_')) {
          msgId = result;
        }
      }


      if (mounted) {
        final sentInLongRange = !shouldWifiDirect &&
            _ble.isCodedPhyReady &&
            _ble.activePhyMode == BlePhyMode.leCodedS8;
        setState(() {
          _isSending = false;
          _messages.add(
            ChatMessageItem(
              id: msgId ?? 'MSG_${DateTime.now().millisecondsSinceEpoch}',
              sender: 'You',
              text: text,
              fileName: currentFileName,
              fileSizeKb: currentFileSizeKb,
              fileBytes: currentFileBytes,
              filePath: currentFilePath,
              time: DateTime.now(),
              isMe: true,
              isEncrypted: isPrivate,
              transferSpeed: shouldWifiDirect ? 'Wi-Fi Direct' : null,
              isDelivered: shouldWifiDirect,
              isLongRange: sentInLongRange,
            ),
          );
          _msgController.clear();
          _attachedFileName = null;
          _attachedFileSizeKb = null;
          _attachedFilePath = null;
          _attachedFileBytes = null;
        });
        _saveMessages();
        _scrollToBottom();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isSending = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Error sending message: $e'),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.only(bottom: 80, left: 16, right: 16),
        ));
      }
    }
  }

  Future<void> _resendMessage(ChatMessageItem msg) async {
    if (_isSending) return;

    // If this message had a file attachment on disk, re-run the Wi-Fi Direct file transfer
    if (msg.filePath != null && msg.fileName != null) {
      final f = File(msg.filePath!);
      if (await f.exists()) {
        setState(() {
          _attachedFilePath = msg.filePath;
          _attachedFileName = msg.fileName;
          _attachedFileSizeKb = msg.fileSizeKb;
          _attachedFileBytes = msg.fileBytes;
          if (msg.text.isNotEmpty) {
            _msgController.text = msg.text;
          }
        });
        await _sendMessage();
        return;
      }
    }

    int? customMsgId;
    final parts = msg.id.split('_');
    if (parts.length >= 2) {
      customMsgId = int.tryParse(parts[1]);
    }

    final isPrivate = _selectedContactId != 'broadcast';
    final mode = isPrivate ? MessageMode.privateE2ee : MessageMode.publicChat;

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Resending message...'),
          duration: Duration(seconds: 1),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }

    try {
      final resentInLongRange = _ble.isCodedPhyReady && _ble.activePhyMode == BlePhyMode.leCodedS8;
      final idx = _messages.indexWhere((m) => m.id == msg.id);
      if (idx != -1 && _messages[idx].isLongRange != resentInLongRange) {
        setState(() {
          _messages[idx] = _messages[idx].copyWith(isLongRange: resentInLongRange);
        });
        _saveMessages();
      }
      await _ble.broadcastChatMessage(
        mode: mode,
        text: msg.text,
        phy: _ble.activePhyMode,
        targetContactId: isPrivate ? _selectedContactId : null,
        customMsgId: customMsgId,
      );
    } catch (e) {
      debugPrint("Error resending message: $e");
    }
  }

  Future<void> _cancelSending() async {
    try {
      await WifiP2pService.instance.stop();
    } catch (_) {}
    if (mounted) setState(() => _isSending = false);
  }

  Future<void> _pickRealFile() async {
    try {
      // Do NOT load entire file bytes into RAM (avoids OOM on large videos/PDFs)
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: false,
      );

      if (result != null && result.files.isNotEmpty) {
        final file = result.files.first;
        String? resolvedPath = file.path;
        Uint8List? resolvedBytes = file.bytes;

        // Fallback: if Android scoped storage returned no disk path, fetch bytes and stage a temp file
        if (resolvedPath == null) {
          final fallbackResult = await FilePicker.platform.pickFiles(
            type: FileType.any,
            allowMultiple: false,
            withData: true,
          );
          if (fallbackResult != null && fallbackResult.files.isNotEmpty) {
            final fb = fallbackResult.files.first;
            resolvedBytes = fb.bytes;
            if (fb.path != null) {
              resolvedPath = fb.path;
            } else if (fb.bytes != null) {
              final tempDir = await getTemporaryDirectory();
              final tempFile = File('${tempDir.path}/${DateTime.now().millisecondsSinceEpoch}_${fb.name}');
              await tempFile.writeAsBytes(fb.bytes!);
              resolvedPath = tempFile.path;
            }
          }
        }

        if (resolvedPath == null) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Could not access selected file path.'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
          return;
        }

        final sizeInKb = (file.size > 0) ? (file.size / 1024).round() : 1;

        setState(() {
          _attachedFileName = file.name;
          _attachedFileSizeKb = sizeInKb;
          _attachedFileBytes = resolvedBytes;
          _attachedFilePath = resolvedPath;
        });
      }
    } catch (e) {
      debugPrint("File pick error: $e");
    }
  }

  Future<void> _saveRealFile(ChatMessageItem msg) async {
    if (msg.fileName == null) return;

    Uint8List? bytesToSave = msg.fileBytes;
    if ((bytesToSave == null || bytesToSave.isEmpty) && msg.filePath != null) {
      try {
        final f = File(msg.filePath!);
        if (await f.exists()) {
          bytesToSave = await f.readAsBytes();
        }
      } catch (_) {}
    }

    final success = await saveFileToDisk(msg.fileName!, bytesToSave);

    if (mounted) {
      final snackIsDark = Theme.of(context).brightness == Brightness.dark;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: success ? ThemeManager.accentGreen : ThemeManager.mutedRed(snackIsDark),
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          content: Row(
            children: [
              Icon(success ? Icons.check_circle_outline : Icons.error_outline, color: Colors.white, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  success
                      ? 'Saved "${msg.fileName}" to your device!'
                      : 'Could not save "${msg.fileName}" (file no longer on disk or cancelled).',
                  style: GoogleFonts.outfit(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  void _openFileViewer(ChatMessageItem msg) {
    if (msg.fileName == null) return;

    showDialog(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final isDark = theme.brightness == Brightness.dark;

        return Dialog(
          backgroundColor: theme.cardColor,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: Container(
            padding: const EdgeInsets.all(16),
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        msg.fileName!,
                        style: GoogleFonts.outfit(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: theme.colorScheme.onSurface,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                Text(
                  'Size: ${msg.fileSizeKb} KB · Transferred Offline via Direct Radio',
                  style: TextStyle(fontSize: 11, color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                ),
                const SizedBox(height: 12),
                if (msg.isImage && (msg.fileBytes != null || (msg.filePath != null && File(msg.filePath!).existsSync()))) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Container(
                      constraints: const BoxConstraints(maxHeight: 320),
                      width: double.infinity,
                      color: isDark ? Colors.black26 : Colors.black12,
                      child: msg.fileBytes != null
                          ? Image.memory(
                              msg.fileBytes!,
                              fit: BoxFit.contain,
                            )
                          : Image.file(
                              File(msg.filePath!),
                              fit: BoxFit.contain,
                            ),
                    ),
                  ),
                ] else ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      children: [
                        const Icon(Icons.insert_drive_file, size: 48, color: ThemeManager.accentBlue),
                        const SizedBox(height: 8),
                        Text(
                          msg.fileName!,
                          style: GoogleFonts.outfit(fontSize: 13, fontWeight: FontWeight.bold),
                          textAlign: TextAlign.center,
                        ),
                        Text(
                          '${msg.fileSizeKb} KB',
                          style: TextStyle(fontSize: 11, color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text('Close', style: TextStyle(color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted)),
                    ),
                    const SizedBox(width: 8),
                    ElevatedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _saveRealFile(msg);
                      },
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text('Save / Download File'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: ThemeManager.accentBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  bool _isChatOpen = false;
  String _contactSearchQuery = '';

  void _openContactChat(String id) {
    if (_isChatOpen && _selectedContactId == id) return;
    setState(() {
      _pressedContactId = id;
    });
    _markConversationAsSeen(id);
    _ble.startScanning().then((_) {
      if (mounted) setState(() {});
    });
    _updateActiveChatTarget(id);

    Future.delayed(const Duration(milliseconds: 75), () {
      if (!mounted) return;
      setState(() {
        _selectedContactId = id;
        _isChatOpen = true;
        RealChatScreen.isChatOpenNotifier.value = true;
      });
      _loadMessages();
      _chatTransitionController.forward(from: 0.0).whenComplete(() {
        if (mounted && _pressedContactId == id) {
          setState(() => _pressedContactId = null);
        }
      });
    });
  }

  void _closeContactChat() {
    if (!_isChatOpen && _chatTransitionController.value == 0.0) return;
    FocusScope.of(context).unfocus();
    _markConversationAsSeen(_selectedContactId);
    _loadLastMessages();
    _updateActiveChatTarget(null);
    _chatTransitionController.reverse().whenComplete(() {
      if (!mounted) return;
      setState(() {
        _isChatOpen = false;
        _pressedContactId = null;
        RealChatScreen.isChatOpenNotifier.value = false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final slideBackdrop = isDark
        ? (ThemeManager.instance.isAmbientMode ? const Color(0xFF071018) : ThemeManager.darkBg)
        : ThemeManager.lightBg;

    return PopScope(
      canPop: !_isChatOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_isChatOpen) {
          _closeContactChat();
        }
      },
      child: AnimatedBuilder(
        animation: _chatTransitionCurve,
        builder: (context, _) {
          final t = _chatTransitionCurve.value;
          if (!_isChatOpen && t <= 0.001) {
            return _buildContactsList();
          }
          if (_isChatOpen && t >= 0.999) {
            return _buildChatView();
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              // Underlying Messages list glides gently left & dims softly during slide-in
              IgnorePointer(
                ignoring: t > 0.05,
                child: FractionalTranslation(
                  translation: Offset(-0.20 * t, 0.0),
                  child: Opacity(
                    opacity: (1.0 - 0.30 * t).clamp(0.0, 1.0),
                    child: _buildContactsList(),
                  ),
                ),
              ),
              // Incoming Chat view slides cleanly from right with subtle edge elevation
              FractionalTranslation(
                translation: Offset(1.0 - t, 0.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: slideBackdrop,
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: (isDark ? 0.45 : 0.14) * t),
                        blurRadius: 18,
                        offset: const Offset(-4, 0),
                      ),
                    ],
                  ),
                  child: _buildChatView(),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildContactsList() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    
    final contacts = ContactVault.contacts.where((c) {
      if (_contactSearchQuery.isEmpty) return true;
      return c.name.toLowerCase().contains(_contactSearchQuery.toLowerCase());
    }).toList()
      ..sort((a, b) {
        final ta = _lastMessageTimes[a.id];
        final tb = _lastMessageTimes[b.id];
        if (ta == null && tb == null) return 0;
        if (ta == null) return 1;
        if (tb == null) return -1;
        return tb.compareTo(ta);
      });

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          children: [
            Container(
              height: 50,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              alignment: Alignment.centerLeft,
              child: Text(
                'Messages',
                style: ThemeManager.displayHeadingStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.45,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 12),
              child: TextField(
                    onChanged: (val) {
                      setState(() => _contactSearchQuery = val);
                    },
                    style: GoogleFonts.outfit(fontSize: 14),
                    decoration: InputDecoration(
                      hintText: 'Search contacts...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      filled: true,
                      fillColor: isDark
                          ? (ThemeManager.instance.isAmbientMode ? const Color(0xFF0D1929) : ThemeManager.darkSurface)
                          : theme.colorScheme.surfaceContainerHighest,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: isDark ? ThemeManager.darkHairline() : theme.colorScheme.outline,
                          width: 1,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: isDark ? ThemeManager.darkHairline() : theme.colorScheme.outline,
                          width: 1,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: isDark ? ThemeManager.darkAccent() : theme.colorScheme.primary,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                ),
            Divider(
              height: 1,
              color: isDark ? ThemeManager.darkHairline() : theme.dividerColor,
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  if (_contactSearchQuery.isEmpty)
                    _buildContactTile(
                      id: 'broadcast',
                      name: 'Broadcast to All Nearby',
                      icon: Icons.cell_tower,
                      color: isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue,
                    ),
                  if (_unknownPeerIds.isNotEmpty && _contactSearchQuery.isEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Row(
                        children: [
                          Icon(Icons.help_outline_rounded, size: 14, color: ThemeManager.dullBlue(isDark)),
                          const SizedBox(width: 6),
                          Text(
                            'UNKNOWN CONVERSATIONS',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: ThemeManager.dullBlue(isDark),
                              letterSpacing: 0.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    ..._unknownPeerIds.map((pId) {
                      final pHash = int.tryParse(pId.substring(5)) ?? 0;
                      final hexStr = pHash.toRadixString(16).toUpperCase();
                      return _buildContactTile(
                        id: pId,
                        name: 'Unknown Peer (#$hexStr)',
                        icon: Icons.person_outline_rounded,
                        color: ThemeManager.dullBlue(isDark),
                        badgeLabel: 'UNKNOWN',
                        onDelete: () async {
                          final prefs = await SharedPreferences.getInstance();
                          await prefs.remove('chat_$pId');
                          await prefs.remove('unknown_pubkey_$pHash');
                          _loadLastMessages();
                        },
                      );
                    }),
                  ],
                  if (_contactSearchQuery.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      child: Text('CONTACTS', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: ThemeManager.accentSlate)),
                    ),
                  ...contacts.map((c) {
                    final trimmed = c.name.trim();
                    final initial = trimmed.isEmpty
                        ? '?'
                        : String.fromCharCode(trimmed.runes.first).toUpperCase();
                    return _buildContactTile(
                      id: c.id,
                      name: c.name,
                      icon: Icons.person,
                      avatarInitial: initial,
                      color: isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue,
                    );
                  }),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContactTile({
    required String id,
    required String name,
    required IconData icon,
    required Color color,
    String? avatarInitial,
    String? badgeLabel,
    VoidCallback? onDelete,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final lastMsg = _lastMessages[id] ?? 'Tap to chat';
    final lastTime = _lastMessageTimes[id];
    final timeStr = lastTime != null ? _formatConversationTime(lastTime) : null;
    final unreadCount = _unreadCounts[id] ?? 0;
    final hasUnread = unreadCount > 0;
    
    final isPressed = _pressedContactId == id;
    final pressFillColor = color.withValues(alpha: isDark ? 0.16 : 0.12);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        color: isPressed ? pressFillColor : Colors.transparent,
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? (ThemeManager.instance.isAmbientMode ? const Color(0x1800F2FE) : const Color(0xFF1C232D))
                : theme.colorScheme.outline.withValues(alpha: 0.2),
            width: 0.5,
          ),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openContactChat(id),
          splashColor: color.withValues(alpha: isDark ? 0.20 : 0.14),
          highlightColor: color.withValues(alpha: isDark ? 0.14 : 0.10),
          child: ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: Container(
          width: 46,
          height: 46,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.15),
            shape: BoxShape.circle,
            border: Border.all(
              color: color.withValues(alpha: 0.35),
              width: 1,
            ),
          ),
          child: Center(
            child: avatarInitial != null
                ? Text(
                    avatarInitial,
                    style: GoogleFonts.outfit(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  )
                : Icon(icon, color: color, size: 22),
          ),
        ),
        title: Text(
          name, 
          style: GoogleFonts.outfit(
            fontWeight: hasUnread ? FontWeight.w700 : FontWeight.bold, 
            fontSize: 16,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4.0),
          child: Text(
            lastMsg.replaceAll('\n', ' '), 
            style: TextStyle(
              fontSize: 13, 
              color: hasUnread 
                  ? theme.colorScheme.onSurface 
                  : theme.colorScheme.onSurface.withValues(alpha: 0.6),
              fontWeight: hasUnread ? FontWeight.w700 : FontWeight.normal,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (timeStr != null)
              Padding(
                padding: EdgeInsets.only(bottom: (hasUnread || badgeLabel != null || onDelete != null) ? 4 : 0),
                child: Text(
                  timeStr,
                  style: GoogleFonts.outfit(
                    fontSize: 11,
                    fontWeight: hasUnread ? FontWeight.w600 : FontWeight.w500,
                    color: hasUnread
                        ? (isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue)
                        : (isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                  ),
                ),
              ),
            if (badgeLabel != null || hasUnread || onDelete != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (badgeLabel != null)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: color.withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        badgeLabel,
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                          color: color,
                        ),
                      ),
                    ),
                  if (hasUnread)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      constraints: const BoxConstraints(minWidth: 20, minHeight: 19),
                      child: Text(
                        '$unreadCount',
                        style: TextStyle(
                          color: isDark ? Colors.black : Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (onDelete != null)
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 16),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
                      tooltip: 'Dismiss conversation',
                      onPressed: onDelete,
                    ),
                ],
              ),
          ],
        ),
      ),
      ),
      ),
    );
  }

  Widget _buildChatView() {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    
    String chatTitle = 'Broadcast to All';
    String? presenceSubtitle;

    if (_selectedContactId != 'broadcast') {
      final c = ContactVault.getById(_selectedContactId);
      if (c != null) {
        chatTitle = c.name;
        if (c.publicKey.isNotEmpty) {
          final cHash = ContactVault.getContactHash(c);
          final peer = _ble.discoveredPeers.firstWhere(
            (p) => p.senderHash == cHash || ContactVault.matchesSender(c, p.senderHash),
            orElse: () => RealPeerNode(
              senderHash: 0,
              deviceAddress: '',
              lastRssi: -99,
              lastSeen: DateTime.fromMillisecondsSinceEpoch(0),
              phyMode: BlePhyMode.standard1M,
            ),
          );
          if (peer.senderHash != 0) {
            final diffSec = DateTime.now().difference(peer.lastSeen).inSeconds;
            if (peer.isTwoWayReady) {
              presenceSubtitle = 'online';
            } else if (diffSec <= 90) {
              final agoStr = diffSec >= 60 ? '${diffSec ~/ 60}m ago' : '${diffSec}s ago';
              presenceSubtitle = 'last seen $agoStr';
            } else {
              final agoStr = diffSec >= 3600
                  ? '${diffSec ~/ 3600}h ago'
                  : (diffSec >= 60 ? '${diffSec ~/ 60}m ago' : '${diffSec}s ago');
              presenceSubtitle = 'last seen $agoStr';
            }
          }
        }
      } else if (_selectedContactId.startsWith('peer_')) {
        final pHash = int.tryParse(_selectedContactId.substring(5)) ?? 0;
        final hexStr = pHash.toRadixString(16).toUpperCase();
        chatTitle = 'Unknown Peer (#$hexStr)';

        final peer = _ble.discoveredPeers.firstWhere(
          (p) => p.senderHash == pHash,
          orElse: () => RealPeerNode(
            senderHash: 0,
            deviceAddress: '',
            lastRssi: -99,
            lastSeen: DateTime.fromMillisecondsSinceEpoch(0),
            phyMode: BlePhyMode.standard1M,
          ),
        );
        if (peer.senderHash != 0) {
          final diffSec = DateTime.now().difference(peer.lastSeen).inSeconds;
          if (peer.isTwoWayReady) {
            presenceSubtitle = 'online';
          } else if (diffSec <= 90) {
            final agoStr = diffSec >= 60 ? '${diffSec ~/ 60}m ago' : '${diffSec}s ago';
            presenceSubtitle = 'last seen $agoStr';
          } else {
            final agoStr = diffSec >= 3600
                ? '${diffSec ~/ 3600}h ago'
                : (diffSec >= 60 ? '${diffSec ~/ 60}m ago' : '${diffSec}s ago');
            presenceSubtitle = 'last seen $agoStr';
          }
        }
      }
    } else {
      presenceSubtitle = 'Broadcast Channel';
    }

    return GestureDetector(
      onTap: () {
        FocusScope.of(context).unfocus();
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
        child: Column(
          children: [
            // ── Top Header Bar ───────────────────────────────────────────────
            Builder(
              builder: (context) {
                final isBroadcastChat = _selectedContactId == 'broadcast';
                final isUnknownChat = _selectedContactId.startsWith('peer_');
                final avatarAccent = isUnknownChat
                    ? ThemeManager.dullBlue(isDark)
                    : (isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue);
                final trimmedTitle = chatTitle.trim();
                final headerInitial = trimmedTitle.isEmpty
                    ? '?'
                    : String.fromCharCode(trimmedTitle.runes.first).toUpperCase();
                final isOnlineNow = presenceSubtitle == 'online';
                final dotCutoutBg = isDark
                    ? (ThemeManager.instance.isAmbientMode ? const Color(0xFF071018) : ThemeManager.darkBg)
                    : ThemeManager.lightBg;

                return Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 12, 8),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back),
                        onPressed: _closeContactChat,
                      ),
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: avatarAccent.withValues(alpha: 0.15),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: avatarAccent.withValues(alpha: 0.35),
                                width: 1,
                              ),
                            ),
                            child: Center(
                              child: isBroadcastChat
                                  ? Icon(Icons.cell_tower, color: avatarAccent, size: 18)
                                  : isUnknownChat
                                      ? Icon(Icons.person_outline_rounded, color: avatarAccent, size: 19)
                                      : Text(
                                          headerInitial,
                                          style: GoogleFonts.outfit(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            color: avatarAccent,
                                          ),
                                        ),
                            ),
                          ),
                          if (isOnlineNow)
                            Positioned(
                              right: -1,
                              bottom: -1,
                              child: Container(
                                width: 11,
                                height: 11,
                                decoration: BoxDecoration(
                                  color: ThemeManager.accentGreen,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: dotCutoutBg,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              chatTitle,
                              style: GoogleFonts.outfit(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: theme.colorScheme.onSurface,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (presenceSubtitle != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 1),
                                child: Text(
                                  presenceSubtitle,
                                  style: GoogleFonts.outfit(
                                    fontSize: 12,
                                    fontWeight: isOnlineNow ? FontWeight.w600 : FontWeight.normal,
                                    color: isOnlineNow
                                        ? ThemeManager.accentGreen
                                        : (isDark ? Colors.white60 : Colors.black54),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (_selectedContactId.startsWith('peer_'))
                        IconButton(
                          icon: const Icon(Icons.person_add_alt_1_rounded, size: 22),
                          color: ThemeManager.dullBlue(isDark),
                          tooltip: 'Save to Contacts',
                          onPressed: () => _promptAddUnknownContact(_selectedContactId),
                        ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 22),
                        color: ThemeManager.mutedRed(isDark).withValues(alpha: 0.85),
                        tooltip: 'Clear Chat History',
                        onPressed: _clearChatHistory,
                      ),
                    ],
                  ),
                );
              },
            ),
            if (_selectedContactId.startsWith('peer_'))
              Container(
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: ThemeManager.dullBlue(isDark).withValues(alpha: isDark ? 0.14 : 0.12),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: ThemeManager.dullBlue(isDark).withValues(alpha: 0.35)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline, size: 16, color: ThemeManager.dullBlue(isDark)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Unknown Peer · Add to contacts to verify & reply securely',
                        style: TextStyle(
                          fontSize: 11,
                          color: isDark ? Colors.white70 : Colors.black87,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: ThemeManager.dullBlue(isDark),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
                      ),
                      onPressed: () => _promptAddUnknownContact(_selectedContactId),
                      child: const Text('Add Contact', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),

            // --- WFD Progress Bar ---
            StreamBuilder<String>(
              stream: WifiP2pService.instance.connectionStatusStream,
              builder: (ctx, snap) {
                if (!snap.hasData) return const SizedBox.shrink();
                final msg = snap.data!;
                if (msg == "Disconnected.") return const SizedBox.shrink();
                
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  color: ThemeManager.accentBlue.withValues(alpha: 0.1),
                  child: Row(
                    children: [
                      const Icon(Icons.wifi, size: 16, color: ThemeManager.accentBlue),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(msg, style: GoogleFonts.outfit(fontSize: 12, color: ThemeManager.accentBlue)),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 16, color: ThemeManager.accentBlue),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        tooltip: 'Dismiss',
                        onPressed: () {
                          WifiP2pService.instance.clearStatus();
                        },
                      ),
                    ],
                  ),
                );
              }
            ),
            StreamBuilder<WfdTransferProgress>(
              stream: WifiP2pService.instance.receiveProgressStream,
              builder: (ctx, snap) {
                if (!snap.hasData) return const SizedBox.shrink();
                final prog = snap.data!;
                if (prog.progressPercent >= 100) return const SizedBox.shrink();

                final mbps = (prog.bytesTransferred / 1024 / 1024).toStringAsFixed(1);
                final total = (prog.totalBytes / 1024 / 1024).toStringAsFixed(1);
                
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Receiving...', style: GoogleFonts.outfit(fontSize: 11)),
                          Text('$mbps MB / $total MB', style: GoogleFonts.outfit(fontSize: 11, fontWeight: FontWeight.bold, color: ThemeManager.accentBlue)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: prog.progressPercent / 100,
                        backgroundColor: ThemeManager.accentBlue.withValues(alpha: 0.2),
                        color: ThemeManager.accentBlue,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ],
                  ),
                );
              }
            ),
            StreamBuilder<WfdTransferProgress>(
              stream: WifiP2pService.instance.sendProgressStream,
              builder: (ctx, snap) {
                if (!snap.hasData) return const SizedBox.shrink();
                final prog = snap.data!;
                if (prog.progressPercent >= 100 || prog.progressPercent == 0) return const SizedBox.shrink();

                final mbps = (prog.bytesTransferred / 1024 / 1024).toStringAsFixed(1);
                final total = (prog.totalBytes / 1024 / 1024).toStringAsFixed(1);
                
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Sending...', style: GoogleFonts.outfit(fontSize: 11)),
                          Text('$mbps MB / $total MB', style: GoogleFonts.outfit(fontSize: 11, fontWeight: FontWeight.bold, color: ThemeManager.accentBlue)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: prog.progressPercent / 100,
                        backgroundColor: ThemeManager.accentBlue.withValues(alpha: 0.2),
                        color: ThemeManager.accentBlue,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ],
                  ),
                );
              }
            ),

            // ── Message Stream List ──────────────────────────────────────────
            Expanded(
              child: _messages.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.chat_bubble_outline_rounded,
                            size: 40,
                            color: isDark ? Colors.white24 : Colors.black26,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            'No Offline Messages Yet',
                            style: GoogleFonts.outfit(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      itemCount: _messages.length,
                      itemBuilder: (context, index) {
                        final msgIdx = _messages.length - 1 - index;
                        final msg = _messages[msgIdx];
                        final isNewDay = msgIdx == 0 ||
                            _messages[msgIdx].time.day != _messages[msgIdx - 1].time.day ||
                            _messages[msgIdx].time.month != _messages[msgIdx - 1].time.month ||
                            _messages[msgIdx].time.year != _messages[msgIdx - 1].time.year;

                        final prevMsg = msgIdx > 0 ? _messages[msgIdx - 1] : null;
                        final nextMsg = msgIdx < _messages.length - 1 ? _messages[msgIdx + 1] : null;

                        final isSameSenderAsPrev = prevMsg != null &&
                            prevMsg.isMe == msg.isMe &&
                            !isNewDay &&
                            msg.time.difference(prevMsg.time).inMinutes < 5;

                        final isNextNewDay = nextMsg != null && (
                            nextMsg.time.day != msg.time.day ||
                            nextMsg.time.month != msg.time.month ||
                            nextMsg.time.year != msg.time.year
                        );

                        final isSameSenderAsNext = nextMsg != null &&
                            nextMsg.isMe == msg.isMe &&
                            !isNextNewDay &&
                            nextMsg.time.difference(msg.time).inMinutes < 5;

                        final isFirstInGroup = !isSameSenderAsPrev;
                        final isLastInGroup = !isSameSenderAsNext;

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (isNewDay) _buildDateHeader(msg.time),
                            _buildMessageBubble(
                              msg,
                              isFirstInGroup: isFirstInGroup,
                              isLastInGroup: isLastInGroup,
                            ),
                          ],
                        );
                      },
                    ),
            ),

            // ── Prominent Selected File Attachment Box ────────────────────────
            if (_attachedFileName != null)
              Container(
                margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: ThemeManager.accentBlue, width: 1.5),
                  boxShadow: [
                    BoxShadow(
                      color: isDark ? Colors.black26 : const Color(0xFF64748B).withValues(alpha: 0.1),
                      offset: const Offset(0, 2),
                      blurRadius: 4,
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: ThemeManager.accentBlue.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        (_attachedFileName!.toLowerCase().endsWith('.jpg') ||
                                _attachedFileName!.toLowerCase().endsWith('.jpeg') ||
                                _attachedFileName!.toLowerCase().endsWith('.png'))
                            ? Icons.image
                            : Icons.attach_file,
                        color: ThemeManager.accentBlue,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _attachedFileName!,
                            style: GoogleFonts.outfit(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.onSurface,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            '$_attachedFileSizeKb KB · Ready to send offline',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: ThemeManager.accentGreen,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.cancel_outlined, size: 20),
                      color: ThemeManager.mutedRed(isDark),
                      tooltip: 'Remove Attachment',
                      onPressed: () => setState(() {
                        _attachedFileName = null;
                        _attachedFileSizeKb = null;
                        _attachedFileBytes = null;
                        _attachedFilePath = null;
                      }),
                    ),
                  ],
                ),
              ),

            // ── Message Input Bar ────────────────────────────────────────────
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
              decoration: BoxDecoration(
                color: isDark
                    ? (ThemeManager.instance.isAmbientMode ? const Color(0xFF06080D) : const Color(0xFF10151C))
                    : theme.cardColor,
                border: Border(
                  top: BorderSide(
                    color: isDark ? ThemeManager.darkHairline() : theme.colorScheme.outline,
                  ),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // Attachment button (exact 36x36 baseline match with LR & Send controls)
                  SizedBox(
                    width: 36,
                    height: 36,
                    child: Tooltip(
                      message: 'Attach Photo / File',
                      child: InkWell(
                        onTap: _pickRealFile,
                        borderRadius: BorderRadius.circular(18),
                        child: Center(
                          child: Icon(
                            Icons.add_photo_alternate_outlined,
                            size: 22,
                            color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  // Long Range (LE Coded PHY) Radio Toggle (Blue theme, aligned cleanly at 36px height)
                  Builder(
                    builder: (context) {
                      final isLrActive = _ble.isCodedPhyReady && _ble.activePhyMode == BlePhyMode.leCodedS8;
                      final lrBlue = isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Tooltip(
                          message: _ble.isCodedPhyReady
                              ? 'Toggle Long Range (LE Coded PHY)'
                              : 'Long Range PHY not supported on this device',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () async {
                              if (!_ble.isCodedPhyReady) {
                                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Long Range (LE Coded PHY) is not supported by this device hardware.'),
                                    duration: Duration(seconds: 2),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                                return;
                              }
                              final nextLr = _ble.activePhyMode != BlePhyMode.leCodedS8;
                              await _ble.setLongRangeMode(nextLr);
                              if (mounted) setState(() {});
                            },
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 160),
                              height: 36,
                              padding: const EdgeInsets.symmetric(horizontal: 9),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: isLrActive
                                    ? lrBlue.withValues(alpha: isDark ? 0.18 : 0.15)
                                    : (isDark
                                        ? Colors.white.withValues(alpha: 0.05)
                                        : Colors.black.withValues(alpha: 0.04)),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: isLrActive
                                      ? lrBlue.withValues(alpha: 0.85)
                                      : (isDark ? Colors.white24 : Colors.black26),
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                'LR',
                                style: GoogleFonts.outfit(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.4,
                                  color: isLrActive
                                      ? lrBlue
                                      : (isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  Expanded(
                    child: TextField(
                      controller: _msgController,
                      minLines: 1,
                      maxLines: 4,
                      keyboardType: TextInputType.multiline,
                      textCapitalization: TextCapitalization.sentences,
                      onChanged: (_) => setState(() {}),
                      style: GoogleFonts.outfit(fontSize: 13.5, color: theme.colorScheme.onSurface),
                      decoration: InputDecoration(
                        hintText: 'Type offline message…',
                        hintStyle: TextStyle(
                          fontSize: 13,
                          color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted,
                        ),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        filled: true,
                        fillColor: isDark
                            ? (ThemeManager.instance.isAmbientMode ? const Color(0xFF0D1929) : const Color(0xFF19202A))
                            : theme.colorScheme.surfaceContainerHighest,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide(
                            color: isDark ? ThemeManager.darkHairline() : Colors.transparent,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide(
                            color: isDark ? ThemeManager.darkHairline() : Colors.transparent,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(20),
                          borderSide: BorderSide(
                            color: isDark ? ThemeManager.darkAccent() : theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Dynamic Circular Send Pill
                  Builder(
                    builder: (context) {
                      final hasDraft = _msgController.text.trim().isNotEmpty || _attachedFileName != null;
                      if (_isSending) {
                        return Stack(
                          alignment: Alignment.center,
                          children: [
                            SizedBox(
                              width: 34,
                              height: 34,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(ThemeManager.mutedRed(isDark)),
                              ),
                            ),
                            IconButton(
                              icon: Icon(Icons.close_rounded, color: ThemeManager.mutedRed(isDark), size: 18),
                              onPressed: _cancelSending,
                              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                              padding: EdgeInsets.zero,
                              tooltip: 'Cancel Transfer',
                            ),
                          ],
                        );
                      }
                      final activeFill = isDark ? const Color(0xFF2B8AE2) : ThemeManager.accentBlue;
                      return Tooltip(
                        message: 'Send Message',
                        child: InkWell(
                          onTap: hasDraft ? _sendMessage : null,
                          borderRadius: BorderRadius.circular(18),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: hasDraft
                                  ? activeFill
                                  : (isDark
                                      ? Colors.white.withValues(alpha: 0.06)
                                      : Colors.black.withValues(alpha: 0.05)),
                            ),
                            child: Icon(
                              Icons.send_rounded,
                              size: 18,
                              color: hasDraft
                                  ? Colors.white
                                  : (isDark
                                      ? ThemeManager.darkTextMuted.withValues(alpha: 0.55)
                                      : ThemeManager.lightTextMuted.withValues(alpha: 0.55)),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildDateHeader(DateTime date) {
    final now = DateTime.now();
    String dateString;
    if (date.year == now.year && date.month == now.month && date.day == now.day) {
      dateString = 'Today';
    } else if (date.year == now.year && date.month == now.month && date.day == now.day - 1) {
      dateString = 'Yesterday';
    } else {
      final months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
      dateString = '${months[date.month - 1]} ${date.day}, ${date.year}';
    }

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 16),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: isDark ? Colors.white12 : Colors.black.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          dateString,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white70 : Colors.black54,
          ),
        ),
      ),
    );
  }

  Widget _buildMessageBubble(
    ChatMessageItem msg, {
    bool isFirstInGroup = true,
    bool isLastInGroup = true,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    // Instagram-style adaptive radii
    const double rDefault = 18.0;
    const double rGrouped = 5.0;

    final BorderRadius bubbleRadius;
    if (msg.isMe) {
      bubbleRadius = BorderRadius.only(
        topLeft: const Radius.circular(rDefault),
        topRight: Radius.circular(isFirstInGroup ? rDefault : rGrouped),
        bottomLeft: const Radius.circular(rDefault),
        bottomRight: Radius.circular(isLastInGroup ? rDefault : rGrouped),
      );
    } else {
      bubbleRadius = BorderRadius.only(
        topLeft: Radius.circular(isFirstInGroup ? rDefault : rGrouped),
        topRight: const Radius.circular(rDefault),
        bottomLeft: Radius.circular(isLastInGroup ? rDefault : rGrouped),
        bottomRight: const Radius.circular(rDefault),
      );
    }

    final double marginBottom = isLastInGroup ? 8.0 : 2.5;

    return Align(
      alignment: msg.isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: EdgeInsets.only(bottom: marginBottom),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.76,
          minWidth: 48,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        decoration: BoxDecoration(
          gradient: (msg.isMe && !isDark)
              ? const LinearGradient(
                  colors: [Color(0xFF0072FF), Color(0xFF00C6FF)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                )
              : null,
          color: msg.isMe
              ? (isDark ? const Color(0xFF2B8AE2) : null)
              : (isDark
                  ? (ThemeManager.instance.isAmbientMode ? const Color(0xE8142030) : const Color(0xFF1B232E))
                  : const Color(0xFFF1F5F9)),
          borderRadius: bubbleRadius,
          border: msg.isMe
              ? null
              : Border.all(
                  color: isDark ? ThemeManager.darkHairline() : const Color(0xFFE2E8F0),
                  width: 1,
                ),
          boxShadow: [
            BoxShadow(
              color: msg.isMe
                  ? (isDark
                      ? Colors.black.withValues(alpha: 0.32)
                      : const Color(0xFF0072FF).withValues(alpha: 0.16))
                  : (isDark ? Colors.black.withValues(alpha: 0.30) : const Color(0xFF64748B).withValues(alpha: 0.06)),
              offset: const Offset(0, 1.5),
              blurRadius: 6,
            ),
          ],
        ),
        child: IntrinsicWidth(
          child: Column(
            crossAxisAlignment: msg.isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!msg.isMe && msg.isSos)
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  decoration: BoxDecoration(
                    color: ThemeManager.mutedRed(isDark).withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: ThemeManager.mutedRed(isDark).withValues(alpha: 0.5)),
                  ),
                  child: Text(
                    'SOS',
                    style: TextStyle(
                      fontSize: 8,
                      fontWeight: FontWeight.bold,
                      color: ThemeManager.mutedRed(isDark),
                    ),
                  ),
                ),
              if (msg.fileName != null) ...[
                InkWell(
                  onTap: () => _openFileViewer(msg),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: (msg.isMe ? Colors.white : Colors.black).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (msg.isImage && (msg.fileBytes != null || (msg.filePath != null && File(msg.filePath!).existsSync()))) ...[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: msg.fileBytes != null
                                ? Image.memory(
                                    msg.fileBytes!,
                                    height: 140,
                                    width: double.infinity,
                                    fit: BoxFit.cover,
                                  )
                                : Image.file(
                                    File(msg.filePath!),
                                    height: 140,
                                    width: double.infinity,
                                    fit: BoxFit.cover,
                                  ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              msg.isImage ? Icons.image : Icons.insert_drive_file_outlined,
                              size: 16,
                              color: msg.isMe ? Colors.white : ThemeManager.accentBlue,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '${msg.fileName} (${msg.fileSizeKb} KB)',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: msg.isMe ? Colors.white : theme.colorScheme.onSurface,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Icon(
                              Icons.open_in_new,
                              size: 13,
                              color: msg.isMe ? Colors.white70 : ThemeManager.accentBlue,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (msg.text.isNotEmpty)
                SelectableText(
                  msg.text,
                  style: GoogleFonts.outfit(
                    fontSize: 14,
                    fontWeight: FontWeight.w400,
                    color: msg.isMe ? Colors.white : theme.colorScheme.onSurface,
                    height: 1.3,
                  ),
                ),
              const SizedBox(height: 3),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (msg.isLongRange) ...[
                    Builder(
                      builder: (context) {
                        final lrBlue = isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue;
                        return Container(
                          margin: const EdgeInsets.only(right: 5),
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
                          decoration: BoxDecoration(
                            color: msg.isMe
                                ? Colors.black.withValues(alpha: 0.20)
                                : lrBlue.withValues(alpha: isDark ? 0.16 : 0.14),
                            borderRadius: BorderRadius.circular(3.5),
                            border: Border.all(
                              color: msg.isMe
                                  ? const Color(0xFFBAE6FD).withValues(alpha: 0.72)
                                  : lrBlue.withValues(alpha: 0.50),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            'LR',
                            style: GoogleFonts.outfit(
                              fontSize: 8.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                              color: msg.isMe ? const Color(0xFFBAE6FD) : lrBlue,
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                  if (msg.isMe && msg.isDelivered) ...[
                    if (msg.hopCount > 0) ...[
                      const Icon(
                        Icons.alt_route_rounded,
                        size: 11,
                        color: Colors.white70,
                      ),
                      const SizedBox(width: 2),
                      Text(
                        '${msg.hopCount} ${msg.hopCount == 1 ? 'hop' : 'hops'} · ',
                        style: GoogleFonts.outfit(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: Colors.white70,
                        ),
                      ),
                    ],
                    const Icon(
                      Icons.check, 
                      size: 13, 
                      color: Colors.white,
                    ),
                    const SizedBox(width: 3),
                  ],
                  if (msg.isMe && !msg.isDelivered) ...[
                    if (_ble.isActivelyTransmitting(msg.id)) ...[
                      const SizedBox(
                        width: 9,
                        height: 9,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.4,
                          valueColor: AlwaysStoppedAnimation<Color>(Colors.white70),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Sending…',
                        style: GoogleFonts.outfit(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w500,
                          color: Colors.white70,
                        ),
                      ),
                      const SizedBox(width: 4),
                    ] else ...[
                      Tooltip(
                        message: 'Message not yet acknowledged. Tap to resend.',
                        child: InkWell(
                          onTap: () => _resendMessage(msg),
                          borderRadius: BorderRadius.circular(8),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.refresh_rounded,
                                  size: 12,
                                  color: Colors.amber.shade200,
                                ),
                                const SizedBox(width: 2),
                                Text(
                                  'Resend',
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.amber.shade200,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 3),
                    ],
                  ],
                  if (!msg.isMe && msg.hopCount > 0) ...[
                    Icon(
                      Icons.alt_route_rounded,
                      size: 11,
                      color: isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue,
                    ),
                    const SizedBox(width: 2),
                    Text(
                      '${msg.hopCount} ${msg.hopCount == 1 ? 'hop' : 'hops'} · ',
                      style: GoogleFonts.outfit(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue,
                      ),
                    ),
                  ],
                  Text(
                    '${msg.time.hour.toString().padLeft(2, '0')}:${msg.time.minute.toString().padLeft(2, '0')}',
                    style: GoogleFonts.outfit(
                      fontSize: 10,
                      color: msg.isMe ? Colors.white70 : (isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}









