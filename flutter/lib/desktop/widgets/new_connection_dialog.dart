import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/common/widgets/autocomplete.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

/// The peers that match [text], by id, user name, host name or alias.
///
/// The peers that were connected to before are returned when the text is
/// empty.
List<Peer> filterPeersByText(Iterable<Peer> peers, String text) {
  if (text.isEmpty) {
    return peers.toList();
  }
  final needle = text.toLowerCase();
  return peers
      .where((peer) =>
          peer.id.toLowerCase().contains(needle) ||
          peer.username.toLowerCase().contains(needle) ||
          peer.hostname.toLowerCase().contains(needle) ||
          peer.alias.toLowerCase().contains(needle))
      .toList();
}

/// A dialog that starts a new connection in the window it is opened in.
///
/// The main window has the page that lists the peers and takes the id, a
/// session window does not have it: it could only bring the main window to
/// the front to start a connection.
///
/// The id is a drop down of the peers that were connected to before, a peer
/// that was saved is connected to with a click, an id that was not saved is
/// typed and connected to with its password.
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
  List<Peer> _peers = [];
  bool _connecting = false;
  bool _showPeers = false;
  // The text the peers are filtered by, it is null until the id is typed, so
  // that the drop down lists all the peers that were connected to before.
  String? _filterText;

  @override
  void initState() {
    super.initState();
    _loadPeers();
    bind.mainGetLastRemoteId().then((id) {
      if (mounted && _idController.text.isEmpty) {
        _idController.text = id;
      }
    });
  }

  @override
  void dispose() {
    _idController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// Loads the peers that were connected to before.
  ///
  /// The models of the peers live in the main window, this window has to ask
  /// the main window for them.
  Future<void> _loadPeers() async {
    try {
      final result =
          await DesktopMultiWindow.invokeMethod(kMainWindowId, kWindowEventGetPeers);
      if (result is String && result.isNotEmpty) {
        final peers = jsonDecode(result) as List;
        _peers = peers
            .map((peer) => Peer.fromJson(Map<String, dynamic>.from(peer)))
            .toList();
      }
    } catch (e) {
      debugPrint('Failed to get the peers: $e');
    }
    if (mounted) {
      setState(() {});
    }
  }

  /// Shows or hides the drop down of the peers that were connected to before.
  void _togglePeers() {
    setState(() {
      _showPeers = !_showPeers;
    });
    if (_showPeers) {
      _loadPeers();
    }
  }

  /// Starts the connection as a new tab of the window.
  Future<void> _connect(String id, {String? password}) async {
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
        'password': (password == null || password.isEmpty) ? null : password,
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
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// The peers that were connected to before, the ones whose id, host name or
  /// alias matches the text that was typed.
  List<Peer> _peersOf(String text) {
    final filter = _filterText;
    if (filter == null) {
      return _peers;
    }
    return filterPeersByText(_peers, filter);
  }

  /// The drop down of the peers that were connected to before.
  Widget _buildPeers() {
    final peers = _peersOf(_idController.text.trim());
    if (peers.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        alignment: Alignment.center,
        child: Text(translate('Empty'),
            style: const TextStyle(fontSize: 12)),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 220),
      child: ListView.builder(
        padding: EdgeInsets.zero,
        shrinkWrap: true,
        itemCount: peers.length,
        itemBuilder: (context, index) {
          final peer = peers[index];
          return AutocompletePeerTile(
            peer: peer,
            onSelect: () {
              setState(() {
                _showPeers = false;
                _filterText = null;
                _idController.text = peer.getId();
                if (peer.password.isNotEmpty) {
                  _passwordController.text = peer.password;
                }
              });
              // A peer that was connected to before keeps its password.
              _connect(peer.getId(),
                  password: peer.password.isNotEmpty
                      ? peer.password
                      : _passwordController.text);
            },
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = Theme.of(context).dividerColor;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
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
                autocorrect: false,
                enableSuggestions: false,
                maxLines: 1,
                decoration: InputDecoration(
                  labelText: 'ID',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showPeers ? Icons.arrow_drop_up : Icons.arrow_drop_down,
                      size: 18,
                    ),
                    tooltip: translate('New Connection'),
                    onPressed: _togglePeers,
                  ),
                ),
                onChanged: (value) {
                  _filterText = value;
                  setState(() {});
                },
                onSubmitted: (value) {
                  _connect(value.trim(), password: _passwordController.text);
                },
              ),
              if (_showPeers) ...[
                const SizedBox(height: 6),
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: borderColor),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: _buildPeers(),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: translate('Password'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (value) {
                  _connect(_idController.text.trim(), password: value);
                },
              ),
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
                    onPressed: _connecting
                        ? null
                        : () => _connect(_idController.text.trim(),
                            password: _passwordController.text),
                    child: Text(translate('Connect')),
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
