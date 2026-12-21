import 'dart:io';

import 'package:path/path.dart' as p;

import 'build.dart';
import 'error.dart';
import 'util.dart';

const _target = 'aarch64-unknown-linux-ohos';
const _targetEnv = 'aarch64_unknown_linux_ohos';

Future<BuildReport> buildHarmonyConcord(BuildRequest request) async {
  final abi = request.target.abi;
  if (abi != 'arm64-v8a') {
    throw BuildException('The HarmonyOS HAP requires arm64-v8a');
  }

  final source = p.join(request.rootDir, 'concord');
  final manifest = p.join(source, 'Cargo.toml');
  if (!File(manifest).existsSync()) {
    throw BuildException('Initialize the Concord submodule before building');
  }

  final bin = request.openHarmonyToolchain!.clangDirectory;
  final nativeSdk = p.normalize(p.join(bin, '..', '..'));
  final targetDir = p.join(request.rootDir, '.dart_tool', 'ohos_concord');
  final clang = _ndkTool(bin, '$_target-clang');
  final clangCpp = _ndkTool(bin, '$_target-clang++');
  final ar = _ndkTool(bin, 'llvm-ar');
  final sysroot = p.join(nativeSdk, 'sysroot');
  final cmakeToolchain = p.join(
    nativeSdk,
    'build',
    'cmake',
    'ohos.toolchain.cmake',
  );
  final environment = {
    'CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER': clang,
    'CC_$_targetEnv': clang,
    'CXX_$_targetEnv': clangCpp,
    'AR_$_targetEnv': ar,
    'BINDGEN_EXTRA_CLANG_ARGS_$_targetEnv': '--sysroot="$sysroot"',
    'BORING_BSSL_RUST_CPPLIB': 'c++_static',
    if (File(cmakeToolchain).existsSync())
      'CMAKE_TOOLCHAIN_FILE_$_targetEnv': cmakeToolchain,
  };

  await runCommandStream(
    'cargo',
    [
      'build',
      '--locked',
      '--release',
      '--package',
      'concord-ohos',
      '--target',
      _target,
      '--target-dir',
      targetDir,
    ],
    workingDirectory: source,
    environment: environment,
  );

  final output = p.join(
    request.rootDir,
    'ohos',
    'core',
    'libs',
    abi,
    'libconcord.so',
  );
  final outputFile = File(output);
  ensureDir(outputFile.parent.path);
  copyFile(p.join(targetDir, _target, 'release', 'libconcord_ohos.so'), output);

  final tracked = runCommand('git', ['ls-files'], workingDirectory: source);
  return BuildReport(
    inputs: [
      p.join(request.rootDir, '.gitmodules'),
      for (final file in (tracked.stdout as String).split(RegExp(r'\r?\n')))
        if (file.isNotEmpty) p.join(source, file),
    ],
    outputs: [output],
    rebuilt: true,
  );
}

String _ndkTool(String directory, String tool) {
  final candidates = Platform.isWindows
      ? ['$tool.exe', '$tool.cmd', '$tool.bat', tool]
      : [tool];
  for (final candidate in candidates) {
    final path = p.join(directory, candidate);
    if (File(path).existsSync()) return path;
  }
  throw BuildException('HarmonyOS NDK tool $tool is missing from $directory');
}
