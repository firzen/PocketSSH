/// Ordinary host configuration never contains authentication secrets.
class Host {
  Host({required this.name, required this.address, required this.user, this.port = 22, this.group = '未分组'});
  final String name;
  final String address;
  final String user;
  final int port;
  final String group;
}

enum ConnectionState { disconnected, connecting, verifying, authenticating, connected, failed }

/// Implementations must verify host fingerprints before authenticating.
/// Credentials belong to a separate secure credential provider.
abstract interface class SessionConnection {
  Stream<List<int>> get output;
  Stream<ConnectionState> get states;
  Future<void> connect(Host host);
  void write(List<int> data);
  void resize(int columns, int rows);
  Future<void> close();
}
