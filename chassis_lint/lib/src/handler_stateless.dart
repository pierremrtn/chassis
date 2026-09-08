import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Handlers are stateless.
///
/// Flags every mutable (non-final) instance field of a `@chassisHandler`
/// class. A handler is instantiated once and shared by every dispatch:
/// mutable fields are cross-request state — hidden coupling and race bait.
/// Final fields (injected dependencies) are the only state a handler holds.
class ChassisHandlerStateless extends AnalysisRule {
  ChassisHandlerStateless()
    : super(
        name: 'chassis_handler_stateless',
        description:
            'Handlers are stateless: final injected dependencies '
            'only, no mutable fields.',
      );

  static const LintCode code = LintCode(
    'chassis_handler_stateless',
    'Handlers are stateless: this field is shared by every dispatch.',
    correctionMessage:
        'Make it final (an injected dependency) or move the state to a '
        'repository.',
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

class _Visitor(final ChassisHandlerStateless rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (!hasChassisHandlerAnnotation(node)) return;
    for (final member in membersOf(node)) {
      if (member is! FieldDeclaration || member.isStatic) continue;
      if (member.fields.isFinal || member.fields.isConst) continue;
      rule.reportAtNode(member);
    }
  }
}
