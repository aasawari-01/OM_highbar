import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Socket;
import 'dart:math';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' as http;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_easyloading/flutter_easyloading.dart';
import '../constants/colors.dart';
import '../feature/failure/service/failure_service.dart';
import '../feature/failure/controller/failure_list_controller.dart';
import '../core/controller/global_master_data_controller.dart';
import '../core/controller/session_controller.dart';
import '../core/models/master_data_response.dart';
import 'local_database_service.dart';
import 'network_service/network_errors.dart';
import '../feature/failure/service/si_offline_service.dart';
import '../feature/failure/service/je_offline_service.dart';
import '../feature/failure/service/depot_offline_service.dart';
import '../feature/failure/service/occ_offline_service.dart';
import '../feature/failure/service/failure_image_cache.dart';
import '../feature/failure/service/station_overlay.dart';
import '../service/auth_manager.dart';
import 'network_service/app_urls.dart';
import '../feature/failure/view/shared/failure_toast.dart';

import '../feature/failure/service/rst_offline_service.dart';
import '../feature/failure/service/rst_lookups.dart';
import '../feature/failure/controller/rst_list_controller.dart';

class MasterDataSyncService extends GetxController {
  bool _syncInProgress = false;
  Timer? _syncTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  bool _wasOffline = false;

  // Station failures that the server refused are tried again with a growing
  // pause (15s, 30s, ... 10 min) and at most [_autoRetryLimit] times by the
  // timer. Internet coming back and the sync button try them all again.
  static const int _autoRetryLimit = 6;
  final Map<int, DateTime> _retryAfter = {};
  
  // Reusable service instances to optimize memory and avoid repeated allocations
  final LocalDatabaseService _dbService = LocalDatabaseService();
  final FailureService _failureService = FailureService();
  
  // Reactive sync status for UI to observe
  final RxBool isSyncing = false.obs;
  final RxString syncStatus = ''.obs;

  @override
  void onInit() {
    super.onInit();
    _startConnectivityMonitoring();
    _startPeriodicSync();
    // Started without internet: the first "connected" event must trigger a sync.
    Connectivity().checkConnectivity().then((results) {
      final connected = results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.mobile) ||
          results.contains(ConnectivityResult.ethernet);
      if (!connected) _wasOffline = true;
    }).catchError((_) {});
  }

  @override
  void onClose() {
    _syncTimer?.cancel();
    _connectivitySubscription?.cancel();
    super.onClose();
  }

  void _startConnectivityMonitoring() {
    _connectivitySubscription = Connectivity().onConnectivityChanged.listen((results) async {
      final isConnected = results.contains(ConnectivityResult.wifi) || 
                          results.contains(ConnectivityResult.mobile) ||
                          results.contains(ConnectivityResult.ethernet);
      
      if (isConnected && _wasOffline) {
        debugPrint("MasterDataSyncService: Internet restored, triggering sync");
        _wasOffline = false;
        // Send what was saved offline right away (after the connection settles).
        await Future.delayed(const Duration(seconds: 2));
        try {
          await syncPendingSubmissions(force: true);
        } catch (e) {
          debugPrint('MasterDataSyncService: pending sync after reconnect: $e');
        }
        // Sync station failures when internet comes back online
        await syncFailureList('Station');
        // Sync last selected station details
        await _syncLastSelectedStation();
      } else if (!isConnected) {
        debugPrint("MasterDataSyncService: Internet lost");
        _wasOffline = true;
      }
    });
  }

  void _startPeriodicSync() {
    // Check for pending submissions every 15 seconds
    _syncTimer = Timer.periodic(const Duration(seconds: 15), (_) async {
      if (!_syncInProgress) {
        try {
          final now = DateTime.now();
          final pending = (await _dbService.getPendingSubmissions()).where((p) {
            if (p['failureType'] == JeOfflineService.queueType) return true;
            final attempts = int.tryParse('${p['attempts']}') ?? 0;
            final wait = _retryAfter[p['id'] as int];
            return attempts < _autoRetryLimit && (wait == null || !wait.isAfter(now));
          }).toList();
          if (pending.isNotEmpty) {
            debugPrint("Periodic sync: Found ${pending.length} pending submissions.");
            await syncPendingSubmissions();
          }
        } catch (e) {
          debugPrint("Periodic sync error: $e");
        }
      }
    });
  }

  /// A reusable wrapper for sync tasks to handle state and error management cleanly
  Future<void> _executeSyncTask(String startMessage, Future<void> Function() task) async {
    if (_syncInProgress) {
      debugPrint("Sync already in progress, skipping duplicate request.");
      return;
    }

    _syncInProgress = true;
    isSyncing.value = true;
    syncStatus.value = startMessage;
    
    try {
      await task();
    } catch (e) {
      debugPrint("Sync Error: $e");
      syncStatus.value = 'Sync failed: $e';
    } finally {
      _syncInProgress = false;
      isSyncing.value = false;
    }
  }

  Future<void> syncMasterData() async {
    await _executeSyncTask('Loading data from assets...', () async {
      debugPrint("syncMasterData: Loading all data from asset databases");
      await _dbService.forceImportFromAssets();
      // The bundled files replaced the synced data: fetch changes again.
      await _dbService.setAppSetting('lastSyncDate', '');
      
      debugPrint("syncMasterData: Reloading GlobalMasterDataController");
      await Get.find<GlobalMasterDataController>().reloadMasterData();
      
      syncStatus.value = 'Data loaded from assets';
    });
  }

  Future<bool>? _transactionSyncRunning;

  /// Downloads the failure lists of the logged-in user (station failures and
  /// Section Incharge failures, one call: GetAllFailuresTransactionData) into
  /// the local copy, so the lists and details work offline. The first sync (or
  /// [forceAll]) takes everything; later syncs send the last sync date and
  /// merge only the changes. Returns false if the server could not be reached.
  Future<bool> syncFailureTransactions({bool forceAll = false}) {
    // Login, the list screens and the sync button can ask at the same time.
    return _transactionSyncRunning ??=
        _syncFailureTransactions(forceAll).whenComplete(() {
          _transactionSyncRunning = null;
        });
  }

  Future<bool>? _rstSyncRunning;

  /// RST has its own call (GetRstFailureTrasactionDetails) and its own local
  /// copy: only the RST screens, login and the sync button ask for it, so the
  /// other failure lists never trigger it (and it never triggers theirs).
  Future<bool> syncRstFailures() {
    return _rstSyncRunning ??= _syncRstTransactions().whenComplete(() {
      _rstSyncRunning = null;
    });
  }

  // RST failures the server stops listing (a closed one) are never mentioned by
  // the incremental sync: after a sent action the next sync takes everything.
  static const String _rstFullNeededKey = 'rstTxnFullNeeded';

  /// Downloads the RST failures of the logged-in user into the local copy (the
  /// RST list and details work offline). Same full / incremental rule as the
  /// other failure lists. Returns false if the server could not be reached.
  Future<bool> _syncRstTransactions() async {
    const userKey = 'rstTxnUserId';
    try {
      final userId = await AuthManager().getUserId() ?? '';
      // A different user on this device must not see the previous user's copy.
      if (await _dbService.getAppSetting(userKey) != userId) {
        await _dbService.clearRstFailureCache();
        await _dbService.setAppSetting(userKey, userId);
      }
      // Always syncType ALL ({"userId":..,"syncType":"ALL"}): the copy is
      // replaced with what the server lists (a closed failure drops out), and
      // a failure with a change waiting to be sent is kept.
      final res = await _failureService
          .getRstFailureTransactions()
          .timeout(const Duration(seconds: 90));
      await _dbService.replaceRstFailureCache(res.records);
      await _dbService.setAppSetting(_rstFullNeededKey, '');
      debugPrint('syncRstTransactions: ALL sync done, rst=${res.records.length}');
      // The RST forms' dropdown lists, saved for offline use.
      try {
        final rows = await _dbService.getRstFailureCache();
        String? anyId;
        if (rows.isNotEmpty) {
          final f = rows.first['record']['failure'];
          anyId = (f['notificationEncryptId'] ?? f['id'] ?? f['notificationId'])
              ?.toString();
        }
        await RstLookups(failureService: _failureService)
            .prefetch(anyFailureId: anyId)
            .timeout(const Duration(seconds: 40));
      } catch (e) {
        debugPrint('syncRstTransactions: lookups not saved: $e');
      }
      return true;
    } catch (e) {
      debugPrint('syncRstTransactions: failed, keeping the local copy: $e');
      return false;
    }
  }

  // The incremental sync only brings what changed: a failure the server stops
  // listing (a closed one leaves the Junior Engineer inbox) is never mentioned,
  // so it stays in the local copy. After such an action this flag makes the
  // next sync download everything and replace the local copy.
  static const String _fullSyncNeededKey = 'failureTxnFullNeeded';
  // Which lists the stored copy holds (raise it when a list is added).
  static const String _txnLayoutKey = 'failureTxnLayout';
  static const String _txnLayout = '2';

  Future<void> markFullSyncNeeded() =>
      _dbService.setAppSetting(_fullSyncNeededKey, '1');

  Future<bool> _syncFailureTransactions(bool forceAll) async {
    const lastSyncKey = 'failureTxnLastSync';
    const userKey = 'failureTxnUserId';
    try {
      final userId = await AuthManager().getUserId() ?? '';
      // A different user on this device must not see the previous user's copy.
      if (await _dbService.getAppSetting(userKey) != userId) {
        await _dbService.clearStationFailureCache();
        await _dbService.clearSiFailureCache();
        await _dbService.clearJeFailureCache();
        await _dbService.clearJeJointCache();
        await _dbService.clearDepotFailureCache();
        await _dbService.clearOccFailureCache();
        await _dbService.clearOccLookups();
        await _dbService.setAppSetting(lastSyncKey, '');
        await _dbService.setAppSetting(userKey, userId);
      }
      final last = await _dbService.getAppSetting(lastSyncKey);
      final fullNeeded = await _dbService.getAppSetting(_fullSyncNeededKey) == '1';
      // The copy is only incremental once a full sync of this layout was done:
      // a list added later (OCC / FMC) has nothing stored before that.
      final layoutOk = await _dbService.getAppSetting(_txnLayoutKey) == _txnLayout;
      final incremental =
          !forceAll && !fullNeeded && layoutOk && (last ?? '').isNotEmpty;

      // The kept date has no time, and the server's own date may be a day
      // ahead of ours: ask from one day earlier so a failure created later the
      // same day (or near midnight) is never missed. Rows are stored by id, so
      // the overlap only repeats what is already stored.
      String? since;
      if (incremental) {
        final day = DateTime.tryParse(last!);
        since = day == null
            ? last
            : DateFormat('yyyy-MM-dd').format(day.subtract(const Duration(days: 1)));
      }
      final res = await _failureService
          .getFailureTransactions(lastSyncDate: since)
          .timeout(Duration(seconds: incremental ? 12 : 90));
      if (incremental) {
        await _dbService.upsertStationFailureCache(res.stationRecords);
        await _dbService.upsertSiFailureCache(res.siRecords);
        await _dbService.upsertJeFailureCache(res.jeRecords);
        await _dbService.upsertJeJointCache(res.jiRecords);
        await _dbService.upsertDepotFailureCache(res.depotRecords);
        await _dbService.upsertOccFailureCache('OCC', res.occRecords);
        await _dbService.upsertOccFailureCache('FMC', res.fmcRecords);
        _prefetchImages([...res.depotRecords, ...res.occRecords, ...res.fmcRecords, ...res.stationRecords, ...res.siRecords, ...res.jeRecords, ...res.jiRecords]);
      } else {
        await _dbService.replaceStationFailureCache(res.stationRecords);
        await _dbService.replaceSiFailureCache(res.siRecords);
        await _dbService.replaceJeFailureCache(res.jeRecords);
        await _dbService.replaceJeJointCache(res.jiRecords);
        await _dbService.replaceDepotFailureCache(res.depotRecords);
        await _dbService.replaceOccFailureCache('OCC', res.occRecords);
        await _dbService.replaceOccFailureCache('FMC', res.fmcRecords);
        _prefetchImages([...res.depotRecords, ...res.occRecords, ...res.fmcRecords, ...res.stationRecords, ...res.siRecords, ...res.jeRecords, ...res.jiRecords]);
      }
      if (!incremental) {
        await _dbService.setAppSetting(_fullSyncNeededKey, '');
        await _dbService.setAppSetting(_txnLayoutKey, _txnLayout);
      }
      final downloaded = DateTime.tryParse(res.downloadedAt ?? '')?.toUtc();
      await _dbService.setAppSetting(
          lastSyncKey,
          DateFormat('yyyy-MM-dd').format(downloaded ?? DateTime.now().toUtc()));
      debugPrint('syncFailureTransactions: ${incremental ? 'incremental' : 'full'} '
          'sync done, station=${res.stationRecords.length} '
          'si=${res.siRecords.length} je=${res.jeRecords.length} '
          'joint=${res.jiRecords.length} depot=${res.depotRecords.length} '
          'occ=${res.occRecords.length} fmc=${res.fmcRecords.length}');
      await _cacheOccLookups();
      return true;
    } catch (e) {
      debugPrint('syncFailureTransactions: failed, keeping the local copy: $e');
      return false;
    }
  }

  /// OCC / FMC users need the Reported To, Line, Reported By and Train Operator
  /// lists on the OCC forms while offline: saved once (the forms refresh them
  /// whenever the server is reached).
  Future<void> _cacheOccLookups() async {
    try {
      final role = Get.isRegistered<SessionController>()
          ? Get.find<SessionController>().selectedRole.value?.roleDescr ?? ''
          : '';
      if (!SessionController.isOccFailureCreatorRole(role) &&
          !SessionController.isOccDelegateRole(role)) {
        return;
      }
      if (await _dbService.getOccLookup(OccOfflineService.lookupKey) != null) return;
      final lookups = await _failureService
          .getOccDeptLocationLookups()
          .timeout(const Duration(seconds: 10));
      await _dbService.saveOccLookup(OccOfflineService.lookupKey, lookups);
    } catch (e) {
      debugPrint('_cacheOccLookups: not saved: $e');
    }
  }

  /// What the sync button does (same as the login sync): dropdown master data
  /// by last sync date, then any failures waiting to be sent.
  Future<void> syncMasterAndPending() async {
    await syncMasterDataFromAPI();
    await syncFailureTransactions();
    await syncRstFailures();
    await syncPendingSubmissions(force: true);
  }

  /// Syncs master data from API using lastSyncDate to get only changed data
  // The version of the master data on this device. MasterDataLogin (a null
  // version) downloads everything and returns it; getMasterDataSync with it
  // returns only what changed after it.
  static const String _rowVersionKey = 'masterDataRowVersion';
  static const String _deviceIdKey = 'masterDataDeviceId';

  Future<String> _masterDeviceId() async {
    var id = await _dbService.getAppSetting(_deviceIdKey);
    if (id == null || id.isEmpty) {
      final r = Random.secure();
      id = 'DEV-${List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join().toUpperCase()}';
      await _dbService.setAppSetting(_deviceIdKey, id);
    }
    return id;
  }

  /// One call of MasterDataLogin ([login], rowVersion null) or getMasterDataSync.
  Future<MasterDataResponse> _callMasterData(
      {required bool login, int? rowVersion}) async {
    final userId = int.tryParse(await AuthManager().getUserId() ?? '') ?? 0;
    final body = {
      'userId': userId,
      'deviceId': await _masterDeviceId(),
      'rowVersion': login ? null : rowVersion,
      'appVersion': '1.0.0',
    };
    final token = await AuthManager().getToken();
    final url =
        '${AppUrls.baseUrl}${login ? AppUrls.masterDataLogin : AppUrls.masterDataSync}';
    debugPrint('syncMasterDataFromAPI: POST $url body=${jsonEncode(body)}');
    final response = await http
        .post(
          Uri.parse(url),
          headers: {
            'Content-Type': 'application/json',
            if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
          },
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 120));
    debugPrint('syncMasterDataFromAPI: status ${response.statusCode}, '
        '${response.body.length} characters');
    if (response.statusCode != 200) {
      throw Exception('Master data: server error ${response.statusCode}');
    }
    // A full download is several MB: decode it off the UI thread.
    final json = await compute(_decodeJsonMap, response.body);
    return MasterDataResponse.fromJson(json);
  }

  /// Master data of the server. At login ([isLogin]) it downloads everything
  /// (MasterDataLogin, version null) and keeps the version it returns; the sync
  /// button asks only for the changes after the kept version (getMasterDataSync).
  Future<void> syncMasterDataFromAPI({bool isLogin = false}) async {
    debugPrint("syncMasterDataFromAPI: STARTING (login=$isLogin)");
    // Bundled depots for the DCC picker are taken in at login, before the server
    // is asked, so they are there even when the sync cannot run.
    await _dbService.ensureDepotMaster();
    await _dbService.ensureTrainSetMaster();
    await _executeSyncTask('Syncing master data from server...', () async {
      try {
        var stored = int.tryParse(await _dbService.getAppSetting(_rowVersionKey) ?? '');
        // No version kept yet (first run, or this app version never synced): full.
        var login = isLogin || stored == null;
        var askedFull = false;
        var pages = 0;
        var totalUpdates = 0;

        while (true) {
          EasyLoading.showProgress(0.05,
              status: 'Connecting to server...', maskType: EasyLoadingMaskType.none);
          final res = await _callMasterData(login: login, rowVersion: stored);
          if (!res.success) {
            syncStatus.value = 'Sync failed: ${res.message}';
            EasyLoading.showError(syncStatus.value);
            return;
          }
          if (res.needFullResync && !login && !askedFull) {
            // The server cannot give the changes after our version: start over.
            askedFull = true;
            login = true;
            stored = null;
            continue;
          }
          if (res.isChanged || login) {
            totalUpdates += await _applyMasterData(res);
          }
          if (res.rowVersion != null) {
            stored = res.rowVersion;
            await _dbService.setAppSetting(_rowVersionKey, '${res.rowVersion}');
          }
          pages++;
          if (!res.hasMore || pages >= 50) break;
          login = false; // the next pages: after the version just received
        }

        if (isLogin) await _reconcileLoginRights();

        // Reload master data controller
        await Get.find<GlobalMasterDataController>().reloadMasterData();
        syncStatus.value = totalUpdates == 0
            ? 'Master data is up to date'
            : 'Synced $totalUpdates records from server';
        debugPrint("syncMasterDataFromAPI: ${syncStatus.value}, rowVersion=$stored");
        EasyLoading.showSuccess(totalUpdates == 0
            ? 'Master data is up to date'
            : 'Successfully synced $totalUpdates records');
      } catch (e) {
        // Never leave the progress popup on screen when the sync fails.
        debugPrint("syncMasterDataFromAPI: failed: $e");
        EasyLoading.showError('Master data sync failed');
        rethrow;
      }
    });
    debugPrint("syncMasterDataFromAPI: FINISHED");
  }

  /// Saves the pictures of the depot and OCC failures on the device in the background,
  /// so they can be seen without internet.
  static const String _pendingImagesKey = 'failureImagesPending';

  void _prefetchImages(List<Map<String, dynamic>> records) {
    final urls = <String>{
      for (final r in records)
        for (final key in const ['documents', 'siDoc', 'jeDoc', 'jointInspectionDoc'])
          if (r[key] is List)
            for (final d in r[key] as List)
              if (d is Map && '${d['fileName'] ?? ''}'.trim().isNotEmpty)
                // The same address the screens build (no leading slash).
                '${d['fileName']}'.trim().startsWith('http')
                    ? '${d['fileName']}'.trim()
                    : '${AppUrls.imageUrl}${'${d['fileName']}'.trim().replaceFirst(RegExp(r'^/+'), '')}'
    };
    () async {
      try {
        // The pictures an earlier sync could not save are tried again now.
        final kept = await _dbService.getAppSetting(_pendingImagesKey);
        if ((kept ?? '').isNotEmpty) {
          urls.addAll((jsonDecode(kept!) as List).map((e) => '$e'));
        }
        final failed = await FailureImageCache.prefetch(urls);
        await _dbService.setAppSetting(_pendingImagesKey, jsonEncode(failed));
      } catch (e) {
        debugPrint('_prefetchImages: $e');
      }
    }();
  }

  /// The login answer lists the roles / departments the user holds now. They
  /// are written into the local user table (what the drawer and offline mode
  /// read), then the drawer lists are read again.
  Future<void> _reconcileLoginRights() async {
    try {
      final userId = int.tryParse(await AuthManager().getUserId() ?? '');
      if (userId == null) return;
      final login = await AuthManager().getRoleAndDeptMaster();
      await _dbService.reconcileUserRights(userId, await AuthManager().getBusinessArea(), [
        for (final r in login)
          {
            'roleId': r.roleId,
            'roleDescr': r.roleDescr,
            'deptId': r.deptId,
            'deptName': r.deptName,
          }
      ]);
      if (Get.isRegistered<SessionController>()) {
        await Get.find<SessionController>().refreshRoleDeptFromLocal();
      }
    } catch (e) {
      debugPrint('syncMasterDataFromAPI: login rights: $e');
    }
  }

  /// Writes the lists of one response into the local master tables; returns
  /// how many rows it handled. A list that fails does not stop the others.
  Future<int> _applyMasterData(MasterDataResponse res) async {
    var total = 0;
    final steps = <String, Future<void> Function(List<dynamic>)>{
      MasterDataResponse.functionalLocations: (rows) async {
        await _dbService.updateFunctionalLocationsFromAPI(rows);
        // Same table the failure-form dropdowns read from.
        await _dbService.upsertFunctionalLocationsToMaster(rows,
            onProgress: (done, total) {
          syncStatus.value = 'Syncing functional locations... $done/$total';
          EasyLoading.showProgress(total == 0 ? 1.0 : done / total,
              status: syncStatus.value, maskType: EasyLoadingMaskType.none);
        });
      },
      MasterDataResponse.equipments: (rows) =>
          _dbService.upsertEquipmentsToMaster(rows, onProgress: (done, total) {
            syncStatus.value = 'Syncing equipment... $done/$total';
            EasyLoading.showProgress(total == 0 ? 1.0 : done / total,
                status: syncStatus.value, maskType: EasyLoadingMaskType.none);
          }),
      MasterDataResponse.measurementPoints: _dbService.updateMeasurementPointsFromAPI,
      MasterDataResponse.locations: _dbService.updateLocationsFromAPI,
      MasterDataResponse.materials: _dbService.updateMaterialsFromAPI,
      MasterDataResponse.priorities: _dbService.updatePrioritiesFromAPI,
      MasterDataResponse.departments: _dbService.upsertDepartmentsToMaster,
      MasterDataResponse.plants: _dbService.upsertPlantsToMaster,
      MasterDataResponse.notificationTypes: _dbService.upsertNotificationTypesToMaster,
      MasterDataResponse.failureCategories: _dbService.upsertFailureCategoryTypesToMaster,
      MasterDataResponse.newFailureCategories: _dbService.upsertRcaCategoriesToMaster,
      MasterDataResponse.newCausesOfFailure: _dbService.upsertRcaCausesToMaster,
      MasterDataResponse.newRootCauses: _dbService.upsertRcaRootCausesToMaster,
      MasterDataResponse.actionMasters: _dbService.upsertActionMastersToMaster,
    };

    final todo = [
      for (final e in steps.entries)
        if (res.list(e.key).isNotEmpty) e.key,
      if (res.users.isNotEmpty) 'users',
      if (res.userChanges.isNotEmpty) 'userChanges',
    ];
    var done = 0;
    for (final name in todo) {
      final rows = name == 'users'
          ? res.users
          : (name == 'userChanges' ? res.userChanges : res.list(name));
      // What arrived: the count and the first row of each list.
      final sample = jsonEncode(rows.first);
      debugPrint('syncMasterDataFromAPI: received $name: ${rows.length} rows, '
          'first = ${sample.length > 300 ? '${sample.substring(0, 300)}...' : sample}');
      syncStatus.value = 'Syncing $name...';
      EasyLoading.showProgress((done + 1) / (todo.length + 1),
          status: syncStatus.value, maskType: EasyLoadingMaskType.none);
      try {
        if (name == 'users') {
          // Users are saved in UserMaster.db, the table they are read from.
          await _dbService.upsertUsersToMaster(rows);
        } else if (name == 'userChanges') {
          await _dbService.applyUserChanges(rows);
        } else {
          await steps[name]!(rows);
        }
        total += rows.length;
        debugPrint('syncMasterDataFromAPI: $name: ${rows.length} rows');
      } catch (e) {
        debugPrint('syncMasterDataFromAPI: $name failed: $e');
      }
      done++;
    }
    // The rights of the users changed: the logged-in user's roles / departments.
    if ((res.users.isNotEmpty || res.userChanges.isNotEmpty) &&
        Get.isRegistered<SessionController>()) {
      try {
        await Get.find<SessionController>().refreshRoleDeptFromLocal();
      } catch (e) {
        debugPrint('syncMasterDataFromAPI: roles / departments refresh: $e');
      }
    }
    return total;
  }

  Future<String?> _getStationFailureLastSyncDate() async {
    final db = await _dbService.database;
    final result = await db.rawQuery(
      "SELECT value FROM AppSettings WHERE key = 'stationFailureLastSyncDate'"
    );
    if (result.isNotEmpty) {
      return result.first['value']?.toString();
    }
    return null; // Return null to get all data on first sync
  }

  Future<void> _setStationFailureLastSyncDate(String date) async {
    final db = await _dbService.database;
    await db.rawInsert(
      "INSERT OR REPLACE INTO AppSettings (key, value) VALUES ('stationFailureLastSyncDate', ?)",
      [date]
    );
  }

  /// Syncs failure list for a specific failure type
  /// If forceFullSync is true, sends null as lastSyncDate to get all data
  Future<void> syncFailureList(String failureType, {bool forceFullSync = false}) async {
    // Offline failure lists are not in use for now: the server no longer has
    // the GetStationFailureListWithData procedure, and the lists load online.
    // Only the dropdown master data is synced (syncMasterDataFromAPI).
    return;
    // ignore: dead_code
    await _executeSyncTask('Syncing $failureType failures...', () async {
      if (failureType == 'Station') {
        final lastSyncDate = forceFullSync ? null : await _getStationFailureLastSyncDate();
        final failures = await _failureService.getStationFailureListWithData(lastSyncDate: lastSyncDate);
        
        try {
          final masterDataController = Get.find<GlobalMasterDataController>();
          
          // CPU/Memory Optimization: Use a HashMap for O(1) lookups instead of O(N) list search per failure
          final locationMap = {
            for (var loc in masterDataController.locationTypeList) 
              loc.value: loc.label
          };

          final enrichedFailures = failures.map((failure) {
            final enriched = Map<String, dynamic>.from(failure);
            if (enriched.containsKey('locationId')) {
              final locationId = enriched['locationId'].toString();
              enriched['locationName'] = locationMap[locationId] ?? enriched['location']?.toString() ?? '';
            }
            // Set syncStatus to 'online' for all items fetched from API
            enriched['syncStatus'] = 'online';
            return enriched;
          }).toList();
          
          await _dbService.clearFailureList(failureType);
          await _dbService.insertFailureList(enrichedFailures, failureType);
          // Update last sync date
          await _setStationFailureLastSyncDate(DateTime.now().toIso8601String().split('T')[0]);
          syncStatus.value = 'Synced ${enrichedFailures.length} station failures';
        } catch (e) {
          debugPrint("syncFailureList enrichment error: $e");
          // Fallback: insert without enrichment
          for (var failure in failures) {
            failure['syncStatus'] = 'online';
          }
          await _dbService.clearFailureList(failureType);
          await _dbService.insertFailureList(failures, failureType);
          syncStatus.value = 'Synced ${failures.length} station failures (without enrichment)';
        }
        
        // Refresh the UI controller if it is currently registered
        try {
          if (Get.isRegistered(tag: failureType)) {
            final failureListController = Get.find(tag: failureType);
            await failureListController.fetchFailures(forceRefresh: true);
          }
        } catch (e) {
          debugPrint("Could not refresh failure list controller: $e");
        }
      } else {
        syncStatus.value = 'Sync not implemented for $failureType';
      }
    });
  }

  /// A quick connect to the API host (3 s), so an offline phone does not make
  /// every sync wait for long time-outs.
  Future<bool> _serverReachable() async {
    try {
      final u = Uri.parse(AppUrls.baseUrl);
      final socket = await Socket.connect(u.host, u.hasPort ? u.port : (u.scheme == 'https' ? 443 : 80),
          timeout: const Duration(seconds: 3));
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Syncs pending failure submissions when internet becomes available
  Future<void> syncPendingSubmissions({bool force = false}) async {
    final pendingSubmissions = await _dbService.getPendingSubmissions();
    if (pendingSubmissions.isEmpty) return;
    if (force) _retryAfter.clear();
    // No server, no sync: do not raise the "Syncing..." overlay (and wait for
    // time-outs) while the internet is off - try again at the next tick.
    if (!await _serverReachable()) return;

    await _executeSyncTask('Syncing pending submissions...', () async {
      int syncedCount = 0;
      var resync = false; // a queued action was dropped: reload the server state
      final siOffline = SiOfflineService(failureService: _failureService);
      final jeOffline = JeOfflineService(failureService: _failureService);
      final depotOffline = DepotOfflineService(failureService: _failureService);
      final occOffline = OccOfflineService(failureService: _failureService);
      var occSynced = 0; // OCC failures (create / update): sent and failed
      var occFailed = 0;
      final occNumbers = <String>[];
      final rstOffline = RstOfflineService(failureService: _failureService);
      var rstSynced = 0; // RST failures (create / assign / work details ...)
      var rstFailed = 0;
      final rstNumbers = <String>[];
      var depotSynced = 0; // DCC depot failures: sent and failed
      var depotFailed = 0;
      final depotNumbers = <String>[];
      final syncedNumbers = <String>[]; // real failure numbers of Station failures
      var stationSynced = 0;
      var stationFailed = 0;
      var depotActSynced = 0; // DCC Acknowledge / Re-Open / Close: sent and failed
      var depotActFailed = 0;
      final depotActNumbers = <String>[];
      var ackSynced = 0; // Station Controller Acknowledge: sent and failed
      var ackFailed = 0;
      final ackNumbers = <String>[];
      var siSynced = 0; // Section Incharge: sent and failed
      var siFailed = 0;
      final siCreatedNumbers = <String>[];
      final siActionCounts = <String, int>{};

      for (var submission in pendingSubmissions) {
        if (submission['failureType'] == 'Station') {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['CreatedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) {
            debugPrint('syncPendingSubmissions: station failure $sid belongs to user $owner, skipped');
            continue;
          }
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }
          try {
            // Images saved with the failure (not part of the data sent).
            final savedImages =
                (payload.remove('_files') as List? ?? const []).map((e) => '$e').toList();
            final imageParts = <http.MultipartFile>[];
            for (final path in savedImages) {
              if (await File(path).exists()) {
                imageParts.add(await http.MultipartFile.fromPath('beforImage', path));
              }
            }
            final no = await _failureService
                .createStationFailure(payload, files: imageParts)
                .timeout(Duration(seconds: imageParts.isEmpty ? 60 : 120));
            for (final path in savedImages) {
              try {
                await File(path).delete();
              } catch (_) {}
            }
            await StationOverlay.save(no, await StationOverlay.build(payload));
            await _dbService.deletePendingSubmission(sid);
            // The real failure comes back with the next list sync.
            await _dbService.deleteStationOfflineEntries(sid);
            _retryAfter.remove(sid);
            syncedCount++;
            stationSynced++;
            if ((no ?? '').trim().isNotEmpty) syncedNumbers.add(no!.trim());
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break; // still offline: the rest waits
            }
            // The server answered with an error: keep the failure, show why.
            final reason = e.toString().replaceFirst('Exception: ', '');
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            await _dbService.markStationOfflineEntries(sid, failed: true, error: reason);
            _retryAfter[sid] =
                DateTime.now().add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            stationFailed++;
            debugPrint('syncPendingSubmissions: station failure $sid failed ($n): $reason');
          }
          continue;
        }

        // DCC: Acknowledge (Accept / Deny), Re-Open or Close of a depot failure
        // saved offline.
        if (submission['failureType'] == 'DepotAck') {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['queuedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }

          Future<void> failIt(String reason) async {
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            _retryAfter[sid] = DateTime.now()
                .add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            depotActFailed++;
            debugPrint('syncPendingSubmissions: depot action $sid failed ($n): $reason');
          }

          try {
            final response = await _failureService
                .updateDepotStatus(
                  id: int.tryParse('${payload['id']}') ?? 0,
                  action: payload['depotAction']?.toString() ?? '',
                  description: payload['remark']?.toString() ?? '',
                  statusId: int.tryParse('${payload['statusId']}') ?? 202,
                )
                .timeout(const Duration(seconds: 60));
            final ok = response['responseCode'] == 200 ||
                '${response['responseMessage']}'.toLowerCase() == 'success';
            if (ok) {
              await _dbService.deletePendingSubmission(sid);
              _retryAfter.remove(sid);
              syncedCount++;
              depotActSynced++;
              resync = true; // a closed failure leaves the list: reload it all
              final no = payload['failureNo']?.toString() ?? '';
              if (no.isNotEmpty) depotActNumbers.add(no);
            } else {
              await failIt('${response['responseMessage'] ?? 'The server did not accept it'}');
            }
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break;
            }
            await failIt(e.toString().replaceFirst('Exception: ', ''));
          }
          continue;
        }

        // Station Controller: Acknowledge (Accept / Deny) saved offline.
        if (submission['failureType'] == 'StationAck') {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['queuedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }

          Future<void> failIt(String reason) async {
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            _retryAfter[sid] = DateTime.now()
                .add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            ackFailed++;
            debugPrint('syncPendingSubmissions: acknowledge $sid failed ($n): $reason');
          }

          try {
            final status = payload['submitStatus']?.toString();
            final response = await _failureService
                .updateStationAcknowledgeStatus(
                  id: int.tryParse('${payload['id']}') ?? 0,
                  action: 'UPDATE_Acknowledge_OCC_Station',
                  description: payload['remark']?.toString() ?? '',
                  statusId: status == 'deny' ? 198 : (status == 'accept' ? 197 : 202),
                  createdBy: int.tryParse(me) ?? 0,
                  createdByName: (await AuthManager().getFullName()) ?? '',
                )
                .timeout(const Duration(seconds: 60));
            final ok = response['responseCode'] == 200 ||
                '${response['responseMessage']}'.toLowerCase() == 'success';
            if (ok) {
              await _dbService.deletePendingSubmission(sid);
              _retryAfter.remove(sid);
              syncedCount++;
              ackSynced++;
              final no = payload['failureNo']?.toString() ?? '';
              if (no.isNotEmpty) ackNumbers.add(no);
            } else {
              await failIt('${response['responseMessage'] ?? 'The server did not accept it'}');
            }
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break;
            }
            await failIt(e.toString().replaceFirst('Exception: ', ''));
          }
          continue;
        }

        // Section Incharge: create / update / assign / close ... saved offline.
        if (submission['failureType'] == SiOfflineService.queueType) {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final action = payload['action']?.toString() ?? '';
          final nid = int.tryParse('${payload['notificationId']}') ?? 0;
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['queuedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) {
            debugPrint('syncPendingSubmissions: SI item $sid belongs to user $owner, skipped');
            continue;
          }
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }

          // The server refused it: keep it, show why, try again later.
          Future<void> failIt(String reason) async {
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            if (action == 'create') {
              await _dbService.markSiCreateEntry(sid, failed: true, error: reason);
            } else if (nid > 0) {
              await _dbService.setSiPendingError(nid, reason);
            }
            _retryAfter[sid] = DateTime.now()
                .add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            siFailed++;
            debugPrint('syncPendingSubmissions: SI $action $sid failed ($n): $reason');
          }

          try {
            final ok = await siOffline.replay(payload).timeout(const Duration(seconds: 90));
            if (ok) {
              await _dbService.deletePendingSubmission(sid);
              if (action == 'create') {
                // The real failure comes back with the next list sync.
                await _dbService.deleteSiCreateEntry(sid);
                final no = siOffline.lastCreatedNumber?.trim() ?? '';
                if (no.isNotEmpty) siCreatedNumbers.add(no);
              } else if (nid > 0 && action == 'delete') {
                // Deleted on the server: it also leaves the local list.
                await _dbService.deleteSiFailureLocal(nid);
              } else if (nid > 0) {
                await _dbService.clearSiFailurePending(nid);
              }
              final label = SiOfflineService.label(action);
              siActionCounts[label] = (siActionCounts[label] ?? 0) + 1;
              _retryAfter.remove(sid);
              syncedCount++;
              siSynced++;
              resync = true;
            } else {
              await failIt('The server did not accept it');
            }
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break; // still offline: the rest waits
            }
            await failIt(e.toString().replaceFirst('Exception: ', ''));
          }
          continue;
        }

        // DCC Depot failure created offline.
        if (submission['failureType'] == DepotOfflineService.queueType) {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['queuedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }
          try {
            final no = await depotOffline
                .replay(payload)
                .timeout(const Duration(seconds: 90));
            await _dbService.deletePendingSubmission(sid);
            // The real failure comes back with the next list sync.
            await _dbService.deleteDepotOfflineEntries(sid);
            _retryAfter.remove(sid);
            syncedCount++;
            depotSynced++;
            if ((no ?? '').trim().isNotEmpty) depotNumbers.add(no!.trim());
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break; // still offline: the rest waits
            }
            // The server answered with an error: keep it, show why.
            final reason = e.toString().replaceFirst('Exception: ', '');
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            await _dbService.markDepotOfflineEntries(sid, failed: true, error: reason);
            _retryAfter[sid] =
                DateTime.now().add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            depotFailed++;
            debugPrint('syncPendingSubmissions: depot failure $sid failed ($n): $reason');
          }
          continue;
        }

        // OCC failure created / updated offline (Chief Controller, FMC, TPC, CSS, RSC).
        if (submission['failureType'] == OccOfflineService.queueType) {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final action = payload['action']?.toString() ?? '';
          final failureId = int.tryParse('${payload['failureId']}') ?? 0;
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['queuedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }
          try {
            final no = await occOffline
                .replay(payload)
                .timeout(const Duration(seconds: 90));
            await _dbService.deletePendingSubmission(sid);
            if (action == OccOfflineService.actionCreate) {
              // The real failure comes back with the next list sync.
              await _dbService.deleteOccOfflineEntries(sid);
            } else if (failureId > 0) {
              await _dbService.clearOccPending(failureId);
            }
            _retryAfter.remove(sid);
            syncedCount++;
            occSynced++;
            resync = true;
            if (action == OccOfflineService.actionCreate && (no ?? '').trim().isNotEmpty) {
              occNumbers.add(no!.trim());
            }
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break; // still offline: the rest waits
            }
            // The server answered with an error: keep it, show why.
            final reason = e.toString().replaceFirst('Exception: ', '');
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            if (action == OccOfflineService.actionCreate) {
              await _dbService.markOccOfflineEntries(sid, failed: true, error: reason);
            } else if (failureId > 0) {
              await _dbService.setOccPending(failureId, action, error: reason);
            }
            _retryAfter[sid] =
                DateTime.now().add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            occFailed++;
            debugPrint('syncPendingSubmissions: OCC submission $sid failed ($n): $reason');
          }
          continue;
        }
        // RST failure created / changed offline (PPIO, Junior Engineer).
        if (submission['failureType'] == RstOfflineService.queueType) {
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final action = payload['action']?.toString() ?? '';
          final failureId = int.tryParse('${payload['notificationId']}') ?? 0;
          final attempts = int.tryParse('${submission['attempts']}') ?? 0;
          // Never send what another user saved on this device.
          final me = await AuthManager().getUserId() ?? '';
          final owner = payload['queuedBy']?.toString() ?? '';
          if (owner.isNotEmpty && me.isNotEmpty && owner != me) continue;
          if (!force &&
              (attempts >= _autoRetryLimit ||
                  (_retryAfter[sid]?.isAfter(DateTime.now()) ?? false))) {
            continue;
          }
          try {
            final no = await rstOffline
                .replay(payload)
                .timeout(const Duration(seconds: 90));
            await _dbService.deletePendingSubmission(sid);
            if (action == RstOfflineService.actionCreate) {
              // The real failure comes back with the next list sync.
              await _dbService.deleteRstOfflineEntries(sid);
            } else if (failureId > 0) {
              await _dbService.clearRstPending(failureId);
            }
            _retryAfter.remove(sid);
            syncedCount++;
            rstSynced++;
            resync = true;
            if (action == RstOfflineService.actionClose ||
                action == RstOfflineService.actionDelete) {
              await _dbService.setAppSetting(_rstFullNeededKey, '1');
            }
            if (action == RstOfflineService.actionCreate && (no ?? '').trim().isNotEmpty) {
              rstNumbers.add(no!.trim());
            }
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break; // still offline: the rest waits
            }
            // The server answered with an error: keep it, show why.
            final reason = e.toString().replaceFirst('Exception: ', '');
            final n = await _dbService.recordSubmissionFailure(sid, reason);
            if (action == RstOfflineService.actionCreate) {
              await _dbService.markRstOfflineEntries(sid, failed: true, error: reason);
            } else if (failureId > 0) {
              await _dbService.setRstPending(failureId, action, error: reason);
            }
            _retryAfter[sid] =
                DateTime.now().add(Duration(seconds: (15 * (1 << n.clamp(0, 6))).clamp(15, 600)));
            rstFailed++;
            debugPrint('syncPendingSubmissions: RST submission $sid failed ($n): $reason');
          }
          continue;
        }

        final isJe = submission['failureType'] == JeOfflineService.queueType;
        if (isJe) {
          // Section Incharge actions (assign, close, update, create, ...)
          final sid = submission['id'] as int;
          final payload = Map<String, dynamic>.from(submission['payload'] as Map);
          final action = payload['action']?.toString() ?? '';
          final nid = int.tryParse('${payload['notificationId']}') ?? 0;

          Future<void> dropIt(String reason) async {
            debugPrint('syncPendingSubmissions: giving up $action ($reason)');
            await _dbService.deletePendingSubmission(sid);
            if (nid > 0 && action == 'jiSubmit') {
              await _dbService.deleteJeJoint(nid);
            } else if (nid > 0 && action != 'jiAdd') {
              isJe
                  ? await _dbService.clearJeFailurePending(nid)
                  : await _dbService.clearSiFailurePending(nid);
            }
            if (action == 'create') {
              final db = await _dbService.database;
              await db.update('FailureList', {'syncStatus': 'failed'},
                  where: 'id = ?', whereArgs: [-sid]);
            }
            resync = true;
            FailureToast.show(
              'Not sent',
              '${SiOfflineService.label(action)} could not be sent: $reason',
              backgroundColor: AppColors.red,
              colorText: AppColors.white1,
            );
          }

          try {
            final ok = await (isJe
                    ? jeOffline.replay(payload)
                    : siOffline.replay(payload))
                .timeout(const Duration(seconds: 90));
            if (ok) {
              await _dbService.deletePendingSubmission(sid);
              if (nid > 0 && action == 'jiSubmit') {
                await _dbService.deleteJeJoint(nid);
              } else if (nid > 0 && action != 'jiAdd') {
                isJe
                    ? await _dbService.clearJeFailurePending(nid)
                    : await _dbService.clearSiFailurePending(nid);
              }
              if (action == 'create') {
                final db = await _dbService.database;
                await db.update('FailureList', {'syncStatus': 'synced'},
                    where: 'id = ?', whereArgs: [-sid]);
              }
              syncedCount++;
              resync = true;
            } else {
              await dropIt('the server did not accept it');
            }
          } catch (e) {
            if (isNetworkError(e)) {
              debugPrint('syncPendingSubmissions: server not reached, stopping');
              break; // still offline: try again later
            }
            final attempts = await _dbService.recordSubmissionFailure(sid, e.toString());
            if (attempts >= 3) await dropIt(e.toString());
          }
          continue;
        }

      }

      syncStatus.value = syncedCount > 0 
          ? 'Synced $syncedCount submissions' 
          : 'Sync complete';
          
      if (stationSynced > 0 || stationFailed > 0) {
        final lines = <String>[
          if (stationSynced > 0)
            '$stationSynced offline failure${stationSynced == 1 ? '' : 's'} synced'
                '${syncedNumbers.isEmpty ? '' : ': ${syncedNumbers.join(', ')}'}',
          if (stationFailed > 0)
            '$stationFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          stationFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: stationFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (depotSynced > 0 || depotFailed > 0) {
        final lines = <String>[
          if (depotSynced > 0)
            '$depotSynced offline depot failure${depotSynced == 1 ? '' : 's'} synced'
                '${depotNumbers.isEmpty ? '' : ': ${depotNumbers.join(', ')}'}',
          if (depotFailed > 0)
            '$depotFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          depotFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: depotFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (depotActSynced > 0 || depotActFailed > 0) {
        final lines = <String>[
          if (depotActSynced > 0)
            '$depotActSynced depot update${depotActSynced == 1 ? '' : 's'} synced'
                '${depotActNumbers.isEmpty ? '' : ': ${depotActNumbers.join(', ')}'}',
          if (depotActFailed > 0)
            '$depotActFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          depotActFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: depotActFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (ackSynced > 0 || ackFailed > 0) {
        final lines = <String>[
          if (ackSynced > 0)
            '$ackSynced acknowledge${ackSynced == 1 ? '' : 's'} synced'
                '${ackNumbers.isEmpty ? '' : ': ${ackNumbers.join(', ')}'}',
          if (ackFailed > 0)
            '$ackFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          ackFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: ackFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (siSynced > 0 || siFailed > 0) {
        final lines = <String>[
          if (siCreatedNumbers.isNotEmpty)
            'Created: ${siCreatedNumbers.join(', ')}',
          if (siActionCounts.entries.any((e) => e.key != 'Create'))
            'Sent: ${siActionCounts.entries.where((e) => e.key != 'Create').map((e) => e.value > 1 ? '${e.key} x${e.value}' : e.key).join(', ')}',
          if (siFailed > 0)
            '$siFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          siFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: siFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (occSynced > 0 || occFailed > 0) {
        final lines = <String>[
          if (occSynced > 0)
            '$occSynced offline OCC failure${occSynced == 1 ? '' : 's'} synced'
                '${occNumbers.isEmpty ? '' : ': ${occNumbers.join(', ')}'}',
          if (occFailed > 0)
            '$occFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          occFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: occFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (rstSynced > 0 || rstFailed > 0) {
        final lines = <String>[
          if (rstSynced > 0)
            '$rstSynced RST submission${rstSynced == 1 ? '' : 's'} synced'
                '${rstNumbers.isEmpty ? '' : ': ${rstNumbers.join(', ')}'}',
          if (rstFailed > 0)
            '$rstFailed could not be sent. Open the list to retry or discard.',
        ];
        FailureToast.show(
          rstFailed > 0 ? 'Sync finished with errors' : 'Sync Complete',
          lines.join('\n'),
          backgroundColor: rstFailed > 0 ? AppColors.red : AppColors.green,
          colorText: AppColors.white1,
          duration: const Duration(seconds: 6),
        );
      }
      if (syncedCount > stationSynced + siSynced + ackSynced + depotSynced + occSynced + depotActSynced +rstSynced) {
        FailureToast.show(
          'Sync Complete',
          'Successfully synced ${syncedCount - stationSynced - siSynced - ackSynced - depotSynced - occSynced - depotActSynced-rstSynced} pending submissions',
          backgroundColor: AppColors.green,
          colorText: AppColors.white1,
        );
      }
      if (syncedCount > 0 || resync || stationFailed > 0 || siFailed > 0 || ackFailed > 0 || depotFailed > 0 || occFailed > 0 || depotActFailed > 0 || rstFailed>0) {
        debugPrint("syncPendingSubmissions: Reloading lists after offline submissions");
        // Bring the server's state of what was just sent (a dropped action gets a
        // full reload so its local change disappears).
        await syncFailureTransactions(forceAll: resync);
        // A list screen that is open shows the new state right away. (The lists
        // are registered by type and tag, so both are needed to find them.)
        for (final tag in const ['Station', 'Maintenance', 'JE', 'Depot', 'OCC']) {
          try {
            if (Get.isRegistered<FailureListController>(tag: tag)) {
              await Get.find<FailureListController>(tag: tag).fetchFailures();
            }
          } catch (e) {
            debugPrint("Could not refresh $tag list: $e");
          }
        }
        try {
          if (rstSynced > 0 || rstFailed > 0) await syncRstFailures();
          if (Get.isRegistered<RstListController>()) {
            await Get.find<RstListController>().fetchRstList();
          }
        } catch (e) {
          debugPrint("Could not refresh the RST list: $e");
        }
      }
    });
  }

  /// Syncs the last selected station when internet is restored
  Future<void> _syncLastSelectedStation() async {
    try {
      final session = Get.find<SessionController>();
      final stationId = session.selectedStationId.value;
      final stationName = session.selectedStationName.value;
      
      if (stationId != null && stationId.isNotEmpty && stationId != '0' && stationName != null && stationName.isNotEmpty) {
        debugPrint("_syncLastSelectedStation: Syncing station $stationName (ID: $stationId)");
        final stationIdInt = int.tryParse(stationId) ?? 0;
        final success = await _failureService.saveUserStationDetails(stationIdInt, stationName);
        if (success) {
          debugPrint("_syncLastSelectedStation: Successfully synced station details");
        } else {
          debugPrint("_syncLastSelectedStation: Failed to sync station details");
        }
      } else {
        debugPrint("_syncLastSelectedStation: No station selected, skipping sync");
      }
    } catch (e) {
      debugPrint("_syncLastSelectedStation error: $e");
    }
  }
}

Map<String, dynamic> _decodeJsonMap(String body) =>
    Map<String, dynamic>.from(jsonDecode(body) as Map);
