import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/localization/app_localizations.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/backup_scheduler.dart';
import '../shared/change_password_dialog.dart';
import '../shared/language_toggle.dart';
import '../shared/responsive.dart';
import '../shared/user_avatar.dart';

class AppShell extends ConsumerStatefulWidget {
  final Widget child;

  const AppShell({super.key, required this.child});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  BackupScheduler? _backupScheduler;

  @override
  void initState() {
    super.initState();
    // The shell only exists inside an authenticated session, so this
    // is where the automatic-backup scheduler lives (Milestone C-1).
    // Starting it must never break the shell: the scheduler itself
    // swallows failures, and this guard covers provider/platform
    // problems (e.g. widget tests without path_provider).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        final scheduler = BackupScheduler(ref.read(backupServiceProvider));
        _backupScheduler = scheduler;
        scheduler.start();
      } catch (_) {
        // Automatic backup stays off for this session.
      }
    });
  }

  @override
  void dispose() {
    _backupScheduler?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);
    final currentRole = ref.watch(currentUserRoleProvider).valueOrNull;
    final currentRoute = GoRouterState.of(context).uri.toString();
    final loc = AppLocalizations.of(context);

    final navItems = [
      _NavItem(
        icon: Icons.dashboard_outlined,
        activeIcon: Icons.dashboard,
        label: loc.t('dashboard'),
        route: '/',
      ),
      _NavItem(
        icon: Icons.point_of_sale_outlined,
        activeIcon: Icons.point_of_sale,
        label: loc.t('pos'),
        route: '/pos',
      ),
      _NavItem(
        icon: Icons.medication_outlined,
        activeIcon: Icons.medication,
        label: loc.t('medicines'),
        route: '/medicines',
      ),
      // Bulk Entry is visible to both roles: catalogue/category entry
      // follows the manageMasterData policy; batch creation inside it
      // is Admin-only (BD-16), enforced in BulkEntryService.
      _NavItem(
        icon: Icons.playlist_add_outlined,
        activeIcon: Icons.playlist_add,
        label: loc.t('bulkEntry'),
        route: '/bulk-entry',
      ),
      _NavItem(
        icon: Icons.shopping_bag_outlined,
        activeIcon: Icons.shopping_bag,
        label: loc.t('purchases'),
        route: '/purchases',
      ),
      _NavItem(
        icon: Icons.receipt_long_outlined,
        activeIcon: Icons.receipt_long,
        label: loc.t('prescriptions'),
        route: '/prescriptions',
      ),
      // Patients is visible to both roles (Phase A policy: full
      // operational patient management for Admin and Pharmacist,
      // enforced in PatientService).
      _NavItem(
        icon: Icons.personal_injury_outlined,
        activeIcon: Icons.personal_injury,
        label: loc.t('patients'),
        route: '/patients',
      ),
      _NavItem(
        icon: Icons.inventory_2_outlined,
        activeIcon: Icons.inventory_2,
        label: loc.t('inventory'),
        route: '/inventory',
      ),
      _NavItem(
        icon: Icons.analytics_outlined,
        activeIcon: Icons.analytics,
        label: loc.t('reports'),
        route: '/reports',
      ),
      // Settings is visible to both roles: pharmacy-wide sections
      // are Admin-editable (service-enforced) and read-only for
      // pharmacists, who can still change their own language there.
      _NavItem(
        icon: Icons.settings_outlined,
        activeIcon: Icons.settings,
        label: loc.t('settings'),
        route: '/settings',
      ),
      // User management is Admin-only; the nav entry mirrors the router
      // guard and the service-layer authorization.
      if (currentRole == RoleName.admin)
        _NavItem(
          icon: Icons.people_outline,
          activeIcon: Icons.people,
          label: loc.t('users'),
          route: '/users',
        ),
      // Database backups are Admin-only for the same reason (a backup
      // file is a full copy of the database).
      if (currentRole == RoleName.admin)
        _NavItem(
          icon: Icons.backup_outlined,
          activeIcon: Icons.backup,
          label: loc.t('backups'),
          route: '/backups',
        ),
      // The audit log viewer is Admin-only (Phase E5, decision D-4).
      // Its label is deliberately distinct from the Inventory stock-
      // movement "Audit Trail" tab: this is the security/management
      // audit trail, not stock history.
      if (currentRole == RoleName.admin)
        _NavItem(
          icon: Icons.fact_check_outlined,
          activeIcon: Icons.fact_check,
          label: loc.t('auditLog'),
          route: '/audit-log',
        ),
    ];

    final onChangePassword = authState.currentUser == null
        ? null
        : () =>
              showChangePasswordDialog(context, ref, authState.currentUser!.id);
    void onLogout() => ref.read(authStateProvider.notifier).logout();

    // C-10: the shell adapts on WINDOW width (AppBreakpoints shell
    // breakpoints). Desktop keeps the original sidebar Row exactly;
    // tablet collapses to an icon rail; mobile moves the full
    // sidebar content into a drawer behind a compact AppBar, so
    // pages finally receive the full window width on a phone.
    // Destinations, order, gating and navigation calls are identical
    // in all three forms.
    final formFactor = AppBreakpoints.shellFormFactor(
      MediaQuery.sizeOf(context).width,
    );

    switch (formFactor) {
      case ShellFormFactor.desktop:
        return Scaffold(
          body: Row(
            children: [
              // Sidebar (C-5.1: dark forest-green presentation; width,
              // destinations, order, gating and behaviour unchanged)
              Container(
                width: 250,
                decoration: const BoxDecoration(
                  color: AppColors.sidebarBackground,
                  border: BorderDirectional(
                    end: BorderSide(
                      color: AppColors.sidebarBackground,
                      width: 1,
                    ),
                  ),
                ),
                child: _SidebarContent(
                  navItems: navItems,
                  currentRoute: currentRoute,
                  pharmacyName: authState.currentPharmacy?.name,
                  avatarPath: authState.currentUser?.avatarPath,
                  avatarName: authState.currentUser?.name ?? '',
                  userName: authState.currentUser?.name ?? loc.t('user'),
                  username: authState.currentUser?.username ?? 'user',
                  onChangePassword: onChangePassword,
                  onLogout: onLogout,
                ),
              ),

              // Main Content View
              Expanded(child: widget.child),
            ],
          ),
        );
      case ShellFormFactor.tablet:
        return Scaffold(
          body: Row(
            children: [
              _NavRail(
                navItems: navItems,
                currentRoute: currentRoute,
                avatarPath: authState.currentUser?.avatarPath,
                userName: authState.currentUser?.name ?? '',
                onChangePassword: onChangePassword,
                onLogout: onLogout,
              ),

              // Main Content View
              Expanded(child: widget.child),
            ],
          ),
        );
      case ShellFormFactor.mobile:
        return Scaffold(
          appBar: AppBar(
            backgroundColor: AppColors.sidebarBackground,
            foregroundColor: Colors.white,
            title: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.asset(
                    'assets/branding/dawa_logo.png',
                    width: 28,
                    height: 28,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    loc.t('appName'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
            actions: const [
              Padding(
                padding: EdgeInsetsDirectional.only(end: 8),
                child: Center(child: LanguageToggle(compact: true)),
              ),
            ],
          ),
          drawer: Drawer(
            backgroundColor: AppColors.sidebarBackground,
            width: 280,
            child: SafeArea(
              child: _SidebarContent(
                navItems: navItems,
                currentRoute: currentRoute,
                pharmacyName: authState.currentPharmacy?.name,
                avatarPath: authState.currentUser?.avatarPath,
                avatarName: authState.currentUser?.name ?? '',
                userName: authState.currentUser?.name ?? loc.t('user'),
                username: authState.currentUser?.username ?? 'user',
                onChangePassword: onChangePassword,
                onLogout: onLogout,
                inDrawer: true,
              ),
            ),
          ),
          body: widget.child,
        );
    }
  }
}

/// The full sidebar content — header, language toggle, navigation
/// list and user footer — shared by the desktop sidebar and the
/// mobile drawer (C-10). [inDrawer] makes destination taps close the
/// drawer after navigating.
class _SidebarContent extends StatelessWidget {
  final List<_NavItem> navItems;
  final String currentRoute;
  final String? pharmacyName;
  final String? avatarPath;
  final String avatarName;
  final String userName;
  final String username;
  final VoidCallback? onChangePassword;
  final VoidCallback onLogout;
  final bool inDrawer;

  const _SidebarContent({
    required this.navItems,
    required this.currentRoute,
    required this.pharmacyName,
    required this.avatarPath,
    required this.avatarName,
    required this.userName,
    required this.username,
    required this.onChangePassword,
    required this.onLogout,
    this.inDrawer = false,
  });

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Column(
      children: [
        // Header Logo & Pharmacy name
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.asset(
                  'assets/branding/dawa_logo.png',
                  width: 44,
                  height: 44,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      loc.t('appName'),
                      maxLines: 2,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      pharmacyName ?? loc.t('appSubtitle'),
                      maxLines: 2,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.white60,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // Language Toggle Bar inside Sidebar
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Center(child: LanguageToggle(compact: true)),
        ),
        const SizedBox(height: 12),
        const Divider(height: 1, color: Colors.white24),
        const SizedBox(height: 8),

        // Navigation list
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: navItems.map((item) {
              final isSelected = currentRoute == item.route;
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Material(
                  color: Colors.transparent,
                  child: ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    selected: isSelected,
                    selectedTileColor: AppColors.sidebarActive,
                    selectedColor: Colors.white,
                    leading: Icon(
                      isSelected ? item.activeIcon : item.icon,
                      color: isSelected ? Colors.white : Colors.white70,
                      size: 20,
                    ),
                    title: Text(
                      item.label,
                      style: TextStyle(
                        color: isSelected ? Colors.white : Colors.white70,
                        fontWeight: isSelected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontSize: 13,
                      ),
                    ),
                    onTap: () {
                      if (inDrawer) {
                        Scaffold.of(context).closeDrawer();
                      }
                      if (!isSelected) {
                        context.go(item.route);
                      }
                    },
                  ),
                ),
              );
            }).toList(),
          ),
        ),

        const Divider(height: 1, color: Colors.white24),
        // Footer user info & actions. In the phone drawer the two
        // actions are labeled buttons — an unlabeled icon with a
        // hover tooltip is not discoverable on touch. The desktop
        // sidebar keeps its compact icon buttons.
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  // Feature C: the current user's profile photo
                  // when one is stored, initials otherwise.
                  UserAvatar(
                    avatarPath: avatarPath,
                    name: avatarName,
                    radius: 18,
                    backgroundColor: AppColors.lightEmerald,
                    foregroundColor: AppColors.deepEmerald,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          userName,
                          maxLines: 2,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          '@$username',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.white60,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!inDrawer) ...[
                    if (onChangePassword != null)
                      IconButton(
                        icon: const Icon(
                          Icons.lock_outline,
                          size: 18,
                          color: Colors.white70,
                        ),
                        tooltip: loc.t('changePassword'),
                        onPressed: onChangePassword,
                      ),
                    IconButton(
                      icon: const Icon(
                        Icons.logout,
                        size: 18,
                        color: Colors.white70,
                      ),
                      tooltip: loc.t('logout'),
                      onPressed: onLogout,
                    ),
                  ],
                ],
              ),
              if (inDrawer) ...[
                const SizedBox(height: 8),
                if (onChangePassword != null)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      alignment: AlignmentDirectional.centerStart,
                    ),
                    icon: const Icon(Icons.lock_outline, size: 18),
                    label: Text(loc.t('changePassword')),
                    onPressed: () {
                      Scaffold.of(context).closeDrawer();
                      onChangePassword!();
                    },
                  ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  icon: const Icon(Icons.logout, size: 18),
                  label: Text(loc.t('logout')),
                  onPressed: onLogout,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Tablet form factor (C-10): a compact icon rail in place of the
/// full sidebar — logo tile on top, one icon per destination (the
/// localized label becomes the tooltip), then the user avatar with
/// change-password and logout actions. Same destinations, order,
/// gating, selected-state logic and navigation calls as the sidebar.
class _NavRail extends StatelessWidget {
  final List<_NavItem> navItems;
  final String currentRoute;
  final String? avatarPath;
  final String userName;
  final VoidCallback? onChangePassword;
  final VoidCallback onLogout;

  const _NavRail({
    required this.navItems,
    required this.currentRoute,
    required this.avatarPath,
    required this.userName,
    required this.onChangePassword,
    required this.onLogout,
  });

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Container(
      width: 72,
      decoration: const BoxDecoration(
        color: AppColors.sidebarBackground,
        border: BorderDirectional(
          end: BorderSide(color: AppColors.sidebarBackground, width: 1),
        ),
      ),
      child: Column(
        children: [
          // Logo tile (the sidebar header, icon only)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset(
                'assets/branding/dawa_logo.png',
                width: 44,
                height: 44,
                fit: BoxFit.cover,
              ),
            ),
          ),
          const Divider(height: 1, color: Colors.white24),
          const SizedBox(height: 8),

          // Navigation icons
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: navItems.map((item) {
                final isSelected = currentRoute == item.route;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Tooltip(
                    message: item.label,
                    child: Material(
                      color: isSelected
                          ? AppColors.sidebarActive
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          if (!isSelected) {
                            context.go(item.route);
                          }
                        },
                        child: SizedBox(
                          height: 44,
                          child: Icon(
                            isSelected ? item.activeIcon : item.icon,
                            color: isSelected ? Colors.white : Colors.white70,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),

          const Divider(height: 1, color: Colors.white24),
          // Footer: avatar, change password, logout
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                UserAvatar(
                  avatarPath: avatarPath,
                  name: userName,
                  radius: 18,
                  backgroundColor: AppColors.lightEmerald,
                  foregroundColor: AppColors.deepEmerald,
                ),
                if (onChangePassword != null)
                  IconButton(
                    icon: const Icon(
                      Icons.lock_outline,
                      size: 18,
                      color: Colors.white70,
                    ),
                    tooltip: loc.t('changePassword'),
                    onPressed: onChangePassword,
                  ),
                IconButton(
                  icon: const Icon(
                    Icons.logout,
                    size: 18,
                    color: Colors.white70,
                  ),
                  tooltip: loc.t('logout'),
                  onPressed: onLogout,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NavItem {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String route;

  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.route,
  });
}
