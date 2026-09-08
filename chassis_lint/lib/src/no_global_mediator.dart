import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// The mediator never lives in a global.
///
/// Flags top-level variables of a mediator type. The one sanctioned
/// installation point is `Chassis.initialize(...)` before `runApp` —
/// ViewModels resolve it lazily, tests inject via the `mediator:`
/// constructor parameter. A global invites raw dispatch from anywhere.
class ChassisNoGlobalMediator extends AnalysisRule {
  ChassisNoGlobalMediator()
    : super(
        name: 'chassis_no_global_mediator',
        description:
            'The mediator is installed with Chassis.initialize, '
            'never stored in a global variable.',
      );

  static const LintCode code = LintCode(
    'chassis_no_global_mediator',
    'A global mediator invites dispatch from anywhere.',
    correctionMessage:
        'Install it with Chassis.initialize before runApp and let '
        'ViewModels resolve it.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addTopLevelVariableDeclaration(this, _Visitor(this));
  }
}

class _Visitor(final ChassisNoGlobalMediator rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitTopLevelVariableDeclaration(TopLevelVariableDeclaration node) {
    for (final variable in node.variables.variables) {
      final element = variable.declaredFragment?.element;
      if (element == null || !isMediatorType(element.type)) continue;
      rule.reportAtNode(variable);
    }
  }
}
