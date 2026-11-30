import 'package:flutter/material.dart';

import '../../theme/app_colors.dart';
import 'dialog_chrome.dart';

Future<void> showUpdateLeaguePinDialog(
  BuildContext context, {
  required String leagueName,
  required String currentPin,
  required Future<bool> Function(String newPin) onSubmit,
}) {
  return showAppDialog(
    context,
    builder: (ctx) => _UpdatePinDialog(
      leagueName: leagueName,
      currentPin: currentPin,
      onSubmit: onSubmit,
    ),
  );
}

class _UpdatePinDialog extends StatefulWidget {
  final String leagueName;
  final String currentPin;
  final Future<bool> Function(String newPin) onSubmit;

  const _UpdatePinDialog({
    required this.leagueName,
    required this.currentPin,
    required this.onSubmit,
  });

  @override
  State<_UpdatePinDialog> createState() => _UpdatePinDialogState();
}

class _UpdatePinDialogState extends State<_UpdatePinDialog> {
  late final _pinController = TextEditingController(text: widget.currentPin);
  bool _isLoading = false;
  String? _error;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final pin = _pinController.text.trim();
    if (pin.isEmpty) {
      setState(() => _error = 'Ingresa la clave PIN de la liga.');
      return;
    }

    setState(() {
      _isLoading = true;
      _error = null;
    });

    final ok = await widget.onSubmit(pin);
    if (!mounted) return;

    if (ok) {
      Navigator.of(context).pop();
      return;
    }

    setState(() {
      _isLoading = false;
      _error =
          'No se pudo sincronizar con ese PIN. Verifica la clave o tu conexión.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Actualizar PIN de la Liga',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: AppColors.white,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Ingresa la clave PIN de "${widget.leagueName}" para subir tus partidas guardadas sin perder datos locales.',
          style: const TextStyle(
            fontSize: 12,
            color: AppColors.slate400,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _pinController,
          autofocus: true,
          style: const TextStyle(
            color: AppColors.white,
            fontSize: 14,
            fontWeight: FontWeight.bold,
            letterSpacing: 2,
          ),
          decoration: const InputDecoration(
            hintText: 'Clave PIN (ej. 4829)',
          ),
          onSubmitted: (_) => _submit(),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(
            _error!,
            style: const TextStyle(
              fontSize: 11,
              color: Colors.redAccent,
            ),
          ),
        ],
        const SizedBox(height: 16),
        DialogActionButtons(
          onCancel: () => Navigator.of(context).pop(),
          onConfirm: _submit,
          confirmLabel: 'Guardar y Subir',
          confirmColor: AppColors.emerald600,
          confirmEnabled: !_isLoading,
          loading: _isLoading,
        ),
      ],
    );
  }
}
