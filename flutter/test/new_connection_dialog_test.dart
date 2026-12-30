import 'package:flutter_hbb/desktop/widgets/new_connection_dialog.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_test/flutter_test.dart';

Peer _peer(String id, {String username = '', String hostname = ''}) {
  return Peer.fromJson({
    'id': id,
    'username': username,
    'hostname': hostname,
    'alias': '',
  });
}

void main() {
  final peers = [
    _peer('123456789', hostname: 'office-pc'),
    _peer('987654321', hostname: 'laptop', username: 'foster'),
    _peer('555555555', hostname: 'server'),
  ];

  test('an empty text lists the peers that were connected to before', () {
    expect(filterPeersByText(peers, '').length, 3);
  });

  test('the peers are filtered by their id', () {
    final found = filterPeersByText(peers, '9876');
    expect(found.length, 1);
    expect(found.first.id, '987654321');
  });

  test('the peers are filtered by their host name', () {
    final found = filterPeersByText(peers, 'office');
    expect(found.length, 1);
    expect(found.first.hostname, 'office-pc');
  });

  test('the peers are filtered by their user name', () {
    final found = filterPeersByText(peers, 'foster');
    expect(found.length, 1);
    expect(found.first.id, '987654321');
  });

  test('a text that matches nothing lists no peer', () {
    expect(filterPeersByText(peers, 'nothing'), isEmpty);
  });
}
