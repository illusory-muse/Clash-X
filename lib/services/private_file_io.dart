import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

final _chmod = DynamicLibrary.process()
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Uint32),
      int Function(Pointer<Utf8>, int)
    >('chmod');

Future<void> removeStaging(Directory directory) async {
  try {
    await directory.delete(recursive: true);
  } on FileSystemException {
    // A successful rename is committed. Do not roll it back for cleanup errors.
    stderr.writeln('无法清理应用临时目录');
  }
}

/// Windows inherits the app-data directory ACL; Unix must retain 0600 after rename.
Future<void> writePrivateFile(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final staging = await file.parent.createTemp('.runtime-');
  try {
    final next = File(p.join(staging.path, 'staged'));
    await next.create(exclusive: true);
    if (!Platform.isWindows) {
      final path = next.path.toNativeUtf8();
      try {
        if (_chmod(path, 0x180) != 0) {
          throw const FileSystemException('无法设置文件权限');
        }
      } finally {
        malloc.free(path);
      }
    }
    await next.writeAsBytes(bytes, flush: true);
    await next.rename(file.path);
  } finally {
    await removeStaging(staging);
  }
}
