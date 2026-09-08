import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// ViewModels never hold repositories.
///
/// Flags instance fields and plain constructor parameters of a `ViewModel`
/// subclass whose type name ends in `Repository` (the house naming
/// convention). Data access belongs to handlers: the ViewModel dispatches a
/// message and the handler works with the repositories.
///
/// Field-forwarding parameters (`this.x`, `super.x`) are not flagged — the
/// field declaration itself already is.
class ChassisNoRepositoryInViewModel extends AnalysisRule {
  ChassisNoRepositoryInViewModel()
    : super(
        name: 'chassis_no_repository_in_view_model',
        description:
            'ViewModels never access repositories: data access belongs '
            'to handlers.',
      );

  static const LintCode code = LintCode(
    'chassis_no_repository_in_view_model',
    'A ViewModel never holds a repository ({0}).',
    correctionMessage:
        'Dispatch a message and let its handler use the repository.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    final visitor = _Visitor(this);
    registry.addFieldDeclaration(this, visitor);
    registry.addConstructorDeclaration(this, visitor);
  }
}

class _Visitor(final ChassisNoRepositoryInViewModel rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (node.isStatic) return;
    if (!isInViewModelClass(node)) return;
    for (final variable in node.fields.variables) {
      final name = repositoryTypeName(variable.declaredFragment?.element.type);
      if (name == null) continue;
      rule.reportAtNode(variable, arguments: [name]);
    }
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    if (!isInViewModelClass(node)) return;
    for (final parameter in node.parameters.parameters) {
      if (parameter is FieldFormalParameter ||
          parameter is SuperFormalParameter) {
        continue;
      }
      final name = repositoryTypeName(parameter.declaredFragment?.element.type);
      if (name == null) continue;
      rule.reportAtNode(parameter, arguments: [name]);
    }
  }
}
