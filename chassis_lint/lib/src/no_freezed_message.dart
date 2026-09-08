import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Messages are never freezed classes.
///
/// Flags `@freezed` on any `Command`/`Query` subtype. Freezed generates
/// abstract shells and union cases, which breaks the one-concrete-message /
/// one-handler contract the builder verifies. Freezed belongs to states and
/// events; messages are plain final classes.
class ChassisNoFreezedMessage extends AnalysisRule {
  ChassisNoFreezedMessage()
    : super(
        name: 'chassis_no_freezed_message',
        description:
            'Commands and Queries are plain final classes, never '
            'freezed classes.',
      );

  static const LintCode code = LintCode(
    'chassis_no_freezed_message',
    "Don't declare Commands or Queries as freezed classes.",
    correctionMessage:
        'Write the message as a plain final class; freezed belongs to '
        'states and events.',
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

class _Visitor(final ChassisNoFreezedMessage rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final element = classElementOf(node);
    if (element == null || !isMessageClass(element)) return;
    for (final annotation in node.metadata) {
      if (!isFreezedAnnotation(annotation)) continue;
      rule.reportAtNode(annotation);
    }
  }
}
