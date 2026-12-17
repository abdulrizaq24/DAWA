import 'package:drift/drift.dart';
import 'pharmacies.dart';
import 'roles.dart';

@TableIndex(name: 'users_pharmacy_id_idx', columns: {#pharmacyId})
@TableIndex(name: 'users_role_id_idx', columns: {#roleId})
class Users extends Table {
  TextColumn get id => text()();
  TextColumn get pharmacyId => text().references(Pharmacies, #id)();
  TextColumn get roleId => text().references(Roles, #id)();
  TextColumn get name => text()();
  TextColumn get username => text().unique()();
  TextColumn get email => text().nullable()();
  TextColumn get passwordHash => text()();

  /// Profile photo location (Schema V5, Feature C): a path RELATIVE
  /// to the application documents directory
  /// (`profile_photos/<userId>.<ext>`), never an absolute path, so the
  /// database stays portable across machines and install locations.
  /// Null when the user has no photo (initials avatar is rendered).
  TextColumn get avatarPath => text().nullable()();

  /// Bcrypt hash of the user's 4-digit sales PIN (Schema V5,
  /// Feature D). Null when the user has no PIN and therefore cannot
  /// authorize a sale. The plaintext PIN is never stored anywhere.
  TextColumn get salesPinHash => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  IntColumn get lastLoginAt => integer().nullable()();
  IntColumn get createdAt => integer().withDefault(const Constant(0))();
  IntColumn get updatedAt => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}
