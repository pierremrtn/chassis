import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Tests never call `Chassis.initialize`.
///
/// Flags `Chassis.initialize(...)` in a package's `test` directory. The
/// static is shared mutable state across the whole test run; the sanctioned
/// seam is the per-ViewModel `mediator:` constructor parameter, which
/// isolates each test for free.
class ChassisNoInitializeInTests extends AnalysisRule {
  ChassisNoInitializeInTests()
    : super(
        name: 'chassis_no_initialize_in_tests',
        description:
            'Tests inject fakes through the ViewModel mediator '
            'parameter, never through Chassis.initialize.',
      );

  static const LintCode code = LintCode(
    'chassis_no_initialize_in_tests',
    'Chassis.initialize in a test is shared mutable state across the run.',
    correctionMessage:
        "Pass the fake through the ViewModel's mediator: parameter instead.",
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addMethodInvocation(this, _Visitor(this, context));
  }
}

class _Visitor(final ChassisNoInitializeInTests rule, final RuleContext context)
    extends SimpleAstVisitor<void> {
  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!context.isInTestDirectory) return;
    if (node.methodName.name != 'initialize') return;
    final element = node.methodName.element;
    if (element is! ExecutableElement) return;
    final enclosing = element.enclosingElement;
    if (enclosing is! InterfaceElement || !isChassisClass(enclosing)) return;
    rule.reportAtNode(node);
  }
}
