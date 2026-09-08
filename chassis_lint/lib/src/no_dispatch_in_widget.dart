import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// E3 — widgets never dispatch through a mediator.
///
/// Flags any method invocation whose target's static type is a "mediator
/// type" (a subtype of chassis's `Mediator`, or a type declared in a
/// generated `.chassis.dart` library) when the enclosing class extends or
/// mixes Flutter's `Widget` or `State`. Dispatch belongs to ViewModels.
class ChassisNoDispatchInWidget extends AnalysisRule {
  ChassisNoDispatchInWidget()
    : super(
        name: 'chassis_no_dispatch_in_widget',
        description:
            'Widgets never dispatch through a mediator: dispatch '
            'belongs to ViewModels.',
      );

  static const LintCode code = LintCode(
    'chassis_no_dispatch_in_widget',
    'Widgets never dispatch: move this to a ViewModel method.',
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

class _Visitor(final ChassisNoDispatchInWidget rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!isMediatorType(node.realTarget?.staticType)) return;

    final classDeclaration = node.thisOrAncestorOfType<ClassDeclaration>();
    final element = classDeclaration?.declaredFragment?.element;
    if (element == null) return;
    if (!isWidgetOrStateClass(element)) return;

    rule.reportAtNode(node);
  }
}
