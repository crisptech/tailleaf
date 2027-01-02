import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../sync/pairing_code.dart';
import '../sync/sync_state.dart';
import '../vault/note_store.dart';
import '../vault/vault.dart';
import 'dates.dart';
import 'device.dart' show openNetworkSettings;

/// Opens the sync screen and shows in one look whether notes arrive.
class SyncButton extends StatelessWidget {
  const SyncButton({super.key, required this.sync, required this.onPressed});

  final SyncControl sync;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return StreamBuilder(
      stream: sync.states,
      initialData: sync.state,
      builder: (context, snapshot) {
        final state = snapshot.data;
        final paired = state != null && state.devices.isNotEmpty;
        final wrong = state?.problem != null || (state?.devices.any((d) => d.problem != null) ?? false);
        return IconButton(
          onPressed: onPressed,
          tooltip: summary(state),
          color: wrong ? p.warning : (state?.anyConnected ?? false ? p.accent : null),
          icon: Icon(switch (state) {
            _ when wrong => Icons.sync_problem,
            _ when !paired => Icons.devices,
            final s? when s.anyConnected => Icons.sync,
            _ => Icons.sync_disabled,
          }),
        );
      },
    );
  }

  /// The same in a word or two, for the line below the notes. Null if there is
  /// nothing to say.
  static String? words(SyncState? state) {
    if (state == null || state.devices.isEmpty) return null;
    if (state.problem != null || state.devices.any((d) => d.problem != null)) {
      return 'sync has a problem';
    }
    if (!state.network) return state.usesLocal ? 'not in your network' : 'Tailscale is off';
    if (state.left > 0) return '${state.left} still to sync';
    if (state.comparing) return 'comparing';
    final connected = [for (final d in state.devices) if (d.connected) d.name];
    if (connected.isEmpty) return 'not connected';
    return connected.length == state.devices.length
        ? 'in sync'
        : 'in sync with ${connected.join(' and ')}';
  }

  static String summary(SyncState? state) {
    if (state == null || state.devices.isEmpty) return 'Sync with another device';
    if (state.problem != null) return state.problem!;
    if (!state.network) {
      return state.usesLocal
          ? 'Sync is waiting until this device is in your network again'
          : 'Sync is waiting: Tailscale is not connected';
    }
    if (state.left > 0) return 'Syncing: ${state.left} left';
    if (state.comparing) return 'Comparing notes';
    final connected = [for (final d in state.devices) if (d.connected) d.name];
    return connected.isEmpty
        ? 'Sync is waiting for the other device'
        : 'In sync with ${connected.join(' and ')}';
  }
}

class SyncDialog extends StatefulWidget {
  const SyncDialog({super.key, required this.sync});

  final SyncControl sync;

  @override
  State<SyncDialog> createState() => _SyncDialogState();
}

class _SyncDialogState extends State<SyncDialog> {
  final _code = TextEditingController();
  late final StreamSubscription<SyncState> _states;
  SyncState? _state;
  bool _entering = false;
  bool _busy = false;

  /// While a code is tried, and after Cancel until that has ended.
  bool _trying = false;
  bool _cancelled = false;
  String? _error;
  String? _done;

  SyncControl get _sync => widget.sync;

  @override
  void initState() {
    super.initState();
    _state = _sync.state;
    _states = _sync.states.listen((next) => setState(() {
          final known = {for (final d in _state?.devices ?? const <DeviceState>[]) d.id};
          final added = next.devices.where((d) => !known.contains(d.id)).firstOrNull;
          if (added != null) _done = 'Paired with ${added.name}.';
          _state = next;
        }));
    _try(_sync.openPairing);
  }

  @override
  void dispose() {
    _states.cancel();
    _code.dispose();
    _sync.closePairing().ignore();
    super.dispose();
  }

  Future<void> _try(Future<void> Function() work) async {
    setState(() {
      _error = null;
      _done = null;
      _busy = true;
    });
    try {
      await work();
    } on VaultException catch (e) {
      if (mounted && !_cancelled) setState(() => _error = e.message);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _enter() async {
    _trying = true;
    _cancelled = false;
    await _try(_pair);
    _trying = _cancelled = false;
  }

  void _stopEntering() {
    if (_trying) {
      _cancelled = true;
      _sync.cancelEntering().ignore();
    }
    setState(() => _entering = false);
  }

  Future<void> _pair() async {
    final name = await _sync.enterCode(_code.text);
    if (!mounted) return;
    setState(() {
      _entering = false;
      _done = 'Paired with $name.';
    });
    _code.clear();
  }

  Future<void> _remove(DeviceState device) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Stop syncing with ${device.name}?', style: Type.heading),
        content: const Text('The notes stay on both devices. To sync again, pair them again.',
            style: Type.body),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(true), child: const Text('Stop syncing')),
        ],
      ),
    );
    if (sure ?? false) await _try(() => _sync.removeDevice(device.id));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final state = _state;
    final quiet = Type.body.copyWith(color: p.quiet);
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Sync', style: Type.heading.copyWith(color: p.ink)),
              const SizedBox(height: 8),
              Text(
                'Your notes go straight from one of your devices to the other. Both have to be on '
                'at the same time.',
                style: quiet,
              ),
              if (state != null && state.devices.isNotEmpty) ...[
                const SizedBox(height: 16),
                for (final device in state.devices)
                  _DeviceRow(device: device, network: state.network, onRemove: () => _remove(device)),
              ],
              if (state?.local case final local?
                  when state!.network || state.devices.isNotEmpty || local.allowed) ...[
                const SizedBox(height: 12),
                LocalRow(local: local, onChanged: (on) => _try(() => _sync.useNetwork(on))),
              ],
              const SizedBox(height: 20),
              ..._pairing(p, state, quiet),
              for (final (text, color) in [(_error ?? state?.problem, p.warning), (_done, p.accent)])
                if (text != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(text, style: Type.body.copyWith(color: color)),
                  ),
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _pairing(Palette p, SyncState? state, TextStyle quiet) {
    if (state == null || !state.network && _busy) return [Text('One moment.', style: quiet)];
    if (!state.network) {
      final local = state.local;
      // The switch above says what is wrong.
      if (local != null && local.allowed && !local.isPrivate) return const [];
      return [
        const Text('Tailscale is not connected', style: Type.strong),
        const SizedBox(height: 4),
        if (local == null)
          Text(
              'Open the Tailscale app on this device and connect, or join the Wi-Fi that your other '
              'device is in. This screen notices by itself.',
              style: quiet)
        else ...[
          Text(
              'You do not need it if your other device is in the same network as this one: '
              '${local.name}. Notes are encrypted on the way.',
              style: quiet),
          if (!local.allowed && state.devices.isEmpty) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(
                onPressed: _busy ? null : () => _try(() => _sync.useNetwork(true)),
                child: const Text('Use this network'),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Text('To sync from anywhere, connect the Tailscale app.', style: quiet),
        ],
      ];
    }
    if (state.code != null) {
      final ends = TimeOfDay.fromDateTime(state.codeEnds!).format(context);
      return [
        const Text('Type this code on the other device', style: Type.strong),
        const SizedBox(height: 8),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            state.code!,
            style: TextStyle(
              fontSize: 32,
              height: 1.4,
              fontWeight: FontWeight.w600,
              letterSpacing: 1.5,
              fontFamily: 'Consolas',
              fontFamilyFallback: const ['monospace'],
              color: p.ink,
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text('On the other device, open Sync and choose Enter a code. It works once, until $ends.',
            style: quiet),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
              onPressed: () => _try(_sync.hideCode), child: const Text('Cancel code')),
        ),
      ];
    }
    if (_entering) {
      return [
        const Text('Code from the other device', style: Type.strong),
        const SizedBox(height: 8),
        TextField(
          controller: _code,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [_CodeFormatter()],
          onSubmitted: (_) => _enter(),
          style: TextStyle(fontSize: 20, letterSpacing: 1, color: p.ink),
          decoration: InputDecoration(
            hintText: 'XXXX-XXXX-XXXX',
            hintStyle: TextStyle(color: p.quiet),
            filled: true,
            fillColor: p.field,
            border: const OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(6)),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
                onPressed: _busy ? null : _enter, child: Text(_busy ? 'Pairing' : 'Pair')),
            OutlinedButton(
              onPressed: _stopEntering,
              child: const Text('Cancel'),
            ),
          ],
        ),
      ];
    }
    return [
      Text(state.devices.isEmpty ? 'Pair your devices once' : 'Add a device', style: Type.strong),
      const SizedBox(height: 4),
      Text('Show a code on one device and enter it on the other.', style: quiet),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton(
              onPressed: _busy ? null : () => _try(_sync.showCode), child: const Text('Show a code')),
          OutlinedButton(
            onPressed: _busy
                ? null
                : () => setState(() {
                      _entering = true;
                      _error = _done = null;
                    }),
            child: const Text('Enter a code'),
          ),
        ],
      ),
    ];
  }
}

/// The network that this device is in, and whether Tailleaf may use it without Tailscale.
class LocalRow extends StatelessWidget {
  const LocalRow({super.key, required this.local, required this.onChanged, this.title, this.about});

  final LocalState local;
  final String? title;
  final String? about;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final closed = local.allowed && !local.isPrivate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MergeSemantics(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title ?? 'Use this network without Tailscale',
                        style: Type.strong.copyWith(color: p.ink)),
                    Text(
                      closed
                          ? '${local.name}: Windows calls this network public, so no other device '
                              'can reach this one. If it is yours, make it a private network.'
                          : about ?? '${local.name}. Notes are encrypted on the way.',
                      style: Type.small.copyWith(color: closed ? p.warning : p.quiet),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Switch(value: local.allowed, onChanged: onChanged),
            ],
          ),
        ),
        if (closed)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: OutlinedButton(
                onPressed: openNetworkSettings, child: Text('Open the Windows settings')),
          ),
      ],
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({required this.device, required this.network, required this.onRemove});

  final DeviceState device;
  final bool network;
  final VoidCallback onRemove;

  String _status(BuildContext context) {
    if (device.problem != null) return device.problem!;
    if (device.connected) {
      if (device.left > 0) return '${device.left} left to sync';
      return device.comparing ? 'Connected, comparing notes' : 'Connected, up to date';
    }
    final seen = device.seen;
    if (seen == null) return 'Not connected yet';
    final time = TimeOfDay.fromDateTime(seen).format(context);
    final now = DateTime.now();
    final days = DateTime(now.year, now.month, now.day)
        .difference(DateTime(seen.year, seen.month, seen.day))
        .inDays;
    return switch (days) {
      0 => 'Last connected today at $time',
      1 => 'Last connected yesterday at $time',
      _ => 'Last connected on ${dayAndMonth(context, seen, now)}',
    };
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            device.mobile ? Icons.smartphone : Icons.computer,
            color: device.connected ? p.accent : p.quiet,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(device.name, style: Type.strong.copyWith(color: p.ink)),
                Text(
                  _status(context),
                  style: Type.small.copyWith(color: device.problem == null ? p.quiet : p.warning),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: onRemove,
            tooltip: 'Stop syncing with ${device.name}',
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

/// Large letters in groups of four, whatever is typed.
class _CodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue before, TextEditingValue after) {
    var letters = PairingCode.clean(after.text);
    if (letters.length > PairingCode.length) letters = letters.substring(0, PairingCode.length);
    final cursor = after.selection.isValid ? after.selection.extentOffset : after.text.length;
    final kept = PairingCode.clean(after.text.substring(0, cursor)).length;
    final text = PairingCode.group(letters);
    var at = kept + (kept > 0 ? (kept - 1) ~/ 4 : 0);
    if (at > text.length) at = text.length;
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: at));
  }
}
