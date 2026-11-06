import 'package:flutter/material.dart';

/// A form with a submit button.
final class FormSection extends StatelessWidget {
  final GlobalKey<FormState> formKey;
  final String action;
  // Null while there's nothing to submit.
  final void Function()? onSubmit;
  final List<Widget> children;

  const FormSection({
    super.key,
    required this.formKey,
    required this.action,
    required this.onSubmit,
    required this.children,
  });

  @override
  Widget build(BuildContext context) => Form(
    key: formKey,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        spacing: 16,
        children: [
          ...children,
          FilledButton(onPressed: onSubmit, child: Text(action)),
        ],
      ),
    ),
  );
}
