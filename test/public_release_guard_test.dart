import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/check_public_release.dart';

void main() {
  test('公开标签匹配原始构建提交或独立空历史', () {
    final repo = Directory.systemTemp.createTempSync('mobile-release-');
    addTearDown(() => repo.deleteSync(recursive: true));
    String git(List<String> args) {
      final result = Process.runSync('git', args, workingDirectory: repo.path);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      return (result.stdout as String).trim();
    }

    const tag = 'v0.0.1+1';
    git(['init', '-b', 'release/rc']);
    git(['config', 'user.name', 'Test']);
    git(['config', 'user.email', 'test@example.invalid']);
    git(['config', 'commit.gpgsign', 'false']);
    git(['commit', '--allow-empty', '-m', 'empty']);
    expect(() => checkPublicRelease(repo.path, tag), throwsStateError);
    git(['tag', tag]);
    expect(checkPublicRelease(repo.path, tag), git(['rev-parse', 'HEAD']));
    File('${repo.path}/example.txt').writeAsStringSync('fixture');
    git(['add', 'example.txt']);
    git(['commit', '-m', 'file']);
    expect(() => checkPublicRelease(repo.path, tag), throwsStateError);
    final build = git(['rev-parse', 'HEAD']);
    git(['tag', '-f', tag]);
    git(['commit', '--allow-empty', '-m', 'advance branch']);
    expect(checkPublicRelease(repo.path, tag, buildCommit: build), build);
    expect(
      () => checkPublicRelease(
        repo.path,
        tag,
        buildCommit: git(['rev-parse', 'HEAD']),
      ),
      throwsStateError,
    );
    git(['rm', 'example.txt']);
    git(['commit', '-m', 'empty tree with non-empty ancestor']);
    git(['tag', '-f', tag]);
    expect(() => checkPublicRelease(repo.path, tag), throwsStateError);
  });
}
