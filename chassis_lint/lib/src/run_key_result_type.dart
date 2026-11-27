import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// Runs sharing a key share a result type.
///
/// The `RunPolicy` machinery hands one run's result to the other callers on
/// its key: a dropped call resolves with the in-flight run, a queued one
/// chains behind it, a debounced burst resolves with its last call. Two
/// runs of different result types on one key therefore end in a cast that
/// cannot hold — a debug assert today, a `CastError` in release.
///
/// Inside one ViewModel class, `run()`/`read()` calls passing the same
/// explicit `key:` expression must have the same result type `R`. A key
/// that is a bare local variable or parameter is not compared: two
/// unrelated locals may share a name.
class ChassisRunKeyResultType extends AnalysisRule {
  ChassisRunKeyResultType()
    : super(
        name: 'chassis_run_key_result_type',
        description:
            'run()/read() calls sharing a key must have the same result '
            'type.',
      );

  static const LintCode code = LintCode(
    'chassis_run_key_result_type',
    'The key `{0}` is shared by runs of result types `{1}` and `{2}`.',
    correctionMessage:
        'Runs sharing a key hand their result to one another (droppable, '
        'sequential, debounce): give runs of different result types '
        'distinct keys.',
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

class _Visitor(final ChassisRunKeyResultType rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final element = classElementOf(node);
    if (element == null || !isViewModelClass(element)) return;

    final keyed = _KeyedDispatches();
    node.visitChildren(keyed);

    // The first run on a key, in source order, sets the type the others
    // are compared against.
    final firstByKey = <String, DartType>{};
    for (final (:argument, :resultType) in keyed.found) {
      final key = argument.argumentExpression.toSource();
      final first = firstByKey.putIfAbsent(key, () => resultType);
      if (first == resultType) continue;
      rule.reportAtNode(
        argument,
        arguments: [
          key,
          first.getDisplayString(),
          resultType.getDisplayString(),
        ],
      );
    }
  }
}

/// Collects the `run()`/`read()` calls of a ViewModel that pass an explicit
/// `key:`, in source order, with their result type.
class _KeyedDispatches extends RecursiveAstVisitor<void> {
  static const _dispatchMethods = {'run', 'read'};

  final List<({NamedArgument argument, DartType resultType})> found = [];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (isViewModelDispatch(node, _dispatchMethods)) {
      final argument = namedArgumentOf(node, 'key');
      final resultType = node.typeArgumentTypes?.firstOrNull;
      if (argument != null &&
          resultType != null &&
          !_isLocal(argument.argumentExpression)) {
        found.add((argument: argument, resultType: resultType));
      }
    }
    super.visitMethodInvocation(node);
  }

  /// Whether [key] is a bare local variable or parameter: its name says
  /// nothing about another method's variable of the same name.
  static bool _isLocal(Expression key) {
    if (key is! SimpleIdentifier) return false;
    final element = key.element;
    return element is LocalVariableElement || element is FormalParameterElement;
  }
}
