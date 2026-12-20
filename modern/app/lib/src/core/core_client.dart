import 'models.dart';

class CoreRpcException implements Exception {
  CoreRpcException(this.message, [this.method]);

  final String message;
  final String? method;

  @override
  String toString() => method == null ? message : '$method: $message';
}

abstract class CoreClient {
  Stream<Json> get events;
  bool get isOpen;

  Future<void> open({
    required String homeDir,
    required String legacyDir,
    required String coreBin,
    required String platformMode,
  });

  Future<dynamic> call(String method, [Json args = const {}]);

  Future<void> trimMemory();

  Future<void> close();
}
