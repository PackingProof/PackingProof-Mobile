import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/services/lan_backup_compatibility.dart';

void main() {
  test('平台版本不可读时使用与 pubspec 一致的构建号', () async {
    final mobile = await loadBackupMobileVersion(
      () async => throw StateError('unavailable'),
    );
    expect(
      File('pubspec.yaml').readAsLinesSync(),
      contains('version: ${mobile.version}+${mobile.build}'),
    );
  });

  test('按实际安装版本和构建号判断主机门槛', () {
    const host = LanBackupHostCompatibility(
      hostVersion: '0.0.55',
      protocol: backupProtocol,
      enrollmentVersion: 2,
      authVersion: 3,
      minimumMobileVersion: '0.5.32',
      minimumMobileBuildNumber: 11066,
    );
    for (final mobile in [
      (version: '0.5.31', build: 11066),
      (version: '0.5.32', build: 11065),
    ]) {
      expect(
        evaluateLanBackupHostCompatibility(host, mobile: mobile).failure,
        LanBackupCompatibilityFailure.mobileTooOld,
      );
    }
    expect(host.supportsCurrentMobile, isTrue);
  });

  test('当前手机接受首个兼容电脑版本及更高兼容版本', () {
    const LanBackupHostCompatibility minimum = LanBackupHostCompatibility(
      hostVersion: '0.0.55',
      protocol: 'mobile-backup-v2',
      enrollmentVersion: 2,
      authVersion: 3,
      minimumMobileVersion: '0.5.23',
      minimumMobileBuildNumber: 11036,
    );
    const LanBackupHostCompatibility newer = LanBackupHostCompatibility(
      hostVersion: '0.0.56',
      protocol: 'mobile-backup-v2',
      enrollmentVersion: 2,
      authVersion: 3,
      minimumMobileVersion: '0.5.23',
      minimumMobileBuildNumber: 11036,
    );

    expect(minimum.supportsCurrentMobile, isTrue);
    expect(newer.supportsCurrentMobile, isTrue);
  });

  test('旧电脑、缺失字段和不匹配协议均不可申请令牌', () {
    expect(parseLanBackupHostCompatibility(null), isNull);
    expect(
      parseLanBackupHostCompatibility(<String, Object?>{
        'hostVersion': '0.0.54',
        'protocol': 'mobile-backup-v2',
        'enrollmentVersion': 2,
        'authVersion': 3,
        'minimumMobileVersion': '0.5.23',
        'minimumMobileBuildNumber': 11036,
      })?.supportsCurrentMobile,
      isFalse,
    );
    expect(
      parseLanBackupHostCompatibility(<String, Object?>{
        'hostVersion': '0.0.55',
        'protocol': 'mobile-backup-v1',
        'enrollmentVersion': 2,
        'authVersion': 3,
        'minimumMobileVersion': '0.5.23',
        'minimumMobileBuildNumber': 11036,
      })?.supportsCurrentMobile,
      isFalse,
    );
  });

  test('兼容失败返回可操作的类型原因', () {
    LanBackupCompatibilityResult evaluate(Map<String, Object?> value) =>
        parseLanBackupCompatibilityResult(value);

    expect(
      evaluate(<String, Object?>{
        'hostVersion': '0.0.55',
        'protocol': 'mobile-backup-v2',
        'enrollmentVersion': 2,
        'authVersion': 3,
        'minimumMobileVersion': '0.5.23',
        'minimumMobileBuildNumber': 11036,
      }).isCompatible,
      isTrue,
    );
    expect(
      evaluate(<String, Object?>{
        'hostVersion': '0.0.55',
        'protocol': 'mobile-backup-v2',
        'enrollmentVersion': 2,
        'authVersion': 3,
        'minimumMobileVersion': '999.0.0',
        'minimumMobileBuildNumber': 99999999,
      }).failure,
      LanBackupCompatibilityFailure.mobileTooOld,
    );
    expect(
      evaluate(<String, Object?>{
        'hostVersion': '0.0.55',
        'protocol': 'mobile-backup-v1',
        'enrollmentVersion': 2,
        'authVersion': 3,
        'minimumMobileVersion': '0.5.23',
        'minimumMobileBuildNumber': 11036,
      }).failure,
      LanBackupCompatibilityFailure.protocolMismatch,
    );
    expect(
      parseLanBackupCompatibilityResult(<String, Object?>{
        'hostVersion': '0.0.55',
      }).failure,
      LanBackupCompatibilityFailure.malformed,
    );
  });
}
