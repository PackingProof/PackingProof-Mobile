import 'dart:io';

// 公开标签与本机构建标签同名，绝不能用本地 refs/tags 的指向代替远端检查。
String _git(List<String> args) {
  final result = Process.runSync('git', args);
  if (result.exitCode != 0) {
    throw StateError('Git 检查失败，无法确认公开发布历史');
  }
  return (result.stdout as String).trim();
}

String checkPublicRelease(
  String repository,
  String tag, {
  String? buildCommit,
}) {
  const branch = 'refs/heads/release/rc';
  final ref = 'refs/tags/$tag';
  final refs = <String, String>{};
  for (final line in _git([
    'ls-remote',
    '--refs',
    repository,
    branch,
    ref,
  ]).split('\n')) {
    final pair = line.trim().split('\t');
    if (pair.length == 2) refs[pair.last] = pair.first;
  }
  final commit = refs[ref];
  if (commit != null && commit == buildCommit) return commit;
  if (commit == null || commit != refs[branch]) {
    throw StateError('公开标签与构建提交或无源码候选分支不匹配，请检查 $tag');
  }
  _git(['fetch', '--no-tags', '--no-write-fetch-head', repository, branch]);
  if (_git(['rev-parse', '--is-shallow-repository']) != 'false' ||
      _git(['cat-file', '-t', commit]) != 'commit' ||
      _git(['--no-replace-objects', 'log', '--format=%T', commit])
          .split(RegExp(r'\s+'))
          .any((tree) => tree != '4b825dc642cb6eb9a060e54bf8d69288fbee4904')) {
    throw StateError('公开候选版本必须具有独立的全空提交历史');
  }
  return commit;
}

void main(List<String> args) {
  final tag = args.single;
  if (!RegExp(r'^v\d+\.\d+\.\d+\+\d+$').hasMatch(tag)) {
    throw ArgumentError('需要完整的手机版发布标签');
  }
  const repo = 'PackingProof/PackingProof-Mobile.git';
  final head = _git(['rev-parse', 'HEAD']);
  if (_git(['rev-parse', '--verify', 'refs/tags/$tag']) != head) {
    throw StateError('本地构建标签与当前提交不一致');
  }
  final github = checkPublicRelease(
    'https://github.com/$repo',
    tag,
    buildCommit: head,
  );
  final gitee = checkPublicRelease(
    'https://gitee.com/$repo',
    tag,
    buildCommit: head,
  );
  if (github != gitee) throw StateError('两个公开仓库的候选提交不一致');
  stdout.writeln(github);
}
