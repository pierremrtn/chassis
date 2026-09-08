import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/error/error.dart';

import 'types.dart';

/// ViewModels are provided with `ViewModelProvider`, never raw `Provider`.
///
/// Flags `Provider<T>.value(...)` where `T` is a `ViewModel`: a ViewModel
/// is a `Listenable`, so provider's `debugCheckInvalidValueType` throws at
/// the first pump. The sanctioned form (widget tests included) is
/// `ViewModelProvider<T>.value`.
class ChassisProviderValueWithViewModel extends AnalysisRule {
  ChassisProviderValueWithViewModel()
    : super(
        name: 'chassis_provider_value_with_view_model',
        description:
            'ViewModels are provided with ViewModelProvider.value, not '
            'Provider.value (which throws on Listenables).',
      );

  static const LintCode code = LintCode(
    'chassis_provider_value_with_view_model',
    'Provider<{0}>.value throws at runtime: a ViewModel is a Listenable.',
    correctionMessage: 'Use ViewModelProvider<{0}>.value instead.',
    severity: DiagnosticSeverity.WARNING,
  );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addInstanceCreationExpression(this, _Visitor(this));
  }
}

class _Visitor(final ChassisProviderValueWithViewModel rule)
    extends SimpleAstVisitor<void> {
  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (node.constructorName.name?.name != 'value') return;
    final type = node.staticType;
    if (type is! InterfaceType || !isProviderClass(type.element)) return;
    final argument = type.typeArguments.firstOrNull;
    if (argument is! InterfaceType || !isViewModelClass(argument.element)) {
      return;
    }
    rule.reportAtNode(
      node.constructorName,
      arguments: [argument.element.name ?? 'ViewModel'],
    );
  }
}
