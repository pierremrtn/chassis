import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Never catch `ChassisError`.
///
/// Flags `on ChassisError` (and subtypes) catch clauses. These are wiring
/// errors — a missing or duplicate handler registration — with zero
/// legitimate recovery: catching one hides a broken build. Let it crash and
/// fix the registration.
class ChassisNoCatchChassisError extends AnalysisRule {
  ChassisNoCatchChassisError()
    : super(
        name: 'chassis_no_catch_chassis_error',
        description:
            'ChassisError means broken wiring: never caught, always '
            'fixed.',
      );

  static const LintCode code = LintCode(
    'chassis_no_catch_chassis_error',
    'Never catch {0}: it means the wiring is broken.',
    correctionMessage:
        'Remove the catch and fix the handler registration it hides.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addCatchClause(this, _Visitor(this));
  }
}

class _Visitor(final ChassisNoCatchChassisError rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitCatchClause(CatchClause node) {
    final typeAnnotation = node.exceptionType;
    if (typeAnnotation == null) return;
    if (!isChassisErrorType(typeAnnotation.type)) return;
    rule.reportAtNode(typeAnnotation, arguments: [typeAnnotation.toSource()]);
  }
}
