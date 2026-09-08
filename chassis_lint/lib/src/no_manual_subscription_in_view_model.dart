import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// ViewModels never manage stream subscriptions.
///
/// Flags `.listen(...)` on any `Stream` inside a `ViewModel` subclass.
/// `watch()` owns the subscription lifecycle — keyed replacement, epoch
/// invalidation, disposal; a hand-rolled subscription escapes all three
/// and leaks past dispose.
class ChassisNoManualSubscriptionInViewModel extends AnalysisRule {
  ChassisNoManualSubscriptionInViewModel()
    : super(
        name: 'chassis_no_manual_subscription_in_view_model',
        description:
            'ViewModels never call Stream.listen: watch() owns the '
            'subscription lifecycle.',
      );

  static const LintCode code = LintCode(
    'chassis_no_manual_subscription_in_view_model',
    'Manual subscriptions escape the watch() lifecycle and leak past '
        'dispose.',
    correctionMessage:
        'Dispatch a WatchQuery with watch() and let the framework own the '
        'subscription.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _Visitor(this));
  }
}

class _Visitor(final ChassisNoManualSubscriptionInViewModel rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name != 'listen') return;
    if (!isStreamType(node.realTarget?.staticType)) return;
    if (!isInViewModelClass(node)) return;
    rule.reportAtNode(node);
  }
}
