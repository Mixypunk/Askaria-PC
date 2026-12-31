import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../core/services/api_service.dart';
import '../core/services/theme_notifier.dart';
import '../main.dart';

/// Récupération de compte : email → code reçu par e-mail → nouveau mot de
/// passe. En cas de succès, l'utilisateur est directement connecté.
class AccountRecoveryScreen extends StatefulWidget {
  const AccountRecoveryScreen({super.key});

  @override
  State<AccountRecoveryScreen> createState() => _AccountRecoveryScreenState();
}

class _AccountRecoveryScreenState extends State<AccountRecoveryScreen> {
  final _api = SwingApiService();
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  bool _loadingStatus = true;
  AccountRecoveryStatus? _status;
  bool _statusError = false;
  int _step = 0;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    setState(() {
      _loadingStatus = true;
      _statusError = false;
    });
    final status = await _api.fetchAccountRecoveryStatus();
    if (!mounted) return;
    setState(() {
      _status = status;
      _loadingStatus = false;
      _statusError = status == null;
    });
  }

  Future<void> _sendCode() async {
    final email = _email.text.trim();
    if (email.isEmpty || !email.contains('@')) {
      setState(() => _error = 'Saisissez une adresse e-mail valide');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final message = await _api.requestAccountRecovery(email);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _step = 1;
        _info = message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _resetPassword() async {
    final email = _email.text.trim();
    final code = _code.text.trim();
    final password = _password.text;
    final minLen = _status?.minPasswordLength ?? 8;
    if (code.length < 4) {
      setState(() => _error = 'Saisissez le code reçu par e-mail');
      return;
    }
    if (password.length < minLen) {
      setState(() => _error =
          'Le mot de passe doit contenir au moins $minLen caractères');
      return;
    }
    if (password != _confirm.text) {
      setState(() => _error = 'Les deux mots de passe ne correspondent pas');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _api.resetPasswordWithCode(
        email: email,
        code: code,
        newPassword: password,
      );
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil('/app', (_) => false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Sp.bg0,
      body: Column(
        children: [
          SizedBox(
            height: 38,
            child: WindowCaption(
              brightness: ThemeNotifier.instance.isDark
                  ? Brightness.dark
                  : Brightness.light,
              backgroundColor: Colors.transparent,
            ),
          ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Container(
                  width: 420,
                  padding: const EdgeInsets.all(36),
                  decoration: BoxDecoration(
                    color: Sp.bg2,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Sp.bd),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black26,
                        blurRadius: 20,
                        offset: Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          IconButton(
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 28, minHeight: 28),
                            icon: Icon(Icons.arrow_back_rounded,
                                color: Sp.t2, size: 20),
                            onPressed: () => Navigator.of(context).maybePop(),
                          ),
                          const Spacer(),
                        ],
                      ),
                      Icon(Icons.lock_reset_rounded, size: 52, color: Sp.ac),
                      const SizedBox(height: 14),
                      Text(
                        'Récupérer mon compte',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                            color: Sp.t1,
                            fontSize: 21,
                            fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Recevez un code par e-mail pour définir un nouveau mot de passe.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Sp.t2, fontSize: 12.5),
                      ),
                      const SizedBox(height: 24),
                      if (_loadingStatus)
                        Center(
                            child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: CircularProgressIndicator(color: Sp.ac),
                        ))
                      else if (_statusError)
                        Column(
                          children: [
                            Text(
                              'Serveur injoignable. Vérifiez l\'adresse du serveur et réessayez.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: Colors.redAccent, fontSize: 13),
                            ),
                            const SizedBox(height: 14),
                            _secondaryButton(
                                'Réessayer', _loadStatus),
                          ],
                        )
                      else if (_status?.enabled != true)
                        Column(
                          children: [
                            Text(
                              'La récupération par e-mail n\'est pas configurée sur ce serveur. Contactez son administrateur.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: Sp.t2, fontSize: 13),
                            ),
                            const SizedBox(height: 14),
                            _secondaryButton(
                                'Retour à la connexion',
                                () => Navigator.of(context).maybePop()),
                          ],
                        )
                      else if (_step == 0)
                        _buildEmailStep()
                      else
                        _buildResetStep(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmailStep() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _field(
          controller: _email,
          hint: 'Adresse e-mail du compte',
          icon: Icons.mail_outline_rounded,
          keyboardType: TextInputType.emailAddress,
        ),
        if (_status != null) ...[
          const SizedBox(height: 8),
          Text(
            'Le code est valable ${_status!.codeTtlMinutes} minutes.',
            style: TextStyle(color: Sp.t3, fontSize: 11.5),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!,
              style:
                  const TextStyle(color: Colors.redAccent, fontSize: 13)),
        ],
        const SizedBox(height: 20),
        _primaryButton(
          _busy ? null : _sendCode,
          _busy ? 'Envoi…' : 'Envoyer le code',
        ),
      ],
    );
  }

  Widget _buildResetStep() {
    final minLen = _status?.minPasswordLength ?? 8;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Un code a été envoyé à ${_email.text.trim()} si un compte y est associé.',
          style: TextStyle(color: Sp.t2, fontSize: 12),
        ),
        if (_info != null) ...[
          const SizedBox(height: 6),
          Text(_info!,
              style: TextStyle(color: Sp.t3, fontSize: 11.5)),
        ],
        const SizedBox(height: 16),
        _field(
          controller: _code,
          hint: 'Code à 6 chiffres',
          icon: Icons.pin_rounded,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          letterSpacing: 6,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          maxLength: 6,
        ),
        const SizedBox(height: 12),
        _field(
          controller: _password,
          hint: 'Nouveau mot de passe ($minLen caractères min.)',
          icon: Icons.lock_outline_rounded,
          obscureText: _obscure,
          suffixIcon: IconButton(
            icon: Icon(
              _obscure
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              color: Sp.t3,
              size: 19,
            ),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
        const SizedBox(height: 12),
        _field(
          controller: _confirm,
          hint: 'Confirmer le mot de passe',
          icon: Icons.lock_outline_rounded,
          obscureText: _obscure,
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!,
              style:
                  const TextStyle(color: Colors.redAccent, fontSize: 13)),
        ],
        const SizedBox(height: 20),
        _primaryButton(
          _busy ? null : _resetPassword,
          _busy ? 'Vérification…' : 'Réinitialiser le mot de passe',
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _step = 0;
                        _error = null;
                        _info = null;
                      }),
              child: Text('Changer d\'e-mail',
                  style: TextStyle(color: Sp.t2, fontSize: 12)),
            ),
            TextButton(
              onPressed: _busy ? null : _sendCode,
              child: Text('Renvoyer le code',
                  style: TextStyle(color: Sp.ac, fontSize: 12)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType? keyboardType,
    bool obscureText = false,
    Widget? suffixIcon,
    TextAlign textAlign = TextAlign.start,
    double? letterSpacing,
    List<TextInputFormatter>? inputFormatters,
    int? maxLength,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Sp.bg3,
        borderRadius: BorderRadius.circular(6),
      ),
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        obscureText: obscureText,
        textAlign: textAlign,
        style: TextStyle(
            color: Sp.t1, fontSize: 14, letterSpacing: letterSpacing),
        inputFormatters: inputFormatters,
        maxLength: maxLength,
        decoration: InputDecoration(
          counterText: '',
          hintText: hint,
          hintStyle: TextStyle(color: Sp.t3),
          prefixIcon: Icon(icon, color: Sp.t3, size: 20),
          suffixIcon: suffixIcon,
          border: InputBorder.none,
          contentPadding:
              const EdgeInsets.symmetric(vertical: 14, horizontal: 4),
        ),
      ),
    );
  }

  Widget _primaryButton(VoidCallback? onPressed, String label) {
    return SizedBox(
      height: 46,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: Sp.ac,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6)),
        ),
        child: _busy
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    color: Colors.white, strokeWidth: 2),
              )
            : Text(label,
                style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.bold,
                    color: Colors.white)),
      ),
    );
  }

  Widget _secondaryButton(String label, VoidCallback onPressed) {
    return SizedBox(
      height: 44,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          foregroundColor: Sp.t1,
          side: BorderSide(color: Sp.bd2),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6)),
        ),
        child: Text(label, style: TextStyle(color: Sp.t1, fontSize: 13)),
      ),
    );
  }
}
