import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pixa/src/request.dart';
import 'package:pixa/src/widgets/pixa_image.dart';
import 'package:pixa/src/widgets/pixa_scroll_coordinator.dart';

void main() {
  test('horizontal carousel playback keeps the previous frame', () {
    expect(
      pixaShouldUseGaplessPlayback(
        requested: false,
        scrollAxis: Axis.horizontal,
      ),
      isTrue,
    );
    expect(
      pixaShouldUseGaplessPlayback(requested: false, scrollAxis: Axis.vertical),
      isFalse,
    );
    expect(
      pixaShouldUseGaplessPlayback(requested: true, scrollAxis: Axis.vertical),
      isTrue,
    );
  });

  test('automatic image targets ignore small animated layout changes', () {
    const PixaTargetSize previous = PixaTargetSize(width: 828, height: 456);
    const PixaTargetSize smallChange = PixaTargetSize(width: 828, height: 432);
    const PixaTargetSize largeChange = PixaTargetSize(width: 828, height: 360);

    expect(
      pixaStabilizeAutomaticTarget(previous: previous, current: smallChange),
      previous,
    );
    expect(
      pixaStabilizeAutomaticTarget(previous: previous, current: largeChange),
      largeChange,
    );
  });

  test('scroll deferral skips rebuilds after a primary frame is available', () {
    expect(
      pixaScrollDeferralNeedsRebuild(
        hasPrimaryFrame: true,
        hasFailedProvider: false,
      ),
      isFalse,
    );
    expect(
      pixaScrollDeferralNeedsRebuild(
        hasPrimaryFrame: false,
        hasFailedProvider: true,
      ),
      isFalse,
    );
    expect(
      pixaScrollDeferralNeedsRebuild(
        hasPrimaryFrame: false,
        hasFailedProvider: false,
      ),
      isTrue,
    );
  });

  test('owned images keep their rendered tree across visibility changes', () {
    expect(
      pixaVisibilityChangeNeedsRebuild(
        ownsController: true,
        visibilityChanged: true,
      ),
      isFalse,
    );
    expect(
      pixaVisibilityChangeNeedsRebuild(
        ownsController: false,
        visibilityChanged: true,
      ),
      isTrue,
    );
    expect(
      pixaVisibilityChangeNeedsRebuild(
        ownsController: false,
        visibilityChanged: false,
      ),
      isFalse,
    );
  });

  testWidgets('horizontal scroll deferral registration stays inactive', (
    WidgetTester tester,
  ) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    PixaScrollDeferRegistration? registration;

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 100,
          height: 100,
          child: SingleChildScrollView(
            controller: controller,
            scrollDirection: Axis.horizontal,
            physics: const _AlwaysDeferPhysics(),
            child: Builder(
              builder: (BuildContext context) {
                final ScrollPosition position = Scrollable.of(context).position;
                registration ??= registerPixaScrollDeferral(
                  position: position,
                  context: () => context,
                  onChanged: (_) {},
                );
                return const SizedBox(width: 600, height: 40);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(registration, isNotNull);
    expect(registration!.deferred, isFalse);
    registration!.dispose();
  });

  testWidgets(
    'vertical deferral follows the scroll position with stale image contexts',
    (WidgetTester tester) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      PixaScrollDeferRegistration? registration;

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 100,
            height: 100,
            child: SingleChildScrollView(
              controller: controller,
              physics: const _AlwaysDeferPhysics(),
              child: Builder(
                builder: (BuildContext context) {
                  final ScrollPosition position = Scrollable.of(
                    context,
                  ).position;
                  registration ??= registerPixaScrollDeferral(
                    position: position,
                    context: () => null,
                    onChanged: (_) {},
                  );
                  return const SizedBox(height: 600, width: 40);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(registration, isNotNull);
      expect(registration!.deferred, isTrue);
      registration!.dispose();
    },
  );

  testWidgets('inactive registrations skip scroll deferral callbacks', (
    WidgetTester tester,
  ) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    PixaScrollDeferRegistration? registration;
    var callbackCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 100,
          height: 100,
          child: SingleChildScrollView(
            controller: controller,
            physics: const _ToggleDeferPhysics(),
            child: Builder(
              builder: (BuildContext context) {
                final ScrollPosition position = Scrollable.of(context).position;
                registration ??= registerPixaScrollDeferral(
                  position: position,
                  context: () => context,
                  onChanged: (_) => callbackCount++,
                );
                return const SizedBox(height: 600, width: 40);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final int initialCallbackCount = callbackCount;
    registration!.setNeedsDeferral(false);
    controller.jumpTo(200);
    await tester.pump();

    expect(callbackCount, initialCallbackCount);
    registration!.dispose();
  });

  testWidgets(
    'vertical deferral reevaluates when scrolling starts after an initial idle state',
    (WidgetTester tester) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      final List<bool> changes = <bool>[];
      var shouldDefer = false;
      PixaScrollDeferRegistration? registration;

      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            height: 100,
            child: SingleChildScrollView(
              controller: controller,
              physics: _ControlledDeferPhysics(shouldDefer: () => shouldDefer),
              child: Builder(
                builder: (BuildContext context) {
                  registration ??= registerPixaScrollDeferral(
                    position: Scrollable.of(context).position,
                    context: () => context,
                    onChanged: changes.add,
                  );
                  return const SizedBox(height: 600, width: 40);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(registration!.deferred, isFalse);
      shouldDefer = true;
      controller.position.isScrollingNotifier.value = true;
      await tester.pump();

      expect(changes, contains(isTrue));
      registration!.dispose();
    },
  );
}

final class _AlwaysDeferPhysics extends ScrollPhysics {
  const _AlwaysDeferPhysics({super.parent});

  @override
  _AlwaysDeferPhysics applyTo(ScrollPhysics? ancestor) {
    return _AlwaysDeferPhysics(parent: buildParent(ancestor));
  }

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) {
    return true;
  }
}

final class _ToggleDeferPhysics extends ScrollPhysics {
  const _ToggleDeferPhysics({super.parent});

  @override
  _ToggleDeferPhysics applyTo(ScrollPhysics? ancestor) {
    return _ToggleDeferPhysics(parent: buildParent(ancestor));
  }

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) {
    return velocity != 0;
  }
}

final class _ControlledDeferPhysics extends ScrollPhysics {
  const _ControlledDeferPhysics({required this.shouldDefer, super.parent});

  final bool Function() shouldDefer;

  @override
  _ControlledDeferPhysics applyTo(ScrollPhysics? ancestor) {
    return _ControlledDeferPhysics(
      shouldDefer: shouldDefer,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) {
    return shouldDefer();
  }
}
