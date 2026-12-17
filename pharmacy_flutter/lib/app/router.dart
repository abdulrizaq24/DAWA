import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../domain/enums/app_enums.dart';
import '../providers/app_providers.dart';
import '../providers/auth_provider.dart';
import '../ui/dashboard/dashboard_page.dart';
import '../ui/inventory/inventory_page.dart';
import '../ui/login/login_page.dart';
import '../ui/medicines/medicines_page.dart';
import '../ui/patients/patients_page.dart';
import '../ui/prescriptions/prescriptions_page.dart';
import '../ui/purchases/purchases_page.dart';
import '../ui/reports/reports_page.dart';
import '../ui/sales/sales_page.dart';
import '../ui/settings/settings_page.dart';
import '../ui/setup/setup_wizard_page.dart';
import '../ui/audit/audit_log_page.dart';
import '../ui/backups/backups_page.dart';
import '../ui/bulk_entry/bulk_entry_page.dart';
import '../ui/shell/app_shell.dart';
import '../ui/users/users_page.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final authState = ref.watch(authStateProvider);
  final currentRole = ref.watch(currentUserRoleProvider).valueOrNull;

  return GoRouter(
    initialLocation: '/',
    redirect: (context, state) {
      if (authState.isLoading) {
        return null;
      }

      final isGoingToSetup = state.matchedLocation == '/setup';
      final isGoingToLogin = state.matchedLocation == '/login';

      if (authState.isSetupRequired) {
        return isGoingToSetup ? null : '/setup';
      }

      if (!authState.isAuthenticated) {
        return isGoingToLogin ? null : '/login';
      }

      if (isGoingToLogin || isGoingToSetup) {
        return '/';
      }

      // Route guard (UI safeguard only — the services enforce the Admin
      // requirement again in the service layer): once the role is
      // resolved, non-admins are bounced away from /users, /backups,
      // and /audit-log. While the role is still loading (null) the
      // page itself shows a guard state.
      if ((state.matchedLocation == '/users' ||
              state.matchedLocation == '/backups' ||
              state.matchedLocation == '/audit-log') &&
          currentRole != null &&
          currentRole != RoleName.admin) {
        return '/';
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/setup',
        builder: (context, state) => const SetupWizardPage(),
      ),
      GoRoute(path: '/login', builder: (context, state) => const LoginPage()),
      ShellRoute(
        builder: (context, state, child) => AppShell(child: child),
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => const DashboardPage(),
          ),
          GoRoute(path: '/pos', builder: (context, state) => const SalesPage()),
          GoRoute(
            path: '/medicines',
            builder: (context, state) => const MedicinesPage(),
          ),
          // Bulk Entry is reachable by BOTH roles (no router guard):
          // catalogue/category entry follows the manageMasterData
          // policy for both roles; batch creation is Admin-only
          // (BD-16) and enforced in BulkEntryService.
          GoRoute(
            path: '/bulk-entry',
            builder: (context, state) => const BulkEntryPage(),
          ),
          GoRoute(
            path: '/purchases',
            builder: (context, state) => const PurchasesPage(),
          ),
          GoRoute(
            path: '/prescriptions',
            builder: (context, state) => const PrescriptionsPage(),
          ),
          // Patients is reachable by BOTH roles (no router guard):
          // the Phase A policy grants Admin and Pharmacist full
          // operational patient management, enforced in
          // PatientService.
          GoRoute(
            path: '/patients',
            builder: (context, state) => const PatientsPage(),
          ),
          GoRoute(
            path: '/inventory',
            // Dashboard stat cards deep-link to a specific tab via
            // ?tab=expiring|expired|lowstock (Phase E3, findings
            // C-2/C-9); anything else opens the default batches tab.
            builder: (context, state) => InventoryPage(
              initialTab: InventoryTab.fromQuery(
                state.uri.queryParameters['tab'],
              ),
            ),
          ),
          GoRoute(
            path: '/reports',
            builder: (context, state) => const ReportsPage(),
          ),
          GoRoute(
            path: '/users',
            builder: (context, state) => const UsersPage(),
          ),
          GoRoute(
            path: '/backups',
            builder: (context, state) => const BackupsPage(),
          ),
          // Audit Log Viewer is Admin-only (Phase E5, decision D-4):
          // guarded here, hidden from the sidebar for pharmacists, and
          // enforced again in AuditLogService on every read.
          GoRoute(
            path: '/audit-log',
            builder: (context, state) => const AuditLogPage(),
          ),
          // Settings is reachable by BOTH roles (no router guard):
          // pharmacists get a read-only view of the pharmacy-wide
          // sections plus their own language control; the service
          // layer enforces the Admin-only mutation rule.
          GoRoute(
            path: '/settings',
            builder: (context, state) => const SettingsPage(),
          ),
        ],
      ),
    ],
  );
});
