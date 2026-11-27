// Fixtures for `chassis_no_dispatch_in_widget` (E3).
//
// Widgets (and States) never invoke methods on a "mediator type": a subtype
// of chassis's `Mediator`, or a type declared in a generated
// `.chassis.dart` library. Dispatch belongs to ViewModels.
//
// The widgets here use primary-constructor (header) form: both branches of
// the rule must fire on Dart 3.13 syntax.

import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:flutter/widgets.dart';

import 'app.chassis.dart';
import 'messages.dart';

class E3ViewModel extends ViewModel<int, Object> {
  E3ViewModel({super.mediator}) : super(0);

  void save() =>
      run(SaveTodoCommand('x'), onError: (error, stack) => sendEvent(error));
}

// BAD: a widget dispatching through the mediator directly (the "subtype of
// Mediator" branch of the rule). The mediator is read from the tree: a
// widget *holding* one is `chassis_no_mediator_dependency`'s business.
class const DispatchingWidget({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    // expect_lint: chassis_no_dispatch_in_widget
    context.read<Mediator>().run(SaveTodoCommand('title'));
    return const SizedBox();
  }
}

class const GeneratedDispatchWidget({super.key}) extends StatefulWidget {
  @override
  State<GeneratedDispatchWidget> createState() =>
      _GeneratedDispatchWidgetState();
}

// BAD: dispatch from a State, through a type declared in a generated
// `.chassis.dart` library (which does not extend Mediator).
class _GeneratedDispatchWidgetState extends State<GeneratedDispatchWidget> {
  @override
  void initState() {
    super.initState();
    // expect_lint: chassis_no_dispatch_in_widget
    context.read<GeneratedAppMediator>().run(SaveTodoCommand('title'));
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}

// GOOD: widgets talk to ViewModels, not to the mediator.
class const DelegatingWidget({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () => context.read<E3ViewModel>().save(),
      child: const SizedBox(),
    );
  }
}
