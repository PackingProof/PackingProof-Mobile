import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/models/work_mode.dart';
import 'package:packing_proof_mobile/services/barcode_work_mode_policy.dart';
import 'package:packing_proof_mobile/services/barcode_stability_tracker.dart';

void main() {
  test('中途确认其他面单不应重置原单离开时间', () {
    final t = BarcodeStabilityTracker();
    String scan(String? raw, int ms) => t
        .observe(raw, DateTime(2026).add(Duration(milliseconds: ms)))
        .confirmedCode;
    const a = 'SF1234567890123', b = 'SF1234567890124';
    scan(a, 0);
    expect(scan(a, 100), a);
    scan(null, 200);
    scan(b, 2400);
    expect(scan(b, 2500), b);
    scan(null, 2600);
    scan(a, 4000);
    final again = scan(a, 4100);
    expect(again, a);
  });

  test('补锁新面单不延后其他面单的解锁', () {
    final tracker = BarcodeStabilityTracker();
    final now = DateTime(2026);
    const first = 'SF1234567890123';
    tracker.lockConfirmed(first);
    tracker.observe(null, now);
    tracker.lockConfirmed('SF1234567890124');
    final back = now.add(BarcodeStabilityTracker.rearmDelay);
    tracker.observe(first, back);
    expect(tracker.observe(first, back).confirmedCode, first);
  });

  test('有效条码需要连续两次一致才确认', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);

    final BarcodeObservation first = tracker.observe('JT1234567890', now);
    expect(first.candidateCode, 'JT1234567890');
    expect(first.confirmedCode, isEmpty);

    final BarcodeObservation second = tracker.observe(
      'JT1234567890',
      now.add(const Duration(milliseconds: 100)),
    );
    expect(second.confirmedCode, 'JT1234567890');
  });

  test('空帧不增加命中次数且窗口内同码再次出现即确认', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);

    final BarcodeObservation first = tracker.observe('JT1234567890', now);
    expect(first.candidateCode, 'JT1234567890');

    final BarcodeObservation missed = tracker.observe(
      null,
      now.add(const Duration(milliseconds: 100)),
    );
    expect(missed.candidateCode, 'JT1234567890');
    expect(missed.confirmedCode, isEmpty);

    final BarcodeObservation confirmed = tracker.observe(
      'JT1234567890',
      now.add(const Duration(milliseconds: 200)),
    );
    expect(confirmed.confirmedCode, 'JT1234567890');
  });

  test('空帧后换码会切换候选并重新计数', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);

    tracker.observe('JT1234567890', now);
    tracker.observe(null, now.add(const Duration(milliseconds: 100)));
    final BarcodeObservation changed = tracker.observe(
      'SF1234567890',
      now.add(const Duration(milliseconds: 200)),
    );
    expect(changed.candidateCode, 'SF1234567890');
    expect(changed.confirmedCode, isEmpty);
    expect(
      tracker
          .observe('SF1234567890', now.add(const Duration(milliseconds: 300)))
          .confirmedCode,
      'SF1234567890',
    );
  });

  test('空帧超过确认窗口后候选过期需重新累计', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);

    tracker.observe('JT1234567890', now);
    final BarcodeObservation expired = tracker.observe(
      null,
      now.add(const Duration(milliseconds: 2100)),
    );
    expect(expired.candidateCode, isEmpty);

    final BarcodeObservation candidateAgain = tracker.observe(
      'JT1234567890',
      now.add(const Duration(milliseconds: 2200)),
    );
    expect(candidateAgain.candidateCode, 'JT1234567890');
    expect(candidateAgain.confirmedCode, isEmpty);
    expect(
      tracker
          .observe('JT1234567890', now.add(const Duration(milliseconds: 2300)))
          .confirmedCode,
      'JT1234567890',
    );
  });

  test('中途变化的条码会重新计数', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);

    tracker.observe('JT1234567890', now);
    final BarcodeObservation changed = tracker.observe(
      'SF1234567890',
      now.add(const Duration(milliseconds: 100)),
    );
    expect(changed.candidateCode, 'SF1234567890');
    expect(changed.confirmedCode, isEmpty);
    expect(
      tracker
          .observe('SF1234567890', now.add(const Duration(milliseconds: 200)))
          .confirmedCode,
      'SF1234567890',
    );
  });

  test('持续停留在画面中的同一条码不会重复确认', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);
    tracker.observe('JT1234567890', now);
    tracker.observe('JT1234567890', now.add(const Duration(milliseconds: 100)));

    final BarcodeObservation locked = tracker.observe(
      'JT1234567890',
      now.add(const Duration(seconds: 2)),
    );
    expect(locked.confirmedCode, isEmpty);
  });

  test('原生空结果解除锁定后同码再次确认触发停录', () {
    final tracker = BarcodeStabilityTracker();
    final now = DateTime(2026, 9, 12);
    const code = 'JT1234567890';
    tracker.observe(code, now);
    tracker.observe(code, now.add(const Duration(milliseconds: 100)));
    // 原生识别器可能只在面单离开时发送一次空结果
    tracker.observe(null, now.add(const Duration(seconds: 1)));
    expect(
      tracker.observe(code, now.add(const Duration(seconds: 5))).confirmedCode,
      isEmpty,
    );
    final confirmed = tracker.observe(
      code,
      now.add(const Duration(milliseconds: 5100)),
    );
    expect(confirmed.confirmedCode, code);
    expect(
      BarcodeWorkModePolicy.decide(
        mode: WorkMode.sameCodeStop,
        currentCode: code,
        scannedCode: confirmed.confirmedCode,
      ),
      BarcodeWorkAction.stopVideo,
    );
  });

  test('条码离开画面后再次进入可重新确认', () {
    final BarcodeStabilityTracker tracker = BarcodeStabilityTracker();
    final DateTime now = DateTime(2026, 7, 16, 10);
    tracker.observe('JT1234567890', now);
    tracker.observe('JT1234567890', now.add(const Duration(milliseconds: 100)));
    tracker.observe(null, now.add(const Duration(seconds: 2)));
    tracker.observe(null, now.add(const Duration(milliseconds: 5200)));
    final BarcodeObservation candidateAgain = tracker.observe(
      'JT1234567890',
      now.add(const Duration(milliseconds: 5400)),
    );
    final BarcodeObservation confirmedAgain = tracker.observe(
      'JT1234567890',
      now.add(const Duration(milliseconds: 5500)),
    );

    expect(candidateAgain.candidateCode, 'JT1234567890');
    expect(confirmedAgain.confirmedCode, 'JT1234567890');
  });
}
