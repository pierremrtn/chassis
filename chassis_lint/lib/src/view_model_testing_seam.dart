import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// ViewModels forward the `{super.mediator}` testing seam.
///
/// On every class extending `ViewModel` *directly* (deeper subclasses
/// inherit the chain): the unnamed generative constructor must declare a
/// `super.mediator` parameter. Without it the only way to inject a fake
/// mediator in tests is the shared `Chassis.initialize` static.
class ChassisViewModelTestingSeam extends AnalysisRule {
  ChassisViewModelTestingSeam()
    : super(
        name: 'chassis_view_model_testing_seam',
        description:
            'ViewModel constructors forward {super.mediator} — '
            'the seam tests use to inject a fake.',
      );

  static const LintCode code = LintCode(
    'chassis_view_model_testing_seam',
    'Without {super.mediator}, tests can only inject a fake through the '
        'shared Chassis.initialize static.',
    correctionMessage: 'Add {super.mediator} to the constructor parameters.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addClassDeclaration(this, _Visitor(this));
  }
}

class _Visitor(final ChassisViewModelTestingSeam rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final element = classElementOf(node);
    if (element == null || !isDirectViewModelSubclass(element)) return;

    for (final member in membersOf(node)) {
      if (member is! ConstructorDeclaration) continue;
      if (member.name != null || member.factoryKeyword != null) continue;
      final hasSeam = member.parameters.parameters.any(
        (parameter) =>
            parameter is SuperFormalParameter &&
            parameter.name.lexeme == 'mediator',
      );
      if (hasSeam) return;
      rule.reportAtSourceRange(member.errorRange);
      return;
    }
  }
}
