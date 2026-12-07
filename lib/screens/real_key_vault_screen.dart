import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../models/models.dart';
import '../services/contact_vault.dart';
import '../services/theme_manager.dart';
import '../widgets/neu_widgets.dart';
import 'qr_scanner_screen.dart';

class RealKeyVaultScreen extends StatefulWidget {
  const RealKeyVaultScreen({super.key});

  @override
  State<RealKeyVaultScreen> createState() => _RealKeyVaultScreenState();
}

class _RealKeyVaultScreenState extends State<RealKeyVaultScreen> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  void initState() {
    super.initState();
    ContactVault.init().then((_) {
      if (mounted) setState(() {});
    });
    ContactVault.updateNotifier.addListener(_onVaultUpdate);
  }

  void _onVaultUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ContactVault.updateNotifier.removeListener(_onVaultUpdate);
    super.dispose();
  }

  Future<void> _openQrScanner() async {
    final scannedCode = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );

    if (scannedCode == null || scannedCode.trim().isEmpty || !mounted) return;
    _handleScannedKey(scannedCode.trim());
  }

  void _handleScannedKey(String rawScanned) {
    var cleanKey = rawScanned.trim();
    if (!cleanKey.toUpperCase().startsWith('PUB_KEY_')) {
      cleanKey = 'PUB_KEY_${cleanKey.toUpperCase()}';
    } else {
      cleanKey = cleanKey.toUpperCase();
    }

    final targetHash = ContactVault.consistentHash(cleanKey) & 0xFFFF;
    final existingIndex = ContactVault.contacts.indexWhere((c) =>
        c.publicKey.trim().toUpperCase() == cleanKey ||
        (targetHash != 0 && ContactVault.matchesSender(c, targetHash)));
    final existingContact = existingIndex != -1 ? ContactVault.contacts[existingIndex] : null;

    final nameCtrl = TextEditingController(
      text: existingContact != null ? existingContact.name : '',
    );

    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: Text(existingContact != null ? 'Update Contact' : 'Contact QR Scanned'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Key: ${cleanKey.length > 22 ? '${cleanKey.substring(0, 20)}...' : cleanKey}',
                style: const TextStyle(fontFamily: 'Courier', fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: nameCtrl,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Contact Name',
                  hintText: 'e.g. Alice, Bob',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () async {
                final name = nameCtrl.text.trim().isEmpty ? (existingContact?.name ?? 'Friend') : nameCtrl.text.trim();
                await ContactVault.addContact(ContactKey(
                  id: existingContact?.id ?? 'QR_${DateTime.now().millisecondsSinceEpoch}',
                  name: name,
                  phoneNumber: '',
                  publicKey: cleanKey,
                  isAppInstalled: true,
                  lastSynced: DateTime.now(),
                ));
                if (context.mounted) {
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Contact "$name" added successfully!'),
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

  void _showManualSyncOverlay() {
    final myKey = ContactVault.myKeyPair['publicKey'] ?? 'Generating key...';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    showDialog(
      context: context,
      builder: (context) {
        return GestureDetector(
          onTap: () => Navigator.pop(context),
          behavior: HitTestBehavior.opaque,
          child: Container(
            color: Colors.transparent,
            child: Center(
              child: GestureDetector(
                onTap: () {}, 
                child: Material(
                  color: Colors.transparent,
                  child: NeuContainer(
                    margin: const EdgeInsets.symmetric(horizontal: 40),
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Your Public Key',
                          style: GoogleFonts.outfit(fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: isDark ? ThemeManager.darkBorder : ThemeManager.lightBorder),
                          ),
                          child: QrImageView(
                            data: myKey,
                            version: QrVersions.auto,
                            size: 180.0,
                          ),
                        ),
                        const SizedBox(height: 16),
                        ElevatedButton.icon(
                          onPressed: () {
                            Clipboard.setData(ClipboardData(text: myKey));
                            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Public key copied!')));
                            Navigator.pop(context);
                          },
                          icon: const Icon(Icons.copy, size: 16),
                          label: const Text('Copy Public Key'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 50,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              alignment: Alignment.centerLeft,
              child: Text(
                'Contacts',
                style: ThemeManager.displayHeadingStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.45,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 90),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 8),
                    Row(
                children: [
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: ThemeManager.dullBlue(isDark),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.16)
                              : const Color(0xFF5A87B0).withValues(alpha: 0.35),
                          width: 1.0,
                        ),
                        boxShadow: [
                          if (isDark) ...[
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.60),
                              offset: const Offset(0, 4),
                              blurRadius: 14,
                              spreadRadius: 1,
                            ),
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.30),
                              offset: const Offset(0, 1),
                              blurRadius: 4,
                              spreadRadius: 0,
                            ),
                          ] else ...[
                            BoxShadow(
                              color: const Color(0xFF0F172A).withValues(alpha: 0.12),
                              offset: const Offset(0, 4),
                              blurRadius: 12,
                              spreadRadius: 1,
                            ),
                            BoxShadow(
                              color: const Color(0xFF0F172A).withValues(alpha: 0.04),
                              offset: const Offset(0, 1),
                              blurRadius: 4,
                              spreadRadius: 0,
                            ),
                          ],
                        ],
                      ),
                      child: ElevatedButton.icon(
                        onPressed: _openQrScanner,
                        icon: const Icon(Icons.qr_code_scanner, size: 18, color: Colors.white),
                        label: const Text('Scan Contact QR', style: TextStyle(fontWeight: FontWeight.bold)),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          backgroundColor: Colors.transparent,
                          foregroundColor: Colors.white,
                          shadowColor: Colors.transparent,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: isDark
                            ? (ThemeManager.instance.isAmbientMode ? const Color(0xCC182434) : ThemeManager.darkSurfaceAlt)
                            : const Color(0xFFFFFFFF),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: isDark ? ThemeManager.darkHairline(elevated: true) : ThemeManager.lightBorder,
                          width: 1.0,
                        ),
                        boxShadow: [
                          if (isDark) ...[
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.60),
                              offset: const Offset(0, 4),
                              blurRadius: 14,
                              spreadRadius: 1,
                            ),
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.30),
                              offset: const Offset(0, 1),
                              blurRadius: 4,
                              spreadRadius: 0,
                            ),
                          ] else ...[
                            BoxShadow(
                              color: const Color(0xFF0F172A).withValues(alpha: 0.12),
                              offset: const Offset(0, 4),
                              blurRadius: 12,
                              spreadRadius: 1,
                            ),
                            BoxShadow(
                              color: const Color(0xFF0F172A).withValues(alpha: 0.04),
                              offset: const Offset(0, 1),
                              blurRadius: 4,
                              spreadRadius: 0,
                            ),
                          ],
                        ],
                      ),
                      child: ElevatedButton.icon(
                        onPressed: _showManualSyncOverlay,
                        icon: Icon(Icons.qr_code, size: 18, color: isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue),
                        label: Text(
                          'Show My QR',
                          style: TextStyle(
                            color: isDark ? ThemeManager.darkText : ThemeManager.lightText,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          backgroundColor: Colors.transparent,
                          foregroundColor: isDark ? ThemeManager.darkText : ThemeManager.lightText,
                          shadowColor: Colors.transparent,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              ValueListenableBuilder<int>(
                valueListenable: ContactVault.updateNotifier,
                builder: (context, _, __) {
                  final contacts = ContactVault.contacts;
                  return Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Synced Contacts (${contacts.length})',
                            style: GoogleFonts.outfit(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.add, size: 20),
                            onPressed: () {
                              final nameCtrl = TextEditingController();
                              final keyCtrl = TextEditingController();

                              showDialog(
                                context: context,
                                builder: (context) {
                                  return AlertDialog(
                                    title: const Text('Add Contact Manually'),
                                    content: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        TextField(
                                          controller: nameCtrl,
                                          decoration: const InputDecoration(labelText: 'Contact Name'),
                                        ),
                                        TextField(
                                          controller: keyCtrl,
                                          decoration: const InputDecoration(labelText: 'Public Key'),
                                        ),
                                      ],
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(context),
                                        child: const Text('Cancel'),
                                      ),
                                      TextButton(
                                        onPressed: () async {
                                          final n = nameCtrl.text.trim();
                                          var k = keyCtrl.text.trim();
                                          if (n.isNotEmpty && k.isNotEmpty) {
                                            if (!k.toUpperCase().startsWith('PUB_KEY_')) {
                                              k = 'PUB_KEY_${k.toUpperCase()}';
                                            } else {
                                              k = k.toUpperCase();
                                            }
                                            await ContactVault.addContact(ContactKey(
                                              id: 'MANUAL_${DateTime.now().millisecondsSinceEpoch}',
                                              name: n,
                                              phoneNumber: '',
                                              publicKey: k,
                                              isAppInstalled: true,
                                              lastSynced: DateTime.now(),
                                            ));
                                            if (mounted) Navigator.pop(context);
                                          }
                                        },
                                        child: const Text('Add'),
                                      ),
                                    ],
                                  );
                                },
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),

                      if (contacts.isEmpty)
                        NeuContainer(
                          padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                          child: Center(
                            child: Column(
                              children: [
                                Icon(Icons.contacts_outlined, size: 36, color: isDark ? Colors.white24 : Colors.black26),
                                const SizedBox(height: 10),
                                Text(
                                  'No Contacts Added Yet',
                                  style: GoogleFonts.outfit(fontSize: 13, fontWeight: FontWeight.w600),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Use Auto-Sync or Manual-Sync to add friends.',
                                  style: TextStyle(fontSize: 11, color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        ...contacts.map((contact) {
                          final trimmedName = contact.name.trim();
                          final initial = trimmedName.isEmpty
                              ? '?'
                              : String.fromCharCode(trimmedName.runes.first).toUpperCase();
                          final avatarColor = isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue;
                          return NeuContainer(
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.all(12),
                            child: Row(
                              children: [
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: avatarColor.withValues(alpha: 0.15),
                                      border: Border.all(
                                        color: avatarColor.withValues(alpha: 0.35),
                                        width: 1,
                                      ),
                                    ),
                                    child: Center(
                                      child: Text(
                                        initial,
                                        style: GoogleFonts.outfit(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                          color: avatarColor,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      children: [
                                        Text(
                                          contact.name,
                                          style: GoogleFonts.outfit(fontSize: 14, fontWeight: FontWeight.bold),
                                        ),
                                        if (contact.phoneNumber.isNotEmpty)
                                          Text(
                                            contact.phoneNumber,
                                            style: TextStyle(fontSize: 11, color: isDark ? ThemeManager.darkTextMuted : ThemeManager.lightTextMuted),
                                          ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.copy, size: 16),
                                    color: (isDark ? ThemeManager.darkAccent() : ThemeManager.accentBlue).withValues(alpha: 0.85),
                                    tooltip: 'Copy Public Key',
                                  onPressed: () {
                                    if (contact.publicKey.isNotEmpty) {
                                      Clipboard.setData(ClipboardData(text: contact.publicKey));
                                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Public key copied!')));
                                    } else {
                                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No public key available for this contact.')));
                                    }
                                  },
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, size: 18),
                                  color: ThemeManager.mutedRed(isDark).withValues(alpha: 0.8),
                                  tooltip: 'Delete Contact',
                                  onPressed: () async {
                                    final confirm = await showDialog<bool>(
                                      context: context,
                                      builder: (context) => AlertDialog(
                                        title: const Text('Delete Contact?'),
                                        content: Text('Are you sure you want to remove ${contact.name}?'),
                                        actions: [
                                          TextButton(
                                            onPressed: () => Navigator.pop(context, false),
                                            child: const Text('Cancel'),
                                          ),
                                          TextButton(
                                            onPressed: () => Navigator.pop(context, true),
                                            style: TextButton.styleFrom(foregroundColor: ThemeManager.mutedRed(isDark)),
                                            child: const Text('Delete'),
                                          ),
                                        ],
                                      ),
                                    );
                                    if (confirm == true) {
                                      await ContactVault.removeContact(contact.id);
                                    }
                                  },
                                ),
                              ],
                            ),
                          );
                        }),
                    ],
                  );
                },
              ),

              const SizedBox(height: 24),
              Center(
                child: Text(
                  'Flare v1.2',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10,
                    color: (isDark 
                        ? ThemeManager.darkTextMuted 
                        : ThemeManager.lightTextMuted).withValues(alpha: 0.5),
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    ],
  ),
),
);
  }
}
