import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// "Change password", from the drawer (26 Nov). Every account started on a
/// guessable password (username + 123), and admins can see every farmer
/// and visit, so each person sets their own on first use.
///
/// Needs signal: Firebase checks the current password on its server.
class ChangePasswordScreen extends StatefulWidget {
  const ChangePasswordScreen({super.key});

  @override
  State<ChangePasswordScreen> createState() => _ChangePasswordScreenState();
}

class _ChangePasswordScreenState extends State<ChangePasswordScreen> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  bool _busy = false;
  bool _show = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }

  String? _checkNew(String? v) {
    final p = v ?? '';
    if (p.length < 8) return 'At least 8 characters';
    if (p == _current.text) return 'Must be different from the current one';
    return null;
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final user = FirebaseAuth.instance.currentUser;
    final email = user?.email;
    if (user == null || email == null) return;

    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final nav = Navigator.of(context);
    try {
      // Firebase only lets a password change through after a recent
      // sign-in, so prove the current password first. That also stops
      // someone who picks up an unlocked phone from changing it.
      await user.reauthenticateWithCredential(
          EmailAuthProvider.credential(email: email, password: _current.text));
      await user.updatePassword(_next.text);
      messenger.showSnackBar(const SnackBar(
          content: Text('Password changed. Use the new one next time you log in.')));
      nav.pop();
    } on FirebaseAuthException catch (e) {
      final msg = switch (e.code) {
        'wrong-password' || 'invalid-credential' => 'Current password is wrong.',
        'too-many-requests' => 'Too many tries. Wait a few minutes and try again.',
        'network-request-failed' => 'No signal. Changing a password needs internet.',
        'weak-password' => 'That password is too weak. Try a longer one.',
        _ => "Couldn't change the password (${e.code}).",
      };
      messenger.showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    InputDecoration deco(String label) => InputDecoration(
          labelText: label,
          suffixIcon: IconButton(
            tooltip: _show ? 'Hide' : 'Show',
            icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                size: 20),
            onPressed: () => setState(() => _show = !_show),
          ),
        );

    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.page,
        foregroundColor: AppColors.ink,
        titleSpacing: 0,
        title: const Text('Change password',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ),
      body: SafeArea(
        child: Form(
          key: _form,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
            children: [
              const Text(
                'At least 8 characters. Needs internet.',
                style: TextStyle(fontSize: 12.5, color: AppColors.muted),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _current,
                obscureText: !_show,
                autofillHints: const [AutofillHints.password],
                decoration: deco('Current password'),
                validator: (v) => (v ?? '').isEmpty ? 'Enter your current password' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _next,
                obscureText: !_show,
                autofillHints: const [AutofillHints.newPassword],
                decoration: deco('New password'),
                validator: _checkNew,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _again,
                obscureText: !_show,
                decoration: deco('New password again'),
                validator: (v) => v != _next.text ? "The two don't match" : null,
              ),
              const SizedBox(height: 22),
              ElevatedButton(
                onPressed: _busy ? null : _save,
                child: _busy
                    ? const SizedBox.square(
                        dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Change password'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}