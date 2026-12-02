import 'package:material_ui/material_ui.dart';
import 'package:shield_dpc/shield_dpc.dart';

import '../api/agent_api.dart';
import '../config.dart';
import '../enrollment.dart';
import 'alerts.dart';
import 'theme.dart';

/// First screen: connect this phone to the organization with the code from the panel.
class EnrollScreen extends StatefulWidget {
  const EnrollScreen({super.key, required this.onEnrolled});

  final VoidCallback onEnrolled;

  @override
  State<EnrollScreen> createState() => _EnrollScreenState();
}

class _EnrollScreenState extends State<EnrollScreen>
    with WidgetsBindingObserver {
  final _enrollment = Enrollment();
  final _server = TextEditingController(text: AgentConfig.defaultServerUrl);
  final _code = TextEditingController();
  String? _mode;
  String? _error;
  bool _busy = false;
  bool _checked = false;

  /// QR enrollment: retry by itself while the new phone's network settles.
  bool _auto = false;
  int _retries = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  /// Back from the terminal (after `dpm set-device-owner`) → check again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _recheckOwner();
  }

  Future<void> _recheckOwner() async {
    final mode = await _enrollment.managementMode();
    if (mounted) setState(() => _mode = mode);
  }

  Future<void> _load() async {
    final mode = await _enrollment.managementMode();
    final hint = await _enrollment.provisioningHint();
    final lastServer = await _enrollment.store.lastServerUrl();
    if (!mounted) return;
    setState(() {
      _mode = mode;
      _checked = true;
      // Don't overwrite what the user is typing when re-checking.
      if (hint.serverUrl != null) {
        _server.text = hint.serverUrl!;
      } else if (lastServer != null &&
          _server.text == AgentConfig.defaultServerUrl) {
        _server.text = lastServer;
      }
      if (hint.code != null) _code.text = hint.code!;
    });
    // QR provisioning: everything is known — enroll without asking.
    if (mode != null && hint.code != null && hint.serverUrl != null) {
      _auto = true;
      _enroll();
    }
  }

  Future<void> _enroll() async {
    if (_server.text.trim().isEmpty || _code.text.trim().isEmpty) {
      setState(
        () => _error = 'Enter the server address and the enrollment code.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _enrollment.enroll(serverUrl: _server.text, code: _code.text);
      widget.onEnrolled();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      final temporary =
          e is AgentApiException && (e.statusCode == 0 || e.statusCode >= 500);
      if (_auto && temporary && _retries++ < 10) {
        Future<void>.delayed(const Duration(seconds: 5), () {
          if (mounted && !_busy) _enroll();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _server.dispose();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 40, 24, 24),
          children: [
            const Center(child: ShieldMark(size: 84)),
            const SizedBox(height: 20),
            Text(
              AgentConfig.appName,
              textAlign: TextAlign.center,
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            Text(
              'Connect this phone to your organization',
              textAlign: TextAlign.center,
              style: text.bodyMedium?.copyWith(color: ShieldColors.muted),
            ),
            const SizedBox(height: 28),
            if (_checked)
              _mode != null
                  ? ShieldAlert(
                      tone: AlertTone.success,
                      title: 'Ready to enroll',
                      message: _mode == 'FULLY_MANAGED'
                          ? 'Manush Shield is the device owner of this phone.'
                          : 'Manush Shield manages this phone\'s work profile.',
                    )
                  : ShieldAlert(
                      tone: AlertTone.warning,
                      title: 'Device owner required',
                      message:
                          'New or factory-reset phone: scan the enrollment QR on the welcome screen.\n'
                          'Development phone: remove all accounts, then run on your computer:',
                      details: 'adb shell dpm set-device-owner com.manush.shield.agent/com.manush.shield.dpc.ShieldAdminReceiver',
                      actionLabel: 'Check again',
                      onAction: _recheckOwner,
                    ),
            const SizedBox(height: 20),
            TextField(
              controller: _server,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Server address',
                hintText: 'https://mdm.yourcompany.com/api/v1',
                prefixIcon: Icon(Icons.dns_outlined),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _code,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              style: const TextStyle(
                letterSpacing: 2,
                fontWeight: FontWeight.w700,
              ),
              decoration: const InputDecoration(
                labelText: 'Enrollment code',
                hintText: 'XXXX-XXXX-XXXX',
                prefixIcon: Icon(Icons.key_rounded),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 14),
              ShieldAlert(
                tone: AlertTone.danger,
                title: 'Enrollment failed',
                actionLabel: 'Wi-Fi settings',
                onAction: () => ShieldDpc.openSettingsShortcut('WIFI'),
                message: _error,
              ),
            ],
            const SizedBox(height: 22),
            FilledButton(
              onPressed: _busy || _mode == null ? null : _enroll,
              child: _busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  : const Text('Enroll this phone'),
            ),
            const SizedBox(height: 14),
            Text(
              'Get the code from the Manush Shield panel → Enrollment → New enrollment (Manush Shield agent).\n\nVersion ${AgentConfig.versionName} (${AgentConfig.versionCode})',
              textAlign: TextAlign.center,
              style: text.bodySmall?.copyWith(color: ShieldColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}
