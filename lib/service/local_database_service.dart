import 'package:intl/intl.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart';
import 'package:flutter/foundation.dart';
import '../core/models/label_value.dart';
import '../core/models/location.dart';
import '../core/models/functional_location.dart';
import '../core/models/equipment.dart';
import '../core/models/measurement_point.dart';
import '../core/models/priority.dart';
import '../core/models/failure_category.dart';
import '../core/models/department.dart';
import '../core/models/master_user.dart';
import '../core/models/rst_failure_type.dart';
import '../core/models/rst_object_part.dart';
import '../core/models/rst_material.dart';
import '../core/models/rst_train_status.dart';
import '../core/models/notification_type.dart';
import '../core/models/root_cause.dart';
import '../core/models/action_taken.dart';
import '../core/models/cause_of_failure.dart';
import '../core/models/rca_failure_category.dart';
import '../core/models/corr_failure_type.dart';
import '../core/models/user_status.dart';
import '../core/models/material_master.dart';
import '../core/models/rst_fault_master.dart';
import '../core/models/rst_old_root_cause.dart';
import '../core/models/store_location.dart';
import '../core/models/reason_for_delay.dart';
import '../core/models/nature_of_work.dart';
import '../core/models/failure_category_type.dart';
class LocalDatabaseService {
  static final LocalDatabaseService _instance = LocalDatabaseService._internal();
  factory LocalDatabaseService() => _instance;
  LocalDatabaseService._internal();

  Database? _database;
  Database? _deptDatabase;
  Database? _funLocDatabase;
  Database? _equipmentDatabase;
  Database? _locationDatabase;
  Database? _measurementDatabase;
  Database? _priorityDatabase;
  Database? _userDatabase;
  Database? _failureCategoryDatabase;
  Database? _notificationTypeDatabase;
  Database? _rootCauseDatabase;
  Database? _actionTakenDatabase;
  Database? _causeOfFailureDatabase;
  Database? _rcaFailureCategoryDatabase;
  Database? _corrFailureTypeDatabase;
  Database? _userStatusDatabase;
  Database? _materialMasterDatabase;
  Database? _rstObjectPartDatabase;
  Database? _rstFaultMasterDatabase;
  Database? _rstOldRootCauseDatabase;
  Database? _rstStoreLocationDatabase;
  Database? _reasonForDelayDatabase;
  Database? _natureOfWorkDatabase;
  Database? _rstFailureTypeDatabase;
  Database? _failureCategoryTypeDatabase;
  Database? _plantDatabase;

  Future<Database> _openAssetDatabase(String dbName, Future<void> Function(String) copyMethod) async {
    final path = join(await getDatabasesPath(), dbName);
    if (!await File(path).exists()) {
      await copyMethod(path);
    }
    // The asset is not bundled (copy failed): do not leave an empty database
    // file behind - it would stop the copy from ever being retried once the
    // asset is added. An in-memory database answers "no data" instead.
    if (!await File(path).exists()) {
      return await openDatabase(inMemoryDatabasePath);
    }
    return await openDatabase(path);
  }

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<Database> get deptDatabase async {
    if (_deptDatabase != null) return _deptDatabase!;
    _deptDatabase = await _openAssetDatabase('dept_data.db', _copyDeptDatabaseFromAssets);
    return _deptDatabase!;
  }

  // The big asset databases are opened once; concurrent callers share the same
  // opening (two callers copying / re-copying the same file at once corrupts
  // it or moves it under an open connection: SQLITE_READONLY_DBMOVED).
  Future<Database>? _funLocOpening;
  Future<Database>? _equipmentOpening;
  Future<Database>? _userOpening;
  Future<Database>? _plantOpening;

  Future<Database> get funLocDatabase =>
      _funLocDatabase != null
          ? Future.value(_funLocDatabase!)
          : (_funLocOpening ??= _openFunLocDatabase());

  Future<Database> _openFunLocDatabase() async {
    try {
      await _recopyAssetOnce('fun_loc_data.db', 'master_repair_funloc_v2');
      final db = await _openAssetDatabase('fun_loc_data.db', _copyFunLocDatabaseFromAssets);
      await _ensureMasterIndexes(db, const [
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_fl_id ON {t}(FuncLocId)',
        'CREATE INDEX IF NOT EXISTS idx_fl_wc_loc ON {t}(WorkCenter, Location, PlanningPlant)',
        'CREATE INDEX IF NOT EXISTS idx_fl_loc ON {t}(Location, PlanningPlant)',
      ]);
      _funLocDatabase = db;
      return db;
    } finally {
      _funLocOpening = null;
    }
  }

  Future<Database> get equipmentDatabase =>
      _equipmentDatabase != null
          ? Future.value(_equipmentDatabase!)
          : (_equipmentOpening ??= _openEquipmentDatabase());

  Future<Database> _openEquipmentDatabase() async {
    try {
      await _recopyAssetOnce('equipment_data.db', 'master_repair_equipment_v2');
      final db = await _openAssetDatabase('equipment_data.db', _copyEquipmentDatabaseFromAssets);
      await _ensureMasterIndexes(db, const [
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_eq_id ON {t}(EquipId)',
        'CREATE INDEX IF NOT EXISTS idx_eq_wc_loc ON {t}(WorkCenter, Location, PlanningPlant)',
        'CREATE INDEX IF NOT EXISTS idx_eq_loc ON {t}(Location, PlanningPlant)',
        'CREATE INDEX IF NOT EXISTS idx_eq_fl ON {t}(FunctionalLocation)',
      ]);
      _equipmentDatabase = db;
      return db;
    } finally {
      _equipmentOpening = null;
    }
  }

  Future<Database> get plantDatabase =>
      _plantDatabase != null
          ? Future.value(_plantDatabase!)
          : (_plantOpening ??= _openPlantDatabase());

  Future<Database> _openPlantDatabase() async {
    try {
      final db = await _openAssetDatabase('plant_data.db', _copyPlantDatabaseFromAssets);
      _plantDatabase = db;
      return db;
    } finally {
      _plantOpening = null;
    }
  }

  Future<void> _copyPlantDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/plant_id.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
    } catch (e) {
      debugPrint("_copyPlantDatabaseFromAssets: Error copying plant_id.db: $e");
    }
  }

  /// Deletes the local copy of an asset database once, so it is copied fresh
  /// from the bundled asset. Repairs copies whose system / sub system values
  /// were wiped by an earlier sync (the next open re-copies the asset).
  Future<void> _recopyAssetOnce(String dbName, String prefKey) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(prefKey) ?? false) return;
      final path = join(await getDatabasesPath(), dbName);
      final file = File(path);
      if (await file.exists()) await file.delete();
      await prefs.setBool(prefKey, true);
    } catch (e) {
      debugPrint('_recopyAssetOnce($dbName) error: $e');
    }
  }

  /// Indexes the big asset tables so the dropdown filters (work center,
  /// location, plant, functional location) do not scan every row. `{t}` is
  /// replaced by the quoted name of the database's table.
  Future<void> _ensureMasterIndexes(Database db, List<String> templates) async {
    try {
      final table = await _firstUserTable(db);
      if (table == null) return;
      for (final t in templates) {
        await db.execute(t.replaceAll('{t}', '"$table"'));
      }
    } catch (e) {
      debugPrint('_ensureMasterIndexes error: $e');
    }
  }

  Future<String?> _firstUserTable(Database db) async {
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' "
        "AND name NOT IN ('android_metadata','sqlite_sequence') ORDER BY name");
    return tables.isEmpty ? null : tables.first['name'] as String;
  }

  Future<Database> get locationDatabase async {
    if (_locationDatabase != null) return _locationDatabase!;
    _locationDatabase = await _openAssetDatabase('location_data.db', _copyLocationDatabaseFromAssets);
    return _locationDatabase!;
  }

  Future<Database> get measurementDatabase async {
    if (_measurementDatabase != null) return _measurementDatabase!;
    final db = await _openAssetDatabase('measurement_data.db', _copyMeasurementDatabaseFromAssets);
    // 569,000 rows searched by ObjectNo: without an index every lookup scans
    // them all (seconds on a phone), so the points of a functional location
    // came late or not at all.
    await _ensureMasterIndexes(
        db, const ['CREATE INDEX IF NOT EXISTS idx_mp_objectno ON {t}(ObjectNo)']);
    _measurementDatabase = db;
    return db;
  }

  Future<Database> get priorityDatabase async {
    if (_priorityDatabase != null) return _priorityDatabase!;
    _priorityDatabase = await _openAssetDatabase('priority_data.db', _copyPriorityDatabaseFromAssets);
    return _priorityDatabase!;
  }

  Future<Database> get userDatabase =>
      _userDatabase != null
          ? Future.value(_userDatabase!)
          : (_userOpening ??= _openUserDatabase());

  Future<Database> _openUserDatabase() async {
    try {
      var db = await _openAssetDatabase('user_data.db', _copyUserDatabaseFromAssets);
      // A copy without DeptName / numeric RoleId (an earlier bad export) cannot
      // answer the Junior Engineer / Section Incharge lookups: take the bundled
      // one again. A healthy copy (with the synced users) is left as it is.
      if (!await _userTableHealthy(db)) {
        final path = db.path;
        await db.close();
        if (path != inMemoryDatabasePath) {
          try {
            await File(path).delete();
          } catch (_) {}
        }
        db = await _openAssetDatabase('user_data.db', _copyUserDatabaseFromAssets);
      }
      await _ensureMasterIndexes(db, const [
        'CREATE INDEX IF NOT EXISTS idx_um_role_ba_dept ON {t}(RoleId, BusinessArea, DeptId)',
      ]);
      _userDatabase = db;
      return db;
    } finally {
      _userOpening = null;
    }
  }

  Future<bool> _userTableHealthy(Database db) async {
    try {
      final t = await _firstUserTable(db);
      if (t == null) return false;
      final cols = (await db.rawQuery('PRAGMA table_info("$t")'))
          .map((r) => '${r['name']}'.toLowerCase())
          .toSet();
      return cols.contains('deptname') && cols.contains('roleid');
    } catch (_) {
      return true;
    }
  }

  Future<Database> get failureCategoryDatabase async {
    if (_failureCategoryDatabase != null) return _failureCategoryDatabase!;
    _failureCategoryDatabase = await _openAssetDatabase('failure_category_data.db', _copyFailureCategoryDatabaseFromAssets);
    return _failureCategoryDatabase!;
  }

  Future<Database> get notificationTypeDatabase async {
    if (_notificationTypeDatabase != null) return _notificationTypeDatabase!;
    // Always refresh from assets/notificationType.db so a stale cached copy
    // on the device can never show wrong data.
    final ntPath = join(await getDatabasesPath(), 'notification_type_data.db');
    if (await File(ntPath).exists()) {
      await File(ntPath).delete();
    }
    await _copyNotificationTypeDatabaseFromAssets(ntPath);
    _notificationTypeDatabase = await openDatabase(ntPath);
    return _notificationTypeDatabase!;
  }

  Future<Database> get rootCauseDatabase async {
    if (_rootCauseDatabase != null) return _rootCauseDatabase!;
    await _recopyAssetOnce('root_cause_data.db', 'rca_assets_v3_rootcause');
    _rootCauseDatabase = await _openAssetDatabase('root_cause_data.db', _copyRootCauseDatabaseFromAssets);
    return _rootCauseDatabase!;
  }

  Future<Database> get actionTakenDatabase async {
    if (_actionTakenDatabase != null) return _actionTakenDatabase!;
    _actionTakenDatabase = await _openAssetDatabase('action_taken_data.db', _copyActionTakenDatabaseFromAssets);
    return _actionTakenDatabase!;
  }

  Future<Database> get causeOfFailureDatabase async {
    if (_causeOfFailureDatabase != null) return _causeOfFailureDatabase!;
    await _recopyAssetOnce('cause_of_failure_data.db', 'rca_assets_v3_cause');
    _causeOfFailureDatabase = await _openAssetDatabase('cause_of_failure_data.db', _copyCauseOfFailureDatabaseFromAssets);
    return _causeOfFailureDatabase!;
  }

  Future<Database> get rcaFailureCategoryDatabase async {
    debugPrint("rcaFailureCategoryDatabase getter called");
    if (_rcaFailureCategoryDatabase != null) {
      debugPrint("rcaFailureCategoryDatabase: Returning cached database");
      return _rcaFailureCategoryDatabase!;
    }
    debugPrint("rcaFailureCategoryDatabase: Opening new database from assets");
    await _recopyAssetOnce('rca_failurecategory_data.db', 'rca_assets_v3_category');
    _rcaFailureCategoryDatabase = await _openAssetDatabase('rca_failurecategory_data.db', _copyRcaFailureCategoryDatabaseFromAssets);
    debugPrint("rcaFailureCategoryDatabase: Database opened successfully");
    return _rcaFailureCategoryDatabase!;
  }

  Future<Database> get corrFailureTypeDatabase async {
    if (_corrFailureTypeDatabase != null) return _corrFailureTypeDatabase!;
    _corrFailureTypeDatabase = await _openAssetDatabase('corrfailuretype_data.db', _copyCorrFailureTypeDatabaseFromAssets);
    return _corrFailureTypeDatabase!;
  }

  Future<Database> get userStatusDatabase async {
    if (_userStatusDatabase != null) return _userStatusDatabase!;
    _userStatusDatabase = await _openAssetDatabase('userstatus_data.db', _copyUserStatusDatabaseFromAssets);
    return _userStatusDatabase!;
  }

  Future<Database> get materialMasterDatabase async {
    if (_materialMasterDatabase != null) return _materialMasterDatabase!;
    await _recopyAssetOnce('materialMaster.db', 'material_master_base_uom_v1');
    _materialMasterDatabase = await _openAssetDatabase('materialMaster.db', _copyMaterialMasterDatabaseFromAssets);
    return _materialMasterDatabase!;
  }

  Future<Database> get rstObjectPartDatabase async {
    if (_rstObjectPartDatabase != null) return _rstObjectPartDatabase!;
    _rstObjectPartDatabase = await _openAssetDatabase('objectpart_data.db', _copyRstObjectPartDatabaseFromAssets);
    return _rstObjectPartDatabase!;
  }

  Future<Database> get rstFaultMasterDatabase async {
    if (_rstFaultMasterDatabase != null) return _rstFaultMasterDatabase!;
    _rstFaultMasterDatabase = await _openAssetDatabase('faultmaster_data.db', _copyRstFaultMasterDatabaseFromAssets);
    return _rstFaultMasterDatabase!;
  }

  Future<Database> get rstOldRootCauseDatabase async {
    if (_rstOldRootCauseDatabase != null) return _rstOldRootCauseDatabase!;
    _rstOldRootCauseDatabase = await _openAssetDatabase('oldrootcause_data.db', _copyRstOldRootCauseDatabaseFromAssets);
    return _rstOldRootCauseDatabase!;
  }

  /// Copies the bundled DepotMaster.db into the app database (once, when the
  /// table is empty), so the DCC depot picker works offline. Called at login /
  /// sync and before the picker reads.
  Future<void> ensureDepotMaster() async {
    try {
      final db = await database;
      final count = Sqflite.firstIntValue(
              await db.rawQuery('SELECT COUNT(*) FROM DepotMaster')) ??
          0;
      if (count > 0) return;
      final byteData = await rootBundle.load('assets/DepotMaster.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      final temp = join(await getDatabasesPath(), 'depotmaster_import.db');
      await File(temp).writeAsBytes(bytes, flush: true);
      final src = await openDatabase(temp, readOnly: true);
      try {
        final table = await _firstUserTable(src);
        if (table == null) {
          debugPrint('ensureDepotMaster: no table in DepotMaster.db');
          return;
        }
        final rows = await src.query(table);
        final batch = db.batch();
        for (final r in rows) {
          batch.insert(
            'DepotMaster',
            {
              'DepotId': r['DepotId'],
              'BusinessArea': r['BusinessArea'],
              'DepotName': r['DepotName'],
              'DepotCode': r['DepotCode'],
              'PlantId': r['PlantId'],
              'IsActive': r['IsActive'],
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
        debugPrint('ensureDepotMaster: ${rows.length} depots imported');
      } finally {
        await src.close();
        try {
          await File(temp).delete();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('ensureDepotMaster error: $e');
    }
  }

  /// Active depots of a business area, for the DCC depot picker:
  /// [{DepotId, DepotName}].
  Future<List<Map<String, Object?>>> getDepotsByBusinessArea(int businessArea) async {
    try {
      await ensureDepotMaster();
      final db = await database;
      return await db.query('DepotMaster',
          columns: ['DepotId', 'DepotName'],
          where: 'BusinessArea = ? AND IsActive = 1',
          whereArgs: [businessArea],
          orderBy: 'DepotName');
    } catch (e) {
      debugPrint('getDepotsByBusinessArea error: $e');
      return [];
    }
  }

  Future<Database> get rstStoreLocationDatabase async {
    if (_rstStoreLocationDatabase != null) return _rstStoreLocationDatabase!;
    await _recopyAssetOnce('storelocation_data.db', 'store_location_plant_v1');
    _rstStoreLocationDatabase = await _openAssetDatabase('storelocation_data.db', _copyRstStoreLocationDatabaseFromAssets);
    return _rstStoreLocationDatabase!;
  }





  Future<Database> get reasonForDelayDatabase async {
    if (_reasonForDelayDatabase != null) return _reasonForDelayDatabase!;
    _reasonForDelayDatabase = await _openAssetDatabase('reasonForDelay_data.db', _copyReasonForDelayDatabaseFromAssets);
    return _reasonForDelayDatabase!;
  }

  Future<Database> get natureOfWorkDatabase async {
    if (_natureOfWorkDatabase != null) return _natureOfWorkDatabase!;
    _natureOfWorkDatabase = await _openAssetDatabase('natureOfWork_data.db', _copyNatureOfWorkDatabaseFromAssets);
    return _natureOfWorkDatabase!;
  }

  Database? _rstFailureTypeAssetDatabase;

  /// assets/RstFailureType.db: the RST Failure Type list (Train-Failure,
  /// M&P-Activity ...), table RstFailureType (Id, Type, OrderId, IsActive).
  Future<Database> get rstFailureTypeAssetDatabase async {
    if (_rstFailureTypeAssetDatabase != null) return _rstFailureTypeAssetDatabase!;
    _rstFailureTypeAssetDatabase = await _openAssetDatabase(
        'RstFailureType_data.db', (targetPath) async {
      try {
        final byteData = await rootBundle.load('assets/RstFailureType.db');
        await File(targetPath).writeAsBytes(
            byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
            flush: true);
      } catch (e) {
        debugPrint('RstFailureType.db copy failed: $e');
      }
    });
    return _rstFailureTypeAssetDatabase!;
  }


  Database? _rstTrainStatusAssetDatabase;

  /// assets/RstTrainStatus.db: the RST Part E Train Status list (PTNF, PFIT ...).
  Future<Database> get rstTrainStatusAssetDatabase async {
    if (_rstTrainStatusAssetDatabase != null) return _rstTrainStatusAssetDatabase!;
    _rstTrainStatusAssetDatabase = await _openAssetDatabase(
        'RstTrainStatus_data.db', (targetPath) async {
      try {
        final byteData = await rootBundle.load('assets/RstTrainStatus.db');
        await File(targetPath).writeAsBytes(
            byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
            flush: true);
      } catch (e) {
        debugPrint('RstTrainStatus.db copy failed: $e');
      }
    });
    return _rstTrainStatusAssetDatabase!;
  }

  /// Active RST train statuses: [{id, name}] in id order.
  Future<List<Map<String, dynamic>>> getRstTrainStatusOptions() async {
    try {
      final db = await rstTrainStatusAssetDatabase;
      final rows = await db.rawQuery(
          'SELECT StatusId, StatusName, StatusDescr FROM "RstTrainStatus" '
              'WHERE IFNULL(IsActive, 1) <> 0 ORDER BY StatusId');
      return [
        for (final r in rows)
          if ('${r['StatusName'] ?? r['StatusDescr'] ?? ''}'.trim().isNotEmpty)
            {
              'id': r['StatusId'],
              'name': '${r['StatusName'] ?? r['StatusDescr']}'.trim()
            }
      ];
    } catch (e) {
      debugPrint('getRstTrainStatusOptions error: $e');
      return [];
    }
  }

  Database? _partDFailureTypeAssetDatabase;

  /// assets/PartDRstFailureType.db: table PartDRstFailureType
  /// (ID, FailureType, Description, IsActive ...) - Part D Failure Type list.
  Future<Database> get partDFailureTypeAssetDatabase async {
    if (_partDFailureTypeAssetDatabase != null) return _partDFailureTypeAssetDatabase!;
    _partDFailureTypeAssetDatabase =
    await _openAssetDatabase('PartDRstFailureType_data.db', (targetPath) async {
      try {
        final byteData = await rootBundle.load('assets/PartDRstFailureType.db');
        await File(targetPath).writeAsBytes(
            byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
            flush: true);
      } catch (e) {
        debugPrint('PartDRstFailureType.db copy failed: $e');
      }
    });
    return _partDFailureTypeAssetDatabase!;
  }

  Future<List<Map<String, dynamic>>> getPartDFailureTypeOptions() async {
    try {
      final db = await partDFailureTypeAssetDatabase;
      final rows = await db.rawQuery(
          'SELECT ID, FailureType FROM "PartDRstFailureType" '
              'WHERE IFNULL(IsActive, 1) <> 0 ORDER BY ID');
      return [
        for (final r in rows)
          if ((r['FailureType']?.toString() ?? '').trim().isNotEmpty)
            {'id': r['ID'], 'name': r['FailureType'].toString().trim()}
      ];
    } catch (e) {
      debugPrint('getPartDFailureTypeOptions error: $e');
      return [];
    }
  }

  /// Part D Object Part list from objectPart.db: [{id, name, group, code}].
  Future<List<Map<String, dynamic>>> getObjectPartOptions() async {
    try {
      final db = await rstObjectPartDatabase;
      final rows = await db.rawQuery(
          'SELECT ID, SystemGroup, ObjectCode, ObjectDescr FROM "objectPart" '
              'WHERE IFNULL(IsActive, 1) <> 0 ORDER BY ObjectDescr COLLATE NOCASE');
      return [
        for (final r in rows)
          if ((r['ObjectDescr']?.toString() ?? '').trim().isNotEmpty)
            {
              'id': r['ID'],
              'name': r['ObjectDescr'].toString().trim(),
              'group': r['SystemGroup']?.toString(),
              'code': r['ObjectCode']?.toString(),
            }
      ];
    } catch (e) {
      debugPrint('getObjectPartOptions error: $e');
      return [];
    }
  }

  /// Faults for one object part from faultMaster.db: those of the part's system
  /// group that are either specific to its ObjectCode or generic (no ObjectCode).
  Future<List<Map<String, dynamic>>> getFaultOptions({
    String? systemGroup,
    String? objectCode,
  }) async {
    try {
      final db = await rstFaultMasterDatabase;
      Future<List<Map<String, Object?>>> q(String cond, List<Object?> args) =>
          db.rawQuery(
              'SELECT ID, SystemGroup, FaultCode, FaultDescr FROM "faultMaster" '
                  'WHERE IFNULL(IsActive, 1) <> 0$cond ORDER BY FaultDescr COLLATE NOCASE',
              args);
      final g = (systemGroup ?? '').trim();
      final c = (objectCode ?? '').trim();
      // Most specific first; never leave the dropdown empty.
      var rows = <Map<String, Object?>>[];
      // System-wise: every fault of the object part's system group.
      if (g.isNotEmpty) {
        rows = await q(' AND TRIM(SystemGroup) = ?', [g]);
      }
      if (rows.isEmpty && c.isNotEmpty) {
        rows = await q(' AND TRIM(ObjectCode) = ?', [c]);
      }
      if (rows.isEmpty) rows = await q('', []);
      debugPrint('getFaultOptions group=$g code=$c -> ${rows.length} faults');
      return [
        for (final r in rows)
          if ((r['FaultDescr']?.toString() ?? '').trim().isNotEmpty)
            {
              'id': r['ID'],
              'name': r['FaultDescr'].toString().trim(),
              'group': r['SystemGroup']?.toString(),
              'code': r['FaultCode']?.toString(),
            }
      ];
    } catch (e) {
      debugPrint('getFaultOptions error: $e');
      return [];
    }
  }

  Database? _sicTypeAssetDatabase;

  /// assets/SICType.db: table SICType (SICTypeID, SICTypeDesc, IsActive ...).
  Future<Database> get sicTypeAssetDatabase async {
    if (_sicTypeAssetDatabase != null) return _sicTypeAssetDatabase!;
    _sicTypeAssetDatabase =
    await _openAssetDatabase('SICType_data.db', (targetPath) async {
      try {
        final byteData = await rootBundle.load('assets/SICType.db');
        await File(targetPath).writeAsBytes(
            byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
            flush: true);
      } catch (e) {
        debugPrint('SICType.db copy failed: $e');
      }
    });
    return _sicTypeAssetDatabase!;
  }

  Database? _sicHeaderAssetDatabase;
  Database? _sicItemAssetDatabase;

  Future<Database> _openBundled(String file, String asset) =>
      _openAssetDatabase(file, (targetPath) async {
        try {
          final byteData = await rootBundle.load(asset);
          await File(targetPath).writeAsBytes(
              byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes),
              flush: true);
        } catch (e) {
          debugPrint('$asset copy failed: $e');
        }
      });

  /// assets/SICHeaderMaster.db: SICHeaderMaster (HeaderId, SICTypeId, Description, IsActive).
  Future<Database> get sicHeaderAssetDatabase async =>
      _sicHeaderAssetDatabase ??=
      await _openBundled('SICHeaderMaster_data.db', 'assets/SICHeaderMaster.db');

  /// assets/SICItemMaster.db: SICItemMaster (LineItemId, HeaderId, Description,
  /// IsDMR, IsTC, IsDMB, IsActive).
  Future<Database> get sicItemAssetDatabase async =>
      _sicItemAssetDatabase ??=
      await _openBundled('SICItemMaster_data.db', 'assets/SICItemMaster.db');

  /// The SIC type id for a type name (SICType.db), for rows that carry only the name.
  Future<int?> getSicTypeIdByName(String name) async {
    try {
      final db = await sicTypeAssetDatabase;
      final rows = await db.rawQuery(
          'SELECT SICTypeID FROM "SICType" WHERE TRIM(SICTypeDesc) = TRIM(?) COLLATE NOCASE LIMIT 1',
          [name]);
      return rows.isEmpty ? null : int.tryParse('${rows.first['SICTypeID']}');
    } catch (e) {
      debugPrint('getSicTypeIdByName error: $e');
      return null;
    }
  }

  /// The checksheet sections (headers) of one SIC type, active only.
  Future<List<Map<String, dynamic>>> getSicHeadersForType(int sicTypeId) async {
    try {
      final db = await sicHeaderAssetDatabase;
      final rows = await db.rawQuery(
          'SELECT HeaderId, Description FROM "SICHeaderMaster" '
              'WHERE SICTypeId = ? AND IFNULL(IsActive, 1) <> 0 ORDER BY HeaderId',
          [sicTypeId]);
      return [
        for (final r in rows)
          {'headerId': r['HeaderId'], 'description': '${r['Description'] ?? ''}'.trim()}
      ];
    } catch (e) {
      debugPrint('getSicHeadersForType error: $e');
      return [];
    }
  }

  /// The check items of the given headers, active only.
  Future<List<Map<String, dynamic>>> getSicItemsForHeaders(List<int> headerIds) async {
    if (headerIds.isEmpty) return [];
    try {
      final db = await sicItemAssetDatabase;
      final marks = List.filled(headerIds.length, '?').join(',');
      final rows = await db.rawQuery(
          'SELECT LineItemId, HeaderId, Description, IsDMR, IsTC, IsDMB '
              'FROM "SICItemMaster" WHERE HeaderId IN ($marks) AND IFNULL(IsActive, 1) <> 0 '
              'ORDER BY HeaderId, LineItemId',
          headerIds);
      return [
        for (final r in rows)
          {
            'lineItemId': r['LineItemId'],
            'headerId': r['HeaderId'],
            'description': '${r['Description'] ?? ''}'.trim(),
            'hasDMR': '${r['IsDMR']}' == '1',
            'hasTC': '${r['IsTC']}' == '1',
            'hasDMB': '${r['IsDMB']}' == '1',
          }
      ];
    } catch (e) {
      debugPrint('getSicItemsForHeaders error: $e');
      return [];
    }
  }

  /// SIC Type options for Part B: [{id, name}], active only, sorted by name.
  Future<List<Map<String, dynamic>>> getSicTypeOptions() async {
    try {
      final db = await sicTypeAssetDatabase;
      final rows = await db.rawQuery(
          'SELECT SICTypeID, SICTypeDesc FROM "SICType" '
              'WHERE IFNULL(IsActive, 1) <> 0 ORDER BY SICTypeDesc COLLATE NOCASE');
      return [
        for (final r in rows)
          if ((r['SICTypeDesc']?.toString() ?? '').trim().isNotEmpty)
            {'id': r['SICTypeID'], 'name': r['SICTypeDesc'].toString().trim()}
      ];
    } catch (e) {
      debugPrint('getSicTypeOptions error: $e');
      return [];
    }
  }

  /// RST Failure Type options: [{id, name}], active ones in their order.
  Future<List<Map<String, dynamic>>> getRstFailureTypeOptions() async {
    try {
      final db = await rstFailureTypeAssetDatabase;
      final rows = await db.rawQuery(
          'SELECT Id, Type FROM "RstFailureType" '
              'WHERE IFNULL(IsActive, 1) <> 0 ORDER BY IFNULL(OrderId, 9999), Id');
      return [
        for (final r in rows)
          if ((r['Type']?.toString() ?? '').trim().isNotEmpty)
            {'id': r['Id'], 'name': r['Type'].toString().trim()}
      ];
    } catch (e) {
      debugPrint('getRstFailureTypeOptions error: $e');
      return [];
    }
  }

  /// Nature of Work rows with the failure type each belongs to
  /// (natureOfWork.db: NatureWorkID, WorkName, NotificationTypeId).
  Future<List<Map<String, dynamic>>> getNatureOfWorkRows() async {
    try {
      final db = await natureOfWorkDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final rows = await db.rawQuery(
          'SELECT NatureWorkID, WorkName, NotificationTypeId FROM "$t" '
              'WHERE IFNULL(Status, 1) <> 0 ORDER BY CAST(IFNULL(OrderId, 9999) AS INTEGER), NatureWorkID');
      return [
        for (final r in rows)
          if ((r['WorkName']?.toString() ?? '').trim().isNotEmpty)
            {
              'id': r['NatureWorkID'],
              'name': r['WorkName'].toString().trim(),
              'typeId': r['NotificationTypeId'],
            }
      ];
    } catch (e) {
      debugPrint('getNatureOfWorkRows error: $e');
      return [];
    }
  }

  Future<Database> get rstFailureTypeDatabase async {
    if (_rstFailureTypeDatabase != null) return _rstFailureTypeDatabase!;
    _rstFailureTypeDatabase = await _openAssetDatabase('rstFailureType_data.db', (targetPath) async {
      try {
        final byteData = await rootBundle.load('assets/RstFailureType.db');
        final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
        await File(targetPath).writeAsBytes(bytes, flush: true);
      } catch (e) {
        debugPrint('rstFailureTypeDatabase: could not copy RstFailureType.db: $e');
      }
    });
    return _rstFailureTypeDatabase!;
  }

  Future<Database> get failureCategoryTypeDatabase async {
    if (_failureCategoryTypeDatabase != null) return _failureCategoryTypeDatabase!;
    _failureCategoryTypeDatabase = await _openAssetDatabase('failure_categorytype_data.db', _copyFailureCategoryTypeDatabaseFromAssets);
    return _failureCategoryTypeDatabase!;
  }

  Future<Database> _initDatabase() async {
    String path = join(await getDatabasesPath(), 'master_data.db');

    return await openDatabase(
      path,
      version: 27,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }



  Future<void> _copyDeptDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/dept.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyDeptDatabaseFromAssets: Successfully copied dept.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyDeptDatabaseFromAssets: Tables in dept.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyDeptDatabaseFromAssets: Error copying dept.db: $e");
    }
  }

  Future<void> _copyFunLocDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/fun_loc.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyFunLocDatabaseFromAssets: Successfully copied fun_loc.db from assets");
    } catch (e) {
      debugPrint("_copyFunLocDatabaseFromAssets: Error copying fun_loc.db: $e");
    }
  }

  Future<void> _copyEquipmentDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/equipment.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyEquipmentDatabaseFromAssets: Successfully copied equipment.db from asets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyEquipmentDatabaseFromAssets: Tables in equipment.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyEquipmentDatabaseFromAssets: Error copying equipment.db: $e");
    }
  }

  Future<void> _copyLocationDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/location.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyLocationDatabaseFromAssets: Successfully copied location.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyLocationDatabaseFromAssets: Tables in location.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyLocationDatabaseFromAssets: Error copying location.db: $e");
    }
  }

  Future<void> _copyMeasurementDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/measurementPointMaster.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyMeasurementDatabaseFromAssets: Successfully copied measurementPointMaster.db from assets");
    } catch (e) {
      debugPrint("_copyMeasurementDatabaseFromAssets: Error copying measurementPointMaster.db: $e");
    }
  }

  Future<void> _copyNotificationTypeDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/notificationType.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyNotificationTypeDatabaseFromAssets: Successfully copied notificationType.db from assets");
    } catch (e) {
      debugPrint("_copyNotificationTypeDatabaseFromAssets: Error copying notificationType.db: $e");
    }
  }

  Future<void> _copyRootCauseDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/rootCause.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyRootCauseDatabaseFromAssets: Successfully copied rootCause.db from assets");
    } catch (e) {
      debugPrint("_copyRootCauseDatabaseFromAssets: Error copying rootCause.db: $e");
    }
  }

  Future<void> _copyActionTakenDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/actiontaken.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyActionTakenDatabaseFromAssets: Successfully copied actiontaken.db from assets");
    } catch (e) {
      debugPrint("_copyActionTakenDatabaseFromAssets: Error copying actiontaken.db: $e");
    }
  }

  Future<void> _copyCauseOfFailureDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/causeOfFailure.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyCauseOfFailureDatabaseFromAssets: Successfully copied causeOfFailure.db from assets");
    } catch (e) {
      debugPrint("_copyCauseOfFailureDatabaseFromAssets: Error copying causeOfFailure.db: $e");
    }
  }

  Future<void> _copyRcaFailureCategoryDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/rca_failurecategory.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyRcaFailureCategoryDatabaseFromAssets: Successfully copied rca_failurecategory.db from assets");
    } catch (e) {
      debugPrint("_copyRcaFailureCategoryDatabaseFromAssets: Error copying rca_failurecategory.db: $e");
    }
  }

  Future<void> _copyPriorityDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/priority.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyPriorityDatabaseFromAssets: Successfully copied priority.db from assets");
    } catch (e) {
      debugPrint("_copyPriorityDatabaseFromAssets: Error copying priority.db: $e");
    }
  }

  Future<void> _copyUserDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/UserMaster.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyUserDatabaseFromAssets: Successfully copied UserMaster.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyUserDatabaseFromAssets: Tables in UserMaster.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyUserDatabaseFromAssets: Error copying UserMaster.db: $e");
    }
  }

  Future<void> _copyCorrFailureTypeDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/CorrfailureCategory.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyCorrFailureTypeDatabaseFromAssets: Successfully copied CorrfailureCategory.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyCorrFailureTypeDatabaseFromAssets: Tables in CorrfailureCategory.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyCorrFailureTypeDatabaseFromAssets: Error copying CorrfailureCategory.db: $e");
    }
  }

  Future<void> _copyUserStatusDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/userStatus.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyUserStatusDatabaseFromAssets: Successfully copied userStatus.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyUserStatusDatabaseFromAssets: Tables in userStatus.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyUserStatusDatabaseFromAssets: Error copying userStatus.db: $e");
    }
  }

  Future<void> _copyMaterialMasterDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/materialMaster.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyMaterialMasterDatabaseFromAssets: Successfully copied materialMaster.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyMaterialMasterDatabaseFromAssets: Tables in materialMaster.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyMaterialMasterDatabaseFromAssets: Error copying materialMaster.db: $e");
    }
  }

  Future<void> _copyRstObjectPartDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/objectPart.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyRstObjectPartDatabaseFromAssets: Successfully copied objectPart.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyRstObjectPartDatabaseFromAssets: Tables in objectPart.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyRstObjectPartDatabaseFromAssets: Error copying objectPart.db: $e");
    }
  }

  Future<void> _copyRstFaultMasterDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/faultMaster.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyRstFaultMasterDatabaseFromAssets: Successfully copied faultMaster.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyRstFaultMasterDatabaseFromAssets: Tables in faultMaster.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyRstFaultMasterDatabaseFromAssets: Error copying faultMaster.db: $e");
    }
  }

  Future<void> _copyRstOldRootCauseDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/OldRootCause.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyRstOldRootCauseDatabaseFromAssets: Successfully copied OldRootCause.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyRstOldRootCauseDatabaseFromAssets: Tables in OldRootCause.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyRstOldRootCauseDatabaseFromAssets: Error copying OldRootCause.db: $e");
    }
  }

  Future<void> _copyRstStoreLocationDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/StoreLocation.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyRstStoreLocationDatabaseFromAssets: Successfully copied StoreLocation.db from assets");

      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyRstStoreLocationDatabaseFromAssets: Tables in StoreLocation.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyRstStoreLocationDatabaseFromAssets: Error copying StoreLocation.db: $e");
    }
  }

  Future<void> _copyFailureCategoryDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/failure_categorytype.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyFailureCategoryDatabaseFromAssets: Successfully copied failure_categorytype.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyFailureCategoryDatabaseFromAssets: Tables in failure_categorytype.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyFailureCategoryDatabaseFromAssets: Error copying failure_categorytype.db: $e");
    }
  }

  Future<void> _copyReasonForDelayDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/reasonForDelay.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyReasonForDelayDatabaseFromAssets: Successfully copied reasonForDelay.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyReasonForDelayDatabaseFromAssets: Tables in reasonForDelay.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyReasonForDelayDatabaseFromAssets: Error copying reasonForDelay.db: $e");
    }
  }

  Future<void> _copyNatureOfWorkDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/natureOfWork.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyNatureOfWorkDatabaseFromAssets: Successfully copied natureOfWork.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyNatureOfWorkDatabaseFromAssets: Tables in natureOfWork.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyNatureOfWorkDatabaseFromAssets: Error copying natureOfWork.db: $e");
    }
  }

  Future<void> _copyFailureCategoryTypeDatabaseFromAssets(String targetPath) async {
    try {
      final byteData = await rootBundle.load('assets/failure_categorytype.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      await File(targetPath).writeAsBytes(bytes, flush: true);
      debugPrint("_copyFailureCategoryTypeDatabaseFromAssets: Successfully copied failure_categorytype.db from assets");

      // Print table structure
      final db = await openDatabase(targetPath);
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("_copyFailureCategoryTypeDatabaseFromAssets: Tables in failure_categorytype.db: ${tables.map((t) => t['name']).toList()}");
      await db.close();
    } catch (e) {
      debugPrint("_copyFailureCategoryTypeDatabaseFromAssets: Error copying failure_categorytype.db: $e");
    }
  }




  /// Force re-import all databases from assets
  Future<void> forceImportFromAssets() async {
    try {
      // Close all existing database connections
      if (_database != null) {
        await _database!.close();
        _database = null;
      }
      if (_deptDatabase != null) {
        await _deptDatabase!.close();
        _deptDatabase = null;
      }
      if (_funLocDatabase != null) {
        await _funLocDatabase!.close();
        _funLocDatabase = null;
      }
      if (_equipmentDatabase != null) {
        await _equipmentDatabase!.close();
        _equipmentDatabase = null;
      }
      if (_locationDatabase != null) {
        await _locationDatabase!.close();
        _locationDatabase = null;
      }
      if (_measurementDatabase != null) {
        await _measurementDatabase!.close();
        _measurementDatabase = null;
      }
      if (_priorityDatabase != null) {
        await _priorityDatabase!.close();
        _priorityDatabase = null;
      }
      if (_userDatabase != null) {
        await _userDatabase!.close();
        _userDatabase = null;
      }
      if (_reasonForDelayDatabase != null) {
        await _reasonForDelayDatabase!.close();
        _reasonForDelayDatabase = null;
      }
      if (_natureOfWorkDatabase != null) {
        await _natureOfWorkDatabase!.close();
        _natureOfWorkDatabase = null;
      }
      if (_rstFailureTypeDatabase != null) {
        await _rstFailureTypeDatabase!.close();
        _rstFailureTypeDatabase = null;
      }
      if (_failureCategoryTypeDatabase != null) {
        await _failureCategoryTypeDatabase!.close();
        _failureCategoryTypeDatabase = null;
      }

      final deptPath = join(await getDatabasesPath(), 'dept_data.db');
      final deptFile = File(deptPath);
      if (await deptFile.exists()) {
        await deptFile.delete();
      }
      await _copyDeptDatabaseFromAssets(deptPath);

      final funLocPath = join(await getDatabasesPath(), 'fun_loc_data.db');
      final funLocFile = File(funLocPath);
      if (await funLocFile.exists()) {
        await funLocFile.delete();
      }
      await _copyFunLocDatabaseFromAssets(funLocPath);

      final equipPath = join(await getDatabasesPath(), 'equipment_data.db');
      final equipFile = File(equipPath);
      if (await equipFile.exists()) {
        await equipFile.delete();
      }
      await _copyEquipmentDatabaseFromAssets(equipPath);

      final locPath = join(await getDatabasesPath(), 'location_data.db');
      final locFile = File(locPath);
      if (await locFile.exists()) {
        await locFile.delete();
      }
      await _copyLocationDatabaseFromAssets(locPath);

      final measPath = join(await getDatabasesPath(), 'measurement_data.db');
      final measFile = File(measPath);
      if (await measFile.exists()) {
        await measFile.delete();
      }
      await _copyMeasurementDatabaseFromAssets(measPath);

      final priPath = join(await getDatabasesPath(), 'priority_data.db');
      final priFile = File(priPath);
      if (await priFile.exists()) {
        await priFile.delete();
      }
      await _copyPriorityDatabaseFromAssets(priPath);

      final userPath = join(await getDatabasesPath(), 'user_data.db');
      final userFile = File(userPath);
      if (await userFile.exists()) {
        await userFile.delete();
      }
      await _copyUserDatabaseFromAssets(userPath);

      final reasonForDelayPath = join(await getDatabasesPath(), 'reasonForDelay_data.db');
      final reasonForDelayFile = File(reasonForDelayPath);
      if (await reasonForDelayFile.exists()) {
        await reasonForDelayFile.delete();
      }
      await _copyReasonForDelayDatabaseFromAssets(reasonForDelayPath);

      final natureOfWorkPath = join(await getDatabasesPath(), 'natureOfWork_data.db');
      final natureOfWorkFile = File(natureOfWorkPath);
      if (await natureOfWorkFile.exists()) {
        await natureOfWorkFile.delete();
      }
      await _copyNatureOfWorkDatabaseFromAssets(natureOfWorkPath);

      final failureCategoryTypePath = join(await getDatabasesPath(), 'failure_categorytype_data.db');
      final failureCategoryTypeFile = File(failureCategoryTypePath);
      if (await failureCategoryTypeFile.exists()) {
        await failureCategoryTypeFile.delete();
      }
      await _copyFailureCategoryTypeDatabaseFromAssets(failureCategoryTypePath);

      debugPrint("forceImportFromAssets: All databases successfully re-imported from assets");
    } catch (e) {
      debugPrint("forceImportFromAssets: Error: $e");
    }
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    debugPrint("_onUpgrade: oldVersion=$oldVersion, newVersion=$newVersion");
    if (oldVersion < 2) {
      await _createLookupTables(db);
    }
    if (oldVersion < 5) {
      await db.execute('''
      CREATE TABLE IF NOT EXISTS Departments (
        deptId INTEGER PRIMARY KEY,
        deptName TEXT,
        workCenter TEXT
      )
    ''');
    }
    if (oldVersion < 6) {
      await _createRstTables(db);
    }
    if (oldVersion < 7) {
      // Ensure workCenter column exists even if Departments was created
      // earlier without it (or got corrupted to `deptCode` by the old bug).
      await _ensureDepartmentsSchema(db);
    }
    if (oldVersion < 8) {
      await _createFailureTables(db);
    }
    if (oldVersion < 9) {
      // Add createdDate column to FailureList
      try {
        await db.execute('ALTER TABLE FailureList ADD COLUMN createdDate TEXT');
      } catch (e) {
        debugPrint("Error adding createdDate column: $e");
      }
    }
    if (oldVersion < 10) {
      // Add new RCA-related tables
      debugPrint("_onUpgrade: Creating failure tables for version 10");
      await _createFailureTables(db);
    }
    if (oldVersion < 11) {
      // Add causeId column to RootCauses table
      try {
        await db.execute('ALTER TABLE RootCauses ADD COLUMN causeId INTEGER');
        debugPrint("_onUpgrade: Added causeId column to RootCauses table");
      } catch (e) {
        debugPrint("_onUpgrade: Error adding causeId column to RootCauses: $e");
      }
    }
    if (oldVersion < 12) {
      // Add systemGroup, actionCode, actionDescr columns to ActionTakens table
      try {
        await db.execute('ALTER TABLE ActionTakens ADD COLUMN systemGroup TEXT');
        await db.execute('ALTER TABLE ActionTakens ADD COLUMN actionCode TEXT');
        await db.execute('ALTER TABLE ActionTakens ADD COLUMN actionDescr TEXT');
        debugPrint("_onUpgrade: Added systemGroup, actionCode, actionDescr columns to ActionTakens table");
      } catch (e) {
        debugPrint("_onUpgrade: Error adding columns to ActionTakens: $e");
      }
    }
    if (oldVersion < 13) {
      // Add workCenter, businessArea columns to CauseOfFailures table
      try {
        await db.execute('ALTER TABLE CauseOfFailures ADD COLUMN workCenter TEXT');
        await db.execute('ALTER TABLE CauseOfFailures ADD COLUMN businessArea TEXT');
        debugPrint("_onUpgrade: Added workCenter, businessArea columns to CauseOfFailures table");
      } catch (e) {
        debugPrint("_onUpgrade: Error adding columns to CauseOfFailures: $e");
      }
    }
    if (oldVersion < 14) {
      // Add failureCategoryId column to CauseOfFailures table
      try {
        await db.execute('ALTER TABLE CauseOfFailures ADD COLUMN failureCategoryId INTEGER');
        debugPrint("_onUpgrade: Added failureCategoryId column to CauseOfFailures table");
      } catch (e) {
        debugPrint("_onUpgrade: Error adding failureCategoryId column to CauseOfFailures: $e");
      }
    }
    if (oldVersion < 15) {
      // Recreate RCA tables with correct schema to match database structure
      debugPrint("_onUpgrade: Recreating RCA tables for version 15");

      // Drop old tables
      try {
        await db.execute('DROP TABLE IF EXISTS RootCauses');
        await db.execute('DROP TABLE IF EXISTS CauseOfFailures');
        await db.execute('DROP TABLE IF EXISTS RcaFailureCategories');
        debugPrint("_onUpgrade: Dropped old RCA tables");
      } catch (e) {
        debugPrint("_onUpgrade: Error dropping old RCA tables: $e");
      }

      // Recreate with new schema
      await _createFailureTables(db);
      debugPrint("_onUpgrade: Recreated RCA tables with new schema");
    }
    if (oldVersion < 16) {
      // Add missing columns to FunctionalLocations table
      debugPrint("_onUpgrade: Adding missing columns to FunctionalLocations for version 16");
      try {
        await db.execute('ALTER TABLE FunctionalLocations ADD COLUMN techObjectType TEXT');
        await db.execute('ALTER TABLE FunctionalLocations ADD COLUMN objectKey TEXT');
        await db.execute('ALTER TABLE FunctionalLocations ADD COLUMN subSystem TEXT');
        debugPrint("_onUpgrade: Added techObjectType, objectKey, subSystem columns to FunctionalLocations");
      } catch (e) {
        debugPrint("_onUpgrade: Error adding columns to FunctionalLocations: $e");
      }
    }
    if (oldVersion < 17) {
      // Ensure Stations table exists for offline station list support
      debugPrint("_onUpgrade: Ensuring Stations table exists for version 17");
      await _createLookupTables(db);
    }
    if (oldVersion < 18) {
      // Add new tables for ReasonForDelay, NatureOfWork, and FailureCategoryType
      debugPrint("_onUpgrade: Creating new tables for version 18");
      await db.execute('''
        CREATE TABLE IF NOT EXISTS ReasonForDelay (
          reasonId INTEGER PRIMARY KEY,
          reasonName TEXT,
          description TEXT,
          createdOn TEXT,
          updatedOn TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS NatureOfWork (
          natureOfWorkId INTEGER PRIMARY KEY,
          natureOfWorkName TEXT,
          description TEXT,
          createdOn TEXT,
          updatedOn TEXT
        )
      ''');
      await db.execute('''
        CREATE TABLE IF NOT EXISTS FailureCategoryType (
          failureCategoryTypeId INTEGER PRIMARY KEY,
          failureCategoryType TEXT,
          description TEXT,
          createdOn TEXT,
          updatedOn TEXT
        )
      ''');
    }
    if (oldVersion < 19) {
      // Station failure list cache (GetAllFailuresTransactionData)
      await _createFailureTables(db);
    }
    if (oldVersion < 26) {
      // OCC / FMC failure list, OCC lookups and the train set master
      await _createFailureTables(db);
    }
    if (oldVersion < 25) {
      // DepotMaster table (DCC depot picker)
      await _createFailureTables(db);
    }
    if (oldVersion < 24) {
      // DCC depot failure list
      await _createFailureTables(db);
    }
    if (oldVersion < 23) {
      // Junior Engineer joint inspection list
      await _createFailureTables(db);
    }
    if (oldVersion < 22) {
      // Why a queued Section Incharge action could not be sent
      try {
        await db.execute('ALTER TABLE SiFailureCache ADD COLUMN pendingError TEXT');
      } catch (e) {
        debugPrint("_onUpgrade: pendingError column: $e");
      }
    }
    if (oldVersion < 21) {
      // Junior Engineer failure cache
      await _createFailureTables(db);
    }
    if (oldVersion < 20) {
      // Section Incharge failure cache + send attempts of queued actions
      await _createFailureTables(db);
      try {
        await db.execute(
            'ALTER TABLE PendingFailureSubmissions ADD COLUMN attempts INTEGER DEFAULT 0');
      } catch (e) {
        debugPrint("_onUpgrade: attempts column: $e");
      }
    }

    if (oldVersion < 27) {
      // RST failure list (GetRstFailureTrasactionDetails)
      await _createFailureTables(db);
    }
  }

  Future<void> _ensureDepartmentsSchema(Database db) async {
    try {
      final cols = await db.rawQuery("PRAGMA table_info(Departments)");
      final hasWorkCenter = cols.any((c) => c['name'] == 'workCenter');
      if (!hasWorkCenter) {
        debugPrint("_ensureDepartmentsSchema: workCenter column missing, migrating...");
        await db.execute('DROP TABLE IF EXISTS Departments');
        await db.execute('''
        CREATE TABLE Departments (
          deptId INTEGER PRIMARY KEY,
          deptName TEXT,
          workCenter TEXT
        )
      ''');
      }
    } catch (e) {
      debugPrint("_ensureDepartmentsSchema error: $e");
    }
  }

  Future<void> debugDumpDepartments() async {
    final db = await database;
    final cols = await db.rawQuery("PRAGMA table_info(Departments)");
    debugPrint("Departments columns: ${cols.map((c) => c['name']).toList()}");
    final rows = await db.query('Departments', limit: 5);
    debugPrint("Sample rows: $rows");
  }

  Future<void> _createLookupTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS Priorities (
        priorityId INTEGER PRIMARY KEY,
        priorityDesc TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS FailureCategories (
        id INTEGER PRIMARY KEY,
        failureCategoryType TEXT,
        orderNo TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS MasterUsers (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        userId INTEGER,
        userName TEXT,
        deptId INTEGER,
        deptName TEXT,
        roleId INTEGER,
        roleDescr TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Departments (
        deptId INTEGER PRIMARY KEY,
        deptName TEXT,
        workCenter TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Stations (
        stationId INTEGER PRIMARY KEY,
        stationLabel TEXT,
        stationValue TEXT
      )
    ''');
  }

  Future<void> _createRstTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS RstFailureTypes (
        id INTEGER PRIMARY KEY,
        failureType TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS RstObjectParts (
        id INTEGER PRIMARY KEY,
        objectCodeDesc TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS RstMaterials (
        materialRowId INTEGER PRIMARY KEY,
        material TEXT,
        type TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS RstStorageLocations (
        value TEXT PRIMARY KEY,
        label TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS RstTrainStatuses (
        statusId INTEGER PRIMARY KEY,
        statusDescr TEXT
      )
    ''');
  }

  Future<void> _createFailureTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS SiFailureCache (
        notificationId INTEGER PRIMARY KEY,
        notificationCode TEXT,
        payload TEXT NOT NULL,
        pendingAction TEXT,
        pendingJson TEXT,
        lastSyncedAt TEXT,
        pendingError TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS DepotMaster (
        DepotId INTEGER PRIMARY KEY,
        BusinessArea INTEGER,
        DepotName TEXT,
        DepotCode TEXT,
        PlantId INTEGER,
        IsActive INTEGER
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS OccFailureCache (
        id INTEGER NOT NULL,
        listType TEXT NOT NULL,
        notificationCode TEXT,
        payload TEXT NOT NULL,
        pendingAction TEXT,
        pendingError TEXT,
        lastSyncedAt TEXT,
        PRIMARY KEY (id, listType)
      )
      ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS RstFailureCache (
        id INTEGER PRIMARY KEY,
        notificationCode TEXT,
        payload TEXT NOT NULL,
        pendingAction TEXT,
        pendingError TEXT,
        lastSyncedAt TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS OccLookupCache (
        cacheKey TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        savedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS TrainSetMaster (
        TrainSetId INTEGER PRIMARY KEY,
        TrainSetName TEXT,
        TrainSetCode TEXT,
        PlantId INTEGER,
        IsActive INTEGER
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS DepotFailureCache (
        id INTEGER PRIMARY KEY,
        notificationCode TEXT,
        depotId INTEGER,
        payload TEXT NOT NULL,
        lastSyncedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS JeJointCache (
        notificationId INTEGER PRIMARY KEY,
        notificationCode TEXT,
        payload TEXT NOT NULL,
        pendingAction TEXT,
        pendingJson TEXT,
        lastSyncedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS JeFailureCache (
        notificationId INTEGER PRIMARY KEY,
        notificationCode TEXT,
        payload TEXT NOT NULL,
        pendingAction TEXT,
        pendingJson TEXT,
        lastSyncedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS StationFailureCache (
        id INTEGER PRIMARY KEY,
        notificationCode TEXT,
        payload TEXT NOT NULL,
        lastSyncedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS FailureList (
        id INTEGER PRIMARY KEY,
        failureNo TEXT,
        notificationCode TEXT,
        jobCardId TEXT,
        failureDescription TEXT,
        functionLocationId INTEGER,
        equipmentId INTEGER,
        functionalLocation TEXT,
        equipmentDescription TEXT,
        statusName TEXT,
        statusDescription TEXT,
        failureOccuranceDateTime TEXT,
        assignedUserId INTEGER,
        occRequestStatus TEXT,
        otherRequestFrom TEXT,
        locationName TEXT,
        remarks TEXT,
        creationType TEXT,
        priority TEXT,
        departmentName TEXT,
        subLocation TEXT,
        trainId TEXT,
        system TEXT,
        actualFailureCompletedDateTime TEXT,
        isTripAffected INTEGER,
        tripDelayUpline INTEGER,
        tripDelayDownline INTEGER,
        tripCancel INTEGER,
        isTrainReplace INTEGER,
        trainReplace INTEGER,
        isTrainDeboarded INTEGER,
        trainDeboarded INTEGER,
        numberOfPassengerAffected INTEGER,
        isPassengerAffected INTEGER,
        trappedDuration INTEGER,
        rescusedDuration INTEGER,
        trainDelayInMin INTEGER,
        noOfTranWithdrawal INTEGER,
        failureReportedby TEXT,
        failureCategoryTypeText TEXT,
        failureRectificationDetails TEXT,
        carriedOutRemarks TEXT,
        departmentId_1 INTEGER,
        locationId INTEGER,
        funcationLocationId INTEGER,
        syncStatus TEXT DEFAULT 'online',
        lastSyncedAt TEXT,
        failureType TEXT,
        getImageBefor TEXT,
        createdDate TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS PendingFailureSubmissions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        payload TEXT NOT NULL,
        failureType TEXT,
        createdAt TEXT NOT NULL,
        synced INTEGER DEFAULT 0,
        syncError TEXT,
        attempts INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS NotificationTypes (
        id INTEGER PRIMARY KEY,
        notificationType TEXT,
        description TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS RootCauses (
        RootCauseId INTEGER PRIMARY KEY,
        RootCause TEXT,
        CauseOfFailureId INTEGER,
        FailureCategoryId INTEGER,
        Systems TEXT,
        WorkCenter TEXT,
        BusinessArea INTEGER,
        CreatedOn TEXT,
        CreatedBy INTEGER,
        IsActive INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS ActionTakens (
        id INTEGER PRIMARY KEY,
        actionTaken TEXT,
        description TEXT,
        systemGroup TEXT,
        actionCode TEXT,
        actionDescr TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS CauseOfFailures (
        CauseOfFailureId INTEGER PRIMARY KEY,
        Cause TEXT,
        FailureCategoryId INTEGER,
        Systems TEXT,
        WorkCenter TEXT,
        BusinessArea INTEGER,
        CreatedOn TEXT,
        CreatedBy INTEGER,
        IsActive INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS RcaFailureCategories (
        FailureCategoryId INTEGER PRIMARY KEY,
        Systems TEXT,
        FailureCategory TEXT,
        WorkCenter TEXT,
        BusinessArea INTEGER,
        CreatedOn TEXT,
        CreatedBy INTEGER,
        IsActive INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS MeasurementPoints (
        measId INTEGER PRIMARY KEY,
        measPoint TEXT,
        measPointDesc TEXT,
        measRangeUnit TEXT,
        internalCharNo TEXT,
        targetValue TEXT,
        objectNo TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS ReasonForDelay (
        reasonId INTEGER PRIMARY KEY,
        reasonName TEXT,
        description TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS NatureOfWork (
        natureOfWorkId INTEGER PRIMARY KEY,
        natureOfWorkName TEXT,
        description TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS FailureCategoryType (
        failureCategoryTypeId INTEGER PRIMARY KEY,
        failureCategoryType TEXT,
        description TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS SyncMeta (
        action TEXT PRIMARY KEY,
        lastCreatedOn TEXT,
        lastUpdatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Locations (
        locationTypeCode TEXT PRIMARY KEY,
        locationTypeId INTEGER,
        locationTypeName TEXT,
        locationName TEXT,
        plantId INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS FunctionalLocations (
        funcLocation TEXT PRIMARY KEY,
        funcLocId INTEGER,
        funcDescription TEXT,
        funcLocationName TEXT,
        location TEXT,
        planningPlant TEXT,
        workCenter TEXT,
        objectNumber TEXT,
        techObjectType TEXT,
        objectKey TEXT,
        subSystem TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS Equipments (
        equipId INTEGER PRIMARY KEY,
        equipNo TEXT,
        equipDesc TEXT,
        equipmentName TEXT,
        functionalLocation TEXT,
        location TEXT,
        planningPlant TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS MeasurementPoints (
        measId INTEGER PRIMARY KEY,
        measPoint TEXT,
        measPointDesc TEXT,
        measRangeUnit TEXT,
        internalCharNo TEXT,
        targetValue TEXT,
        objectNo TEXT,
        createdOn TEXT,
        updatedOn TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS FailureList (
        id INTEGER PRIMARY KEY,
        failureNo TEXT,
        notificationCode TEXT,
        jobCardId TEXT,
        failureDescription TEXT,
        functionLocationId INTEGER,
        equipmentId INTEGER,
        functionalLocation TEXT,
        equipmentDescription TEXT,
        statusName TEXT,
        statusDescription TEXT,
        failureOccuranceDateTime TEXT,
        assignedUserId INTEGER,
        occRequestStatus TEXT,
        otherRequestFrom TEXT,
        locationName TEXT,
        remarks TEXT,
        creationType TEXT,
        priority TEXT,
        departmentName TEXT,
        subLocation TEXT,
        trainId TEXT,
        system TEXT,
        actualFailureCompletedDateTime TEXT,
        isTripAffected INTEGER,
        tripDelayUpline INTEGER,
        tripDelayDownline INTEGER,
        tripCancel INTEGER,
        isTrainReplace INTEGER,
        trainReplace INTEGER,
        isTrainDeboarded INTEGER,
        trainDeboarded INTEGER,
        numberOfPassengerAffected INTEGER,
        isPassengerAffected INTEGER,
        trappedDuration INTEGER,
        rescusedDuration INTEGER,
        trainDelayInMin INTEGER,
        noOfTranWithdrawal INTEGER,
        failureReportedby TEXT,
        failureCategoryTypeText TEXT,
        failureRectificationDetails TEXT,
        carriedOutRemarks TEXT,
        departmentId_1 INTEGER,
        locationId INTEGER,
        funcationLocationId INTEGER,
        syncStatus TEXT DEFAULT 'online',
        lastSyncedAt TEXT,
        failureType TEXT,
        getImageBefor TEXT,
        createdDate TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS PendingFailureSubmissions (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        payload TEXT NOT NULL,
        failureType TEXT,
        createdAt TEXT NOT NULL,
        synced INTEGER DEFAULT 0,
        syncError TEXT,
        attempts INTEGER DEFAULT 0
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS AppSettings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    await _createLookupTables(db);
    await _createRstTables(db);
  }

  Future<void> clearAssetTables() async {
    final db = await database;
    await db.delete('Locations');
    await db.delete('FunctionalLocations');
    await db.delete('Equipments');
    await db.delete('MeasurementPoints');
    await db.delete('SyncMeta');
    debugPrint('clearAssetTables: Successfully cleared Locations, FunctionalLocations, Equipments, MeasurementPoints, and SyncMeta.');
  }

  // Insert Operations
  Future<void> insertLocations(List<LocationModel> locations) async {
    final db = await database;
    await db.delete('Locations');
    Batch batch = db.batch();
    for (var loc in locations) {
      batch.insert('Locations', loc.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertFunctionalLocations(List<FunctionalLocationModel> funcLocs) async {
    final db = await database;
    Batch batch = db.batch();
    for (var loc in funcLocs) {
      batch.insert('FunctionalLocations', loc.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertEquipments(List<EquipmentModel> equips) async {
    final db = await database;
    Batch batch = db.batch();
    for (var eq in equips) {
      batch.insert('Equipments', eq.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertMeasurementPoints(List<MeasurementPointModel> points) async {
    final db = await database;
    try {
      await db.delete('MeasurementPoints');
    } catch (e) {
      debugPrint("insertMeasurementPoints: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    Batch batch = db.batch();
    for (var pt in points) {
      batch.insert('MeasurementPoints', pt.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertMeasurementPoints: Inserted ${points.length} measurement points");
  }

  // Fetch Operations
  Future<List<LocationModel>> getLocations() async {
    try {
      final db = await locationDatabase;
      debugPrint("getLocations: Opening location database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getLocations: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Use locationMaster table from asset database
      String query = 'SELECT * FROM locationMaster';
      final results = await db.rawQuery(query);
      debugPrint("getLocations: Found ${results.length} locations");
      if (results.isNotEmpty) {
        debugPrint("getLocations: First row columns: ${results.first.keys.toList()}");
        debugPrint("getLocations: First location: ${results.first}");
      }
      return results.map((e) => LocationModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint("getLocations error: $e");
      return [];
    }
  }

  Future<List<FunctionalLocationModel>> getFunctionalLocations() async {
    // Always use fun_loc database for functional locations
    return await getFunctionalLocationsFromFunLoc();
  }

  Future<List<FunctionalLocationModel>> getFunctionalLocationsFromFunLoc() async {
    try {
      final funLocDb = await funLocDatabase;
      const batchSize = 1000;
      final List<FunctionalLocationModel> allResults = [];

      // First, get the actual table names from the database
      final tables = await funLocDb.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"
      );
      debugPrint("getFunctionalLocationsFromFunLoc: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Filter out system tables
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) {
        debugPrint("getFunctionalLocationsFromFunLoc: No tables found in fun_loc database");
        return [];
      }

      // Try each table
      for (var tableName in tableNames) {
        try {
          debugPrint("getFunctionalLocationsFromFunLoc: Trying table '$tableName'");

          // Use the exact table name with quotes to handle spaces and special characters
          String baseQuery = 'SELECT * FROM "$tableName"';
          int offset = 0;

          while (true) {
            final results = await funLocDb.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset');
            if (results.isEmpty) break;

            debugPrint("getFunctionalLocationsFromFunLoc: Found ${results.length} rows in '$tableName'");

            // Map the results to FunctionalLocationModel
            for (var row in results) {
              try {
                // Print first row to debug column names
                if (allResults.isEmpty) {
                  debugPrint("getFunctionalLocationsFromFunLoc: First row columns: ${row.keys.toList()}");
                  debugPrint("getFunctionalLocationsFromFunLoc: First row data: $row");
                }
                final model = FunctionalLocationModel.fromJson(row);
                allResults.add(model);
              } catch (e) {
                debugPrint("getFunctionalLocationsFromFunLoc: Error mapping row: $e");
              }
            }

            if (results.length < batchSize) break;
            offset += batchSize;
          }

          if (allResults.isNotEmpty) {
            debugPrint("getFunctionalLocationsFromFunLoc: Successfully loaded ${allResults.length} functional locations from table '$tableName'");
            break;
          }
        } catch (e) {
          debugPrint("getFunctionalLocationsFromFunLoc: Error querying table '$tableName': $e");
          continue;
        }
      }

      return allResults;
    } catch (e) {
      debugPrint("getFunctionalLocationsFromFunLoc: Error: $e");
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getFilteredFunctionalLocations({String? locationCode, String? workCenter, String? searchTerm, int limit = 100, int offset = 0}) async {
    final db = await database;
    String query = 'SELECT funcLocation, funcLocId, funcLocationName, funcDescription, location, objectNumber, workCenter, planningPlant FROM FunctionalLocations WHERE 1=1';
    List<dynamic> args = [];
    if (locationCode != null && locationCode.isNotEmpty) {
      query += ' AND UPPER(location) = ?';
      args.add(locationCode.toUpperCase());
    }
    if (workCenter != null && workCenter.isNotEmpty) {
      query += ' AND UPPER(workCenter) = ?';
      args.add(workCenter.toUpperCase());
    }
    if (searchTerm != null && searchTerm.isNotEmpty) {
      query += ' AND (UPPER(funcLocation) LIKE ? OR UPPER(funcLocationName) LIKE ? OR UPPER(funcDescription) LIKE ?)';
      final searchPattern = '%${searchTerm.toUpperCase()}%';
      args.addAll([searchPattern, searchPattern, searchPattern]);
    }

    query += ' LIMIT ? OFFSET ?';
    args.addAll([limit, offset]);

    final results = await db.rawQuery(query, args);
    return results;
  }

  Future<Map<String, dynamic>?> getFunctionalLocationById(int funcLocId) async {
    final db = await funLocDatabase;
    try {
      // Find the first user table dynamically
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => !name.startsWith('sqlite_') && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) {
        debugPrint("getFunctionalLocationById: No tables found in fun_loc database");
        return null;
      }

      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery(
          'SELECT * FROM $escapedTableName WHERE FuncLocId = ? LIMIT 1',
          [funcLocId]
      );

      if (results.isNotEmpty) {
        return results.first;
      }
      return null;
    } catch (e) {
      debugPrint('getFunctionalLocationById error: $e');
      return null;
    }
  }

  Future<List<EquipmentModel>> getEquipments() async {
    try {
      final db = await equipmentDatabase;
      debugPrint("getEquipments: Opening equipment database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getEquipments: Available tables: ${tables.map((t) => t['name']).toList()}");

      const batchSize = 1000;
      // Use equipmentMaster table from asset database
      String baseQuery = 'SELECT * FROM equipmentMaster';
      List<dynamic> baseArgs = [];
      final List<Map<String, dynamic>> allRawResults = [];
      int offset = 0;
      while (true) {
        final results = await db.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset', baseArgs);
        if (results.isEmpty) break;
        allRawResults.addAll(results);
        if (results.length < batchSize) break;
        offset += batchSize;
      }

      debugPrint("getEquipments: Found ${allRawResults.length} equipments");
      if (allRawResults.isNotEmpty) {
        debugPrint("getEquipments: First row columns: ${allRawResults.first.keys.toList()}");
        debugPrint("getEquipments: First row data: ${allRawResults.first}");
      }

      // Map column names to match model expectations
      final List<EquipmentModel> allResults = allRawResults.map((row) {
        return EquipmentModel.fromJson({
          'equipId': row['EquipId'] ?? row['equipId'],
          'equipNo': row['EquipNo']?.toString() ?? row['equipNo']?.toString() ?? '',
          'equipDesc': row['EquipDesc']?.toString() ?? row['equipDesc']?.toString() ?? '',
          'equipmentName': row['EquipmentName']?.toString() ?? row['equipmentName']?.toString() ?? '',
          'functionalLocation': row['FunctionalLocation']?.toString() ?? row['functionalLocation']?.toString() ?? '',
          'location': row['Location']?.toString() ?? row['location']?.toString() ?? '',
          'planningPlant': row['PlanningPlant']?.toString() ?? row['planningPlant']?.toString() ?? '',
        });
      }).toList();

      if (allResults.isNotEmpty) {
        debugPrint("getEquipments: First mapped equipment: ${allResults.first.toJson()}");
      }

      return allResults;
    } catch (e) {
      debugPrint("getEquipments error: $e");
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getFilteredEquipments({String? locationCode, String? funcLocCode, String? searchTerm, int limit = 100, int offset = 0}) async {
    final db = await database;
    String query = 'SELECT equipId, equipmentName, functionalLocation, location, equipNo, equipDesc, planningPlant FROM Equipments WHERE 1=1';
    List<dynamic> args = [];
    if (locationCode != null && locationCode.isNotEmpty) {
      query += ' AND UPPER(location) = ?';
      args.add(locationCode.toUpperCase());
    }
    if (funcLocCode != null && funcLocCode.isNotEmpty) {
      query += ' AND UPPER(functionalLocation) = ?';
      args.add(funcLocCode.toUpperCase());
    }
    if (searchTerm != null && searchTerm.isNotEmpty) {
      query += ' AND (UPPER(equipNo) LIKE ? OR UPPER(equipDesc) LIKE ? OR UPPER(equipmentName) LIKE ?)';
      final searchPattern = '%${searchTerm.toUpperCase()}%';
      args.addAll([searchPattern, searchPattern, searchPattern]);
    }

    query += ' LIMIT ? OFFSET ?';
    args.addAll([limit, offset]);

    final results = await db.rawQuery(query, args);
    return results;
  }

  /// Measurement points of a functional location: the object number of the
  /// functional location (fun_loc ObjectNumber) is matched with the ObjectNo of
  /// the measurement point master - the copy kept by the master data sync and
  /// the bundled measurementPointMaster.db. Works offline.
  Future<List<Map<String, dynamic>>> getMeasurementPointsForFunctionalLocation(
      int funcLocId) async {
    try {
      final fl = await funLocDatabase;
      final t = await _firstUserTable(fl);
      if (t == null) return [];
      final rows = await fl.rawQuery(
          'SELECT ObjectNumber, ObjectKey FROM "$t" WHERE FuncLocId = ? LIMIT 1',
          [funcLocId]);
      if (rows.isEmpty) return [];
      final candidates = <String>{
        for (final k in ['ObjectNumber', 'ObjectKey'])
          if ('${rows.first[k] ?? ''}'.trim().isNotEmpty &&
              '${rows.first[k]}'.trim().toUpperCase() != 'NULL')
            '${rows.first[k]}'.trim(),
      };
      final byId = <String, Map<String, dynamic>>{};
      for (final objectNo in candidates) {
        final found = <MeasurementPointModel>[
          ...await getMeasurementPointsFromLocal(objectNumber: objectNo),
          ...await getMeasurementPointsFromAssetsFiltered(objectNo),
        ];
        for (final m in found) {
          final key = '${m.measId ?? m.measPoint}';
          byId.putIfAbsent(key, () => {
                'measId': m.measId,
                'measPoint': m.measPoint,
                'measPointDesc': m.measPointDesc,
                'measRangeUnit': m.measRangeUnit,
              });
        }
        if (byId.isNotEmpty) break; // the object number matched
      }
      final out = byId.values.toList()
        ..sort((a, b) => '${a['measPoint']}'.compareTo('${b['measPoint']}'));
      return out;
    } catch (e) {
      debugPrint('getMeasurementPointsForFunctionalLocation error: $e');
      return [];
    }
  }

  Future<List<MeasurementPointModel>> getMeasurementPoints() async {
    try {
      final db = await measurementDatabase;
      debugPrint("getMeasurementPoints: Opening measurement database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getMeasurementPoints: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Check table schema
      final tableInfo = await db.rawQuery("PRAGMA table_info(measurementPointMaster)");
      debugPrint("getMeasurementPoints: measurementPointMaster columns: ${tableInfo.map((t) => t['name']).toList()}");

      const batchSize = 1000;
      // Use measurementPointMaster table from asset database
      String baseQuery = 'SELECT * FROM measurementPointMaster';
      List<dynamic> baseArgs = [];
      final List<MeasurementPointModel> allResults = [];
      int offset = 0;
      while (true) {
        final results = await db.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset', baseArgs);
        if (results.isEmpty) break;
        if (results.isNotEmpty && allResults.isEmpty) {
          debugPrint("getMeasurementPoints: First row columns: ${results.first.keys.toList()}");
          debugPrint("getMeasurementPoints: First row data: ${results.first}");
        }
        allResults.addAll(results.map((e) => MeasurementPointModel.fromJson(e)));
        if (results.length < batchSize) break;
        offset += batchSize;
      }
      debugPrint("getMeasurementPoints: Found ${allResults.length} measurement points");
      if (allResults.isNotEmpty) {
        debugPrint("getMeasurementPoints: First measurement point: ${allResults.first.toJson()}");
        debugPrint("getMeasurementPoints: Sample objectNo values from assets: ${allResults.take(5).map((e) => e.objectNo).toList()}");
      }
      return allResults;
    } catch (e) {
      debugPrint("getMeasurementPoints error: $e");
      return [];
    }
  }

  Future<List<MeasurementPointModel>> getMeasurementPointsFromAssetsFiltered(String objectNumber) async {
    try {
      final db = await measurementDatabase;
      debugPrint("getMeasurementPointsFromAssetsFiltered: Querying assets database with filter: $objectNumber");

      // Check table schema
      final tableInfo = await db.rawQuery("PRAGMA table_info(measurementPointMaster)");
      debugPrint("getMeasurementPointsFromAssetsFiltered: measurementPointMaster columns: ${tableInfo.map((t) => t['name']).toList()}");

      // First, show sample ObjectNo values to understand the data
      final sampleResults = await db.rawQuery('SELECT ObjectNo FROM measurementPointMaster LIMIT 10');
      debugPrint("getMeasurementPointsFromAssetsFiltered: Sample ObjectNo values in assets: ${sampleResults.map((e) => e['ObjectNo']).toList()}");

      // Query with ObjectNo filter - try both ObjectNo and objectNo column names
      String query = 'SELECT * FROM measurementPointMaster WHERE ObjectNo = ?';
      List<dynamic> args = [objectNumber];

      final results = await db.rawQuery(query, args);
      debugPrint("getMeasurementPointsFromAssetsFiltered: Found ${results.length} measurement points from assets");

      if (results.isEmpty) {
        // Try with lowercase objectNo
        query = 'SELECT * FROM measurementPointMaster WHERE objectNo = ?';
        final results2 = await db.rawQuery(query, args);
        debugPrint("getMeasurementPointsFromAssetsFiltered: Found ${results2.length} measurement points with lowercase objectNo");
        if (results2.isNotEmpty) {
          debugPrint("getMeasurementPointsFromAssetsFiltered: First row data: ${results2.first}");
          return results2.map((e) => MeasurementPointModel.fromJson(e)).toList();
        }
      } else {
        debugPrint("getMeasurementPointsFromAssetsFiltered: First row data: ${results.first}");
      }

      return results.map((e) => MeasurementPointModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint("getMeasurementPointsFromAssetsFiltered error: $e");
      return [];
    }
  }

  Future<List<MeasurementPointModel>> getMeasurementPointsFromLocal({String? objectNumber}) async {
    try {
      final db = await database;
      debugPrint("getMeasurementPointsFromLocal: Opening local database${objectNumber != null ? ' with filter: $objectNumber' : ''}");

      // Check table schema
      final tableInfo = await db.rawQuery("PRAGMA table_info(MeasurementPoints)");
      debugPrint("getMeasurementPointsFromLocal: MeasurementPoints columns: ${tableInfo.map((t) => t['name']).toList()}");

      String query = 'SELECT * FROM MeasurementPoints';
      List<dynamic> args = [];

      // If objectNumber is provided, filter directly in SQL
      if (objectNumber != null && objectNumber.isNotEmpty) {
        query += ' WHERE ObjectNo = ?';
        args.add(objectNumber);
      }

      final results = await db.rawQuery(query, args);
      debugPrint("getMeasurementPointsFromLocal: Found ${results.length} measurement points from local DB");
      if (results.isNotEmpty) {
        debugPrint("getMeasurementPointsFromLocal: First row columns: ${results.first.keys.toList()}");
        debugPrint("getMeasurementPointsFromLocal: First row data: ${results.first}");
        if (objectNumber == null) {
          debugPrint("getMeasurementPointsFromLocal: Sample objectNo values: ${results.take(5).map((e) => e['ObjectNo']).toList()}");
        }
      } else {
        // If no results with filter, show sample data to understand the values
        if (objectNumber != null) {
          final sampleResults = await db.rawQuery('SELECT ObjectNo FROM MeasurementPoints LIMIT 5');
          debugPrint("getMeasurementPointsFromLocal: No match for '$objectNumber'. Sample ObjectNo values in DB: ${sampleResults.map((e) => e['ObjectNo']).toList()}");
        }
      }

      return results.map((e) => MeasurementPointModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint("getMeasurementPointsFromLocal error: $e");
      return [];
    }
  }

  Future<List<NotificationTypeModel>> getNotificationTypes() async {
    try {
      final db = await notificationTypeDatabase;
      final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT IN ('android_metadata','sqlite_sequence')");
      if (tables.isEmpty) return [];
      final tableName = tables.first['name'] as String; // "notificationType (1)"

      const batchSize = 1000;
      final List<NotificationTypeModel> allResults = [];
      int offset = 0;
      while (true) {
        // quotes are required because the name contains a space and parentheses
        final results = await db.rawQuery(
            'SELECT * FROM "$tableName" LIMIT $batchSize OFFSET $offset');
        if (results.isEmpty) break;
        if (offset == 0) debugPrint('getNotificationTypes: columns ${results.first.keys.toList()}');
        allResults.addAll(results.map((e) => NotificationTypeModel.fromJson(e)));
        if (results.length < batchSize) break;
        offset += batchSize;
      }
      return allResults;
    } catch (e) {
      debugPrint("getNotificationTypes error: $e");
      return [];
    }
  }
  Future<List<RootCauseModel>> getRootCauses() async {
    try {
      final db = await rootCauseDatabase;
      debugPrint("getRootCauses: Opening root cause database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getRootCauses: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Check table columns
      final columns = await db.rawQuery("PRAGMA table_info(rootCause)");
      debugPrint("getRootCauses: Table columns: ${columns.map((c) => c['name']).toList()}");

      const batchSize = 1000;
      String baseQuery = 'SELECT * FROM rootCause';
      List<dynamic> baseArgs = [];
      final List<RootCauseModel> allResults = [];
      int offset = 0;
      while (true) {
        final results = await db.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset', baseArgs);
        if (results.isEmpty) break;
        if (results.isNotEmpty) {
          debugPrint("getRootCauses: First row columns: ${results.first.keys.toList()}");
          debugPrint("getRootCauses: First row data: ${results.first}");
        }
        allResults.addAll(results.map((e) => RootCauseModel.fromJson(e)));
        if (results.length < batchSize) break;
        offset += batchSize;
      }
      debugPrint("getRootCauses: Found ${allResults.length} root causes");
      return allResults;
    } catch (e) {
      debugPrint("getRootCauses error: $e");
      return [];
    }
  }

  // ===========================================================================
  // RCA dropdowns of the Junior Engineer form, all from the bundled databases:
  //   failure category  <- system + sub system   (rca_failurecategory.db)
  //   cause             <- failure category      (causeOfFailure.db)
  //   root cause        <- cause                 (rootCause.db)
  // Rows are {id, label}.
  // ===========================================================================

  Future<List<Map<String, dynamic>>> _rcaRows(Database db, String idCol,
      String labelCol, List<String> where, List<Object?> args) async {
    final t = await _firstUserTable(db);
    if (t == null) return [];
    final rows = await db.rawQuery(
        'SELECT DISTINCT $idCol AS id, $labelCol AS label FROM "$t" '
        'WHERE ${where.join(' AND ')} ORDER BY $labelCol',
        args);
    return [
      for (final r in rows)
        if ('${r['id'] ?? ''}'.isNotEmpty && '${r['label'] ?? ''}'.trim().isNotEmpty)
          {'id': '${r['id']}', 'label': '${r['label']}'.trim()}
    ];
  }

  /// Failure categories of a system (and sub system, when there is one).
  Future<List<Map<String, dynamic>>> getRcaCategoryOptions(
      {required String system, String subSystem = ''}) async {
    try {
      final sys = system.trim().toLowerCase();
      if (sys.isEmpty) return [];
      final where = <String>[
        'IFNULL(IsActive,1) = 1',
        'lower(trim(Systems)) = ?',
      ];
      final args = <Object?>[sys];
      final sub = subSystem.trim().toLowerCase();
      if (sub.isNotEmpty) {
        where.add('lower(trim(SubSystem)) = ?');
        args.add(sub);
      }
      return await _rcaRows(await rcaFailureCategoryDatabase,
          'FailureCategoryId', 'FailureCategory', where, args);
    } catch (e) {
      debugPrint('getRcaCategoryOptions error: $e');
      return [];
    }
  }

  /// Causes of a failure category.
  Future<List<Map<String, dynamic>>> getRcaCauseOptions(int failureCategoryId,
      {String workCenter = '', int businessArea = 0}) async {
    try {
      if (failureCategoryId <= 0) return [];
      final where = ['IsActive = 1', 'FailureCategoryId = ?'];
      final args = <Object?>[failureCategoryId];
      final wc = workCenter.trim().toLowerCase();
      if (wc.isNotEmpty) {
        where.add('lower(trim(WorkCenter)) = ?');
        args.add(wc);
      }
      if (businessArea > 0) {
        where.add('BusinessArea = ?');
        args.add(businessArea);
      }
      return await _rcaRows(await causeOfFailureDatabase, 'CauseOfFailureId',
          'Cause', where, args);
    } catch (e) {
      debugPrint('getRcaCauseOptions error: $e');
      return [];
    }
  }

  /// Root causes of a cause.
  Future<List<Map<String, dynamic>>> getRcaRootCauseOptions(int causeOfFailureId,
      {String workCenter = '', int businessArea = 0}) async {
    try {
      if (causeOfFailureId <= 0) return [];
      final where = ['IsActive = 1', 'CauseOfFailureId = ?'];
      final args = <Object?>[causeOfFailureId];
      final wc = workCenter.trim().toLowerCase();
      if (wc.isNotEmpty) {
        where.add('lower(trim(WorkCenter)) = ?');
        args.add(wc);
      }
      if (businessArea > 0) {
        where.add('BusinessArea = ?');
        args.add(businessArea);
      }
      return await _rcaRows(await rootCauseDatabase, 'RootCauseId', 'RootCause',
          where, args);
    } catch (e) {
      debugPrint('getRcaRootCauseOptions error: $e');
      return [];
    }
  }

  Future<List<ActionTakenModel>> getActionTakens() async {
    try {
      final db = await actionTakenDatabase;
      debugPrint("getActionTakens: Opening action taken database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getActionTakens: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Check table columns
      final columns = await db.rawQuery("PRAGMA table_info(actionTaken)");
      debugPrint("getActionTakens: Table columns: ${columns.map((c) => c['name']).toList()}");

      const batchSize = 1000;
      String baseQuery = 'SELECT * FROM actionTaken';
      List<dynamic> baseArgs = [];
      final List<ActionTakenModel> allResults = [];
      int offset = 0;
      while (true) {
        final results = await db.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset', baseArgs);
        if (results.isEmpty) break;
        if (results.isNotEmpty) {
          debugPrint("getActionTakens: First row columns: ${results.first.keys.toList()}");
          debugPrint("getActionTakens: First row data: ${results.first}");
        }
        allResults.addAll(results.map((e) => ActionTakenModel.fromJson(e)));
        if (results.length < batchSize) break;
        offset += batchSize;
      }
      debugPrint("getActionTakens: Found ${allResults.length} action takens");
      return allResults;
    } catch (e) {
      debugPrint("getActionTakens error: $e");
      return [];
    }
  }

  Future<List<CauseOfFailureModel>> getCauseOfFailures() async {
    try {
      final db = await causeOfFailureDatabase;
      debugPrint("getCauseOfFailures: Opening cause of failure database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getCauseOfFailures: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Check table columns
      final columns = await db.rawQuery("PRAGMA table_info(causeOfFailure)");
      debugPrint("getCauseOfFailures: Table columns: ${columns.map((c) => c['name']).toList()}");

      const batchSize = 1000;
      String baseQuery = 'SELECT * FROM causeOfFailure';
      List<dynamic> baseArgs = [];
      final List<CauseOfFailureModel> allResults = [];
      int offset = 0;
      while (true) {
        final results = await db.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset', baseArgs);
        if (results.isEmpty) break;
        if (results.isNotEmpty) {
          debugPrint("getCauseOfFailures: First row columns: ${results.first.keys.toList()}");
          debugPrint("getCauseOfFailures: First row data: ${results.first}");
        }
        allResults.addAll(results.map((e) => CauseOfFailureModel.fromJson(e)));
        if (results.length < batchSize) break;
        offset += batchSize;
      }
      debugPrint("getCauseOfFailures: Found ${allResults.length} cause of failures");
      return allResults;
    } catch (e) {
      debugPrint("getCauseOfFailures error: $e");
      return [];
    }
  }

  Future<List<RcaFailureCategoryModel>> getRcaFailureCategories() async {
    debugPrint("getRcaFailureCategories: STARTING");
    try {
      final db = await rcaFailureCategoryDatabase;
      debugPrint("getRcaFailureCategories: Opening RCA failure category database");

      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getRcaFailureCategories: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Determine the correct table name
      String tableName = 'NewFailureCategory';
      final tableNames = tables.map((t) => t['name'].toString()).toList();
      if (!tableNames.contains(tableName)) {
        // Try alternative table names
        if (tableNames.contains('RcaFailureCategories')) {
          tableName = 'RcaFailureCategories';
        } else if (tableNames.contains('failureCategory')) {
          tableName = 'failureCategory';
        } else if (tableNames.contains('FailureCategory')) {
          tableName = 'FailureCategory';
        } else {
          debugPrint("getRcaFailureCategories: No suitable table found, returning empty list");
          return [];
        }
      }
      debugPrint("getRcaFailureCategories: Using table '$tableName'");

      // Check table columns
      final columns = await db.rawQuery("PRAGMA table_info($tableName)");
      debugPrint("getRcaFailureCategories: Table columns: ${columns.map((c) => c['name']).toList()}");

      const batchSize = 1000;
      String baseQuery = 'SELECT * FROM $tableName';
      List<dynamic> baseArgs = [];
      final List<RcaFailureCategoryModel> allResults = [];
      int offset = 0;
      while (true) {
        final results = await db.rawQuery('$baseQuery LIMIT $batchSize OFFSET $offset', baseArgs);
        if (results.isEmpty) break;
        if (results.isNotEmpty && offset == 0) {
          debugPrint("getRcaFailureCategories: First row columns: ${results.first.keys.toList()}");
          debugPrint("getRcaFailureCategories: First row data: ${results.first}");
        }
        allResults.addAll(results.map((e) => RcaFailureCategoryModel.fromJson(e)));
        if (results.length < batchSize) break;
        offset += batchSize;
      }
      debugPrint("getRcaFailureCategories: Found ${allResults.length} RCA failure categories");
      if (allResults.isNotEmpty) {
        debugPrint("getRcaFailureCategories: First mapped item: ${allResults.first.toJson()}");
      }
      return allResults;
    } catch (e) {
      debugPrint("getRcaFailureCategories error: $e");
      return [];
    }
  }

  Future<void> insertPriorities(List<PriorityModel> items) async {
    final db = await priorityDatabase;
    final batch = db.batch();
    await db.delete('Priorities');
    for (final item in items) {
      batch.insert('Priorities', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertFailureCategories(List<FailureCategoryModel> items) async {
    final db = await database;
    final batch = db.batch();
    await db.delete('FailureCategories');
    for (final item in items) {
      batch.insert('FailureCategories', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertNotificationTypes(List<NotificationTypeModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('NotificationTypes');
    } catch (e) {
      debugPrint("insertNotificationTypes: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('NotificationTypes', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertRootCauses(List<RootCauseModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('RootCauses');
    } catch (e) {
      debugPrint("insertRootCauses: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('RootCauses', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertActionTakens(List<ActionTakenModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('ActionTakens');
    } catch (e) {
      debugPrint("insertActionTakens: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('ActionTakens', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertCauseOfFailures(List<CauseOfFailureModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('CauseOfFailures');
    } catch (e) {
      debugPrint("insertCauseOfFailures: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('CauseOfFailures', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertRcaFailureCategories(List<RcaFailureCategoryModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('RcaFailureCategories');
    } catch (e) {
      debugPrint("insertRcaFailureCategories: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('RcaFailureCategories', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertReasonsForDelay(List<ReasonForDelayModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('ReasonForDelay');
    } catch (e) {
      debugPrint("insertReasonsForDelay: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('ReasonForDelay', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertNatureOfWorks(List<NatureOfWorkModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('NatureOfWork');
    } catch (e) {
      debugPrint("insertNatureOfWorks: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('NatureOfWork', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertFailureCategoryTypes(List<FailureCategoryTypeModel> items) async {
    final db = await database;
    final batch = db.batch();
    try {
      await db.delete('FailureCategoryType');
    } catch (e) {
      debugPrint("insertFailureCategoryTypes: Table might not exist, creating it: $e");
      await _createFailureTables(db);
    }
    for (final item in items) {
      batch.insert('FailureCategoryType', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<RcaFailureCategoryModel>> getRcaFailureCategoriesFromLocal() async {
    final db = await database;
    try {
      debugPrint("getRcaFailureCategoriesFromLocal: Opening local database for RCA failure categories");

      // Check table schema
      final tableInfo = await db.rawQuery("PRAGMA table_info(RcaFailureCategories)");
      debugPrint("getRcaFailureCategoriesFromLocal: RcaFailureCategories columns: ${tableInfo.map((t) => t['name']).toList()}");

      final results = await db.query('RcaFailureCategories');
      debugPrint("getRcaFailureCategoriesFromLocal: Retrieved ${results.length} RCA failure categories from local DB");
      if (results.isNotEmpty) {
        debugPrint("getRcaFailureCategoriesFromLocal: First row columns: ${results.first.keys.toList()}");
        debugPrint("getRcaFailureCategoriesFromLocal: First row data: ${results.first}");
      }
      return results.map((e) => RcaFailureCategoryModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getRcaFailureCategoriesFromLocal error: $e');
      return [];
    }
  }

  Future<void> insertMasterUsers(List<MasterUserModel> items) async {
    final db = await userDatabase;
    final batch = db.batch();
    await db.delete('MasterUsers');
    for (final item in items) {
      batch.insert('MasterUsers', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<void> insertDepartments(List<DepartmentModel> items) async {
    final db = await database;
    try {
      final batch = db.batch();
      await db.delete('Departments');
      for (final item in items) {
        batch.insert('Departments', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      debugPrint("insertDepartments: Successfully inserted ${items.length} departments");
    } catch (e) {
      debugPrint("insertDepartments error: $e. Recreating Departments table with correct schema...");
      await db.execute('DROP TABLE IF EXISTS Departments');
      await db.execute('''
      CREATE TABLE Departments (
        deptId INTEGER PRIMARY KEY,
        deptName TEXT,
        workCenter TEXT
      )
    ''');

      final batch = db.batch();
      for (final item in items) {
        batch.insert('Departments', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
      debugPrint("insertDepartments: Recovered and inserted ${items.length} departments");
    }
  }

  Future<List<PriorityModel>> getPriorities() async {
    final db = await priorityDatabase;
    try {
      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getPriorities: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Use priorityMaster table from asset database
      final results = await db.query('priorityMaster');
      debugPrint("getPriorities: Found ${results.length} priorities");
      if (results.isNotEmpty) {
        debugPrint("getPriorities: First row columns: ${results.first.keys.toList()}");
        debugPrint("getPriorities: First row data: ${results.first}");
      }
      return results.map((e) => PriorityModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getPriorities error: $e');
      return [];
    }
  }

  Future<List<DepartmentModel>> getDepartments() async {
    final db = await deptDatabase;
    try {
      debugPrint("getDepartments: Opening department database (dept.db)");
      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getDepartments: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Try to find department table - could be Departments, departmentMaster, or similar
      String tableName = 'deptMaster';
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'Departments';
      }
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'departmentMaster';
      }
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'Department';
      }

      // If still not found, try to find any table containing 'dept' in the name
      if (!tables.any((t) => t['name'] == tableName)) {
        for (var table in tables) {
          final tableNameStr = table['name']?.toString().toLowerCase() ?? '';
          if (tableNameStr.contains('dept')) {
            debugPrint("getDepartments: Found potential department table: ${table['name']}");
            tableName = table['name'].toString();
            break;
          }
        }
      }

      debugPrint("getDepartments: Using table '$tableName'");
      final results = await db.query(tableName);
      debugPrint("getDepartments: Retrieved ${results.length} departments from local storage");
      if (results.isNotEmpty) {
        debugPrint("getDepartments: First row columns: ${results.first.keys.toList()}");
        debugPrint("getDepartments: First row data: ${results.first}");

        // Log all department IDs
        final deptIds = results.map((r) => r['DeptId'] ?? r['deptId']).where((id) => id != null).toList();
        debugPrint("getDepartments: Available DeptId values: $deptIds");
      }
      return results.map((e) => DepartmentModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getDepartments error: $e');
      return [];
    }
  }

  Future<List<FailureCategoryModel>> getFailureCategories() async {
    // First try to load from the failure category asset database
    try {
      final db = await failureCategoryDatabase;
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getFailureCategories: Available tables in failure_category_data.db: ${tables.map((t) => t['name']).toList()}");

      // Try common table names
      String tableName = 'failureCategory';
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'FailureCategoryType';
      }
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'FailureCategories';
      }
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'failureCategoryType';
      }
      if (!tables.any((t) => t['name'] == tableName)) {
        tableName = 'CorrfailureCategory';
      }

      debugPrint("getFailureCategories: Using table '$tableName'");
      final results = await db.query(tableName, orderBy: 'orderNo ASC');
      debugPrint("getFailureCategories: Retrieved ${results.length} categories from asset database");
      if (results.isNotEmpty) {
        debugPrint("getFailureCategories: First row columns: ${results.first.keys.toList()}");
        debugPrint("getFailureCategories: First row data: ${results.first}");
      }
      return results.map((e) => FailureCategoryModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getFailureCategories: Error loading from asset database: $e');

      // Fallback to main database
      final db = await database;
      try {
        final results = await db.query('FailureCategories', orderBy: 'orderNo ASC');
        debugPrint("getFailureCategories: Retrieved ${results.length} categories from main database");
        return results.map((e) => FailureCategoryModel.fromJson(e)).toList();
      } catch (e2) {
        debugPrint('getFailureCategories – creating lookup tables: $e2');
        await _createLookupTables(db);
        final results = await db.query('FailureCategories', orderBy: 'orderNo ASC');
        return results.map((e) => FailureCategoryModel.fromJson(e)).toList();
      }
    }
  }

  Future<List<MasterUserModel>> getMasterUsers() async {
    debugPrint("getMasterUsers: Opening user database (user_data.db)");
    final db = await userDatabase;
    try {
      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      debugPrint("getMasterUsers: Available tables: ${tables.map((t) => t['name']).toList()}");

      // Try to find user table - could be UserMaster, userMaster, MasterUsers, Users, or similar
      String tableName = 'UserMaster';
      if (!tables.any((t) => t['name'] == tableName)) {
        if (tables.any((t) => t['name'] == 'userMaster')) {
          tableName = 'userMaster';
        } else if (tables.any((t) => t['name'] == 'MasterUsers')) {
          tableName = 'MasterUsers';
        } else if (tables.any((t) => t['name'] == 'Users')) {
          tableName = 'Users';
        }
      }

      debugPrint("getMasterUsers: Using table '$tableName'");

      // Get column names to check what's available
      final columns = await db.rawQuery("PRAGMA table_info($tableName)");
      final columnNames = columns.map((c) => c['name']).toList();
      debugPrint("getMasterUsers: Table columns: $columnNames");

      // Print first 10 raw rows from database
      final rawRows = await db.rawQuery('SELECT * FROM $tableName LIMIT 10');
      debugPrint("getMasterUsers: First 10 raw rows from database:");
      for (int i = 0; i < rawRows.length; i++) {
        debugPrint("  [$i] ${rawRows[i]}");
      }

      // Build SELECT clause based on available columns
      final selectColumns = <String>[];
      if (columnNames.contains('UserId')) selectColumns.add('UserId');
      if (columnNames.contains('FirstName')) selectColumns.add('FirstName');
      if (columnNames.contains('LastName')) selectColumns.add('LastName');
      if (columnNames.contains('FullName')) selectColumns.add('FullName');
      if (columnNames.contains('UserName')) selectColumns.add('UserName');
      if (columnNames.contains('DeptId')) selectColumns.add('DeptId');
      if (columnNames.contains('DeptName')) selectColumns.add('DeptName');
      if (columnNames.contains('BusinessArea')) selectColumns.add('BusinessArea');
      if (columnNames.contains('RoleId')) selectColumns.add('RoleId');
      if (columnNames.contains('RoleDescr')) selectColumns.add('RoleDescr');
      if (columnNames.contains('DesignationID')) selectColumns.add('DesignationID');
      if (columnNames.contains('DesignationName')) selectColumns.add('DesignationName');
      if (columnNames.contains('Initial')) selectColumns.add('Initial');
      if (columnNames.contains('EmailId')) selectColumns.add('EmailId');
      if (columnNames.contains('EmpCode')) selectColumns.add('EmpCode');
      if (selectColumns.isEmpty) {
        debugPrint("getMasterUsers: No recognized columns found, selecting all");
        selectColumns.add('*');
      }

      // Load data in batches to avoid memory errors
      const batchSize = 500;
      final List<MasterUserModel> allResults = [];
      int offset = 0;

      while (true) {
        final results = await db.rawQuery('SELECT ${selectColumns.join(', ')} FROM $tableName LIMIT $batchSize OFFSET $offset');
        if (results.isEmpty) break;
        for (var row in results) {
          try {
            allResults.add(MasterUserModel.fromJson(row));
          } catch (e) {
            debugPrint("getMasterUsers: Error mapping row: $e");
          }
        }
        offset += batchSize;
        debugPrint("getMasterUsers: Loaded ${allResults.length} users so far...");
      }

      debugPrint("getMasterUsers: Found ${allResults.length} users");
      if (allResults.isNotEmpty) {
        debugPrint("getMasterUsers: First row columns: ${allResults.first.toJson().keys.toList()}");
        debugPrint("getMasterUsers: First row data: ${allResults.first.toJson()}");

        // Log distinct DeptId values
        final distinctDeptIds = allResults.map((u) => u.deptId).where((id) => id != null).toSet().toList();
        debugPrint("getMasterUsers: Distinct DeptId values found: $distinctDeptIds");

        // Log distinct BusinessArea values
        final distinctBusinessAreas = allResults.map((u) => u.businessArea).where((id) => id != null).toSet().toList();
        debugPrint("getMasterUsers: Distinct BusinessArea values found: $distinctBusinessAreas");

        // Log distinct RoleDescr values
        final distinctRoleDescrs = allResults.map((u) => u.roleDescr).where((r) => r != null && r!.isNotEmpty).toSet().toList();
        debugPrint("getMasterUsers: Distinct RoleDescr values found: $distinctRoleDescrs");

        // Count users with valid DeptId
        final usersWithDept = allResults.where((u) => u.deptId != null).length;
        debugPrint("getMasterUsers: Users with DeptId: $usersWithDept, Users without DeptId: ${allResults.length - usersWithDept}");
      }
      return allResults;
    } catch (e) {
      debugPrint('getMasterUsers error: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> searchUsers({String? searchTerm, int limit = 100, int offset = 0}) async {
    final db = await userDatabase;
    try {
      // Check available tables
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      String tableName = 'UserMaster';
      if (!tables.any((t) => t['name'] == tableName)) {
        if (tables.any((t) => t['name'] == 'userMaster')) {
          tableName = 'userMaster';
        } else if (tables.any((t) => t['name'] == 'MasterUsers')) {
          tableName = 'MasterUsers';
        } else if (tables.any((t) => t['name'] == 'Users')) {
          tableName = 'Users';
        }
      }

      String query = 'SELECT * FROM $tableName WHERE 1=1';
      List<dynamic> args = [];

      if (searchTerm != null && searchTerm.isNotEmpty) {
        query += ' AND (UPPER(userName) LIKE ? OR UPPER(fullName) LIKE ? OR UPPER(firstName) LIKE ? OR UPPER(lastName) LIKE ?)';
        final searchPattern = '%${searchTerm.toUpperCase()}%';
        args.addAll([searchPattern, searchPattern, searchPattern, searchPattern]);
      }

      query += ' LIMIT ? OFFSET ?';
      args.addAll([limit, offset]);

      final results = await db.rawQuery(query, args);
      return results;
    } catch (e) {
      debugPrint('searchUsers error: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getStations() async {
    final db = await database;
    try {
      final results = await db.query('Stations', orderBy: 'stationId ASC');
      debugPrint("getStations: Retrieved ${results.length} stations from local storage");
      if (results.isNotEmpty) {
        debugPrint("getStations: First station data: ${results.first}");
        debugPrint("getStations: Station columns: ${results.first.keys.toList()}");
      }
      return results;
    } catch (e) {
      debugPrint('getStations – creating lookup tables: $e');
      await _createLookupTables(db);
      // Try again after creating tables
      try {
        final results = await db.query('Stations', orderBy: 'stationId ASC');
        debugPrint("getStations: Retrieved ${results.length} stations after creating lookup tables");
        if (results.isNotEmpty) {
          debugPrint("getStations: First station data after table creation: ${results.first}");
        }
        return results;
      } catch (e2) {
        debugPrint("getStations: Still failed after creating tables: $e2");
        return [];
      }
    }
  }

  Future<void> insertStations(List<Map<String, dynamic>> stations) async {
    final db = await database;
    final batch = db.batch();
    for (final station in stations) {
      batch.insert(
        'Stations',
        {
          'stationId': int.tryParse(station['value']?.toString() ?? '0') ?? 0,
          'stationLabel': station['label']?.toString() ?? '',
          'stationValue': station['value']?.toString() ?? '',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
    debugPrint("insertStations: Inserted ${stations.length} stations");
  }

  Future<void> clearStations() async {
    final db = await database;
    await db.delete('Stations');
    debugPrint("clearStations: Cleared all stations");
  }

  // RST Master Data Operations
  Future<void> insertRstFailureTypes(List<RstFailureType> items) async {
    final db = await database;
    Batch batch = db.batch();
    for (var item in items) {
      batch.insert('RstFailureTypes', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertRstFailureTypes: Successfully inserted ${items.length} failure types");
  }

  Future<void> insertRstObjectParts(List<RstObjectPart> items) async {
    final db = await database;
    Batch batch = db.batch();
    for (var item in items) {
      batch.insert('RstObjectParts', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertRstObjectParts: Successfully inserted ${items.length} object parts");
  }

  Future<void> insertRstMaterials(List<RstMaterial> items) async {
    final db = await database;
    Batch batch = db.batch();
    for (var item in items) {
      batch.insert('RstMaterials', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertRstMaterials: Successfully inserted ${items.length} materials");
  }

  Future<void> insertRstStorageLocations(List<LabelValue> items) async {
    final db = await database;
    Batch batch = db.batch();
    for (var item in items) {
      batch.insert('RstStorageLocations', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertRstStorageLocations: Successfully inserted ${items.length} storage locations");
  }

  Future<void> insertRstTrainStatuses(List<RstTrainStatus> items) async {
    final db = await database;
    Batch batch = db.batch();
    for (var item in items) {
      batch.insert('RstTrainStatuses', item.toJson(), conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertRstTrainStatuses: Successfully inserted ${items.length} train statuses");
  }

  Future<List<RstFailureType>> getRstFailureTypes() async {
    final db = await database;
    try {
      final results = await db.query('RstFailureTypes', orderBy: 'id ASC');
      return results.map((e) => RstFailureType.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getRstFailureTypes – creating RST tables: $e');
      await _createRstTables(db);
      final results = await db.query('RstFailureTypes', orderBy: 'id ASC');
      return results.map((e) => RstFailureType.fromJson(e)).toList();
    }
  }

  Future<List<RstObjectPart>> getRstObjectParts() async {
    final db = await database;
    try {
      final results = await db.query('RstObjectParts', orderBy: 'id ASC');
      return results.map((e) => RstObjectPart.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getRstObjectParts – creating RST tables: $e');
      await _createRstTables(db);
      final results = await db.query('RstObjectParts', orderBy: 'id ASC');
      return results.map((e) => RstObjectPart.fromJson(e)).toList();
    }
  }

  Future<List<RstMaterial>> getRstMaterials() async {
    final db = await database;
    try {
      final results = await db.query('RstMaterials', orderBy: 'materialRowId ASC');
      return results.map((e) => RstMaterial.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getRstMaterials – creating RST tables: $e');
      await _createRstTables(db);
      final results = await db.query('RstMaterials', orderBy: 'materialRowId ASC');
      return results.map((e) => RstMaterial.fromJson(e)).toList();
    }
  }

  Future<List<RstTrainStatus>> getRstTrainStatuses() async {
    final db = await database;
    try {
      final results = await db.query('RstTrainStatuses', orderBy: 'statusId ASC');
      return results.map((e) => RstTrainStatus.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getRstTrainStatuses – creating RST tables: $e');
      await _createRstTables(db);
      final results = await db.query('RstTrainStatuses', orderBy: 'statusId ASC');
      return results.map((e) => RstTrainStatus.fromJson(e)).toList();
    }
  }

  Future<List<LabelValue>> getRstStorageLocations() async {
    final db = await database;
    try {
      final results = await db.query('RstStorageLocations', orderBy: 'value ASC');
      return results.map((e) => LabelValue.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getRstStorageLocations – creating RST tables: $e');
      await _createRstTables(db);
      final results = await db.query('RstStorageLocations', orderBy: 'value ASC');
      return results.map((e) => LabelValue.fromJson(e)).toList();
    }
  }

  // Failure List Operations
  Future<void> insertFailureList(List<Map<String, dynamic>> failures, String failureType) async {
    final db = await database;
    final batch = db.batch();

    // Define allowed columns based on database schema
    final allowedColumns = {
      'id', 'failureNo', 'notificationCode', 'jobCardId', 'failureDescription',
      'functionLocationId', 'equipmentId', 'functionalLocation', 'equipmentDescription',
      'statusName', 'statusDescription', 'failureOccuranceDateTime', 'assignedUserId',
      'occRequestStatus', 'otherRequestFrom', 'locationName', 'remarks', 'creationType',
      'priority', 'departmentName', 'subLocation', 'trainId', 'system',
      'actualFailureCompletedDateTime', 'isTripAffected', 'tripDelayUpline',
      'tripDelayDownline', 'tripCancel', 'isTrainReplace', 'trainReplace',
      'isTrainDeboarded', 'trainDeboarded', 'numberOfPassengerAffected',
      'isPassengerAffected', 'trappedDuration', 'rescusedDuration', 'trainDelayInMin',
      'noOfTranWithdrawal', 'failureReportedby', 'failureCategoryTypeText',
      'failureRectificationDetails', 'carriedOutRemarks', 'departmentId_1',
      'locationId', 'funcationLocationId', 'syncStatus', 'lastSyncedAt',
      'failureType', 'getImageBefor', 'createdDate'
    };

    for (var failure in failures) {
      final data = Map<String, dynamic>.from(failure);
      final givenStatus = data['syncStatus']?.toString() ?? '';
      data['syncStatus'] = givenStatus.isEmpty ? 'online' : givenStatus;
      data['lastSyncedAt'] = DateTime.now().toIso8601String();
      data['failureType'] = failureType;

      // Map API field names to database column names
      if (data.containsKey('failureId') && !data.containsKey('failureNo')) {
        data['failureNo'] = data['failureId'];
        data.remove('failureId');
      }

      // Map location to locationName
      if (data.containsKey('location') && !data.containsKey('locationName')) {
        // If we have locationId, try to get full location name from locationTypeList
        if (data.containsKey('locationId')) {
          // This will be handled by the caller with access to locationTypeList
          // For now, just use the API value
          data['locationName'] = data['location'];
        } else {
          data['locationName'] = data['location'];
        }
        data.remove('location');
      }

      // Map API's funcationLocation (typo) to database's functionalLocation
      if (data.containsKey('funcationLocation') && !data.containsKey('functionalLocation')) {
        data['functionalLocation'] = data['funcationLocation'];
        data.remove('funcationLocation');
      }

      // Map API date fields to database's failureOccuranceDateTime
      if (!data.containsKey('failureOccuranceDateTime') || (data['failureOccuranceDateTime'] == null || data['failureOccuranceDateTime'].toString().trim().isEmpty)) {
        final dateVal = data['actualFailureOccuranceDate'] ??
            data['actualFailureOccuranceDatetime'] ??
            data['actualFailureOccuranceOn'];
        if (dateVal != null && dateVal.toString().trim().isNotEmpty) {
          data['failureOccuranceDateTime'] = dateVal.toString();
        }
      }

      // Map API status fields to database's statusName
      if (!data.containsKey('statusName') || (data['statusName'] == null || data['statusName'].toString().trim().isEmpty)) {
        final statusVal = data['mainStatusName'] ?? data['status'] ?? data['statusDescription'];
        if (statusVal != null && statusVal.toString().trim().isNotEmpty) {
          data['statusName'] = statusVal.toString();
        }
      }

      // Convert all boolean values to integer for SQLite
      data.forEach((key, value) {
        if (value is bool) {
          data[key] = value ? 1 : 0;
        }
      });

      // Convert list to JSON string
      if (data['getImageBefor'] is List) {
        data['getImageBefor'] = jsonEncode(data['getImageBefor']);
      }

      // Filter to only include allowed columns
      final filteredData = Map<String, dynamic>.fromEntries(
          data.entries.where((entry) => allowedColumns.contains(entry.key))
      );

      batch.insert('FailureList', filteredData, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
    debugPrint("insertFailureList: Inserted ${failures.length} failures for type $failureType");
  }

  Future<List<Map<String, dynamic>>> getFailureList(String failureType) async {
    final db = await database;
    try {
      final results = await db.query(
        'FailureList',
        where: 'failureType = ?',
        whereArgs: [failureType],
        orderBy: 'id DESC',
      );
      // Convert back boolean values and parse JSON
      return results.map((e) {
        final data = Map<String, dynamic>.from(e);
        if (data['isTripAffected'] is int) {
          data['isTripAffected'] = data['isTripAffected'] == 1;
        }
        if (data['isTrainReplace'] is int) {
          data['isTrainReplace'] = data['isTrainReplace'] == 1;
        }
        if (data['isTrainDeboarded'] is int) {
          data['isTrainDeboarded'] = data['isTrainDeboarded'] == 1;
        }
        if (data['isPassengerAffected'] is int) {
          data['isPassengerAffected'] = data['isPassengerAffected'] == 1;
        }
        if (data['getImageBefor'] is String && data['getImageBefor'].isNotEmpty) {
          try {
            data['getImageBefor'] = jsonDecode(data['getImageBefor']);
          } catch (e) {
            data['getImageBefor'] = null;
          }
        }
        // Map funcationLocation to functionalLocation for model compatibility
        if (data.containsKey('funcationLocation') && !data.containsKey('functionalLocation')) {
          data['functionalLocation'] = data['funcationLocation'];
        }
        return data;
      }).toList();
    } catch (e) {
      debugPrint('getFailureList error: $e');
      await _createFailureTables(db);
      return [];
    }
  }

  Future<void> clearFailureList(String failureType) async {
    final db = await database;
    await db.delete('FailureList', where: 'failureType = ?', whereArgs: [failureType]);
    debugPrint("clearFailureList: Cleared failures for type $failureType");
  }

  Future<void> updateFailureSyncStatus(int id, String syncStatus) async {
    final db = await database;
    await db.update(
      'FailureList',
      {
        'syncStatus': syncStatus,
        'lastSyncedAt': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // Pending Failure Submissions Operations
  Future<int> insertPendingSubmission(Map<String, dynamic> payload, String failureType) async {
    final db = await database;
    final result = await db.insert('PendingFailureSubmissions', {
      'payload': jsonEncode(payload),
      'failureType': failureType,
      'createdAt': DateTime.now().toIso8601String(),
      'synced': 0,
    });
    debugPrint("insertPendingSubmission: Added pending submission with id $result");
    return result;
  }

  Future<List<Map<String, dynamic>>> getPendingSubmissions() async {
    final db = await database;
    try {
      final results = await db.query(
        'PendingFailureSubmissions',
        where: 'synced = 0',
        orderBy: 'createdAt ASC',
      );
      return results.map((e) {
        final data = Map<String, dynamic>.from(e);
        if (data['payload'] is String) {
          try {
            data['payload'] = jsonDecode(data['payload']);
          } catch (e) {
            debugPrint('Error decoding payload: $e');
          }
        }
        return data;
      }).toList();
    } catch (e) {
      debugPrint('getPendingSubmissions error: $e');
      return [];
    }
  }

  /// Update functional locations from API sync
  Future<void> updateFunctionalLocationsFromAPI(List<dynamic> funcLocs) async {
    final db = await database;
    final batch = db.batch();

    for (var loc in funcLocs) {
      batch.insert(
        'FunctionalLocations',
        {
          'funcLocId': loc['funcLocId'],
          'funcLocation': loc['funcLocation'],
          'funcLocationName': loc['funcLocationName'],
          'funcDescription': loc['funcDescription'],
          'location': loc['location'],
          'planningPlant': loc['planningPlant'],
          'workCenter': loc['workCenter'],
          'objectNumber': loc['objectNumber'],
          'techObjectType': loc['techObjectType'] ?? '',
          'objectKey': loc['objectKey'] ?? loc['funcLocation'],
          'subSystem': loc['subSystem'] ?? '',
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    await batch.commit(noResult: true);
  }

  /// Update measurement points from API sync
  Future<void> updateMeasurementPointsFromAPI(List<dynamic> measPoints) async {
    final db = await database;
    final batch = db.batch();

    for (var point in measPoints) {
      batch.insert(
        'MeasurementPoints',
        {
          'measId': point['measId'],
          'measPoint': point['measPoint'],
          'measPointDesc': point['measPointDesc'],
          'measRangeUnit': point['measRangeUnit'],
          'internalCharNo': point['internalCharNo'],
          'targetValue': point['targetValue'],
          'objectNo': point['objectNo'],
          'createdOn': point['createdOn'],
          'updatedOn': point['updatedOn'],
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    await batch.commit(noResult: true);
  }

  /// Update locations from API sync
  Future<void> updateLocationsFromAPI(List<dynamic> locations) async {
    final db = await database;
    final batch = db.batch();

    for (var loc in locations) {
      batch.insert(
        'Locations',
        {
          'locationTypeId': loc['locationTypeId'],
          'locationTypeCode': loc['locationTypeCode'],
          'locationName': loc['locationName'],
          'plantId': loc['plantId'],
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    await batch.commit(noResult: true);
  }

  // Users from the API sync are saved by upsertUsersToMaster (UserMaster.db).
  // The old updateUsersFromAPI inserted into the small MasterUsers table with
  // columns it does not have, which failed the whole master data sync.

  /// Update materials from API sync
  Future<void> updateMaterialsFromAPI(List<dynamic> materials) async {
    final db = await database;

    // Ensure RstMaterials table exists
    try {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS RstMaterials (
          materialRowId INTEGER PRIMARY KEY,
          material TEXT,
          type TEXT
        )
      ''');
    } catch (e) {
      debugPrint('updateMaterialsFromAPI: Error creating RstMaterials table: $e');
    }

    final batch = db.batch();

    for (var material in materials) {
      batch.insert(
        'RstMaterials',
        {
          'materialRowId': material['materialRowId'],
          'material': material['material'],
          'type': material['type'],
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    await batch.commit(noResult: true);
  }

  /// Update priorities from API sync
  Future<void> updatePrioritiesFromAPI(List<dynamic> priorities) async {
    final db = await database;
    final batch = db.batch();

    for (var priority in priorities) {
      batch.insert(
        'Priorities',
        {
          'priorityId': priority['priorityId'],
          'priorityDesc': priority['priorityDesc'],
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    await batch.commit(noResult: true);
  }

  Future<void> updateSubmissionSynced(int id, bool synced, {String? error}) async {
    final db = await database;
    await db.update(
      'PendingFailureSubmissions',
      {
        'synced': synced ? 1 : 0,
        'syncError': error,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// A queued submission failed for a reason that is not "no internet".
  /// Returns the number of failed attempts so far.
  Future<int> recordSubmissionFailure(int id, String error) async {
    final db = await database;
    final rows = await db.query('PendingFailureSubmissions',
        columns: ['attempts'], where: 'id = ?', whereArgs: [id], limit: 1);
    final attempts =
        (rows.isEmpty ? 0 : int.tryParse('${rows.first['attempts']}') ?? 0) + 1;
    await db.update('PendingFailureSubmissions',
        {'attempts': attempts, 'syncError': error},
        where: 'id = ?', whereArgs: [id]);
    return attempts;
  }

  /// The saved payload of one queued submission, or null when it is gone.
  Future<Map<String, dynamic>?> getPendingSubmissionPayload(int id) async {
    final db = await database;
    final rows = await db.query('PendingFailureSubmissions',
        columns: ['payload'], where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(
          jsonDecode(rows.first['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }

  /// A queued submission is tried again from the start (user pressed Retry).
  Future<void> resetSubmissionAttempts(int id) async {
    final db = await database;
    await db.update('PendingFailureSubmissions', {'attempts': 0, 'syncError': null},
        where: 'id = ?', whereArgs: [id]);
  }

  // The offline Station entries of one queued submission in FailureList have
  // ids -(sid*10 + index) (older ones: the plain sid).
  static const String _stationEntryWhere =
      'failureType = ? AND (id = ? OR (id <= ? AND id > ?))';
  List<Object?> _stationEntryArgs(int sid) =>
      ['Station', sid, -(sid * 10), -(sid * 10 + 10)];

  /// Shows the offline Station entries of a submission as failed (with the
  /// reason) or as waiting again.
  Future<void> markStationOfflineEntries(int sid,
      {required bool failed, String? error}) async {
    final db = await database;
    await db.update(
      'FailureList',
      {
        'statusName': failed ? 'Sync Failed' : 'Pending Sync',
        'syncStatus': failed ? 'failed' : 'offline',
        'remarks': failed ? (error ?? '') : '',
        'lastSyncedAt': DateTime.now().toIso8601String(),
      },
      where: _stationEntryWhere,
      whereArgs: _stationEntryArgs(sid),
    );
  }

  Future<void> deleteStationOfflineEntries(int sid) async {
    final db = await database;
    await db.delete('FailureList',
        where: _stationEntryWhere, whereArgs: _stationEntryArgs(sid));
  }

  /// Joint inspections added offline for a failure and not sent yet, as rows of
  /// the joint inspection history ({jiId: -queue id, ...}).
  Future<List<Map<String, dynamic>>> getPendingJiEntries(int notificationId) async {
    final db = await database;
    final rows = await db.query('PendingFailureSubmissions',
        where: 'failureType = ? AND synced = 0', whereArgs: ['JE']);
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        final p = jsonDecode(r['payload'] as String) as Map;
        if (p['action'] != 'jiAdd') continue;
        if (int.tryParse('${p['notificationId']}') != notificationId) continue;
        final body = Map<String, dynamic>.from(p['body'] as Map);
        out.add({
          'jiId': -(r['id'] as int),
          'notificationId': notificationId,
          'deptId': int.tryParse('${body['DeptId']}'),
          'assignedTo': int.tryParse('${body['AssignedTo']}'),
          'remark': body['Remark'],
          'assginedUser': p['assignedUser'],
          'deptName': p['deptName'],
          'statusName': 'Pending Sync',
          // When it was added on the device (the server's time replaces it on sync).
          'assginedOn': DateFormat('dd/MM/yyyy hh:mm a').format(
              DateTime.tryParse('${r['createdAt']}') ?? DateTime.now()),
          'type': body['Type'],
          'createdBy': body['CreatedBy'],
          'createdByName': body['CreatedByName'],
        });
      } catch (_) {}
    }
    return out;
  }

  /// The joint inspection screen saved offline for a failure and not sent yet
  /// (what the user entered), or null.
  Future<Map<String, dynamic>?> getPendingJiSubmitPayload(int notificationId) async {
    final db = await database;
    final rows = await db.query('PendingFailureSubmissions',
        where: 'failureType = ? AND synced = 0',
        whereArgs: ['JE'],
        orderBy: 'id DESC');
    for (final r in rows) {
      try {
        final p = jsonDecode(r['payload'] as String) as Map;
        if (p['action'] != 'jiSubmit') continue;
        if (int.tryParse('${p['notificationId']}') != notificationId) continue;
        if (p['payload'] is Map) return Map<String, dynamic>.from(p['payload'] as Map);
      } catch (_) {}
    }
    return null;
  }

  Future<void> deletePendingSubmission(int id) async {
    final db = await database;
    await db.delete('PendingFailureSubmissions', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearPendingSubmissions() async {
    final db = await database;
    await db.delete('PendingFailureSubmissions');
    debugPrint("clearPendingSubmissions: Cleared all pending submissions");
  }

  Future<List<LocationModel>> getLocationsByBusinessArea(int businessArea) async {
    final db = await locationDatabase;
    try {
      // Find the first user table dynamically
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      // Get column names from location table
      final columns = await db.rawQuery("PRAGMA table_info($escapedTableName)");
      final columnNames = columns.map((c) => c['name']).toList();
      debugPrint("getLocationsByBusinessArea: $tableName columns: $columnNames");

      // Use BusinessLocation column for filtering
      String? businessAreaColumn;
      final candidates = ['BusinessLocation', 'businessLocation', 'BUSINESSLOCATION', 'BusinessArea', 'businessArea', 'BUSINESSAREA', 'MaintenancePlant', 'Maintenanceplant', 'MAINTENANCEPLANT'];
      for (var candidate in candidates) {
        if (columnNames.contains(candidate)) {
          businessAreaColumn = candidate;
          break;
        }
      }
      debugPrint("getLocationsByBusinessArea: Using business location column '$businessAreaColumn'");

      // If BusinessLocation column doesn't exist, return a limited subset of locations to avoid OOM
      if (businessAreaColumn == null) {
        debugPrint("getLocationsByBusinessArea: BusinessLocation column not found, returning all locations");
        final results = await db.rawQuery('SELECT * FROM $escapedTableName');
        debugPrint("getLocationsByBusinessArea: Retrieved ${results.length} locations (all)");
        return results.map((e) => LocationModel.fromJson(e)).toList();
      }

      final results = await db.rawQuery(
        'SELECT * FROM $escapedTableName WHERE "$businessAreaColumn" = ?',
        [businessArea],
      );
      debugPrint("getLocationsByBusinessArea: Retrieved ${results.length} locations for business area $businessArea");
      return results.map((e) => LocationModel.fromJson(e)).toList();
    } catch (e) {
      debugPrint('getLocationsByBusinessArea error: $e');
      return [];
    }
  }

  /// Name of the data table of fun_loc.db.
  Future<String?> _funLocTable(Database db) async {
    final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
    final names = tables
        .map((t) => t['name'] as String)
        .where((n) => n != 'sqlite_sequence' && n != 'android_metadata')
        .toList();
    return names.isEmpty ? null : names.first;
  }




  /// WHERE parts shared by the RST location filters (fun_loc.db columns
  /// BusinessArea, WorkCenter, PlanningPlant, Location, Room, SubSystem).
  ({String where, List<Object?> args}) _funLocWhere({
    int? businessArea,
    String? workCenter,
    String? plant,
    String? location,
    String? room,
    String? system,
    bool? longCodes, // true: asset tags (>= 29 chars), false: superior (< 29)
  }) {
    final where = <String>[];
    final args = <Object?>[];
    void eq(String col, Object? v) {
      if (v == null || '$v'.isEmpty) return;
      // Text compare, trimmed and case-insensitive: the columns may hold
      // numbers or text, with stray spaces.
      where.add('UPPER(TRIM(CAST("$col" AS TEXT))) = UPPER(?)');
      args.add('$v'.trim());
    }

    if (businessArea != null) {
      where.add('TRIM(CAST("BusinessArea" AS TEXT)) = ?');
      args.add('$businessArea'.trim());
    }
    eq('WorkCenter', workCenter);
    eq('PlanningPlant', plant);
    eq('Location', location);
    eq('Room', room);
    eq('TechObjectType', system);
    if (longCodes != null) {
      where.add(longCodes
          ? 'LENGTH(TRIM("FuncLocation")) >= 29'
          : 'LENGTH(TRIM("FuncLocation")) < 29');
    }
    return (where: where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}', args: args);
  }

  /// Distinct values of one fun_loc.db column ([column] is one of PlanningPlant,
  /// Location, Room, TechObjectType) under the given filters, sorted.
  Future<List<String>> getFunctionalLocationDistinct(
      String column, {
        int? businessArea,
        String? workCenter,
        String? plant,
        String? location,
        String? room,
        bool? longCodes,
      }) async {
    try {
      final db = await funLocDatabase;
      final t = await _funLocTable(db);
      if (t == null) return [];
      final w = _funLocWhere(
          businessArea: businessArea,
          workCenter: workCenter,
          plant: plant,
          location: location,
          room: room,
          longCodes: longCodes);
      final rows = await db.rawQuery(
          'SELECT DISTINCT TRIM(CAST("$column" AS TEXT)) AS v FROM "$t"${w.where} ORDER BY v',
          w.args);
      debugPrint('getFunctionalLocationDistinct($column): ${rows.length} rows, '
          'where=${w.where} args=${w.args}');
      return [
        for (final r in rows)
          if ((r['v']?.toString() ?? '').isNotEmpty) r['v'].toString()
      ];
    } catch (e) {
      debugPrint('getFunctionalLocationDistinct($column) error: $e');
      return [];
    }
  }

  /// The functional locations that match every given filter.
  Future<List<FunctionalLocationModel>> getFunctionalLocationsByFilters({
    int? businessArea,
    String? workCenter,
    String? plant,
    String? location,
    String? room,
    String? system,
    bool? longCodes,
  }) async {
    try {
      final db = await funLocDatabase;
      final t = await _funLocTable(db);
      if (t == null) return [];
      final w = _funLocWhere(
          businessArea: businessArea,
          workCenter: workCenter,
          plant: plant,
          location: location,
          room: room,
          system: system,
          longCodes: longCodes);
      final rows = await db.rawQuery('SELECT * FROM "$t"${w.where}', w.args);
      debugPrint('getFunctionalLocationsByFilters: ${rows.length} rows, '
          'where=${w.where} args=${w.args}');
      return rows.map((r) => FunctionalLocationModel.fromJson(r)).toList();
    } catch (e) {
      debugPrint('getFunctionalLocationsByFilters error: $e');
      return [];
    }
  }

  // ON-DEMAND: Load functional locations with SQL filtering (no batch loading of all data)
  Future<List<FunctionalLocationModel>> getFunctionalLocationsFiltered({
    int? businessArea,
    String? workCenter,
    String? location,
    int? limit, // No default limit - load all filtered results
  }) async {
    final db = await funLocDatabase;
    try {
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final columns = await db.rawQuery("PRAGMA table_info($escapedTableName)");
      final columnNames = columns.map((c) => c['name']).toList();

      // Build WHERE clause with multiple filters
      final where = <String>[];
      final args = <dynamic>[];

      if (businessArea != null) {
        final baCol = columnNames.firstWhere(
              (c) => ['BusinessArea', 'businessArea', 'BUSINESSAREA'].contains(c),
          orElse: () => 'BusinessArea',
        );
        where.add('"$baCol" = ?');
        args.add(businessArea);
      }

      if (workCenter != null && workCenter.isNotEmpty) {
        final wcCol = columnNames.firstWhere(
              (c) => ['WorkCenter', 'workCenter', 'WORKCENTER'].contains(c),
          orElse: () => 'WorkCenter',
        );
        where.add('"$wcCol" = ?');
        args.add(workCenter);
      }

      if (location != null && location.isNotEmpty) {
        final locCol = columnNames.firstWhere(
              (c) => ['Location', 'location', 'LOCATION'].contains(c),
          orElse: () => 'Location',
        );
        where.add('"$locCol" = ?');
        args.add(location);
      }

      // Build SELECT clause
      final selectColumns = <String>[];
      if (columnNames.contains('FuncLocId')) selectColumns.add('FuncLocId');
      if (columnNames.contains('FuncLocation')) selectColumns.add('FuncLocation');
      if (columnNames.contains('FuncLocationName')) selectColumns.add('FuncLocationName');
      if (columnNames.contains('FuncDescription')) selectColumns.add('FuncDescription');
      if (columnNames.contains('TechObjectType')) selectColumns.add('TechObjectType');
      if (columnNames.contains('ObjectKey')) selectColumns.add('ObjectKey');
      if (columnNames.contains('ObjectNumber')) selectColumns.add('ObjectNumber');
      if (columnNames.contains('SubSystem')) selectColumns.add('SubSystem');
      if (columnNames.contains('Systems')) selectColumns.add('Systems');
      // Add filtering columns for client-side filtering
      if (columnNames.contains('Location')) selectColumns.add('Location');
      if (columnNames.contains('WorkCenter')) selectColumns.add('WorkCenter');
      if (columnNames.contains('BusinessArea')) selectColumns.add('BusinessArea');
      if (selectColumns.isEmpty) selectColumns.add('*');

      // Execute filtered query with optional limit
      String query = 'SELECT ${selectColumns.join(', ')} FROM $escapedTableName'
          '${where.isNotEmpty ? ' WHERE ${where.join(' AND ')}' : ''}';
      if (limit != null) {
        query += ' LIMIT $limit';
      }

      debugPrint("getFunctionalLocationsFiltered: Query = $query, args = $args");
      final results = await db.rawQuery(query, args);

      debugPrint("getFunctionalLocationsFiltered: Retrieved ${results.length} functional locations");
      return results.map((row) => FunctionalLocationModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getFunctionalLocationsFiltered error: $e');
      return [];
    }
  }

  // LEGACY: Keep for backward compatibility (but this loads ALL data - avoid using)
  Future<List<FunctionalLocationModel>> getFunctionalLocationsByBusinessArea(int businessArea) async {
    final db = await funLocDatabase;
    try {
      // Find the first user table dynamically
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      debugPrint("getFunctionalLocationsByBusinessArea: Using table '$tableName'");

      final columns = await db.rawQuery("PRAGMA table_info($escapedTableName)");
      final columnNames = columns.map((c) => c['name']).toList();
      debugPrint("getFunctionalLocationsByBusinessArea: Table columns: $columnNames");

      // Use BusinessArea column for filtering (fun_loc.db has 'BusinessArea' column)
      String? businessAreaColumn;
      final candidates = ['BusinessArea', 'businessArea', 'BUSINESSAREA', 'BusinessLocation', 'businessLocation', 'BUSINESSLOCATION', 'MaintenancePlant', 'Maintenanceplant', 'MAINTENANCEPLANT'];
      for (var candidate in candidates) {
        if (columnNames.contains(candidate)) {
          businessAreaColumn = candidate;
          break;
        }
      }
      debugPrint("getFunctionalLocationsByBusinessArea: Using business location column '$businessAreaColumn'");

      // Build SELECT clause based on available columns - include system/subsystem fields
      final selectColumns = <String>[];
      if (columnNames.contains('FuncLocId')) selectColumns.add('FuncLocId');
      if (columnNames.contains('FuncLocation')) selectColumns.add('FuncLocation');
      if (columnNames.contains('FuncLocationName')) selectColumns.add('FuncLocationName');
      if (columnNames.contains('FuncDescription')) selectColumns.add('FuncDescription');
      if (columnNames.contains('TechObjectType')) selectColumns.add('TechObjectType');
      if (columnNames.contains('ObjectKey')) selectColumns.add('ObjectKey');
      if (columnNames.contains('SubSystem')) selectColumns.add('SubSystem');
      if (columnNames.contains('Systems')) selectColumns.add('Systems');
      if (selectColumns.isEmpty) {
        debugPrint("getFunctionalLocationsByBusinessArea: No recognized columns found, selecting all");
        selectColumns.add('*');
      }

      // Load data in batches to avoid memory errors
      const batchSize = 500;
      final List<FunctionalLocationModel> allResults = [];
      int offset = 0;

      if (businessAreaColumn == null) {
        debugPrint("getFunctionalLocationsByBusinessArea: BusinessLocation column not found, loading ALL functional locations in batches");
        while (true) {
          final results = await db.rawQuery('SELECT ${selectColumns.join(', ')} FROM $escapedTableName LIMIT $batchSize OFFSET $offset');
          if (results.isEmpty) break;
          for (var row in results) {
            try {
              allResults.add(FunctionalLocationModel.fromJson(row));
            } catch (e) {
              debugPrint("getFunctionalLocationsByBusinessArea: Error mapping row: $e");
            }
          }
          offset += batchSize;
          debugPrint("getFunctionalLocationsByBusinessArea: Loaded ${allResults.length} functional locations so far...");
        }
        debugPrint("getFunctionalLocationsByBusinessArea: Retrieved ${allResults.length} functional locations (all in batches)");
        return allResults;
      }

      // Load filtered data in batches
      while (true) {
        final results = await db.rawQuery(
          'SELECT ${selectColumns.join(', ')} FROM $escapedTableName WHERE "$businessAreaColumn" = ? LIMIT $batchSize OFFSET $offset',
          [businessArea],
        );
        if (results.isEmpty) break;
        for (var row in results) {
          try {
            allResults.add(FunctionalLocationModel.fromJson(row));
          } catch (e) {
            debugPrint("getFunctionalLocationsByBusinessArea: Error mapping row: $e");
          }
        }
        offset += batchSize;
        debugPrint("getFunctionalLocationsByBusinessArea: Loaded ${allResults.length} functional locations so far...");
      }

      // If no results found with business area filter, load ALL records as fallback in batches
      if (allResults.isEmpty) {
        debugPrint("getFunctionalLocationsByBusinessArea: No records for business area $businessArea, loading ALL functional locations as fallback in batches");
        offset = 0;
        while (true) {
          final results = await db.rawQuery('SELECT ${selectColumns.join(', ')} FROM $escapedTableName LIMIT $batchSize OFFSET $offset');
          if (results.isEmpty) break;
          for (var row in results) {
            try {
              allResults.add(FunctionalLocationModel.fromJson(row));
            } catch (e) {
              debugPrint("getFunctionalLocationsByBusinessArea: Error mapping row: $e");
            }
          }
          offset += batchSize;
        }
      }

      debugPrint("getFunctionalLocationsByBusinessArea: Retrieved ${allResults.length} functional locations for business area $businessArea");
      return allResults;
    } catch (e) {
      debugPrint('getFunctionalLocationsByBusinessArea error: $e');
      return [];
    }
  }

  // ON-DEMAND: Load equipment with SQL filtering (no batch loading of all data)
  Future<List<EquipmentModel>> getEquipmentsFiltered({
    int? businessArea,
    String? functionalLocationId,
    String? workCenter,
    int? limit, // No default limit - load all filtered results
  }) async {
    final db = await equipmentDatabase;
    try {
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final columns = await db.rawQuery("PRAGMA table_info($escapedTableName)");
      final columnNames = columns.map((c) => c['name']).toList();

      final flCol = columnNames.firstWhere(
            (c) => ['FunctionalLocation', 'functionalLocation', 'FUNCTIONALLOCATION'].contains(c),
        orElse: () => 'FunctionalLocation',
      );

      // If functionalLocationId is provided, query by it first (most specific filter)
      if (functionalLocationId != null && functionalLocationId.trim().isNotEmpty) {
        final raw = functionalLocationId.trim();
        final cleanCode = raw.contains(' - ') ? raw.split(' - ').first.trim() : raw;

        String flQuery = 'SELECT * FROM $escapedTableName WHERE TRIM(UPPER("$flCol")) = UPPER(?) OR TRIM(UPPER("$flCol")) = UPPER(?)';
        List<dynamic> flArgs = [cleanCode, raw];
        if (limit != null) flQuery += ' LIMIT $limit';

        debugPrint("getEquipmentsFiltered: FL exact query = $flQuery, args = $flArgs");
        var results = await db.rawQuery(flQuery, flArgs);

        if (results.isEmpty && cleanCode.isNotEmpty) {
          String likeQuery = 'SELECT * FROM $escapedTableName WHERE "$flCol" LIKE ?';
          if (limit != null) likeQuery += ' LIMIT $limit';
          debugPrint("getEquipmentsFiltered: FL LIKE query = $likeQuery, args = [%$cleanCode%]");
          results = await db.rawQuery(likeQuery, ['%$cleanCode%']);
        }

        if (results.isNotEmpty) {
          debugPrint("getEquipmentsFiltered: Retrieved ${results.length} equipments for functionalLocation: $cleanCode");
          return results.map((row) => EquipmentModel.fromJson(row)).toList();
        }
      }

      // Build WHERE clause with businessArea and workCenter filters
      final where = <String>[];
      final args = <dynamic>[];

      if (businessArea != null) {
        final baCol = columnNames.firstWhere(
              (c) => ['PlanningPlant', 'MaintenancePlant', 'BusinessArea', 'businessArea'].contains(c),
          orElse: () => 'PlanningPlant',
        );
        where.add('"$baCol" = ?');
        args.add(businessArea);
      }

      if (workCenter != null && workCenter.isNotEmpty) {
        final wcCol = columnNames.firstWhere(
              (c) => ['WorkCenter', 'workCenter', 'WORKCENTER'].contains(c),
          orElse: () => 'WorkCenter',
        );
        where.add('"$wcCol" = ?');
        args.add(workCenter);
      }

      // Execute filtered query with optional limit
      String query = 'SELECT * FROM $escapedTableName'
          '${where.isNotEmpty ? ' WHERE ${where.join(' AND ')}' : ''}';
      if (limit != null) {
        query += ' LIMIT $limit';
      }

      debugPrint("getEquipmentsFiltered fallback: Query = $query, args = $args");
      final results = await db.rawQuery(query, args);

      debugPrint("getEquipmentsFiltered fallback: Retrieved ${results.length} equipments");
      return results.map((row) => EquipmentModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getEquipmentsFiltered error: $e');
      return [];
    }
  }

  // LEGACY: Keep for backward compatibility (but this loads ALL data - avoid using)
  Future<List<EquipmentModel>> getEquipmentsByBusinessArea(int businessArea) async {
    final db = await equipmentDatabase;
    try {
      // Find the first user table dynamically
      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      // Get column names from equipment table
      final columns = await db.rawQuery("PRAGMA table_info($escapedTableName)");
      final columnNames = columns.map((c) => c['name']).toList();
      debugPrint("getEquipmentsByBusinessArea: $tableName columns: $columnNames");

      // Load data in batches to avoid memory errors
      const batchSize = 1000;
      final List<EquipmentModel> allResults = [];
      int offset = 0;

      // Cascading filter: business area -> PlanningPlant -> MaintenancePlant
      String? filterColumn;
      if (columnNames.contains('PlanningPlant')) {
        filterColumn = 'PlanningPlant';
        debugPrint("getEquipmentsByBusinessArea: Using PlanningPlant filter");
      } else if (columnNames.contains('MaintenancePlant')) {
        filterColumn = 'MaintenancePlant';
        debugPrint("getEquipmentsByBusinessArea: Using MaintenancePlant filter");
      } else {
        final baColumn = ['BusinessArea', 'businessArea', 'BUSINESSAREA']
            .firstWhere((c) => columnNames.contains(c), orElse: () => '');
        if (baColumn.isNotEmpty) {
          filterColumn = baColumn;
          debugPrint("getEquipmentsByBusinessArea: Using $baColumn filter");
        }
      }

      if (filterColumn != null) {
        // Load filtered data in batches
        while (true) {
          final results = await db.rawQuery(
            'SELECT * FROM $escapedTableName WHERE "$filterColumn" = ? LIMIT $batchSize OFFSET $offset',
            [businessArea],
          );
          if (results.isEmpty) break;
          for (var row in results) {
            try {
              allResults.add(EquipmentModel.fromJson(row));
            } catch (e) {
              debugPrint("getEquipmentsByBusinessArea: Error mapping row: $e");
            }
          }
          offset += batchSize;
          debugPrint("getEquipmentsByBusinessArea: Loaded ${allResults.length} equipments so far...");
        }
      }

      // If no results found with filter, load ALL records as fallback in batches
      if (allResults.isEmpty) {
        debugPrint("getEquipmentsByBusinessArea: No match found, loading ALL equipments in batches");
        offset = 0;
        while (true) {
          final results = await db.rawQuery('SELECT * FROM $escapedTableName LIMIT $batchSize OFFSET $offset');
          if (results.isEmpty) break;
          for (var row in results) {
            try {
              allResults.add(EquipmentModel.fromJson(row));
            } catch (e) {
              debugPrint("getEquipmentsByBusinessArea: Error mapping row: $e");
            }
          }
          offset += batchSize;
        }
      }

      debugPrint("getEquipmentsByBusinessArea: Total retrieved ${allResults.length} equipments for business area $businessArea");
      return allResults;
    } catch (e) {
      debugPrint('getEquipmentsByBusinessArea error: $e');
      return [];
    }
  }

  // NEW: JE View Databases
  Future<List<CorrFailureType>> getCorrFailureTypes() async {
    try {
      final db = await corrFailureTypeDatabase;
      debugPrint("getCorrFailureTypes: Opening corr failure type database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getCorrFailureTypes: Found ${results.length} corr failure types");
      if (results.isNotEmpty) {
        debugPrint("getCorrFailureTypes: First row columns: ${results.first.keys.toList()}");
        debugPrint("getCorrFailureTypes: First row data: ${results.first}");
      }

      return results.map((row) => CorrFailureType.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getCorrFailureTypes error: $e');
      return [];
    }
  }

  Future<List<UserStatus>> getUserStatuses() async {
    try {
      final db = await userStatusDatabase;
      debugPrint("getUserStatuses: Opening user status database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getUserStatuses: Found ${results.length} user statuses");
      if (results.isNotEmpty) {
        debugPrint("getUserStatuses: First row columns: ${results.first.keys.toList()}");
        debugPrint("getUserStatuses: First row data: ${results.first}");
      }

      return results.map((row) => UserStatus.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getUserStatuses error: $e');
      return [];
    }
  }

  /// Unit of measurement of a material (materialMaster.db); "N/A" when the
  /// master has none.
  Future<String> getMaterialUnit(int materialId) async {
    try {
      final db = await materialMasterDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return 'N/A';
      final rows = await db.rawQuery(
          'SELECT BaseUnitOfMeasure FROM "$t" WHERE MaterialId = ? LIMIT 1',
          [materialId]);
      final unit = rows.isEmpty ? '' : '${rows.first['BaseUnitOfMeasure'] ?? ''}'.trim();
      return (unit.isEmpty || unit.toUpperCase() == 'NULL') ? 'N/A' : unit;
    } catch (e) {
      debugPrint('getMaterialUnit error: $e');
      return 'N/A';
    }
  }

  Future<List<MaterialMaster>> getMaterialMasters() async {
    try {
      final db = await materialMasterDatabase;
      debugPrint("getMaterialMasters: Opening material master database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getMaterialMasters: Found ${results.length} material masters");

      if (results.isNotEmpty) {
        debugPrint("getMaterialMasters: First row columns: ${results.first.keys.toList()}");
        debugPrint("getMaterialMasters: First row data: ${results.first}");
      }

      return results.map((row) => MaterialMaster.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getMaterialMasters error: $e');
      return [];
    }
  }

  // NEW: RST View Databases
  Future<List<RstObjectPart>> getRstObjectPartsFromDb() async {
    try {
      final db = await rstObjectPartDatabase;
      debugPrint("getRstObjectPartsFromDb: Opening RST object part database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getRstObjectPartsFromDb: Found ${results.length} RST object parts");

      return results.map((row) => RstObjectPart.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getRstObjectPartsFromDb error: $e');
      return [];
    }
  }

  Future<List<RstFaultMaster>> getRstFaultMasters() async {
    try {
      final db = await rstFaultMasterDatabase;
      debugPrint("getRstFaultMasters: Opening RST fault master database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getRstFaultMasters: Found ${results.length} RST fault masters");

      return results.map((row) => RstFaultMaster.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getRstFaultMasters error: $e');
      return [];
    }
  }

  Future<List<RstOldRootCause>> getRstOldRootCauses() async {
    try {
      final db = await rstOldRootCauseDatabase;
      debugPrint("getRstOldRootCauses: Opening RST old root cause database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getRstOldRootCauses: Found ${results.length} RST old root causes");

      return results.map((row) => RstOldRootCause.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getRstOldRootCauses error: $e');
      return [];
    }
  }
  Future<String?> getFunctionalLocationPlant(int funcLocId) async {
    try {
      final db = await funLocDatabase;
      final t = await _funLocTable(db);
      if (t == null) return null;
      final rows = await db.rawQuery(
          'SELECT PlanningPlant FROM "$t" WHERE FuncLocId = ? LIMIT 1', [funcLocId]);
      final v = rows.isEmpty ? '' : '${rows.first['PlanningPlant'] ?? ''}'.trim();
      return (v.isEmpty || v.toLowerCase() == 'null') ? null : v;
    } catch (e) {
      debugPrint('getFunctionalLocationPlant error: $e');
      return null;
    }
  }
  /// StoreId -> Plant of every store location (StoreLocation.db).
  Future<Map<String, int>> getStorePlants() async {
    try {
      final db = await rstStoreLocationDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return {};
      final rows = await db.rawQuery('SELECT StoreId, Plant FROM "$t"');
      return {
        for (final r in rows)
          '${r['StoreId']}': int.tryParse('${r['Plant'] ?? ''}') ?? 0
      };
    } catch (e) {
      debugPrint('getStorePlants error: $e');
      return {};
    }
  }

  Future<List<StoreLocation>> getStoreLocations() async {
    try {
      final db = await rstStoreLocationDatabase;
      debugPrint("getStoreLocations: Opening store location database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getStoreLocations: Found ${results.length} store locations");

      if (results.isNotEmpty) {
        debugPrint("getStoreLocations: First row columns: ${results.first.keys.toList()}");
        debugPrint("getStoreLocations: First row data: ${results.first}");
      }

      return results.map((row) => StoreLocation.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getStoreLocations error: $e');
      return [];
    }
  }

  Future<List<ReasonForDelayModel>> getReasonsForDelay() async {
    try {
      final db = await reasonForDelayDatabase;
      debugPrint("getReasonsForDelay: Opening reason for delay database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getReasonsForDelay: Found ${results.length} reasons for delay");

      if (results.isNotEmpty) {
        debugPrint("getReasonsForDelay: First row columns: ${results.first.keys.toList()}");
        debugPrint("getReasonsForDelay: First row data: ${results.first}");
      }

      return results.map((row) => ReasonForDelayModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getReasonsForDelay error: $e');
      return [];
    }
  }

  Future<List<NatureOfWorkModel>> getNatureOfWorks() async {
    try {
      final db = await natureOfWorkDatabase;
      debugPrint("getNatureOfWorks: Opening nature of work database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getNatureOfWorks: Found ${results.length} nature of work entries");

      if (results.isNotEmpty) {
        debugPrint("getNatureOfWorks: First row columns: ${results.first.keys.toList()}");
        debugPrint("getNatureOfWorks: First row data: ${results.first}");
      }

      return results.map((row) => NatureOfWorkModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getNatureOfWorks error: $e');
      return [];
    }
  }

  /// Section Incharge maintenance form, department Rolling Stock: the Nature of
  /// Work dropdown, straight from natureOfWork.db (active rows), so it works
  /// without internet. [{label, value}] = WorkName / NatureWorkID.
  Future<List<Map<String, String>>> getMaintenanceNatureOfWorkOptions() async {
    try {
      final db = await natureOfWorkDatabase;
      final rows = await db.rawQuery(
          'SELECT NatureWorkID, WorkName FROM natureOfWork WHERE Status = 1 ORDER BY NatureWorkID');
      return [
        for (final r in rows)
          if ('${r['WorkName'] ?? ''}'.trim().isNotEmpty)
            {'label': '${r['WorkName']}'.trim(), 'value': '${r['NatureWorkID']}'}
      ];
    } catch (e) {
      debugPrint('getMaintenanceNatureOfWorkOptions error: $e');
      return [];
    }
  }

  /// The Failure Type dropdown of the same form, straight from
  /// RstFailureType.db (active rows, in the table's own order).
  Future<List<Map<String, String>>> getMaintenanceFailureTypeOptions() async {
    try {
      final db = await rstFailureTypeDatabase;
      final rows = await db.rawQuery(
          'SELECT Id, Type FROM RstFailureType WHERE IsActive = 1 ORDER BY CAST(OrderId AS INTEGER), Id');
      return [
        for (final r in rows)
          if ('${r['Type'] ?? ''}'.trim().isNotEmpty)
            {'label': '${r['Type']}'.trim(), 'value': '${r['Id']}'}
      ];
    } catch (e) {
      debugPrint('getMaintenanceFailureTypeOptions error: $e');
      return [];
    }
  }

  Future<List<FailureCategoryTypeModel>> getFailureCategoryTypes() async {
    try {
      final db = await failureCategoryTypeDatabase;
      debugPrint("getFailureCategoryTypes: Opening failure category type database");

      final tables = await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'");
      final tableNames = tables
          .map((t) => t['name'] as String)
          .where((name) => name != 'sqlite_sequence' && name != 'android_metadata')
          .toList();

      if (tableNames.isEmpty) return [];
      String tableName = tableNames.first;
      final escapedTableName = '"$tableName"';

      final results = await db.rawQuery('SELECT * FROM $escapedTableName');
      debugPrint("getFailureCategoryTypes: Found ${results.length} failure category types");

      if (results.isNotEmpty) {
        debugPrint("getFailureCategoryTypes: First row columns: ${results.first.keys.toList()}");
        debugPrint("getFailureCategoryTypes: First row data: ${results.first}");
      }

      return results.map((row) => FailureCategoryTypeModel.fromJson(row)).toList();
    } catch (e) {
      debugPrint('getFailureCategoryTypes error: $e');
      return [];
    }
  }

  // ===========================================================================
  // FAILURE FORM DROPDOWNS (offline) - functional location / equipment
  // Mirrors the online stored procedure (GetFunctionLocEquipmentNo...):
  //   dept + location  : WorkCenter, Location, Plant
  //   dept only        : WorkCenter, Plant
  //   location only    : Location, Plant, WorkCenter in the user's departments
  //   neither          : Plant, WorkCenter in the user's departments
  // Functional location also needs Status != 'Deletion Flag', and for business
  // area 1200 with work center SIG / AFC only 29 character codes are listed.
  // ===========================================================================

  final Map<int, List<int>> _plantsByBusinessArea = {};

  Future<List<int>> _plantsFor(int businessArea) async {
    final cached = _plantsByBusinessArea[businessArea];
    if (cached != null) return cached;
    var plants = <int>[];
    try {
      final db = await plantDatabase;
      final rows = await db.rawQuery(
          'SELECT DISTINCT Plant FROM plantMAster WHERE BusinessArea = ?',
          [businessArea]);
      plants = rows
          .map((r) => int.tryParse('${r['Plant']}') ?? 0)
          .where((p) => p > 0)
          .toList();
    } catch (e) {
      debugPrint('_plantsFor: plant table unavailable: $e');
    }
    if (plants.isEmpty) {
      // Fallback: the plants used by that business area's functional locations.
      try {
        final db = await funLocDatabase;
        final t = await _firstUserTable(db);
        if (t != null) {
          final rows = await db.rawQuery(
              'SELECT DISTINCT PlanningPlant AS p FROM "$t" WHERE BusinessArea = ?',
              [businessArea]);
          plants = rows
              .map((r) => int.tryParse('${r['p']}') ?? 0)
              .where((p) => p > 0)
              .toList();
        }
      } catch (e) {
        debugPrint('_plantsFor fallback error: $e');
      }
    }
    if (plants.isNotEmpty) _plantsByBusinessArea[businessArea] = plants;
    return plants;
  }

  Future<int?> getDeptIdByName(String name) async {
    try {
      final db = await deptDatabase;
      final rows = await db.rawQuery(
          'SELECT DeptId FROM deptMaster WHERE lower(trim(DeptName)) = ? LIMIT 1',
          [name.trim().toLowerCase()]);
      return rows.isEmpty ? null : int.tryParse('${rows.first['DeptId']}');
    } catch (e) {
      debugPrint('getDeptIdByName error: $e');
      return null;
    }
  }

  Future<int?> getDeptIdByCode(String code) async {
    try {
      final db = await deptDatabase;
      final rows = await db.rawQuery(
          'SELECT DeptId FROM deptMaster WHERE upper(trim(DeptCode)) = ? LIMIT 1',
          [code.trim().toUpperCase()]);
      return rows.isEmpty ? null : int.tryParse('${rows.first['DeptId']}');
    } catch (e) {
      debugPrint('getDeptIdByCode error: $e');
      return null;
    }
  }

  Future<String?> getUserNameById(int userId) async {
    try {
      final db = await userDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return null;
      final rows = await db.rawQuery(
          'SELECT UserName FROM "$t" WHERE UserId = ? LIMIT 1', [userId]);
      return rows.isEmpty ? null : rows.first['UserName']?.toString();
    } catch (e) {
      debugPrint('getUserNameById error: $e');
      return null;
    }
  }

  Future<String?> getDeptCodeById(int deptId) async {
    try {
      final db = await deptDatabase;
      final rows = await db.rawQuery(
          'SELECT DeptCode FROM deptMaster WHERE DeptId = ? LIMIT 1', [deptId]);
      return rows.isEmpty ? null : rows.first['DeptCode']?.toString();
    } catch (e) {
      debugPrint('getDeptCodeById error: $e');
      return null;
    }
  }

  Future<List<String>> getDeptCodesByIds(Iterable<int> deptIds) async {
    final codes = <String>{};
    for (final id in deptIds) {
      final c = await getDeptCodeById(id);
      if (c != null && c.trim().isNotEmpty) codes.add(c.trim());
    }
    return codes.toList();
  }

  Future<String?> getLocationCodeById(int locationTypeId) async {
    try {
      final db = await locationDatabase;
      final rows = await db.rawQuery(
          'SELECT LocationTypeCode FROM locationMaster WHERE LocationTypeId = ? LIMIT 1',
          [locationTypeId]);
      return rows.isEmpty ? null : rows.first['LocationTypeCode']?.toString();
    } catch (e) {
      debugPrint('getLocationCodeById error: $e');
      return null;
    }
  }

  Future<int?> getLocationIdByCode(String code) async {
    try {
      final db = await locationDatabase;
      final rows = await db.rawQuery(
          'SELECT LocationTypeId FROM locationMaster WHERE LocationTypeCode = ? LIMIT 1',
          [code.trim()]);
      return rows.isEmpty ? null : int.tryParse('${rows.first['LocationTypeId']}');
    } catch (e) {
      debugPrint('getLocationIdByCode error: $e');
      return null;
    }
  }

  String _inList(Iterable<Object> values, List<Object?> args) {
    final list = values.toList();
    args.addAll(list);
    return '(${List.filled(list.length, '?').join(',')})';
  }

  /// Functional locations for the failure form.
  /// Rows: FuncLocId, FuncLocation, FuncDescription, TechObjectType (system),
  /// SubSystem, WorkCenter, Location.
  Future<List<Map<String, dynamic>>> queryFailureFunctionalLocations({
    required int businessArea,
    List<String> workCenters = const [],
    String? locationCode,
    List<String> userWorkCenters = const [],
  }) async {
    try {
      final db = await funLocDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final plants = await _plantsFor(businessArea);
      if (plants.isEmpty) return [];

      final wcs = workCenters.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      final loc = (locationCode ?? '').trim();
      final args = <Object?>[];
      final where = <String>[
        "Status NOT IN ('Deletion Flag')",
        'PlanningPlant IN ${_inList(plants, args)}',
      ];

      if (wcs.isNotEmpty) {
        where.add('WorkCenter IN ${_inList(wcs, args)}');
        if (loc.isNotEmpty) {
          where.add('Location = ?');
          args.add(loc);
        }
        // SIG / AFC at business area 1200 list only 29 character codes.
        if (businessArea == 1200 &&
            wcs.any((w) => w.toUpperCase() == 'SIG' || w.toUpperCase() == 'AFC')) {
          where.add(
              "(WorkCenter NOT IN ('SIG','AFC') OR length(FuncLocation) = 29)");
        }
      } else {
        if (userWorkCenters.isEmpty) return [];
        where.add('WorkCenter IN ${_inList(userWorkCenters, args)}');
        if (loc.isNotEmpty) {
          where.add('Location = ?');
          args.add(loc);
        } else if (businessArea == 1200) {
          // Neither department nor location chosen: apply the code length rule.
          where.add(
              "(WorkCenter NOT IN ('SIG','AFC') OR length(FuncLocation) = 29)");
        }
      }

      return await db.rawQuery(
          'SELECT FuncLocId, FuncLocation, FuncDescription, TechObjectType, '
          'SubSystem, WorkCenter, Location FROM "$t" '
          'WHERE ${where.join(' AND ')} ORDER BY FuncLocation',
          args);
    } catch (e) {
      debugPrint('queryFailureFunctionalLocations error: $e');
      return [];
    }
  }

  /// One functional location (system / sub system come from this row).
  Future<Map<String, dynamic>?> getFailureFunctionalLocationRow(
      int funcLocId) async {
    try {
      final db = await funLocDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return null;
      final rows = await db.rawQuery(
          'SELECT FuncLocId, FuncLocation, FuncDescription, TechObjectType, '
          'SubSystem, WorkCenter, Location FROM "$t" WHERE FuncLocId = ? LIMIT 1',
          [funcLocId]);
      return rows.isEmpty ? null : rows.first;
    } catch (e) {
      debugPrint('getFailureFunctionalLocationRow error: $e');
      return null;
    }
  }

  /// Id of a functional location from its code (the OCC lists send the code
  /// only); null when it is not in the local master data.
  Future<int?> getFailureFunctionalLocationIdByCode(String code) async {
    try {
      final db = await funLocDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return null;
      final rows = await db.rawQuery(
          'SELECT FuncLocId FROM "$t" WHERE FuncLocation = ? LIMIT 1', [code.trim()]);
      return rows.isEmpty ? null : int.tryParse('${rows.first['FuncLocId']}');
    } catch (e) {
      debugPrint('getFailureFunctionalLocationIdByCode error: $e');
      return null;
    }
  }

  /// Equipment for the failure form. With [funcLocCode] the list is that
  /// functional location's equipment; otherwise it follows the same
  /// department / location rules as the functional location list.
  /// Rows: EquipId, EquipNo, EquipDesc, FunctionalLocation.
  Future<List<Map<String, dynamic>>> queryFailureEquipments({
    required int businessArea,
    String? funcLocCode,
    List<String> workCenters = const [],
    String? locationCode,
    List<String> userWorkCenters = const [],
  }) async {
    try {
      final db = await equipmentDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final args = <Object?>[];
      final where = <String>[];

      final fl = (funcLocCode ?? '').trim();
      if (fl.isNotEmpty) {
        where.add('FunctionalLocation = ?');
        args.add(fl);
      } else {
        final plants = await _plantsFor(businessArea);
        if (plants.isEmpty) return [];
        where.add('PlanningPlant IN ${_inList(plants, args)}');
        final wcs = workCenters.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
        final loc = (locationCode ?? '').trim();
        if (wcs.isNotEmpty) {
          where.add('WorkCenter IN ${_inList(wcs, args)}');
          if (loc.isNotEmpty) {
            where.add('Location = ?');
            args.add(loc);
          }
        } else {
          if (userWorkCenters.isEmpty) return [];
          where.add('WorkCenter IN ${_inList(userWorkCenters, args)}');
          if (loc.isNotEmpty) {
            where.add('Location = ?');
            args.add(loc);
          }
        }
      }

      return await db.rawQuery(
          'SELECT EquipId, EquipNo, EquipDesc, FunctionalLocation FROM "$t" '
          'WHERE ${where.join(' AND ')} ORDER BY EquipNo',
          args);
    } catch (e) {
      debugPrint('queryFailureEquipments error: $e');
      return [];
    }
  }

  /// Failure category type options for the failure forms, from the bundled
  /// failure_categorytype.db: active rows only, in OrderNo order.
  /// Rows: ID (value), FailureCategoryType (label).
  Future<List<Map<String, dynamic>>> getFailureCategoryTypeOptions() async {
    try {
      final db = await failureCategoryDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      return await db.rawQuery(
          'SELECT ID, FailureCategoryType, MIN(OrderNo) AS OrderNo FROM "$t" '
          'WHERE IsActive = 1 GROUP BY ID, FailureCategoryType ORDER BY OrderNo, ID');
    } catch (e) {
      debugPrint('getFailureCategoryTypeOptions error: $e');
      return [];
    }
  }

  /// Junior Engineers of a department in the user's business area (role id 4),
  /// from the bundled UserMaster.db. Used for Person Responsible when a
  /// Section Incharge creates or edits a failure.
  /// Returns {UserId, UserName (the display label, "Mr.Name - EmpCode")}.
  Future<List<Map<String, dynamic>>> getJuniorEngineersForDepartment({
    required int deptId,
    int? businessArea,
  }) async {
    try {
      final db = await userDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final args = <Object?>[4, deptId];
      var ba = '';
      if (businessArea != null) {
        ba = ' AND BusinessArea = ?';
        args.add(businessArea);
      }
      final rows = await db.rawQuery(
          'SELECT DISTINCT UserId, UserName, Initial, FirstName, LastName, EmpCode '
          'FROM "$t" WHERE RoleId = ? AND DeptId = ?$ba ORDER BY UserName',
          args);
      final seen = <int>{};
      final out = <Map<String, dynamic>>[];
      for (final r in rows) {
        final id = int.tryParse('${r['UserId']}');
        if (id == null || id <= 0 || !seen.add(id)) continue;
        var label = _cleanMasterText(r['UserName']);
        if (label.isEmpty) {
          final first = _cleanMasterText(r['FirstName']);
          final last = _cleanMasterText(r['LastName']);
          final initial = _cleanMasterText(r['Initial']);
          final emp = _cleanMasterText(r['EmpCode']);
          label = '${initial.isEmpty ? '' : '$initial.'}$first${last.isEmpty ? '' : ' $last'}'
              '${emp.isEmpty ? '' : ' - $emp'}';
        }
        if (label.trim().isEmpty) continue;
        out.add({'UserId': id, 'UserName': label.trim()});
      }
      return out;
    } catch (e) {
      debugPrint('getJuniorEngineersForDepartment error: $e');
      return [];
    }
  }

  /// The master data stores a missing system / sub system as the text 'NULL'.
  String _cleanMasterText(dynamic v) {
    final s = v?.toString().trim() ?? '';
    return s.toUpperCase() == 'NULL' ? '' : s;
  }

  final Map<String, List<Map<String, dynamic>>> _systemPairsCache = {};

  /// System / sub system choices for a chosen functional location.
  /// - Both known on the row: that single pair (filled in automatically).
  /// - Only the system known: the sub systems used with that system in the
  ///   same work center.
  /// - Neither known (about 1 in 5 rows): every system / sub system of the
  ///   row's work center, so the user can pick them.
  /// Pairs are {system, subSystem}.
  Future<List<Map<String, dynamic>>> getFailureSystemPairsForFunctionalLocation(
      int funcLocId, {required int businessArea,
      List<String>? departmentWorkCenters}) async {
    final row = await getFailureFunctionalLocationRow(funcLocId);
    if (row == null) return [];
    final system = _cleanMasterText(row['TechObjectType']);
    final sub = _cleanMasterText(row['SubSystem']);
    if (system.isNotEmpty && sub.isNotEmpty) {
      return [
        {'system': system, 'subSystem': sub}
      ];
    }

    // The selected department(s) decide the work centers when given, else the
    // work center of the functional location row.
    final rowWc = _cleanMasterText(row['WorkCenter']);
    final wcs = (departmentWorkCenters ?? const <String>[])
        .where((e) => e.trim().isNotEmpty)
        .toList();
    final codes = wcs.isNotEmpty ? wcs : <String>[rowWc];
    final merged = <String, List<String>>{};
    for (final wc in codes) {
      final cacheKey = '$businessArea|$wc';
      var part = _systemPairsCache[cacheKey];
      if (part == null) {
        part = await getFailureSystemSubsystems(
            businessArea: businessArea, workCenter: wc.isEmpty ? null : wc);
        _systemPairsCache[cacheKey] = part;
      }
      for (final g in part) {
        final list = merged.putIfAbsent(g['system'].toString(), () => <String>[]);
        for (final ss in (g['subSystem'] as List)) {
          if (!list.contains(ss.toString())) list.add(ss.toString());
        }
      }
    }
    final grouped = merged.entries
        .map((e) => <String, dynamic>{'system': e.key, 'subSystem': e.value})
        .toList();

    final pairs = <Map<String, dynamic>>[];
    for (final g in grouped) {
      final s = g['system']?.toString() ?? '';
      if (system.isNotEmpty && s != system) continue;
      for (final ss in (g['subSystem'] as List)) {
        pairs.add({'system': s, 'subSystem': ss.toString()});
      }
      if ((g['subSystem'] as List).isEmpty) {
        pairs.add({'system': s, 'subSystem': ''});
      }
    }
    if (pairs.isEmpty && system.isNotEmpty) {
      pairs.add({'system': system, 'subSystem': sub});
    }
    return pairs;
  }

  /// System -> sub systems for a department (OCC role picks them freely).
  /// Same row shape as the API: [{system, subSystem: [..]}].
  Future<List<Map<String, dynamic>>> getFailureSystemSubsystems({
    required int businessArea,
    String? workCenter,
  }) async {
    try {
      final db = await funLocDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final plants = await _plantsFor(businessArea);
      if (plants.isEmpty) return [];
      final args = <Object?>[];
      final where = <String>[
        "Status NOT IN ('Deletion Flag')",
        'PlanningPlant IN ${_inList(plants, args)}',
        "TechObjectType IS NOT NULL AND TechObjectType NOT IN ('', 'NULL')",
      ];
      final wc = (workCenter ?? '').trim();
      if (wc.isNotEmpty) {
        where.add('WorkCenter = ?');
        args.add(wc);
      }
      final rows = await db.rawQuery(
          'SELECT DISTINCT TechObjectType AS system, SubSystem AS sub FROM "$t" '
          'WHERE ${where.join(' AND ')} ORDER BY 1, 2',
          args);
      final grouped = <String, List<String>>{};
      for (final r in rows) {
        final sys = r['system']?.toString().trim() ?? '';
        if (sys.isEmpty) continue;
        final list = grouped.putIfAbsent(sys, () => <String>[]);
        final sub = _cleanMasterText(r['sub']);
        if (sub.isNotEmpty) list.add(sub);
      }
      return grouped.entries
          .map((e) => <String, dynamic>{'system': e.key, 'subSystem': e.value})
          .toList();
    } catch (e) {
      debugPrint('getFailureSystemSubsystems error: $e');
      return [];
    }
  }

  /// Date of the data that shipped in the asset databases (older of the two
  /// newest UpdatedOn values, minus a day). The first delta sync starts from
  /// here so nothing changed after the export is missed.
  Future<String?> getMasterBaselineDate() async {
    try {
      final dates = <String>[];
      for (final db in [await funLocDatabase, await equipmentDatabase]) {
        final t = await _firstUserTable(db);
        if (t == null) continue;
        final rows = await db.rawQuery(
            "SELECT MAX(UpdatedOn) AS m FROM \"$t\" WHERE UpdatedOn LIKE '20__-__-__%'");
        final m = rows.isEmpty ? null : rows.first['m']?.toString();
        if (m != null && m.length >= 10) dates.add(m.substring(0, 10));
      }
      if (dates.isEmpty) return null;
      dates.sort();
      final oldest = DateTime.tryParse(dates.first);
      if (oldest == null) return null;
      final d = oldest.subtract(const Duration(days: 1));
      return '${d.year.toString().padLeft(4, '0')}-'
          '${d.month.toString().padLeft(2, '0')}-'
          '${d.day.toString().padLeft(2, '0')}';
    } catch (e) {
      debugPrint('getMasterBaselineDate error: $e');
      return null;
    }
  }

  /// Runs a write on an asset database; if SQLite says the file was moved or is
  /// read-only (the file was replaced under the open connection), drops the
  /// stale connection and retries once on a fresh one.
  Future<void> _retryIfDbMoved(
      Future<void> Function() action, Future<void> Function() reset) async {
    try {
      await action();
    } on DatabaseException catch (e) {
      final m = e.toString().toLowerCase();
      if (!m.contains('readonly') && !m.contains('dbmoved')) rethrow;
      debugPrint('Asset database was moved, reopening and retrying: $e');
      await reset();
      await action();
    }
  }

  /// True for values the sync must not write over existing data: null or blank.
  bool _isBlankSyncValue(Object? v) => v == null || (v is String && v.trim().isEmpty);

  /// Inserts new rows and, for rows that already exist, updates only the
  /// columns the API actually sent. (The API rows omit system, sub system,
  /// business area ...; INSERT OR REPLACE would have wiped them locally.)
  Future<void> _mergeMasterRows(
    Database db,
    String table,
    String keyColumn,
    List<Map<String, Object?>> inserts,
    List<Map<String, Object?>> updates, {
    void Function(int done, int total)? onProgress,
  }) async {
    // Written in chunks (one transaction each) so a large sync reports
    // progress and lets the UI breathe instead of looking stuck.
    const chunk = 2000;
    for (var start = 0; start < inserts.length; start += chunk) {
      final end = (start + chunk < inserts.length) ? start + chunk : inserts.length;
      final batch = db.batch();
      for (var i = start; i < end; i++) {
        final key = inserts[i][keyColumn];
        if (key == null) continue;
        batch.insert('"$table"', inserts[i],
            conflictAlgorithm: ConflictAlgorithm.ignore);
        final changed = Map<String, Object?>.from(updates[i])
          ..removeWhere((k, v) => k == keyColumn || _isBlankSyncValue(v));
        if (changed.isNotEmpty) {
          batch.update('"$table"', changed,
              where: '$keyColumn = ?', whereArgs: [key]);
        }
      }
      await batch.commit(noResult: true);
      onProgress?.call(end, inserts.length);
      await Future<void>.delayed(Duration.zero);
    }
  }

  // ===========================================================================
  // Master data of MasterDataLogin / getMasterDataSync written into the bundled
  // databases the dropdowns read: rows that exist are updated with the values
  // the server sent, new rows are added (see _mergeMasterRows).
  // ===========================================================================

  Object? _masterValue(Object? v) => v is bool ? (v ? 1 : 0) : v;

  Future<void> _upsertAssetRows(
    Database db,
    String keyColumn,
    List<dynamic> apiRows,
    Map<String, String> columns, // local column -> name in the API row
    Map<String, Object?> insertDefaults,
  ) async {
    final t = await _firstUserTable(db);
    if (t == null) return;
    // The bundled tables have no key, so "insert if new" would add the same row
    // again at every sync: drop the copies made so far (keep the first row of
    // each key) and make the key unique.
    try {
      await db.execute(
          'DELETE FROM "$t" WHERE rowid NOT IN (SELECT MIN(rowid) FROM "$t" GROUP BY $keyColumn)');
      await db.execute(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_key_${keyColumn.toLowerCase()} ON "$t"($keyColumn)');
    } catch (e) {
      debugPrint('_upsertAssetRows: key of $t: $e');
    }
    final inserts = <Map<String, Object?>>[];
    final updates = <Map<String, Object?>>[];
    for (final r in apiRows) {
      if (r is! Map) continue;
      final sent = <String, Object?>{
        for (final e in columns.entries) e.key: _masterValue(r[e.value]),
      };
      updates.add(sent);
      inserts.add({
        ...insertDefaults,
        ...Map<String, Object?>.from(sent)..removeWhere((k, v) => v == null),
      });
    }
    await _mergeMasterRows(db, t, keyColumn, inserts, updates);
  }

  Future<void> upsertDepartmentsToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await deptDatabase,
          'DeptId',
          rows,
          {'DeptId': 'deptId', 'DeptName': 'deptName', 'DeptCode': 'workCenter'},
          {'IsActive': 1, 'IsONM': 1});

  Future<void> upsertNotificationTypesToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await notificationTypeDatabase,
          'ID',
          rows,
          {
            'ID': 'notificationTypeId',
            'NotificationType': 'notificationType',
            'Description': 'notificationType',
            'CreatedOn': 'createdOn',
          },
          {'IsActive': 1});

  Future<void> upsertFailureCategoryTypesToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await failureCategoryDatabase,
          'ID',
          rows,
          {
            'ID': 'id',
            'FailureCategoryType': 'failureCategoryType',
            'Description': 'failureCategoryType',
            'OrderNo': 'orderNo',
          },
          {'IsActive': 1});

  Future<void> upsertPlantsToMaster(List<dynamic> rows) async {
    await _upsertAssetRows(
        await plantDatabase,
        'Plant',
        rows,
        {
          'Plant': 'plant',
          'Name1': 'name1',
          'Name2': 'name2',
          'BusinessArea': 'businessArea',
        },
        {});
    _plantsByBusinessArea.clear();
  }

  Future<void> upsertActionMastersToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await actionTakenDatabase,
          'ID',
          rows,
          {
            'ID': 'id',
            'SystemGroup': 'systemGroup',
            'ActionCode': 'actionCode',
            'ActionDescr': 'actionDescr',
            'IsActive': 'isActive',
          },
          {'IsActive': 1, 'ObjectCode': 'NULL', 'FaultCode': 'NULL'});

  Future<void> upsertRcaCategoriesToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await rcaFailureCategoryDatabase,
          'FailureCategoryId',
          rows,
          {
            'FailureCategoryId': 'failureCategoryId',
            'Systems': 'systems',
            'FailureCategory': 'failureCategory',
            'WorkCenter': 'workCenter',
            'BusinessArea': 'businessArea',
            'CreatedOn': 'createdOn',
            'CreatedBy': 'createdBy',
            'IsActive': 'isActive',
            'SubSystem': 'subSystem',
          },
          {'IsActive': 1});

  Future<void> upsertRcaCausesToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await causeOfFailureDatabase,
          'CauseOfFailureId',
          rows,
          {
            'CauseOfFailureId': 'causeOfFailureId',
            'Cause': 'cause',
            'FailureCategoryId': 'failureCategoryId',
            'Systems': 'systems',
            'WorkCenter': 'workCenter',
            'BusinessArea': 'businessArea',
            'IsActive': 'isActive',
            'subSystem': 'subSystem',
          },
          {'IsActive': 1});

  Future<void> upsertRcaRootCausesToMaster(List<dynamic> rows) async =>
      _upsertAssetRows(
          await rootCauseDatabase,
          'RootCauseId',
          rows,
          {
            'RootCauseId': 'rootCauseId',
            'RootCause': 'rootCause',
            'CauseOfFailureId': 'causeOfFailureId',
            'FailureCategoryId': 'failureCategoryId',
            'Systems': 'systems',
            'WorkCenter': 'workCenter',
            'BusinessArea': 'businessArea',
            'IsActive': 'isActive',
            'subSystems': 'subSystems',
          },
          {'IsActive': 1});

  /// Merges functional locations from the API sync into the table the
  /// dropdowns read. New rows get status 'Created' when the API sends none
  /// (a NULL status is filtered out by the Deletion Flag check); existing
  /// rows keep every value the API did not send.
  Future<void> upsertFunctionalLocationsToMaster(List<dynamic> rows,
      {void Function(int done, int total)? onProgress}) =>
      _retryIfDbMoved(
          () => _upsertFunctionalLocationsToMasterOnce(rows, onProgress: onProgress),
          () async {
            try {
              await _funLocDatabase?.close();
            } catch (_) {}
            _funLocDatabase = null;
          });

  Future<void> _upsertFunctionalLocationsToMasterOnce(List<dynamic> rows,
      {void Function(int done, int total)? onProgress}) async {
    final db = await funLocDatabase;
    final t = await _firstUserTable(db);
    if (t == null) return;
    final now = DateTime.now().toIso8601String();
    final inserts = <Map<String, Object?>>[];
    final updates = <Map<String, Object?>>[];
    for (final r in rows) {
      if (r is! Map) continue;
      final code = r['funcLocation']?.toString() ?? '';
      final desc = r['funcDescription']?.toString() ?? '';
      final sent = <String, Object?>{
        'FuncLocId': r['funcLocId'],
        'FuncLocation': code,
        'FuncDescription': desc,
        'FuncLocationName': r['funcLocationName'],
        'ObjectNumber': r['objectNumber'],
        'PlanningPlant': r['planningPlant'],
        'MaintenancePlant': r['maintenancePlant'],
        'Room': r['room'],
        'TechObjectType': r['techObjectType'] ?? r['system'],
        'ObjectKey': r['objectKey'],
        'SubSystem': r['subSystem'],
        'BusinessArea': r['businessArea'],
        'WorkCenter': r['workCenter'],
        'Location': r['location'],
        'CreatedOn': r['createdOn'],
        'UpdatedOn': r['updatedOn'],
        'Status': r['status'],
      };
      updates.add(sent);
      inserts.add({
        ...sent,
        'FuncLocationName': sent['FuncLocationName'] ??
            (desc.isEmpty ? code : '$code - $desc'),
        'MaintenancePlant': sent['MaintenancePlant'] ?? sent['PlanningPlant'],
        'ObjectKey': sent['ObjectKey'] ?? code,
        'UpdatedOn': sent['UpdatedOn'] ?? now,
        'Status': _isBlankSyncValue(sent['Status']) ? 'Created' : sent['Status'],
      });
    }
    await _mergeMasterRows(db, t, 'FuncLocId', inserts, updates,
        onProgress: onProgress);
  }

  /// Writes the users from the API sync into UserMaster.db (the table Person
  /// Responsible reads), so a newly added Junior Engineer shows up. UserMaster
  /// has one row per user / role / department / business area (and exact
  /// duplicates), so for every API row the old rows with that key are removed
  /// and one fresh row is inserted. Users the API does not send stay as they are.
  Future<void> upsertUsersToMaster(List<dynamic> rows,
      {void Function(int done, int total)? onProgress}) =>
      _retryIfDbMoved(
          () => _upsertUsersToMasterOnce(rows, onProgress: onProgress),
          () async {
            try {
              await _userDatabase?.close();
            } catch (_) {}
            _userDatabase = null;
          });

  /// Applies the user changes of MasterDataLogin / getMasterDataSync, one entry
  /// per user {userId, action, addedRights, removedRights}:
  ///  DELETE     the user is gone or inactive: all their rows are removed
  ///  NO_RIGHTS  the user keeps no right: all their rows are removed
  ///  NEW        a new user: the added rights are stored (none yet = nothing)
  ///  UPSERT     profile or role / department / designation names changed: the
  ///             removed rights go, the added rights are stored, and the profile
  ///             (name, email, code, area, designation) is updated on every row
  ///  RIGHTS     only rights added / removed
  /// A right without a role is the user alone (no right): it is not stored,
  /// so the user does not appear in any user list.
  Future<void> applyUserChanges(List<dynamic> changes) =>
      _retryIfDbMoved(() => _applyUserChangesOnce(changes), () async {
        try {
          await _userDatabase?.close();
        } catch (_) {}
        _userDatabase = null;
      });

  Future<void> _applyUserChangesOnce(List<dynamic> changes) async {
    final db = await userDatabase;
    final t = await _firstUserTable(db);
    if (t == null) return;
    for (final c in changes) {
      if (c is! Map) continue;
      final userId = int.tryParse('${c['userId']}');
      if (userId == null || userId <= 0) continue;
      final action = '${c['action'] ?? ''}'.trim().toUpperCase();
      List<Map> rights(String key) => [
            for (final r in (c[key] as List? ?? const []))
              if (r is Map) r
          ];
      final added = rights('addedRights');
      final removed = rights('removedRights');
      String right(Map r) =>
          'role=${r['roleId']}(${r['roleDescr']}) dept=${r['deptId']} area=${r['businessArea']}';
      debugPrint('applyUserChanges: user $userId $action '
          'added=[${added.map(right).join('; ')}] '
          'removed=[${removed.map(right).join('; ')}]');

      if (action == 'DELETE' || action == 'NO_RIGHTS') {
        final n = await db.delete('"$t"', where: 'UserId = ?', whereArgs: [userId]);
        debugPrint('applyUserChanges: user $userId: $n rows removed');
        continue;
      }

      for (final r in removed) {
        await db.delete('"$t"',
            where: 'UserId = ? AND RoleId IS ? AND DeptId IS ?',
            whereArgs: [userId, r['roleId'], r['deptId']]);
      }
      final withRole = [
        for (final r in added)
          if (r['roleId'] != null) {...r, 'userId': userId}
      ];
      if (withRole.isNotEmpty) await _upsertUsersToMasterOnce(withRole);

      // The profile is the same on every row of the user.
      if (added.isNotEmpty) {
        final p = added.first;
        var userName = _cleanMasterText(p['userName']);
        if (userName.isEmpty) {
          userName = '${_cleanMasterText(p['firstName'])} ${_cleanMasterText(p['lastName'])}'
              .trim();
        }
        await db.update(
          '"$t"',
          {
            'Initial': p['initial'],
            'FirstName': p['firstName'],
            'LastName': p['lastName'],
            'EmailId': p['emailId'],
            'EmpCode': p['empCode'],
            if (userName.isNotEmpty) 'UserName': userName,
            'BusinessArea': p['businessArea'],
            'DesignationID': p['designationID'],
            'DesignationName': p['designationName'],
          },
          where: 'UserId = ?',
          whereArgs: [userId],
        );
      }
      final now = await db.rawQuery(
          'SELECT DISTINCT RoleId, DeptId, BusinessArea FROM "$t" WHERE UserId = ?',
          [userId]);
      debugPrint('applyUserChanges: user $userId now has '
          '${now.map((r) => 'role=${r['RoleId']} dept=${r['DeptId']} area=${r['BusinessArea']}').toList()}');
    }
  }

  Future<void> _upsertUsersToMasterOnce(List<dynamic> rows,
      {void Function(int done, int total)? onProgress}) async {
    final db = await userDatabase;
    final t = await _firstUserTable(db);
    if (t == null) return;
    final now = DateTime.now().toIso8601String();
    const chunk = 1000;
    for (var start = 0; start < rows.length; start += chunk) {
      final end = (start + chunk < rows.length) ? start + chunk : rows.length;
      final batch = db.batch();
      for (var i = start; i < end; i++) {
        final r = rows[i];
        if (r is! Map) continue;
        final userId = int.tryParse('${r['userId']}');
        if (userId == null || userId <= 0) continue;
        final first = _cleanMasterText(r['firstName']);
        final last = _cleanMasterText(r['lastName']);
        final initial = _cleanMasterText(r['initial']);
        final emp = _cleanMasterText(r['empCode']);
        var userName = _cleanMasterText(r['userName']);
        if (userName.isEmpty) {
          userName = '${initial.isEmpty ? '' : '$initial.'}$first'
              '${last.isEmpty ? '' : ' $last'}${emp.isEmpty ? '' : ' - $emp'}'
              .trim();
        }
        final roleId = r['roleId'];
        final deptId = r['deptId'];
        final ba = r['businessArea'];
        batch.delete('"$t"',
            where: 'UserId = ? AND RoleId IS ? AND DeptId IS ? AND BusinessArea IS ?',
            whereArgs: [userId, roleId, deptId, ba]);
        batch.insert('"$t"', {
          'UserId': userId,
          'Initial': r['initial'],
          'FirstName': r['firstName'],
          'LastName': r['lastName'],
          'EmailId': r['emailId'],
          'EmpCode': r['empCode'],
          'UserName': userName,
          'DeptId': deptId,
          'DeptName': r['deptName'],
          'RoleId': roleId,
          'RoleDescr': r['roleDescr'],
          'BusinessArea': ba,
          'DesignationID': r['designationID'],
          'DesignationName': r['designationName'],
          'UpdatedOn': r['updatedOn'] ?? now,
        });
      }
      await batch.commit(noResult: true);
      onProgress?.call(end, rows.length);
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Merges equipment from the API sync into the equipment dropdown table.
  Future<void> upsertEquipmentsToMaster(List<dynamic> rows,
      {void Function(int done, int total)? onProgress}) =>
      _retryIfDbMoved(
          () => _upsertEquipmentsToMasterOnce(rows, onProgress: onProgress),
          () async {
            try {
              await _equipmentDatabase?.close();
            } catch (_) {}
            _equipmentDatabase = null;
          });

  Future<void> _upsertEquipmentsToMasterOnce(List<dynamic> rows,
      {void Function(int done, int total)? onProgress}) async {
    final db = await equipmentDatabase;
    final t = await _firstUserTable(db);
    if (t == null) return;
    final now = DateTime.now().toIso8601String();
    final inserts = <Map<String, Object?>>[];
    final updates = <Map<String, Object?>>[];
    for (final r in rows) {
      if (r is! Map) continue;
      final sent = <String, Object?>{
        'EquipId': r['equipId'],
        'EquipNo': r['equipNo'],
        'EquipDesc': r['equipDesc'],
        'ObjectNo': r['objectNo'],
        'EquipStatus': r['equipStatus'],
        'PlanningPlant': r['planningPlant'],
        'WorkCenter': r['workCenter'],
        'MaintenancePlant': r['maintenancePlant'],
        'Location': r['location'],
        'FunctionalLocation': r['functionalLocation'],
        'Room': r['room'],
        'Status': r['status'],
        'CreatedOn': r['createdOn'],
        'UpdatedOn': r['updatedOn'],
      };
      updates.add(sent);
      inserts.add({
        ...sent,
        'MaintenancePlant': sent['MaintenancePlant'] ?? sent['PlanningPlant'],
        'UpdatedOn': sent['UpdatedOn'] ?? now,
      });
    }
    await _mergeMasterRows(db, t, 'EquipId', inserts, updates,
        onProgress: onProgress);
  }

  // ===========================================================================
  // Station failure list cache (GetAllFailuresTransactionData, stationFailures)
  // Each row keeps the whole record: {failure, documents, history, assignments}.
  // ===========================================================================

  Future<String?> getAppSetting(String key) async {
    final db = await database;
    final rows = await db.rawQuery('SELECT value FROM AppSettings WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value']?.toString();
  }

  /// App settings whose key starts with [prefix], as {key: value}.
  Future<Map<String, String>> getAppSettingsByPrefix(String prefix) async {
    final db = await database;
    final rows = await db.rawQuery(
        'SELECT key, value FROM AppSettings WHERE key LIKE ?', ['$prefix%']);
    return {
      for (final r in rows) r['key'].toString(): r['value']?.toString() ?? ''
    };
  }

  Future<void> setAppSetting(String key, String value) async {
    final db = await database;
    await db.rawInsert(
        'INSERT OR REPLACE INTO AppSettings (key, value) VALUES (?, ?)', [key, value]);
  }

  /// Replaces the whole cache (full sync).
  Future<void> replaceStationFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('StationFailureCache');
      await _insertStationRecords(txn, records);
    });
  }

  /// Adds / updates only the given records (incremental sync).
  Future<void> upsertStationFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertStationRecords(txn, records);
    });
  }

  /// Station failures with an Acknowledge waiting to be sent: {failure id:
  /// {sid, error, status}}.
  Future<Map<int, Map<String, dynamic>>> getStationAckPending() async {
    final db = await database;
    return _stationAckPending(db);
  }

  /// Depot failures (DCC) with an Acknowledge / Re-Open / Close waiting to be
  /// sent: {failure id: {sid, error, action}}.
  Future<Map<int, Map<String, dynamic>>> getDepotActionPending() async {
    final db = await database;
    final out = <int, Map<String, dynamic>>{};
    final rows = await db.query('PendingFailureSubmissions',
        where: 'failureType = ? AND synced = 0', whereArgs: ['DepotAck']);
    for (final r in rows) {
      try {
        final p = jsonDecode(r['payload'] as String) as Map;
        final id = int.tryParse('${p['id']}');
        if (id == null) continue;
        out[id] = {
          'sid': r['id'],
          'error': r['syncError'],
          'action': p['action'],
        };
      } catch (_) {}
    }
    return out;
  }

  Future<Map<int, Map<String, dynamic>>> _stationAckPending(DatabaseExecutor ex) async {
    final out = <int, Map<String, dynamic>>{};
    final rows = await ex.query('PendingFailureSubmissions',
        where: 'failureType = ? AND synced = 0', whereArgs: ['StationAck']);
    for (final r in rows) {
      try {
        final p = jsonDecode(r['payload'] as String) as Map;
        final id = int.tryParse('${p['id']}');
        if (id == null) continue;
        out[id] = {
          'sid': r['id'],
          'error': r['syncError'],
          'status': p['submitStatus'],
        };
      } catch (_) {}
    }
    return out;
  }

  Future<void> _insertStationRecords(
      DatabaseExecutor txn, List<Map<String, dynamic>> records) async {
    final now = DateTime.now().toIso8601String();
    // The server does not know about an Acknowledge waiting to be sent yet: its
    // state must not replace the local one.
    final pendingAck = (await _stationAckPending(txn)).keys.toSet();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['failure'];
      final id = f is Map ? int.tryParse('${f['id']}') : null;
      if (id == null || pendingAck.contains(id)) continue;
      batch.insert(
        'StationFailureCache',
        {
          'id': id,
          'notificationCode': f['notificationCode']?.toString(),
          'payload': jsonEncode(r),
          'lastSyncedAt': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getStationFailureCache() async {
    final db = await database;
    final rows = await db.query('StationFailureCache', orderBy: 'id DESC');
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        out.add(Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map));
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, dynamic>?> getStationFailureCacheRow(int id) async {
    final db = await database;
    final rows = await db.query('StationFailureCache',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> clearStationFailureCache() async {
    final db = await database;
    await db.delete('StationFailureCache');
  }

  // ===========================================================================
  // Section Incharge failure cache (GetAllFailuresTransactionData, siFailureList)
  // A row keeps the whole record {siFailure, siNewRca, ..., history}. While an
  // action done offline waits to be sent, pendingAction names it and the sync
  // must not overwrite the row.
  // ===========================================================================

  Future<void> replaceSiFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('SiFailureCache', where: 'pendingAction IS NULL');
      await _insertSiRecords(txn, records);
    });
  }

  Future<void> upsertSiFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertSiRecords(txn, records);
    });
  }

  Future<void> _insertSiRecords(
      DatabaseExecutor txn, List<Map<String, dynamic>> records) async {
    final pending = <int>{
      for (final r in await txn.query('SiFailureCache',
          columns: ['notificationId'], where: 'pendingAction IS NOT NULL'))
        int.parse('${r['notificationId']}'),
    };
    final now = DateTime.now().toIso8601String();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['siFailure'];
      final id = f is Map ? int.tryParse('${f['notificationId']}') : null;
      if (id == null || pending.contains(id)) continue;
      batch.insert(
        'SiFailureCache',
        {
          'notificationId': id,
          'notificationCode': f['notificationCode']?.toString(),
          'payload': jsonEncode(r),
          'lastSyncedAt': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// Rows as {record, pendingAction, pendingJson}, newest notification first.
  Future<List<Map<String, dynamic>>> getSiFailureCache() async {
    final db = await database;
    final rows = await db.query('SiFailureCache', orderBy: 'notificationId DESC');
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        out.add({
          'record': Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
          'pendingAction': r['pendingAction'],
          'pendingJson': r['pendingJson'],
          'pendingError': r['pendingError'],
        });
      } catch (_) {}
    }
    return out;
  }

  /// One cached failure by notification id or notification code.
  Future<Map<String, dynamic>?> findSiFailure({int? notificationId, String? code}) async {
    final db = await database;
    List<Map<String, Object?>> rows = const [];
    if (notificationId != null && notificationId > 0) {
      rows = await db.query('SiFailureCache',
          where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    }
    if (rows.isEmpty && (code ?? '').trim().isNotEmpty) {
      rows = await db.query('SiFailureCache',
          where: 'notificationCode = ?', whereArgs: [code!.trim()], limit: 1);
    }
    if (rows.isEmpty) return null;
    try {
      return {
        'record': Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map),
        'pendingAction': rows.first['pendingAction'],
        'pendingJson': rows.first['pendingJson'],
        'pendingError': rows.first['pendingError'],
      };
    } catch (_) {
      return null;
    }
  }

  /// Marks a cached failure as having an action waiting to be sent and applies
  /// [patch] to its siFailure fields, so list and details show the change.
  Future<void> setSiFailurePending(int notificationId, String action,
      {Map<String, dynamic>? patch}) async {
    final db = await database;
    final rows = await db.query('SiFailureCache',
        where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    if (rows.isEmpty) return;
    final record = Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    final si = Map<String, dynamic>.from(record['siFailure'] as Map);
    patch?.forEach((k, v) => si[k] = v);
    record['siFailure'] = si;
    await db.update(
      'SiFailureCache',
      {
        'payload': jsonEncode(record),
        'pendingAction': action,
        'pendingJson': jsonEncode(patch ?? const {}),
        'pendingError': null,
      },
      where: 'notificationId = ?',
      whereArgs: [notificationId],
    );
  }

  /// The encrypted id the details API returned for this failure (CreateVM
  /// "Id"); assign / close / update send it instead of the numeric id.
  Future<void> setSiEncryptedId(int notificationId, String token) async {
    final db = await database;
    final rows = await db.query('SiFailureCache',
        where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    if (rows.isEmpty) return;
    final record = Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    if (record['encryptedId'] == token) return;
    record['encryptedId'] = token;
    await db.update('SiFailureCache', {'payload': jsonEncode(record)},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  /// A failure the server deleted: removed from the local copy and list.
  Future<void> deleteSiFailureLocal(int notificationId) async {
    final db = await database;
    await db.delete('SiFailureCache',
        where: 'notificationId = ?', whereArgs: [notificationId]);
    await db.delete('FailureList',
        where: 'id = ? AND failureType = ?',
        whereArgs: [notificationId, 'Maintenance']);
  }

  Future<void> clearSiFailurePending(int notificationId) async {
    final db = await database;
    await db.update(
        'SiFailureCache', {'pendingAction': null, 'pendingJson': null, 'pendingError': null},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  /// The reason a queued action could not be sent (null = none).
  Future<void> setSiPendingError(int notificationId, String? error) async {
    final db = await database;
    await db.update('SiFailureCache', {'pendingError': error},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  /// Queue ids of the Section Incharge actions waiting for a failure.
  Future<List<int>> getSiSubmissionIds(int notificationId) async {
    final db = await database;
    final rows = await db.query('PendingFailureSubmissions',
        where: 'failureType = ? AND synced = 0', whereArgs: ['SI']);
    final out = <int>[];
    for (final r in rows) {
      try {
        final p = jsonDecode(r['payload'] as String) as Map;
        if (int.tryParse('${p['notificationId']}') == notificationId) {
          out.add(r['id'] as int);
        }
      } catch (_) {}
    }
    return out;
  }

  /// The offline entry of a queued Section Incharge create (id = -queue id).
  Future<void> markSiCreateEntry(int sid, {required bool failed, String? error}) async {
    final db = await database;
    await db.update(
      'FailureList',
      {
        'statusName': failed ? 'Sync Failed' : 'Pending Sync',
        'syncStatus': failed ? 'failed' : 'offline',
        'remarks': failed ? (error ?? '') : '',
        'lastSyncedAt': DateTime.now().toIso8601String(),
      },
      where: 'failureType = ? AND id = ?',
      whereArgs: ['Maintenance', -sid],
    );
  }

  Future<void> deleteSiCreateEntry(int sid) async {
    final db = await database;
    await db.delete('FailureList',
        where: 'failureType = ? AND id = ?', whereArgs: ['Maintenance', -sid]);
  }

  // ===========================================================================
  // Junior Engineer failure cache (GetAllFailuresTransactionData,
  // jeInboxFailureList). A row keeps the whole record {jeFailure, newRca,
  // oldRca, measurementPoint, joinInspectionHistory, ...}. Same rules as the
  // Section Incharge cache: a row with an action waiting to be sent is not
  // overwritten by the sync.
  // ===========================================================================

  Future<void> replaceJeFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('JeFailureCache', where: 'pendingAction IS NULL');
      await _insertJeRecords(txn, records);
    });
  }

  Future<void> upsertJeFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertJeRecords(txn, records);
    });
  }

  Future<void> _insertJeRecords(
      DatabaseExecutor txn, List<Map<String, dynamic>> records) async {
    final pending = <int>{
      for (final r in await txn.query('JeFailureCache',
          columns: ['notificationId'], where: 'pendingAction IS NOT NULL'))
        int.parse('${r['notificationId']}'),
    };
    final now = DateTime.now().toIso8601String();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['jeFailure'];
      final id = f is Map ? int.tryParse('${f['notificationId']}') : null;
      if (id == null || pending.contains(id)) continue;
      batch.insert(
        'JeFailureCache',
        {
          'notificationId': id,
          'notificationCode': f['notificationCode']?.toString(),
          'payload': jsonEncode(r),
          'lastSyncedAt': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Map<String, dynamic>? _jeRow(Map<String, Object?> r) {
    try {
      return {
        'record': Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
        'pendingAction': r['pendingAction'],
        'pendingJson': r['pendingJson'],
      };
    } catch (_) {
      return null;
    }
  }

  /// Rows as {record, pendingAction, pendingJson}, newest notification first.
  Future<List<Map<String, dynamic>>> getJeFailureCache() async {
    final db = await database;
    final rows = await db.query('JeFailureCache', orderBy: 'notificationId DESC');
    return [for (final r in rows) if (_jeRow(r) != null) _jeRow(r)!];
  }

  /// One cached failure by notification id, notification code or the
  /// encrypted id (jobCardNo).
  Future<Map<String, dynamic>?> findJeFailure(
      {int? notificationId, String? code, String? token}) async {
    final db = await database;
    List<Map<String, Object?>> rows = const [];
    if (notificationId != null && notificationId > 0) {
      rows = await db.query('JeFailureCache',
          where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    }
    if (rows.isEmpty && (code ?? '').trim().isNotEmpty) {
      rows = await db.query('JeFailureCache',
          where: 'notificationCode = ?', whereArgs: [code!.trim()], limit: 1);
    }
    if (rows.isEmpty && (token ?? '').trim().isNotEmpty) {
      rows = await db.query('JeFailureCache',
          where: 'payload LIKE ?',
          whereArgs: ['%"jobCardNo":"${token!.trim()}"%'],
          limit: 1);
    }
    return rows.isEmpty ? null : _jeRow(rows.first);
  }

  /// Marks a cached failure as having an action waiting to be sent and applies
  /// [patch] to its jeFailure fields.
  Future<void> setJeFailurePending(int notificationId, String action,
      {Map<String, dynamic>? patch}) async {
    final db = await database;
    final rows = await db.query('JeFailureCache',
        where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    if (rows.isEmpty) return;
    final record = Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    final je = Map<String, dynamic>.from(record['jeFailure'] as Map);
    patch?.forEach((k, v) => je[k] = v);
    record['jeFailure'] = je;
    await db.update(
      'JeFailureCache',
      {
        'payload': jsonEncode(record),
        'pendingAction': action,
        'pendingJson': jsonEncode(patch ?? const {}),
      },
      where: 'notificationId = ?',
      whereArgs: [notificationId],
    );
  }

  /// The encrypted id (jobCardNo) found for a failure, kept with its local copy.
  Future<void> setJeEncryptedId(int notificationId, String token) async {
    final db = await database;
    final rows = await db.query('JeFailureCache',
        where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    if (rows.isEmpty) return;
    final record = Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    if (record['encryptedId'] == token) return;
    record['encryptedId'] = token;
    await db.update('JeFailureCache', {'payload': jsonEncode(record)},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  Future<void> clearJeFailurePending(int notificationId) async {
    final db = await database;
    await db.update('JeFailureCache', {'pendingAction': null, 'pendingJson': null},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  Future<void> clearJeFailureCache() async {
    final db = await database;
    await db.delete('JeFailureCache');
  }

  // ===========================================================================
  // Junior Engineer joint inspection list (GetAllFailuresTransactionData,
  // jeJointInspectionList): failures a joint inspection was asked of this user
  // for. Same rules as the other failure caches: a row with an action waiting
  // to be sent is not overwritten by the sync.
  // ===========================================================================

  Future<void> replaceJeJointCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('JeJointCache', where: 'pendingAction IS NULL');
      await _insertJointRecords(txn, records);
    });
  }

  Future<void> upsertJeJointCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertJointRecords(txn, records);
    });
  }

  Future<void> _insertJointRecords(
      DatabaseExecutor txn, List<Map<String, dynamic>> records) async {
    final pending = <int>{
      for (final r in await txn.query('JeJointCache',
          columns: ['notificationId'], where: 'pendingAction IS NOT NULL'))
        int.parse('${r['notificationId']}'),
    };
    final now = DateTime.now().toIso8601String();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['jeFailure'];
      final id = f is Map ? int.tryParse('${f['notificationId']}') : null;
      if (id == null || pending.contains(id)) continue;
      batch.insert(
        'JeJointCache',
        {
          'notificationId': id,
          'notificationCode': f['notificationCode']?.toString(),
          'payload': jsonEncode(r),
          'lastSyncedAt': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Map<String, dynamic>? _jointRow(Map<String, Object?> r) {
    try {
      return {
        'record': Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
        'pendingAction': r['pendingAction'],
      };
    } catch (_) {
      return null;
    }
  }

  Future<List<Map<String, dynamic>>> getJeJointCache() async {
    final db = await database;
    final rows = await db.query('JeJointCache', orderBy: 'notificationId DESC');
    return [for (final r in rows) if (_jointRow(r) != null) _jointRow(r)!];
  }

  Future<Map<String, dynamic>?> findJeJoint({int? notificationId, String? code}) async {
    final db = await database;
    List<Map<String, Object?>> rows = const [];
    if (notificationId != null && notificationId > 0) {
      rows = await db.query('JeJointCache',
          where: 'notificationId = ?', whereArgs: [notificationId], limit: 1);
    }
    if (rows.isEmpty && (code ?? '').trim().isNotEmpty) {
      rows = await db.query('JeJointCache',
          where: 'notificationCode = ?', whereArgs: [code!.trim()], limit: 1);
    }
    return rows.isEmpty ? null : _jointRow(rows.first);
  }

  Future<void> setJeJointPending(int notificationId, String action) async {
    final db = await database;
    await db.update('JeJointCache', {'pendingAction': action},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  Future<void> clearJeJointPending(int notificationId) async {
    final db = await database;
    await db.update('JeJointCache', {'pendingAction': null},
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  /// A joint inspection that was submitted leaves the list (the server no
  /// longer sends it).
  Future<void> deleteJeJoint(int notificationId) async {
    final db = await database;
    await db.delete('JeJointCache',
        where: 'notificationId = ?', whereArgs: [notificationId]);
  }

  Future<void> clearJeJointCache() async {
    final db = await database;
    await db.delete('JeJointCache');
  }

  // ===========================================================================
  // DCC depot failure list (GetAllFailuresTransactionData, depotFailuresList).
  // Each row keeps the whole record: {depotFailures, documents, history, ...}.
  // ===========================================================================

  Future<void> replaceDepotFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('DepotFailureCache');
      await _insertDepotRecords(txn, records);
    });
  }

  Future<void> upsertDepotFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertDepotRecords(txn, records);
    });
  }

  Future<void> _insertDepotRecords(
      DatabaseExecutor txn, List<Map<String, dynamic>> records) async {
    final now = DateTime.now().toIso8601String();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['depotFailures'];
      final id = f is Map ? int.tryParse('${f['id']}') : null;
      if (id == null) continue;
      batch.insert(
        'DepotFailureCache',
        {
          'id': id,
          'notificationCode': f['failureId']?.toString(),
          'depotId': int.tryParse('${f['depotId']}'),
          'payload': jsonEncode(r),
          'lastSyncedAt': now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  /// The depot failures of one depot.
  Future<List<Map<String, dynamic>>> getDepotFailureCache(int depotId) async {
    final db = await database;
    final rows = await db.query('DepotFailureCache',
        where: 'depotId = ?', whereArgs: [depotId], orderBy: 'id DESC');
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        out.add(Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map));
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, dynamic>?> getDepotFailureCacheRow(int id) async {
    final db = await database;
    final rows = await db.query('DepotFailureCache',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> clearDepotFailureCache() async {
    final db = await database;
    await db.delete('DepotFailureCache');
  }

  // Offline depot entries are in FailureList (failureType DepotOffline_<depot>)
  // with ids -(submissionId * 10 + index).
  static const String _depotEntryWhere =
      'failureType LIKE ? AND id <= ? AND id > ?';
  List<Object?> _depotEntryArgs(int sid) =>
      ['DepotOffline_%', -(sid * 10), -(sid * 10 + 10)];

  Future<void> markDepotOfflineEntries(int sid,
      {required bool failed, String? error}) async {
    final db = await database;
    await db.update(
      'FailureList',
      {
        'statusName': failed ? 'Sync Failed' : 'Pending Sync',
        'syncStatus': failed ? 'failed' : 'offline',
        'remarks': failed ? (error ?? '') : '',
        'lastSyncedAt': DateTime.now().toIso8601String(),
      },
      where: _depotEntryWhere,
      whereArgs: _depotEntryArgs(sid),
    );
  }

  Future<void> deleteDepotOfflineEntries(int sid) async {
    final db = await database;
    await db.delete('FailureList',
        where: _depotEntryWhere, whereArgs: _depotEntryArgs(sid));
  }

  // ===========================================================================
  // OCC failure lists (GetAllFailuresTransactionData: occFailures for the Chief
  // Controller, fmcFailures for FMC / TPC / CSS / RSC). Each row keeps the whole
  // record: {failure, documents, histories, assignHistories}. An update waiting
  // to be sent is marked in pendingAction.
  // ===========================================================================

  Future<void> replaceOccFailureCache(
      String listType, List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('OccFailureCache',
          where: 'listType = ? AND pendingAction IS NULL', whereArgs: [listType]);
      await _insertOccRecords(txn, listType, records);
    });
  }

  Future<void> upsertOccFailureCache(
      String listType, List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertOccRecords(txn, listType, records);
    });
  }

  Future<void> _insertOccRecords(DatabaseExecutor txn, String listType,
      List<Map<String, dynamic>> records) async {
    final now = DateTime.now().toIso8601String();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['failure'];
      final id = f is Map ? int.tryParse('${f['id']}') : null;
      if (id == null) continue;
      // Insert when new, then refresh the record: the pending marker of a
      // queued update survives (and no UPSERT syntax, older Android SQLite).
      final payload = jsonEncode(r);
      final code = f['failureId']?.toString();
      batch.rawInsert(
        'INSERT OR IGNORE INTO OccFailureCache '
        '(id, listType, notificationCode, payload, lastSyncedAt) VALUES (?, ?, ?, ?, ?)',
        [id, listType, code, payload, now],
      );
      batch.rawUpdate(
        'UPDATE OccFailureCache SET notificationCode = ?, payload = ?, lastSyncedAt = ? '
        'WHERE id = ? AND listType = ?',
        [code, payload, now, id, listType],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Rows of one list: {record, pendingAction, pendingError}.
  Future<List<Map<String, dynamic>>> getOccFailureCache(String listType) async {
    final db = await database;
    final rows = await db.query('OccFailureCache',
        where: 'listType = ?', whereArgs: [listType], orderBy: 'id DESC');
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        out.add({
          'record': Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
          'pendingAction': r['pendingAction'],
          'pendingError': r['pendingError'],
        });
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, dynamic>?> getOccFailureCacheRow(int id) async {
    final db = await database;
    final rows = await db.query('OccFailureCache',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> setOccPending(int id, String action, {String? error}) async {
    final db = await database;
    await db.update('OccFailureCache',
        {'pendingAction': action, 'pendingError': error ?? ''},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearOccPending(int id) async {
    final db = await database;
    await db.update('OccFailureCache', {'pendingAction': null, 'pendingError': null},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearOccFailureCache() async {
    final db = await database;
    await db.delete('OccFailureCache');
  }

  // Offline OCC creates are in FailureList (failureType OccOffline) with ids
  // -(submissionId * 10).
  static const String _occEntryWhere = 'failureType = ? AND id <= ? AND id > ?';
  List<Object?> _occEntryArgs(int sid) =>
      ['OccOffline', -(sid * 10), -(sid * 10 + 10)];

  Future<void> markOccOfflineEntries(int sid,
      {required bool failed, String? error}) async {
    final db = await database;
    await db.update(
      'FailureList',
      {
        'statusName': failed ? 'Sync Failed' : 'Pending Sync',
        'syncStatus': failed ? 'failed' : 'offline',
        'remarks': failed ? (error ?? '') : '',
        'lastSyncedAt': DateTime.now().toIso8601String(),
      },
      where: _occEntryWhere,
      whereArgs: _occEntryArgs(sid),
    );
  }

  Future<void> deleteOccOfflineEntries(int sid) async {
    final db = await database;
    await db.delete('FailureList',
        where: _occEntryWhere, whereArgs: _occEntryArgs(sid));
  }

  /// A saved server answer the OCC forms need offline (Reported To, Line,
  /// Reported By, Train Operator lists), per key.
  Future<void> saveOccLookup(String key, Map<String, dynamic> value) async {
    final db = await database;
    await db.insert(
      'OccLookupCache',
      {
        'cacheKey': key,
        'payload': jsonEncode(value),
        'savedAt': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Map<String, dynamic>?> getOccLookup(String key) async {
    final db = await database;
    final rows = await db.query('OccLookupCache',
        where: 'cacheKey = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }
  // ===========================================================================
  // RST failure list (GetRstFailureTrasactionDetails). Each row keeps the whole
  // record: {failure, documents, history, sicDetails, ...}. An action waiting
  // to be sent is marked in pendingAction. Offline RST creates are in
  // FailureList (failureType RstOffline) with ids -(submissionId * 10).
  // ===========================================================================

  Future<void> replaceRstFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('RstFailureCache', where: 'pendingAction IS NULL');
      await _insertRstRecords(txn, records);
    });
  }

  Future<void> upsertRstFailureCache(List<Map<String, dynamic>> records) async {
    final db = await database;
    await db.transaction((txn) async {
      await _insertRstRecords(txn, records);
    });
  }

  Future<void> _insertRstRecords(
      DatabaseExecutor txn, List<Map<String, dynamic>> records) async {
    final now = DateTime.now().toIso8601String();
    final batch = txn.batch();
    for (final r in records) {
      final f = r['failure'];
      final id = f is Map ? int.tryParse('${f['notificationId']}') : null;
      if (id == null) continue;
      final payload = jsonEncode(r);
      final code = f['notificationCode']?.toString();
      batch.rawInsert(
        'INSERT OR IGNORE INTO RstFailureCache '
            '(id, notificationCode, payload, lastSyncedAt) VALUES (?, ?, ?, ?)',
        [id, code, payload, now],
      );
      // The pending marker of a queued action survives the refresh.
      batch.rawUpdate(
        'UPDATE RstFailureCache SET notificationCode = ?, payload = ?, lastSyncedAt = ? '
            'WHERE id = ?',
        [code, payload, now, id],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Rows: {record, pendingAction, pendingError}, newest failure first.
  Future<List<Map<String, dynamic>>> getRstFailureCache() async {
    final db = await database;
    final rows = await db.query('RstFailureCache', orderBy: 'id DESC');
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      try {
        out.add({
          'record': Map<String, dynamic>.from(jsonDecode(r['payload'] as String) as Map),
          'pendingAction': r['pendingAction'],
          'pendingError': r['pendingError'],
        });
      } catch (_) {}
    }
    return out;
  }

  Future<Map<String, dynamic>?> getRstFailureCacheRow(int id) async {
    final db = await database;
    final rows = await db.query('RstFailureCache',
        where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(rows.first['payload'] as String) as Map);
    } catch (_) {
      return null;
    }
  }

  /// Replaces the stored record of one failure (the screen shows the offline
  /// edit at once); the pending marker is kept.
  Future<void> saveRstFailureRecord(int id, Map<String, dynamic> record) async {
    final db = await database;
    await db.update('RstFailureCache', {'payload': jsonEncode(record)},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<String?> getRstPendingAction(int id) async {
    final db = await database;
    final rows = await db.query('RstFailureCache',
        columns: ['pendingAction'], where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first['pendingAction'] as String?;
  }

  Future<void> setRstPending(int id, String action, {String? error}) async {
    final db = await database;
    await db.update('RstFailureCache',
        {'pendingAction': action, 'pendingError': error ?? ''},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearRstPending(int id) async {
    final db = await database;
    await db.update('RstFailureCache', {'pendingAction': null, 'pendingError': null},
        where: 'id = ?', whereArgs: [id]);
  }

  Future<void> clearRstFailureCache() async {
    final db = await database;
    await db.delete('RstFailureCache');
  }

  static const String _rstEntryWhere = 'failureType = ? AND id <= ? AND id > ?';
  List<Object?> _rstEntryArgs(int sid) =>
      ['RstOffline', -(sid * 10), -(sid * 10 + 10)];

  Future<List<Map<String, dynamic>>> getRstOfflineEntries() async {
    final db = await database;
    return db.query('FailureList',
        where: 'failureType = ?', whereArgs: ['RstOffline'], orderBy: 'id ASC');
  }

  Future<void> markRstOfflineEntries(int sid,
      {required bool failed, String? error}) async {
    final db = await database;
    await db.update(
      'FailureList',
      {
        'statusName': failed ? 'Sync Failed' : 'Pending Sync',
        'syncStatus': failed ? 'failed' : 'offline',
        'remarks': failed ? (error ?? '') : '',
        'lastSyncedAt': DateTime.now().toIso8601String(),
      },
      where: _rstEntryWhere,
      whereArgs: _rstEntryArgs(sid),
    );
  }

  Future<void> deleteRstOfflineEntries(int sid) async {
    final db = await database;
    await db.delete('FailureList',
        where: _rstEntryWhere, whereArgs: _rstEntryArgs(sid));
  }

  Future<void> clearOccLookups() async {
    final db = await database;
    await db.delete('OccLookupCache');
  }

  /// Copies the bundled trainMaster.db into the app database (once, when the
  /// table is empty), so the Train Set list works offline. Called at login /
  /// sync and before the list is read.
  Future<void> ensureTrainSetMaster() async {
    try {
      final db = await database;
      final count = Sqflite.firstIntValue(
              await db.rawQuery('SELECT COUNT(*) FROM TrainSetMaster')) ??
          0;
      if (count > 0) return;
      final byteData = await rootBundle.load('assets/trainMaster.db');
      final bytes = byteData.buffer.asUint8List(byteData.offsetInBytes, byteData.lengthInBytes);
      final temp = join(await getDatabasesPath(), 'trainmaster_import.db');
      await File(temp).writeAsBytes(bytes, flush: true);
      final src = await openDatabase(temp, readOnly: true);
      try {
        final table = await _firstUserTable(src);
        if (table == null) {
          debugPrint('ensureTrainSetMaster: no table in trainMaster.db');
          return;
        }
        final rows = await src.query(table);
        final batch = db.batch();
        for (final r in rows) {
          batch.insert(
            'TrainSetMaster',
            {
              'TrainSetId': r['TrainSetId'],
              'TrainSetName': r['TrainSetName'],
              'TrainSetCode': r['TrainSetCode'],
              'PlantId': r['PlantId'],
              'IsActive': r['IsActive'],
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        await batch.commit(noResult: true);
        debugPrint('ensureTrainSetMaster: ${rows.length} train sets imported');
      } finally {
        await src.close();
        try {
          await File(temp).delete();
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('ensureTrainSetMaster error: $e');
    }
  }

  /// Active train sets of a business area (plants 1201, 1202 belong to business
  /// area 1200): [{TrainSetId, TrainSetName}].
  Future<List<Map<String, Object?>>> getTrainSetsByBusinessArea(int businessArea) async {
    try {
      await ensureTrainSetMaster();
      final db = await database;
      final area = (businessArea ~/ 100) * 100;
      return await db.query('TrainSetMaster',
          columns: ['TrainSetId', 'TrainSetName'],
          where: '(PlantId / 100) * 100 = ? AND IsActive = 1',
          whereArgs: [area],
          orderBy: 'TrainSetId');
    } catch (e) {
      debugPrint('getTrainSetsByBusinessArea error: $e');
      return [];
    }
  }

  Future<void> clearSiFailureCache() async {
    final db = await database;
    await db.delete('SiFailureCache');
  }

  Future<String?> getDeptNameById(int deptId) async {
    try {
      final db = await deptDatabase;
      final rows = await db.rawQuery(
          'SELECT DeptName FROM deptMaster WHERE DeptId = ? LIMIT 1', [deptId]);
      return rows.isEmpty ? null : rows.first['DeptName']?.toString();
    } catch (e) {
      debugPrint('getDeptNameById error: $e');
      return null;
    }
  }

  Future<String?> getLocationNameById(int locationTypeId) async {
    try {
      final db = await locationDatabase;
      final rows = await db.rawQuery(
          'SELECT LocationName FROM locationMaster WHERE LocationTypeId = ? LIMIT 1',
          [locationTypeId]);
      return rows.isEmpty ? null : rows.first['LocationName']?.toString();
    } catch (e) {
      debugPrint('getLocationNameById error: $e');
      return null;
    }
  }

  /// Junior Engineers of several departments (role id 4) in the user's business
  /// area, from UserMaster.db: the staff a Section Incharge can assign to.
  /// Rows: {UserId, UserName, DeptId, DeptName}.
  /// The roles and departments a user holds (UserMaster.db, kept up to date by
  /// the master data sync), within a business area when given.
  Future<List<Map<String, dynamic>>> getUserRoleDeptRows(int userId,
      {int? businessArea}) async {
    try {
      final db = await userDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final args = <Object?>[userId];
      var area = '';
      if (businessArea != null) {
        area = ' AND BusinessArea = ?';
        args.add(businessArea);
      }
      return await db.rawQuery(
          'SELECT DISTINCT RoleId, RoleDescr, DeptId, DeptName FROM "$t" '
          'WHERE UserId = ? AND RoleId IS NOT NULL AND DeptId IS NOT NULL$area '
          'ORDER BY DeptName, RoleDescr',
          args);
    } catch (e) {
      debugPrint('getUserRoleDeptRows error: $e');
      return [];
    }
  }

  /// Makes the user's rows in UserMaster match the roles / departments the
  /// login returned (the server's current answer): a right missing here is
  /// added, a right the server no longer gives is removed. Without this a
  /// stale bundled copy hides a role or department added after it was built.
  /// [rights]: [{roleId, roleDescr, deptId, deptName}].
  Future<void> reconcileUserRights(
      int userId, int? businessArea, List<Map<String, Object?>> rights) async {
    final valid = [
      for (final r in rights)
        if (int.tryParse('${r['roleId']}') != null &&
            int.tryParse('${r['deptId']}') != null)
          r
    ];
    if (valid.isEmpty) return; // never wipe the user because of an empty answer
    try {
      final db = await userDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return;
      final existing = await db.query('"$t"',
          where: 'UserId = ? AND BusinessArea IS ?',
          whereArgs: [userId, businessArea]);
      final have = {
        for (final e in existing) '${e['RoleId']}-${e['DeptId']}',
      };
      final want = {
        for (final r in valid) '${r['roleId']}-${r['deptId']}',
      };
      final template = existing.isNotEmpty
          ? Map<String, Object?>.from(existing.first)
          : ((await db.query('"$t"',
                      where: 'UserId = ?', whereArgs: [userId], limit: 1))
                  .firstOrNull ??
              <String, Object?>{'UserId': userId});
      final now = DateTime.now().toIso8601String();
      final batch = db.batch();
      for (final key in have.difference(want)) {
        final parts = key.split('-');
        batch.delete('"$t"',
            where: 'UserId = ? AND BusinessArea IS ? AND RoleId = ? AND DeptId = ?',
            whereArgs: [userId, businessArea, parts[0], parts[1]]);
      }
      final added = <String>{};
      for (final r in valid) {
        final key = '${r['roleId']}-${r['deptId']}';
        if (have.contains(key) || !added.add(key)) continue;
        batch.insert('"$t"', {
          ...template,
          'UserId': userId,
          'RoleId': int.parse('${r['roleId']}'),
          'RoleDescr': r['roleDescr'],
          'DeptId': int.parse('${r['deptId']}'),
          'DeptName': r['deptName'],
          'BusinessArea': businessArea,
          'UpdatedOn': now,
        });
      }
      await batch.commit(noResult: true);
      debugPrint('reconcileUserRights: user $userId added=${added.length} '
          'removed=${have.difference(want).length}');
    } catch (e) {
      debugPrint('reconcileUserRights error: $e');
    }
  }

  Future<List<Map<String, dynamic>>> getJuniorEngineersForDepartments(
      Iterable<int> deptIds, {int? businessArea}) async {
    final ids = deptIds.where((e) => e > 0).toSet().toList();
    if (ids.isEmpty) return [];
    try {
      final db = await userDatabase;
      final t = await _firstUserTable(db);
      if (t == null) return [];
      final args = <Object?>[4, ...ids];
      var ba = '';
      if (businessArea != null) {
        ba = ' AND BusinessArea = ?';
        args.add(businessArea);
      }
      final rows = await db.rawQuery(
          'SELECT DISTINCT UserId, UserName, DeptId, DeptName FROM "$t" '
          'WHERE RoleId = ? AND DeptId IN (${List.filled(ids.length, '?').join(',')})$ba '
          'ORDER BY UserName',
          args);
      final seen = <String>{};
      return rows
          .where((r) => seen.add('${r['UserId']}-${r['DeptId']}'))
          .map((r) => Map<String, dynamic>.from(r))
          .toList();
    } catch (e) {
      debugPrint('getJuniorEngineersForDepartments error: $e');
      return [];
    }
  }
}
