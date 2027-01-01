import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:window_manager/window_manager.dart';

import '../core/service_locator.dart';
import '../core/services/api_service.dart';
import '../core/services/theme_notifier.dart';
import '../main.dart';
import 'components/toast_service.dart';

class LoginDesktop extends StatefulWidget {
  const LoginDesktop({super.key});
  @override
  State<LoginDesktop> createState() => _LoginDesktopState();
}

enum _LoginMode { quick, password }

class _LoginDesktopState extends State<LoginDesktop> {
  final _u = TextEditingController();
  final _p = TextEditingController();
  final _api = sl<SwingApiService>();

  _LoginMode _mode = _LoginMode.quick;

  // Mot de passe
  bool _loading = false, _obs = true;
  String? _err;

  // Connexion rapide (code 6 chiffres, même flux que la connexion TV)
  String? _pairCode;
  bool _codeLoading = true;
  bool _pairSuccess = false;
  String? _pairError;
  int _secondsLeft = 300;
  Timer? _pollTimer;
  Timer? _countdownTimer;
  bool _pollInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _generateCode();
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    _u.dispose();
    _p.dispose();
    super.dispose();
  }

  void _selectMode(_LoginMode mode) {
    if (_mode == mode) return;
    setState(() {
      _mode = mode;
      _err = null;
    });
    if (mode == _LoginMode.quick &&
        _pairCode == null &&
        !_codeLoading &&
        !_pairSuccess &&
        _pairError == null) {
      _generateCode();
    }
  }

  Future<void> _login() async {
    if (_u.text.trim().isEmpty || _p.text.isEmpty) {
      setState(() => _err = 'Remplissez tous les champs');
      return;
    }
    setState(() {
      _loading = true;
      _err = null;
    });

    try {
      final ok = await _api.login(_u.text.trim(), _p.text);
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pushReplacementNamed('/app');
      } else {
        setState(() {
          _loading = false;
          _err = "Nom d'utilisateur ou mot de passe incorrect";
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _err = e is Exception
            ? e.toString().replaceFirst('Exception: ', '')
            : e.toString();
      });
    }
  }

  // ── Connexion rapide ────────────────────────────────────────────────────
  Future<void> _generateCode() async {
    _pollTimer?.cancel();
    _countdownTimer?.cancel();
    setState(() {
      _codeLoading = true;
      _pairError = null;
      _pairSuccess = false;
      _pairCode = null;
      _secondsLeft = 300;
    });

    try {
      final code = await _api.createTvPairCode();
      if (!mounted) return;
      setState(() {
        _pairCode = code;
        _codeLoading = false;
      });
      _startPolling(code);
      _startCountdown();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pairError = e.toString().replaceFirst('Exception: ', '');
        _codeLoading = false;
      });
    }
  }

  void _startPolling(String code) {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) async {
      if (!mounted || _pollInFlight || _pairCode != code) return;
      _pollInFlight = true;
      try {
        final result = await _api.pollTvPair(code);
        if (!mounted || _pairCode != code) return;
        if (result != null) {
          _pollTimer?.cancel();
          _countdownTimer?.cancel();
          setState(() => _pairSuccess = true);
          await Future.delayed(const Duration(milliseconds: 800));
          if (!mounted) return;
          Navigator.of(context).pushReplacementNamed('/app');
        }
      } catch (e) {
        if (!mounted || _pairCode != code) return;
        _pollTimer?.cancel();
        _countdownTimer?.cancel();
        setState(() {
          _pairError = e.toString().replaceFirst('Exception: ', '');
          _pairCode = null;
        });
      } finally {
        _pollInFlight = false;
      }
    });
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_secondsLeft <= 1) {
        _countdownTimer?.cancel();
        _pollTimer?.cancel();
        setState(() {
          _secondsLeft = 0;
          _pairError = 'Code expiré. Générez-en un nouveau.';
          _pairCode = null;
        });
      } else {
        setState(() => _secondsLeft--);
      }
    });
  }

  Future<void> _copyCode() async {
    final code = _pairCode;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    ToastService.show(context, 'Code copié : ${_fmtCode(code)}');
  }

  String _fmtCode(String code) {
    if (code.length == 6) return '${code.substring(0, 3)} ${code.substring(3)}';
    return code;
  }

  String _fmtTime(int seconds) {
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext ctx) {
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
                  width: 440,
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
                      Icon(Icons.music_note_rounded, size: 54, color: Sp.ac),
                      const SizedBox(height: 14),
                      Text(
                        'Connexion à Askaria',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Sp.t1,
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Votre musique, chez vous.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Sp.t2, fontSize: 13.5),
                      ),
                      const SizedBox(height: 24),
                      _buildModeSelector(),
                      const SizedBox(height: 24),
                      if (_mode == _LoginMode.quick)
                        _buildQuickConnect()
                      else
                        _buildPasswordLogin(),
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

  Widget _buildModeSelector() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Sp.bg3,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            child: _modeButton(
                _LoginMode.quick, Icons.bolt_rounded, 'Connexion rapide'),
          ),
          Expanded(
            child: _modeButton(
                _LoginMode.password, Icons.key_rounded, 'Mot de passe'),
          ),
        ],
      ),
    );
  }

  Widget _modeButton(_LoginMode mode, IconData icon, String label) {
    final selected = _mode == mode;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _selectMode(mode),
        borderRadius: BorderRadius.circular(7),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            color: selected ? Sp.ac : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: selected ? Colors.white : Sp.t2),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? Colors.white : Sp.t2,
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Onglet Connexion rapide ─────────────────────────────────────────────
  Widget _buildQuickConnect() {
    if (_codeLoading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Column(
          children: [
            CircularProgressIndicator(color: Sp.ac, strokeWidth: 2),
            const SizedBox(height: 16),
            Text('Génération du code…',
                style: TextStyle(color: Sp.t2, fontSize: 14)),
          ],
        ),
      );
    }

    if (_pairSuccess) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.green.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.check_circle_rounded,
                  color: Colors.green.shade600, size: 54),
            ),
            const SizedBox(height: 16),
            Text(
              'Connexion réussie !',
              style: TextStyle(
                color: Sp.t1,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      );
    }

    if (_pairCode == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_pairError != null) ...[
            _banner(_pairError!, error: true),
            const SizedBox(height: 16),
          ],
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              onPressed: _generateCode,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text(
                'Générer un code',
                style: TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w700, color: Colors.white),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Sp.ac,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6)),
              ),
            ),
          ),
        ],
      );
    }

    final code = _pairCode!;
    final timerColor = _secondsLeft < 60 ? Colors.orange : Sp.t3;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          "Dans l'app mobile Askaria : Paramètres → Connecter la TV, puis saisissez ce code ou scannez le QR code.",
          style: TextStyle(color: Sp.t2, fontSize: 13, height: 1.4),
        ),
        const SizedBox(height: 16),

        // Code à 6 chiffres
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
          decoration: BoxDecoration(
            color: Sp.ac.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Sp.ac.withValues(alpha: 0.35), width: 1.5),
          ),
          child: SelectableText(
            _fmtCode(code),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Sp.t1,
              fontSize: 40,
              fontWeight: FontWeight.w900,
              letterSpacing: 8,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // QR code (le mobile le scanne dans « Connecter la TV »)
        Center(
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
            ),
            child: QrImageView(
              data: code,
              version: QrVersions.auto,
              size: 128.0,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 18),

        // Attente de validation + compte à rebours
        Row(
          children: [
            SizedBox(
              width: 13,
              height: 13,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Sp.ac.withValues(alpha: 0.8),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'En attente de validation…',
                style: TextStyle(color: Sp.t2, fontSize: 13),
              ),
            ),
            Icon(Icons.timer_outlined, color: timerColor, size: 15),
            const SizedBox(width: 5),
            Text(
              'Expire dans ${_fmtTime(_secondsLeft)}',
              style: TextStyle(color: timerColor, fontSize: 12.5),
            ),
          ],
        ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: (_secondsLeft / 300).clamp(0.0, 1.0).toDouble(),
            backgroundColor: Sp.bg3,
            valueColor: AlwaysStoppedAnimation<Color>(
              _secondsLeft < 60 ? Colors.orange : Sp.ac,
            ),
            minHeight: 3,
          ),
        ),
        const SizedBox(height: 18),

        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _copyCode,
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copier'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Sp.t1,
                  side: BorderSide(color: Sp.bd2),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6)),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _generateCode,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Nouveau code'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Sp.t1,
                  side: BorderSide(color: Sp.bd2),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6)),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ── Onglet Mot de passe ─────────────────────────────────────────────────
  Widget _buildPasswordLogin() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _input(_u, "Nom d'utilisateur", Icons.person_outline_rounded),
        const SizedBox(height: 12),
        Container(
          height: 48,
          decoration: BoxDecoration(
              color: Sp.bg3, borderRadius: BorderRadius.circular(6)),
          child: TextField(
            controller: _p,
            obscureText: _obs,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _login(),
            style: TextStyle(color: Sp.t1, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'Mot de passe',
              hintStyle: TextStyle(color: Sp.t3),
              prefixIcon:
                  Icon(Icons.lock_outline_rounded, color: Sp.t3, size: 20),
              suffixIcon: IconButton(
                icon: Icon(
                  _obs
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  color: Sp.t3,
                  size: 20,
                ),
                onPressed: () => setState(() => _obs = !_obs),
              ),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ),
        if (_err != null) ...[
          const SizedBox(height: 12),
          _banner(_err!, error: true),
        ],
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          height: 48,
          child: ElevatedButton(
            onPressed: _loading ? null : _login,
            style: ElevatedButton.styleFrom(
              backgroundColor: Sp.ac,
              disabledBackgroundColor: Sp.ac.withValues(alpha: 0.6),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6)),
            ),
            child: _loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        color: Colors.white, strokeWidth: 2),
                  )
                : const Text(
                    'Se connecter',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => Navigator.of(context).pushNamed('/recover'),
          style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 6)),
          child: Text(
            'Identifiants oubliés ?',
            style: TextStyle(color: Sp.t2, fontSize: 12.5),
          ),
        ),
      ],
    );
  }

  Widget _banner(String message, {required bool error}) {
    final color = error ? Colors.red.shade600 : Colors.green.shade600;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color.withValues(alpha: 0.40)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(
            error
                ? Icons.error_outline_rounded
                : Icons.check_circle_outline_rounded,
            color: color,
            size: 18,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: color, fontSize: 13, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _input(TextEditingController c, String hint, IconData icon) {
    return Container(
      height: 48,
      decoration:
          BoxDecoration(color: Sp.bg3, borderRadius: BorderRadius.circular(6)),
      child: TextField(
        controller: c,
        textInputAction: TextInputAction.next,
        style: TextStyle(color: Sp.t1, fontSize: 14),
        decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: Sp.t3),
            prefixIcon: Icon(icon, color: Sp.t3, size: 20),
            border: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(vertical: 14)),
      ),
    );
  }
}
