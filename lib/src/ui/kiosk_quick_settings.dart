import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shield_dpc/shield_dpc.dart';

import 'theme.dart';

/// Quick settings on the kiosk screen. The controls are the agent's own, so they
/// work with the Settings app blocked. Only mobile data opens Android's own panel
/// (no app may switch it). That panel belongs to Settings, so while Settings is
/// blocked the agent watches it and comes back if the user goes further into Settings.
class KioskQuickSettings extends StatefulWidget {
  const KioskQuickSettings({
    super.key,
    required this.items,
    required this.settingsAllowed,
  });

  final List<String> items;
  final bool settingsAllowed;

  @override
  State<KioskQuickSettings> createState() => _KioskQuickSettingsState();
}

class _KioskQuickSettingsState extends State<KioskQuickSettings>
    with WidgetsBindingObserver {
  static const _meta = <String, (IconData, String)>{
    'WIFI': (Icons.wifi_rounded, 'Wi-Fi'),
    'BLUETOOTH': (Icons.bluetooth_rounded, 'Bluetooth'),
    'LOCATION': (Icons.location_on_rounded, 'Location'),
    'VOLUME': (Icons.volume_up_rounded, 'Sound'),
    'BRIGHTNESS': (Icons.brightness_6_rounded, 'Brightness'),
    'INTERNET': (Icons.signal_cellular_alt_rounded, 'Data'),
  };

  Map<String, Object?> _state = const {};
  Timer? _timer;

  /// Data panel open while Settings is blocked: brings the kiosk back.
  Timer? _dataGuard;
  bool _dataOpen = false;

  /// The panel covers only part of the screen. If the kiosk disappears completely,
  /// the user went on into Settings ("See more"): come back after this.
  static const _settingsGrace = Duration(seconds: 10);

  /// Longest time the data panel may stay open.
  static const _dataPanelLimit = Duration(seconds: 90);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _dataGuard?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _endDataGuard();
      _refresh();
    } else if (_dataOpen &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      _guard(_settingsGrace);
    }
  }

  void _guard(Duration after) {
    _dataGuard?.cancel();
    _dataGuard = Timer(after, () async {
      if (!_dataOpen) return;
      _dataOpen = false;
      try {
        await ShieldDpc.goHome(); // the kiosk is the home screen
      } catch (_) {}
    });
  }

  void _endDataGuard() {
    _dataOpen = false;
    _dataGuard?.cancel();
    _dataGuard = null;
  }

  Future<void> _refresh() async {
    try {
      final s = await ShieldDpc.quickSettings();
      if (mounted) setState(() => _state = s);
    } catch (_) {}
  }

  bool _isOn(String kind) => switch (kind) {
    'WIFI' ||
    'BLUETOOTH' ||
    'LOCATION' => (_state[kind.toLowerCase()] as Map?)?['on'] == true,
    _ => true,
  };

  Future<void> _open(String kind) async {
    if (kind == 'INTERNET') {
      try {
        await ShieldDpc.openSettingsShortcut('INTERNET');
        if (!widget.settingsAllowed) {
          _dataOpen = true;
          _guard(_dataPanelLimit);
        }
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Mobile data can't be opened on this phone"),
            ),
          );
        }
      }
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: ShieldColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => Padding(
        // keep the Wi-Fi password field above the keyboard
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            child: switch (kind) {
              'WIFI' => const _WifiSheet(),
              'VOLUME' => const _SoundSheet(),
              'BRIGHTNESS' => const _BrightnessSheet(),
              _ => _SwitchSheet(
                kind: kind,
                settingsAllowed: widget.settingsAllowed,
              ),
            },
          ),
        ),
      ),
    );
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items.where((k) => _meta.containsKey(k)).toList();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          for (final kind in items)
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _open(kind),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isOn(kind)
                            ? ShieldColors.cyan.withValues(alpha: 0.16)
                            : ShieldColors.surface.withValues(alpha: 0.75),
                        border: Border.all(
                          color: _isOn(kind)
                              ? ShieldColors.cyan.withValues(alpha: 0.45)
                              : ShieldColors.border,
                        ),
                      ),
                      child: Icon(
                        _meta[kind]!.$1,
                        size: 22,
                        color: _isOn(kind)
                            ? ShieldColors.cyan
                            : ShieldColors.muted,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _meta[kind]!.$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: ShieldColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _message(Object e) =>
    e is PlatformException ? (e.message ?? e.code) : '$e';

class _Header extends StatelessWidget {
  const _Header(this.title, {this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          title,
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(color: Colors.white, fontWeight: FontWeight.w800),
        ),
      ),
      ?trailing,
    ],
  );
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.error = false});

  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Text(
      text,
      style: TextStyle(
        color: error ? ShieldColors.red : ShieldColors.muted,
        fontSize: 13,
        height: 1.4,
      ),
    ),
  );
}

const _lockedText = 'Set by your organization — it can’t be changed here.';

/// Bluetooth / Location: one switch.
class _SwitchSheet extends StatefulWidget {
  const _SwitchSheet({required this.kind, required this.settingsAllowed});

  final String kind;
  final bool settingsAllowed;

  @override
  State<_SwitchSheet> createState() => _SwitchSheetState();
}

class _SwitchSheetState extends State<_SwitchSheet> {
  bool? _on;
  bool _locked = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s =
          (await ShieldDpc.quickSettings())[widget.kind.toLowerCase()] as Map?;
      if (!mounted) return;
      setState(() {
        _on = s?['on'] == true;
        _locked = s?['locked'] == true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  Future<void> _set(bool on) async {
    setState(() {
      _on = on;
      _error = null;
    });
    try {
      await ShieldDpc.setQuickSetting(widget.kind, {'on': on});
      // Radios take a moment to switch
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final bluetooth = widget.kind == 'BLUETOOTH';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Header(
          bluetooth ? 'Bluetooth' : 'Location',
          trailing: Switch(
            value: _on ?? false,
            onChanged: _on == null || _locked ? null : _set,
          ),
        ),
        if (_on != null && _locked) const _Note(_lockedText),
        if (bluetooth && !widget.settingsAllowed)
          const _Note(
            'Devices paired before reconnect by themselves. Pairing a new one needs the Settings app.',
          ),
        if (bluetooth && widget.settingsAllowed)
          TextButton(
            onPressed: () => ShieldDpc.openSettingsShortcut('BLUETOOTH'),
            child: const Text('Pair a device'),
          ),
        if (_error != null) _Note(_error!, error: true),
      ],
    );
  }
}

class _SoundSheet extends StatefulWidget {
  const _SoundSheet();

  @override
  State<_SoundSheet> createState() => _SoundSheetState();
}

class _SoundSheetState extends State<_SoundSheet> {
  static const _streams = [
    ('media', 'Media', Icons.music_note_rounded),
    ('ring', 'Ringtone', Icons.notifications_rounded),
    ('alarm', 'Alarm', Icons.alarm_rounded),
  ];
  Map<String, double> _levels = {};
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final v = (await ShieldDpc.quickSettings())['volume'] as Map?;
      if (!mounted) return;
      setState(
        () => _levels = {
          for (final (k, _, _) in _streams)
            k: (v?[k] as num?)?.toDouble().clamp(0.0, 1.0) ?? 0,
        },
      );
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  Future<void> _set(String stream, double level) async {
    try {
      await ShieldDpc.setQuickSetting('VOLUME', {
        'stream': stream,
        'level': level,
      });
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const _Header('Sound'),
      const SizedBox(height: 8),
      for (final (key, label, icon) in _streams)
        Row(
          children: [
            Icon(icon, size: 20, color: ShieldColors.cyan),
            const SizedBox(width: 10),
            SizedBox(
              width: 70,
              child: Text(label, style: const TextStyle(color: Colors.white)),
            ),
            Expanded(
              child: Slider(
                value: _levels[key] ?? 0,
                onChanged: _levels.isEmpty
                    ? null
                    : (v) => setState(() => _levels[key] = v),
                onChangeEnd: (v) => _set(key, v),
              ),
            ),
          ],
        ),
      if (_error != null) _Note(_error!, error: true),
    ],
  );
}

class _BrightnessSheet extends StatefulWidget {
  const _BrightnessSheet();

  @override
  State<_BrightnessSheet> createState() => _BrightnessSheetState();
}

class _BrightnessSheetState extends State<_BrightnessSheet> {
  double? _level;
  bool _auto = false;
  bool _locked = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final b = (await ShieldDpc.quickSettings())['brightness'] as Map?;
      if (!mounted) return;
      setState(() {
        _level = ((b?['level'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0);
        _auto = b?['auto'] == true;
        _locked = b?['locked'] == true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  Future<void> _apply() async {
    try {
      await ShieldDpc.setQuickSetting('BRIGHTNESS', {
        'level': _level ?? 0.5,
        'auto': _auto,
      });
      if (mounted) setState(() => _error = null);
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const _Header('Brightness'),
      Row(
        children: [
          const Icon(
            Icons.brightness_low_rounded,
            size: 20,
            color: ShieldColors.muted,
          ),
          Expanded(
            child: Slider(
              value: _level ?? 0.5,
              onChanged: _level == null || _locked
                  ? null
                  : (v) => setState(() {
                      _level = v;
                      _auto = false;
                    }),
              onChangeEnd: (_) => _apply(),
            ),
          ),
          const Icon(
            Icons.brightness_high_rounded,
            size: 20,
            color: ShieldColors.cyan,
          ),
        ],
      ),
      Row(
        children: [
          const Expanded(
            child: Text(
              'Adjust automatically',
              style: TextStyle(color: Colors.white),
            ),
          ),
          Switch(
            value: _auto,
            onChanged: _level == null || _locked
                ? null
                : (v) {
                    setState(() => _auto = v);
                    _apply();
                  },
          ),
        ],
      ),
      if (_locked) const _Note('Brightness control needs Android 9 or newer.'),
      if (_error != null) _Note(_error!, error: true),
    ],
  );
}

class _WifiSheet extends StatefulWidget {
  const _WifiSheet();

  @override
  State<_WifiSheet> createState() => _WifiSheetState();
}

class _WifiSheetState extends State<_WifiSheet> {
  final _password = TextEditingController();
  Map? _wifi;
  bool _locationOn = true;
  List<Map<String, Object?>> _networks = const [];
  String? _asking; // network whose password is being typed
  String? _connecting;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await ShieldDpc.quickSettings();
      final wifi = s['wifi'] as Map?;
      final networks = wifi?['on'] == true
          ? await ShieldDpc.scanWifi()
          : <Map<String, Object?>>[];
      if (!mounted) return;
      setState(() {
        _wifi = wifi;
        _locationOn = (s['location'] as Map?)?['on'] == true;
        _networks = networks;
        if (_connecting != null && wifi?['ssid'] == _connecting) {
          _connecting = null;
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  Future<void> _toggle(bool on) async {
    setState(() => _error = null);
    try {
      await ShieldDpc.setQuickSetting('WIFI', {'on': on});
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
    if (mounted) await _load();
  }

  Future<void> _connect(String ssid, {String? password}) async {
    setState(() {
      _asking = null;
      _connecting = ssid;
      _error = null;
    });
    _password.clear();
    try {
      await ShieldDpc.connectWifi(ssid, password: password);
      await Future<void>.delayed(const Duration(seconds: 12));
      if (mounted && _connecting == ssid) {
        setState(() {
          _connecting = null;
          _error = 'Couldn’t connect to $ssid. Check the password.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _connecting = null;
          _error = _message(e);
        });
      }
    }
  }

  void _tap(Map<String, Object?> n) {
    final ssid = '${n['ssid']}';
    if (ssid == _wifi?['ssid']) return;
    if (n['supported'] != true) {
      setState(
        () => _error =
            'This type of network can only be added by your administrator.',
      );
    } else if (n['secured'] == true && n['saved'] != true) {
      setState(() {
        _asking = ssid;
        _error = null;
      });
    } else {
      _connect(ssid);
    }
  }

  @override
  Widget build(BuildContext context) {
    final on = _wifi?['on'] == true;
    final locked = _wifi?['locked'] == true;
    final current = _wifi?['ssid'];
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.6,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Header(
            'Wi-Fi',
            trailing: Switch(
              value: on,
              onChanged: _wifi == null || locked ? null : _toggle,
            ),
          ),
          if (locked) const _Note(_lockedText),
          if (_error != null) _Note(_error!, error: true),
          if (on && !_locationOn)
            const _Note('Turn on Location to see nearby networks.'),
          if (on && _asking != null) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              autofocus: true,
              decoration: InputDecoration(labelText: 'Password for $_asking'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                TextButton(
                  onPressed: () => setState(() => _asking = null),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _password.text.length < 8
                        ? null
                        : () => _connect(_asking!, password: _password.text),
                    child: const Text('Connect'),
                  ),
                ),
              ],
            ),
          ] else if (on)
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.only(top: 8),
                children: [
                  for (final n in _networks)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      enabled: !locked,
                      leading: Icon(
                        (n['level'] as num? ?? 0) >= 2
                            ? Icons.wifi_rounded
                            : Icons.wifi_2_bar_rounded,
                        color: n['ssid'] == current
                            ? ShieldColors.cyan
                            : ShieldColors.muted,
                      ),
                      title: Text(
                        '${n['ssid']}',
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: n['ssid'] == current
                          ? const Text(
                              'Connected',
                              style: TextStyle(color: ShieldColors.teal),
                            )
                          : n['ssid'] == _connecting
                          ? const Text(
                              'Connecting…',
                              style: TextStyle(color: ShieldColors.muted),
                            )
                          : null,
                      trailing: n['secured'] == true
                          ? const Icon(
                              Icons.lock_outline_rounded,
                              size: 18,
                              color: ShieldColors.muted,
                            )
                          : null,
                      onTap: locked ? null : () => _tap(n),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
