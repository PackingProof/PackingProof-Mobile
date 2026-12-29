import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/models/order_info.dart';
import 'package:packing_proof_mobile/models/recording_session.dart';

void main() {
  test('订单摘要优先显示退款并生成默认播报内容', () {
    final OrderInfo info = OrderInfo.fromMap(<Object?, Object?>{
      'trackingNumber': ' track-1 ',
      'buyerMessage': '请放门口',
      'sellerMemo': '核对颜色',
      'productInfo': '商品 A',
      'hasRefund': true,
      'refundStatus': '退款处理中',
    });

    expect(info.trackingNumber, 'TRACK-1');
    expect(info.summary, '退款：退款处理中');
    expect(info.speechMessages.map((value) => value.text), <String>[
      '退款提醒，退款处理中',
      '买家留言，请放门口',
      '卖家备注，核对颜色',
    ]);
    expect(info.speechMessages.first.warning, isTrue);
    expect(
      info.speechMessages.any((value) => value.text.contains('商品 A')),
      isFalse,
    );
  });

  test('退款标记与无退款状态冲突时保留警报并提示人工核对', () {
    const info = OrderInfo(
      trackingNumber: 'TRACK-1',
      hasRefund: true,
      isPrintedRefund: true,
      refundStatus: 'NO_REFUND',
    );
    expect(info.hasRefundWarning, isTrue);
    expect(info.summary, contains('请人工核对'));
    expect(info.speechMessages.single.warning, isTrue);
    expect(info.speechMessages.single.text, '退款提醒，退款状态不一致，请人工核对');
  });

  test('明确无退款时不生成退款播报', () {
    const OrderInfo info = OrderInfo(
      trackingNumber: 'TRACK-1',
      isPrintedRefund: true,
      refundStatus: 'NO_REFUND',
      buyerMessage: '请放门口',
    );

    expect(info.hasRefundWarning, isFalse);
    expect(info.summary, '买家留言：请放门口');
    expect(info.speechMessages.map((value) => value.text), <String>[
      '买家留言，请放门口',
    ]);
  });

  test('退款标记变化会生成新的播报签名', () {
    const OrderInfo normal = OrderInfo(trackingNumber: 'TRACK-1');
    const OrderInfo refund = OrderInfo(
      trackingNumber: 'TRACK-1',
      hasRefund: true,
    );

    expect(refund.announcementSignature, isNot(normal.announcementSignature));
  });

  test('录像索引持久化订单快照', () {
    final RecordingSession session = RecordingSession(
      id: 'session-1',
      filePath: '/tmp/video.mp4',
      startedAt: DateTime(2026, 7, 20, 10),
      endedAt: DateTime(2026, 7, 20, 10, 0, 5),
      markers: const [],
      orderInfo: const OrderInfo(
        trackingNumber: 'TRACK-1',
        orderId: 'ORDER-1',
        buyerMessage: '留言',
      ),
    );

    final RecordingSession restored = RecordingSession.fromJson(
      session.toJson(),
    );
    expect(restored.orderInfo?.orderId, 'ORDER-1');
    expect(restored.orderInfo?.buyerMessage, '留言');
  });
}
