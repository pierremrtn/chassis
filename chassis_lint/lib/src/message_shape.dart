import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Messages are immutable final classes.
///
/// On every concrete `Command`/`Query` subclass: the class must be declared
/// `final` (no further subclassing — one message, one meaning), and all its
/// instance fields must be `final` (a message is an immutable value; the
/// `base`-modifier chain already guarantees `extends`, and the compiler
/// forces *some* modifier — this rule pins it to `final`).
class ChassisMessageShape extends AnalysisRule {
  ChassisMessageShape()
    : super(
        name: 'chassis_message_shape',
        description:
            'Messages are immutable final classes: final class, final '
            'fields.',
      );

  static const LintCode code = LintCode(
    'chassis_message_shape',
    'A message {0}.',
    correctionMessage:
        'Messages are immutable final classes — see docs/02_business_logic.md.',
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

class _Visitor(final ChassisMessageShape rule) extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final element = classElementOf(node);
    if (element == null || !isMessageClass(element)) return;

    final isConcrete =
        node.abstractKeyword == null && node.sealedKeyword == null;
    if (isConcrete && node.finalKeyword == null) {
      rule.reportAtNode(
        node.namePart,
        arguments: ['must be declared as a final class'],
      );
    }

    for (final member in membersOf(node)) {
      if (member is! FieldDeclaration || member.isStatic) continue;
      if (member.fields.isFinal || member.fields.isConst) continue;
      rule.reportAtNode(member, arguments: ['must have only final fields']);
    }
  }
}
