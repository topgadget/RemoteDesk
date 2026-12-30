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
  final _idFocusNode = FocusNode();
  final _allPeersLoader = AllPeersLoader();
  Iterable<Peer> _autocompleteOpts = const [];
  bool _connecting = false;

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init((callback) {
      if (mounted) {
        setState(callback);
      }
    });
    bind.mainGetLastRemoteId().then((id) {
      if (mounted && _idController.text.isEmpty) {
        _idController.text = id;
      }
    });
  }

  @override
  void dispose() {
    _allPeersLoader.clear();
    _idController.dispose();
    _passwordController.dispose();
    _idFocusNode.dispose();
    super.dispose();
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
  /// alias matches [text].
  Iterable<Peer> _optionsOf(String text) {
    final options = filterPeersByText(_allPeersLoader.peers, text);
    _allPeersLoader.queryOnlines(options);
    return options;
  }

  @override
  Widget build(BuildContext context) {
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
              RawAutocomplete<Peer>(
                optionsBuilder: (TextEditingValue value) {
                  _autocompleteOpts = _optionsOf(value.text.trim());
                  return _autocompleteOpts;
                },
                focusNode: _idFocusNode,
                textEditingController: _idController,
                fieldViewBuilder: (
                  BuildContext context,
                  TextEditingController fieldTextEditingController,
                  FocusNode fieldFocusNode,
                  VoidCallback onFieldSubmitted,
                ) {
                  return TextField(
                    controller: fieldTextEditingController,
                    focusNode: fieldFocusNode,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    maxLines: 1,
                    decoration: InputDecoration(
                      labelText: 'ID',
                      border: const OutlineInputBorder(),
                      suffixIcon: const Icon(Icons.arrow_drop_down, size: 18),
                    ),
                    onChanged: (value) {
                      _idController.text = value;
                    },
                    onSubmitted: (_) {
                      _connect(_idController.text.trim(),
                          password: _passwordController.text);
                    },
                  );
                },
                onSelected: (peer) {
                  FocusScope.of(context).unfocus();
                  // A peer that was connected to before keeps its password.
                  _connect(peer.getId(),
                      password: peer.password.isNotEmpty
                          ? peer.password
                          : _passwordController.text);
                },
                optionsViewBuilder: (BuildContext context,
                    AutocompleteOnSelected<Peer> onSelected,
                    Iterable<Peer> options) {
                  final items = options.toList();
                  final maxHeight = (items.length * 47.0).clamp(52.0, 220.0);
                  return Align(
                    alignment: Alignment.topLeft,
                    child: Container(
                      decoration: BoxDecoration(
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.3),
                            blurRadius: 5,
                            spreadRadius: 1,
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(5),
                        child: Material(
                          elevation: 4,
                          child: ConstrainedBox(
                            constraints:
                                BoxConstraints(maxHeight: maxHeight, maxWidth: 428),
                            child: ListView.builder(
                              padding: EdgeInsets.zero,
                              shrinkWrap: true,
                              itemCount: items.length,
                              itemBuilder: (context, index) {
                                final peer = items[index];
                                return AutocompletePeerTile(
                                  peer: peer,
                                  onSelect: () => onSelected(peer),
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _passwordController,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: translate('Password'),
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) {
                  _connect(_idController.text.trim(),
                      password: _passwordController.text);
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
