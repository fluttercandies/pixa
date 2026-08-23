import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/pixa.dart';
import 'package:pixa/src/cache/decoded_progress_registry.dart';

void main() {
  test('progress subscriptions reference count the same listener', () {
    final PixaDecodedProgressRegistry registry = PixaDecodedProgressRegistry();
    final List<PixaProgress> received = <PixaProgress>[];
    final PixaDecodedProgressListener listener = PixaDecodedProgressListener(
      received.add,
    );
    const PixaProgress progress = PixaProgress(
      requestId: 1,
      stage: PixaStage.fetch,
    );

    final PixaDecodedProgressSubscription first = registry.track(
      key: 'shared',
      listener: listener,
    );
    final PixaDecodedProgressSubscription second = registry.track(
      key: 'shared',
      listener: listener,
    );

    registry.emit('shared', progress);
    first.dispose();
    registry.emit('shared', progress);
    second.dispose();
    registry.emit('shared', progress);

    expect(received, hasLength(2));
  });
}
