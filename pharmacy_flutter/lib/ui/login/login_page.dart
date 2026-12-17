import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../providers/auth_provider.dart';
import '../shared/error_messages.dart';
import '../shared/language_toggle.dart';

class LoginPage extends ConsumerStatefulWidget {
  const LoginPage({super.key});

  @override
  ConsumerState<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends ConsumerState<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;
  bool _obscurePassword = true;

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isLoading = true);
    try {
      await ref
          .read(authStateProvider.notifier)
          .login(_usernameController.text, _passwordController.text);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              localizedErrorMessage(AppLocalizations.of(context), e),
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final pharmacyName = authState.currentPharmacy?.name;
    final loc = AppLocalizations.of(context);
    final isRtl = Directionality.of(context) == TextDirection.rtl;

    return Scaffold(
      backgroundColor: Colors.white,
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= 860) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(flex: 5, child: _BrandPanel(isRtl: isRtl)),
                Expanded(
                  flex: 6,
                  child: _buildFormPanel(context, pharmacyName, loc),
                ),
              ],
            );
          }
          return _buildNarrowLayout(context, pharmacyName, loc);
        },
      ),
    );
  }

  /// Right-hand panel of the wide layout: language selector pinned to
  /// the top (outside the card, as in the approved mockup), the
  /// sign-in card centered in the remaining space on a pale
  /// blue-grey backdrop.
  Widget _buildFormPanel(
    BuildContext context,
    String? pharmacyName,
    AppLocalizations loc,
  ) {
    return Container(
      color: _formPanelBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 16, 24, 0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [LanguageToggle()],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
              child: Center(child: _buildCard(context, pharmacyName, loc)),
            ),
          ),
        ],
      ),
    );
  }

  /// The white sign-in card shared by both layouts: rounded, softly
  /// shadowed, holding the form column and the creator credit.
  Widget _buildCard(
    BuildContext context,
    String? pharmacyName,
    AppLocalizations loc,
  ) {
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Container(
      constraints: const BoxConstraints(maxWidth: 430),
      padding: EdgeInsets.all(narrow ? 20 : 32),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildFormColumn(context, pharmacyName, loc),
          const SizedBox(height: 24),
          _buildCreditBlock(context, loc),
        ],
      ),
    );
  }

  /// Narrow layout: the brand artwork as a top band with a rounded
  /// bottom edge, the language selector in a row above the form
  /// (the band is an image, so the toggle cannot live inside it),
  /// then the same white sign-in card — all in one scroll view on
  /// the pale backdrop.
  Widget _buildNarrowLayout(
    BuildContext context,
    String? pharmacyName,
    AppLocalizations loc,
  ) {
    return Container(
      color: _formPanelBackground,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(24),
              ),
              child: SizedBox(
                height: 190,
                width: double.infinity,
                child: Image.asset(
                  'assets/branding/login_brand.png',
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -0.55),
                  errorBuilder: (context, error, stackTrace) => Container(
                    decoration: const BoxDecoration(gradient: _brandGradient),
                    alignment: Alignment.center,
                    child: const _DawaLogo(size: 64),
                  ),
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [LanguageToggle()],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              child: Center(child: _buildCard(context, pharmacyName, loc)),
            ),
          ],
        ),
      ),
    );
  }

  /// The sign-in form column inside the card: storefront mark,
  /// heading, supporting message, the tenant line when a pharmacy is
  /// known, the credential form, the forgot-password action and the
  /// gradient sign-in button.
  Widget _buildFormColumn(
    BuildContext context,
    String? pharmacyName,
    AppLocalizations loc,
  ) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.storefront_outlined,
          size: 52,
          color: AppColors.sidebarActive,
        ),
        const SizedBox(height: 14),
        Text(
          loc.t('loginWelcomeToDawa'),
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: 27,
            fontWeight: FontWeight.w800,
            color: AppColors.sidebarBackground,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          loc.t('loginSignInMessage'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: AppColors.textMuted,
          ),
        ),
        // Tenant identity (when a pharmacy is configured): one small
        // muted line under the supporting message.
        if (pharmacyName != null) ...[
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.storefront_outlined,
                size: 17,
                color: AppColors.textMuted,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  pharmacyName,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 20),
        Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _usernameController,
                decoration: InputDecoration(
                  labelText: loc.t('username'),
                  prefixIcon: const Icon(Icons.person_outline),
                ),
                validator: (v) =>
                    v == null || v.trim().isEmpty ? loc.t('required') : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _passwordController,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: loc.t('password'),
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword
                        ? loc.t('showPassword')
                        : loc.t('hidePassword'),
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    onPressed: () {
                      setState(() {
                        _obscurePassword = !_obscurePassword;
                      });
                    },
                  ),
                ),
                validator: (v) =>
                    v == null || v.trim().isEmpty ? loc.t('required') : null,
                onFieldSubmitted: (_) => _login(),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => _showForgotPasswordDialog(loc),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.sidebarActive,
                      padding: EdgeInsets.zero,
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(loc.t('forgotPassword')),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _buildSignInButton(loc),
            ],
          ),
        ),
      ],
    );
  }

  /// Gradient sign-in button (mockup): emerald gradient, login icon
  /// and the CTA label. Behaviour is identical to the previous
  /// button — taps call [_login], and while a login is in flight the
  /// button is disabled and shows the spinner instead.
  Widget _buildSignInButton(AppLocalizations loc) {
    return Container(
      height: 52,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: AlignmentDirectional.centerStart,
          end: AlignmentDirectional.centerEnd,
          colors: [Color(0xFF1E9E6A), Color(0xFF0B7A55)],
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _isLoading ? null : _login,
          child: Center(
            child: _isLoading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.login, color: Colors.white, size: 20),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          loc.t('loginCta'),
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  /// Forgot-password help: this offline app has no recovery flow, so
  /// the action explains that an administrator resets passwords from
  /// the Users screen.
  Future<void> _showForgotPasswordDialog(AppLocalizations loc) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(loc.t('forgotPassword')),
        content: SingleChildScrollView(
          child: Text(loc.t('forgotPasswordMessage')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(loc.t('close')),
          ),
        ],
      ),
    );
  }

  /// Creator credit, mockup style: the "Designed & Developed By"
  /// label centered between two hairlines, the creator's name bold
  /// beneath it and the "Creator of DAWA" line below.
  Widget _buildCreditBlock(BuildContext context, AppLocalizations loc) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            const Expanded(child: Divider(height: 1)),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  loc.t('designedAndDevelopedBy'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 1.1,
                    color: AppColors.textMuted,
                  ),
                ),
              ),
            ),
            const Expanded(child: Divider(height: 1)),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Ahmed Fathi Suliman Elfaki',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.sidebarBackground,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          loc.t('creatorOfDawa'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppColors.textMuted,
          ),
        ),
      ],
    );
  }
}

/// Pale blue-grey backdrop behind the sign-in card (mockup).
const Color _formPanelBackground = Color(0xFFEDF3F5);

/// The shared brand gradient: dark navy → forest → teal, diagonal.
const LinearGradient _brandGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [Color(0xFF0A2540), AppColors.sidebarBackground, Color(0xFF0E7C66)],
  stops: [0.0, 0.55, 1.0],
);

/// The official DAWA logo asset. The fallback tile only appears if
/// the asset cannot be loaded, so the page never renders broken.
class _DawaLogo extends StatelessWidget {
  final double size;

  const _DawaLogo({required this.size});

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      'assets/branding/dawa_logo.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: AppColors.primary,
          borderRadius: BorderRadius.circular(size * 0.22),
        ),
        child: Icon(
          Icons.local_pharmacy,
          color: Colors.white,
          size: size * 0.55,
        ),
      ),
    );
  }
}

/// Left branding panel of the wide layout: the supplied brand
/// artwork (gradient, logo, wordmark, subtitle, icon tagline and the
/// pharmacy photo scene are all baked into the image) filling the
/// panel, clipped by the elegant curved trailing edge over the brand
/// gradient as a backdrop/fallback.
class _BrandPanel extends StatelessWidget {
  final bool isRtl;

  const _BrandPanel({required this.isRtl});

  @override
  Widget build(BuildContext context) {
    return ClipPath(
      clipper: _CurvedEdgeClipper(isRtl: isRtl),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(gradient: _brandGradient),
          ),
          Image.asset(
            'assets/branding/login_brand.png',
            fit: BoxFit.cover,
            alignment: Alignment.topCenter,
            errorBuilder: (context, error, stackTrace) =>
                const Center(child: _DawaLogo(size: 104)),
          ),
        ],
      ),
    );
  }
}

/// Clips the brand panel so its trailing edge bulges gently toward
/// the form panel at mid-height and pulls back at the corners. In
/// RTL the panel sits on the opposite side, so the curve mirrors to
/// the panel's left edge.
class _CurvedEdgeClipper extends CustomClipper<Path> {
  final bool isRtl;

  const _CurvedEdgeClipper({required this.isRtl});

  @override
  Path getClip(Size size) {
    final bulge = size.width * 0.14;
    final midY = size.height / 2;
    final path = Path();
    if (!isRtl) {
      path.moveTo(0, 0);
      path.lineTo(size.width - bulge, 0);
      path.quadraticBezierTo(
        size.width + bulge,
        midY,
        size.width - bulge,
        size.height,
      );
      path.lineTo(0, size.height);
      path.close();
    } else {
      path.moveTo(size.width, 0);
      path.lineTo(bulge, 0);
      path.quadraticBezierTo(-bulge, midY, bulge, size.height);
      path.lineTo(size.width, size.height);
      path.close();
    }
    return path;
  }

  @override
  bool shouldReclip(_CurvedEdgeClipper oldClipper) => oldClipper.isRtl != isRtl;
}
