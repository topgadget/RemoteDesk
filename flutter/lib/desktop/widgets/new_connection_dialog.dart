import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

/// A dialog that starts a new connection in the window it is opened in.
///
/// The main window has the page that lists the peers and takes the id, a
/// session window does not have it: it could only bring the main window to
/// the front to start a connection.
class NewConnectionDialog extends StatefulWidget {
  /// The window the connection is started in.
  final int windowId;

  const NewConnectionDialog({Key? key, required this.windowId})
      : super(key: key);

  @override
  State<NewConnectionDialog> createState() => _NewConnectionDialogState();
}

class _NewConnectionDialogState extends State<NewConnectionDialog> {
  final _idController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _connecting = false;

  @override
  void initState() {
    super.initState();
    bind.mainGetLastRemoteId().then((id) {
      if (mounted && _idController.text.isEmpty) {
        _idController.text = id;
      }
    });
    if (gFFI.recentPeersModel.peers.isEmpty) {
      bind.mainLoadRecentPeers();
    }
  }

  @override
  void dispose() {
    _idController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// Starts the connection as a new tab of the window.
  Future<void> _connect() async {
    final id = _idController.text.trim();
    if (id.isEmpty || _connecting) {
      return;
    }
    setState(() {
      _connecting = true;
    });
    try {
      final remoteId = await bind.mainHandleRelayId(id: id);
      final params = {
        'type': WindowType.RemoteDesktop.index,
        'id': remoteId,
        'password':
            _passwordController.text.isEmpty ? null : _passwordController.text,
        'forceRelay': remoteId != id,
      };
      if (mounted) {
        Navigator.of(context).pop();
      }
      await DesktopMultiWindow.invokeMethod(
          widget.windowId, kWindowEventNewRemoteDesktop, jsonEncode(params));
    } catch (e) {
      debugPrint('Failed to start the connection: $e');
      if (mounted) {
        setState(() {
          _connecting = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final peers = gFFI.recentPeersModel.peers;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(translate('New Connection'),
                    style: Get.textTheme.titleMedium),
                const SizedBox(height: 12),
                TextField(
                  controller: _idController,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'ID',
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _passwordController,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: translate('Password'),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _connect(),
                ),
                if (peers.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: peers
                        .take(12)
                        .map((peer) => ActionChip(
                              label: Text(peer.hostname.isEmpty
                                  ? peer.getId()
                                  : peer.hostname),
                              onPressed: () {
                                _idController.text = peer.getId();
                              },
                            ))
                        .toList(),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(translate('Cancel')),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _connecting ? null : _connect,
                      child: Text(translate('Connect')),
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
}
