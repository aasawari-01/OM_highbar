import 'package:om_mobile/feature/failure/service/failure_log.dart';
import 'package:flutter/foundation.dart';
import 'dart:convert';
import 'dart:io' show File;
import 'package:intl/intl.dart';
import 'package:flutter/cupertino.dart';
import 'package:http/http.dart' as http;
import '../../../core/models/label_value.dart';
import '../../../core/models/functional_location_details.dart';
import '../model/rst_failure_full_response.dart';
import '../../../service/auth_manager.dart';
import '../../../service/network_service/api_client.dart';
import '../../../service/network_service/network_errors.dart';
import '../../../service/network_service/app_urls.dart';
import '../../../service/local_database_service.dart';
import '../model/failure_detail_response.dart';
import 'si_ids.dart';
import 'je_overlay.dart';
import 'si_normalize.dart';
import '../model/joint_inspection_history.dart';
import '../model/asset_qr_response.dart';

class FailureService {
  final ApiClient _apiClient = ApiClient();

  // ── Private helpers ───────────────────────────────────────────────────────

  Future<Map<String, String>> _authHeaders() async {
    final token = await AuthManager().getToken();
    return {
      'accept': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  Future<bool> saveUserStationDetails(int stationId, String stationName) async {
    try {
      final userId = await AuthManager().getUserId();
      final response = await _apiClient.post(
        AppUrls.insertUserStationDetails,
        body: {
          'CreatedBy': userId,
          'StationId': stationId.toString(),
        },
      );

      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        return body['responseCode'] == 200 || body['success'] == true;
      }
      return false;
    } catch (e) {
      failureLog('Error saving user station details: $e');
      return false;
    }
  }

  Future<int> _userId() async =>
      int.tryParse(await AuthManager().getUserId() ?? '0') ?? 0;

  Future<int> getUserId() async =>
      int.tryParse(await AuthManager().getUserId() ?? '0') ?? 0;

  Future<String> _userName() async => await AuthManager().getUserName() ?? '';

  List<JointInspectionHistory> _mapJIHistory(List<dynamic> raw) => raw
      .map<JointInspectionHistory>(
          (e) => JointInspectionHistory.fromJson(e as Map<String, dynamic>))
      .toList();

  // ── JE Failure ────────────────────────────────────────────────────────────

  /// Loads full failure details for the JE change-notification screen. A
  /// Junior Engineer failure with an action waiting to be sent shows its local
  /// copy; otherwise the server is asked first and the local copy (synced from
  /// GetAllFailuresTransactionData) is used when the server cannot be reached
  /// or has no model for it. [ids] are other ids of the same failure (numeric
  /// id, notification code) used to find the local copy.
  Future<FailureDetailResponse> getFailureDetails(String failureNo,
      {List<String> ids = const [], int deptId = 0}) async {
    final local = await _jeLocalDetails([failureNo, ...ids]);
    if (local != null && local.pending) return local.response;
    if (local == null) return _getFailureDetailsFromServer(failureNo);
    // The list may carry only the numeric id; the details call needs the
    // encrypted one, which the local copy knows once it was found.
    var token = local.token;
    final numeric = RegExp(r'^\d+$').hasMatch(failureNo.trim());
    if (numeric && (token ?? '').isEmpty) {
      // Not known yet: the inbox lists carry it. Failing here (no connection)
      // just leaves the local copy.
      try {
        final nid = int.tryParse(failureNo.trim()) ?? 0;
        token = await findJeEncryptedId(notificationId: nid, deptId: deptId);
        if ((token ?? '').isNotEmpty) {
          await LocalDatabaseService().setJeEncryptedId(nid, token!);
        }
      } catch (e) {
        failureLog('JE details: encrypted id not found ($e)');
      }
    }
    // The details come from the synced GetAllFailuresTransactionData copy, not
    // from the details API: what the sync did not carry stays empty.
    return local.response;
  }

  /// The encrypted id (jobCardNo) of a Junior Engineer failure, read from the
  /// inbox lists, which carry it as the failure number. Used when the synced
  /// data has none. Returns null when the failure is not in them; a network
  /// error is passed on.
  Future<String?> findJeEncryptedId(
      {required int notificationId, String? code, required int deptId}) async {
    final userId = await _userId();
    for (final url in [AppUrls.jeInboxList, AppUrls.jeJointInboxList]) {
      final response = await _apiClient
          .post(url, body: {'assignedUserId': userId, 'deptId': deptId})
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) continue;
      final body = jsonDecode(response.body);
      final list = body is Map ? body['responseOutput'] : null;
      if (list is! List) continue;
      for (final m in list) {
        if (m is! Map) continue;
        final same = (code != null && m['notificationCode']?.toString() == code) ||
            '${m['notificationId']}' == '$notificationId' ||
            '${m['id']}' == '$notificationId';
        if (!same) continue;
        for (final k in const ['failureNo', 'jobCardId', 'jobCardNo']) {
          final v = m[k]?.toString().trim() ?? '';
          if (v.isNotEmpty && v != '$notificationId') return v;
        }
      }
    }
    return null;
  }

  static DateTime? _historyDate(dynamic v) {
    final t = v?.toString().trim() ?? '';
    if (t.isEmpty) return null;
    for (final f in const ['dd-MM-yyyy HH:mm:ss', 'dd/MM/yyyy HH:mm', 'dd-MM-yyyy HH:mm']) {
      try {
        return DateFormat(f).parse(t);
      } catch (_) {}
    }
    return DateTime.tryParse(t);
  }

  /// The latest action in a failure's history, which is its current status.
  static Map<String, dynamic>? latestHistory(List<dynamic> history) {
    Map<String, dynamic>? best;
    DateTime? bestDate;
    for (final h in history) {
      if (h is! Map) continue;
      final d = _historyDate(h['updatedOn']) ?? _historyDate(h['actionOn']);
      if (best == null || (d != null && (bestDate == null || d.isAfter(bestDate)))) {
        best = Map<String, dynamic>.from(h);
        bestDate = d;
      }
    }
    return best;
  }

  /// The measurement points the Section Incharge chose for a Junior Engineer
  /// failure: the stored copy from GetAllFailuresTransactionData, with the
  /// readings the JE saved offline on top. Empty when the failure is not stored.
  Future<List<Map<String, dynamic>>> jeMeasurementPoints(
      {int? notificationId, String? code}) async {
    final row = await LocalDatabaseService()
        .findJeFailure(notificationId: notificationId, code: code);
    if (row == null) return [];
    final rec = row['record'] as Map<String, dynamic>;
    final nid = int.tryParse('${(rec['jeFailure'] as Map?)?['notificationId']}') ?? 0;
    final ov = await JeOverlay.load(nid);
    final readings = {
      for (final r in (ov?['readings'] as List? ?? const []))
        if (r is Map) '${r['measId']}': r,
    };
    return [
      for (final m in (rec['measurementPoint'] as List? ?? const []))
        if (m is Map)
          {
            ...Map<String, dynamic>.from(m),
            if (readings['${m['measId']}'] != null) ...{
              'beforeReading': readings['${m['measId']}']!['beforeReading'],
              'afterReading': readings['${m['measId']}']!['afterReading'],
            },
          }
    ];
  }

  /// The Junior Engineer failure from the local copy as a details response.
  Future<({FailureDetailResponse response, bool pending, String? token})?>
      _jeLocalDetails(List<String> ids) async {
    int? notificationId;
    String? code;
    String? token;
    for (final raw in ids) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      final n = int.tryParse(t);
      if (n != null && n > 0) {
        notificationId ??= n;
      } else if (t.contains('/')) {
        code ??= t;
      } else {
        token ??= t;
      }
    }
    final row = await LocalDatabaseService()
        .findJeFailure(notificationId: notificationId, code: code, token: token);
    if (row == null) return null;
    final rec = row['record'] as Map<String, dynamic>;
    final je = await SiNormalize.normalize(
        Map<String, dynamic>.from(rec['jeFailure'] as Map), rec);
    List<dynamic> list(String key) => rec[key] is List ? rec[key] as List : const [];

    final history = list('correctiveNotificationActionUserHistory');
    final latest = latestHistory(history);
    final nid = int.tryParse('${je['notificationId']}') ?? 0;

    // jeFailure -> the details model (CreateVMModel) field names.
    final model = <String, dynamic>{
      'notificationId': nid,
      'notificationCode': je['notificationCode'],
      'description': je['description'],
      'locationFailure': je['locationFailure'],
      // What the JE form shows about the service / passengers.
      'isServiceAffected': je['isServiceAffected'],
      'trainDelayInMin': je['trainDelayInMin'],
      'trainDelayInNo': je['trainDelayInNo'],
      'noOfTranCancel': je['noOfTranCancel'],
      'noOfTranWithdrawal': je['noOfTranWithdrawal'],
      'noOfTrainReplace': je['noOfTrainReplace'],
      'isPassengerDeboarding': je['isPassengerDeboarding'],
      'noofTrainDeboarded': je['noofTrainDeboarded'],
      'isPassengerAffected': je['isPassengerAffected'],
      'noOfPassengerAffected': je['noOfPassengerAffected'],
      'trappedDuration': je['trappedDuration'],
      'rescuedDuration': je['rescuedDuration'],
      'corr_NotificationTypeId': je['corr_NotificationTypeId'],
      'functionLocationId': je['functionLocationId'],
      'equipmentId': je['equipmentId'],
      'funcLocation': je['functionalLocation'],
      'equipmentName': je['equipmentDescription'],
      'assignedUserId': je['assignedUserId'],
      'locationName': je['locationName'],
      'locationTypeId': je['locationTypeId'],
      'deptId': je['deptId'] ?? je['mainDeptId'],
      'priorityId': je['priorityId'],
      'priorityType': je['priorityType'],
      'actualFailureOccuranceOn':
          ('${je['failureOccuranceDateTime'] ?? ''}'.trim().isNotEmpty)
              ? je['failureOccuranceDateTime']
              : je['actualFailureOccuranceOn'],
      'systems': je['systems'],
      'subSystems': je['subSystems'],
      'frequency': je['freq'],
      'statusId': latest?['statusId'] ?? je['statusId'] ?? 0,
      'mainStatusName': (je['statusName']?.toString().isNotEmpty ?? false)
          ? je['statusName']
          : latest?['statusName'],
    };
    final token2 = encryptedIdFromSiFailure(je, nid) ?? rec['encryptedId']?.toString();
    if ((token2 ?? '').isNotEmpty) model['Id'] = token2;

    // RCA rows in the shape the form reads from FailureRectificationJson.
    var rca = [
      for (final r in list('newRca'))
        if (r is Map)
          {
            ...Map<String, dynamic>.from(r),
            'system': je['systems'],
            'subsystem': je['subSystems'],
          }
    ];

    // What the JE already filled in (user status, rectification details, dates,
    // RCA, materials) when the synced data does not carry it.
    final ov = await JeOverlay.load(nid);
    var materials = <dynamic>[];
    var dismantle = <dynamic>[];
    var measurementPoints = list('measurementPoint');
    if (ov != null) {
      // An update saved on this device and not sent yet is newer than the
      // synced copy: it wins. Otherwise it only fills what the copy lacks.
      final unsent = row['pendingAction'] != null;
      void fill(String k) {
        final cur = model[k];
        final v = ov[k];
        if (v != null &&
            (unsent || cur == null || (cur is String && cur.trim().isEmpty))) {
          model[k] = v;
        }
      }

      for (final k in const [
        'userStatus', 'failureRectificationDetails', 'failureAttendedDate',
        'actualFailureRectifiedDate', 'underObservationDate', 'failureType',
        'failureTypeId', 'ptwNo', 'isPTWReq', 'isHardwareReplaced',
        'isJointInspectionReq', 'isServiceAffected', 'trainDelayInMin',
        'trainDelayInNo', 'noOfTranWithdrawal', 'noOfTranCancel',
        'noOfTrainReplace', 'isPassengerDeboarding', 'noofTrainDeboarded',
        'isPassengerAffected', 'noOfPassengerAffected', 'trappedDuration',
        'rescuedDuration', 'locationFailure', 'description',
      ]) {
        fill(k);
      }
      if (rca.isEmpty && ov['rca'] is List) {
        rca = [for (final r in ov['rca'] as List) if (r is Map) Map<String, dynamic>.from(r)];
      }
      // The update body names them differently from the details lists.
      final serverMat = ov['serverMaterials'];
      final serverDis = ov['serverDismantle'];
      materials = serverMat is List
          ? [for (final m in serverMat) if (m is Map) Map<String, dynamic>.from(m)]
          : [
        for (final m in (ov['materials'] as List? ?? const []))
          if (m is Map)
            {
              'id': m['Id'],
              'materialid': m['Materialid'],
              'materialValue': m['MaterialValue'],
              'quantity': m['Quantity'],
              'issuedQty': m['IssuedQty'],
              'usedQty': m['UsedQty'],
              'balanceQty': m['BalanceQty'],
              'remainingBalanceQTY': m['RemainingBalanceQTY'],
              'storageLocation': m['StorageLocation'],
              'unitOfMeasurement': m['UnitMeasurement'],
            }
      ];
      dismantle = serverDis is List
          ? [for (final m in serverDis) if (m is Map) Map<String, dynamic>.from(m)]
          : [
        for (final m in (ov['dismantle'] as List? ?? const []))
          if (m is Map && '${m['InsertUpdateStatusId']}' != '3')
            {...Map<String, dynamic>.from(m), 'id': m['Id']}
      ];
      // The readings the JE saved offline are newer than the synced ones.
      final readings = {
        for (final r in (ov['readings'] as List? ?? const []))
          if (r is Map) '${r['measId']}': r,
      };
      if (readings.isNotEmpty) {
        measurementPoints = [
          for (final m in measurementPoints)
            if (m is Map)
              {
                ...Map<String, dynamic>.from(m),
                if (readings['${m['measId']}'] != null) ...{
                  'beforeReading': readings['${m['measId']}']!['beforeReading'],
                  'afterReading': readings['${m['measId']}']!['afterReading'],
                },
              }
        ];
      }
    }

    final response = FailureDetailResponse.fromJson({
      'responseCode': 200,
      'responseMessage': 'Success',
      'responseOutput': {
        'getCreateVMModel': model,
        'getNotificationActionUserHistory': history,
        // Earlier descriptions of the failure, as the server sends them.
        'getNotificationHistory': list('jeNotificationHistory'),
        'getMaterialReqDetails': materials,
        'getMaterialDismantleDetails': dismantle,
        'measurementPoint': measurementPoints,
        // The pictures sent with the failure (server address, saved on the
        // device once seen) and those added offline and not sent yet.
        'getImageBefor': [
          for (final d in list('jeDoc'))
            if (d is Map && '${d['fileName'] ?? ''}'.trim().isNotEmpty)
              {
                ...Map<String, dynamic>.from(d),
                'fileName': '${d['fileName']}'.trim().startsWith('http')
                    ? '${d['fileName']}'.trim()
                    : '${AppUrls.imageUrl}${'${d['fileName']}'.trim().replaceFirst(RegExp(r'^/+'), '')}',
              },
          if (ov?['localFiles'] is Map)
            for (final e in (ov!['localFiles'] as Map).entries)
              if (File('${e.value}').existsSync())
                {
                  'fileName': '${e.value}',
                  'documentType': switch ('${e.key}') {
                    'afterImage' => 'AFTER_NOT',
                    'rcaImage' => 'RCA_NOT',
                    _ => 'BEFORE_NOT',
                  },
                },
        ],
        'getJoinInspectionHistory': [
          ...list('joinInspectionHistory'),
          // Added offline and not sent yet.
          ...await LocalDatabaseService().getPendingJiEntries(nid),
        ],
      },
    });
    return (
    response: FailureDetailResponse(
      responseCode: response.responseCode,
      responseMessage: response.responseMessage,
      responseOutput: response.responseOutput,
      failureRectificationJson: rca.isEmpty ? null : jsonEncode(rca),
    ),
    pending: row['pendingAction'] != null,
    token: token2,
    );
  }

  /// The failure as the server holds it (used to learn the ids of the
  /// material rows after an update was sent).
  Future<FailureDetailResponse> fetchJeDetailsFromServer(String failureNo) =>
      _getFailureDetailsFromServer(failureNo);

  Future<FailureDetailResponse> _getFailureDetailsFromServer(
      String failureNo) async {
    final userId = await _userId();
    final body = {'AssignedUserId': userId, 'Id': failureNo};

    failureLog("========================================");
    failureLog("JE CHANGE NOTIFICATION API CALL");
    failureLog("========================================");
    failureLog("API URL: ${AppUrls.jeChangeNotification}");
    failureLog("Request Body: $body");
    failureLog("UserId: $userId");
    failureLog("FailureNo: $failureNo");

    final response = await _apiClient.post(
      AppUrls.jeChangeNotification,
      body: body,
    );

    failureLog("Response Status Code: ${response.statusCode}");
    failureLog("Response Body: ${response.body}");

    if (response.statusCode != 200) {
      failureLog("API Error: Server returned status ${response.statusCode}");
      throw Exception('Server error: ${response.statusCode}');
    }

    final parsedResponse = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog("Parsed Response: $parsedResponse");

    // Check inside responseOutput.getCreateVMModel first
    final responseOutput =
    parsedResponse['responseOutput'] as Map<String, dynamic>?;

    // Log the getCreateVMModel structure
    if (responseOutput != null) {
      final createVMModel =
      responseOutput['getCreateVMModel'] as Map<String, dynamic>?;
      if (createVMModel != null) {
        failureLog("=== getCreateVMModel keys ===");
        failureLog(createVMModel.keys.toString());
        failureLog("=== getCreateVMModel subsystem field ===");
        failureLog("subSystems: ${createVMModel['subSystems']}");
        failureLog("subsystem: ${createVMModel['subsystem']}");
        failureLog("SubSystems: ${createVMModel['SubSystems']}");
        failureLog("SubSystem: ${createVMModel['SubSystem']}");
      }
    }

    // Extract FailureRectificationJson from the response
    // It can be either a String or a List/Array
    String? failureRectificationJson;
    if (responseOutput != null) {
      final createVMModel =
      responseOutput['getCreateVMModel'] as Map<String, dynamic>?;
      if (createVMModel != null) {
        final rcaValue = createVMModel['failureRectificationJson'];
        if (rcaValue != null) {
          if (rcaValue is String) {
            failureRectificationJson = rcaValue;
            failureLog(
                "Service - Found failureRectificationJson inside getCreateVMModel (String): ${failureRectificationJson?.length ?? 0} chars");
          } else if (rcaValue is List) {
            failureRectificationJson = jsonEncode(rcaValue);
            failureLog(
                "Service - Found failureRectificationJson inside getCreateVMModel (List converted to String): ${failureRectificationJson?.length ?? 0} chars");
          }
        }
      }
    }

    // If not found in getCreateVMModel, try top-level as fallback
    if (failureRectificationJson == null) {
      final rcaValue = parsedResponse['FailureRectificationJson'];
      if (rcaValue != null) {
        if (rcaValue is String) {
          failureRectificationJson = rcaValue;
          failureLog(
              "Service - Found failureRectificationJson at top-level (String): ${failureRectificationJson?.length ?? 0} chars");
        } else if (rcaValue is List) {
          failureRectificationJson = jsonEncode(rcaValue);
          failureLog(
              "Service - Found failureRectificationJson at top-level (List converted to String): ${failureRectificationJson?.length ?? 0} chars");
        }
      }
    }

    failureLog(
        "Service - Final FailureRectificationJson: ${failureRectificationJson?.length ?? 0} chars");

    // Create response with the extracted FailureRectificationJson
    final failureDetailResponse =
    FailureDetailResponse.fromJson(parsedResponse);

    // Override the failureRectificationJson with the extracted value
    final updatedResponse = FailureDetailResponse(
      responseCode: failureDetailResponse.responseCode,
      responseMessage: failureDetailResponse.responseMessage,
      responseOutput: failureDetailResponse.responseOutput,
      failureRectificationJson: failureRectificationJson,
    );

    failureLog(
        "FailureDetailResponse - responseCode: ${updatedResponse.responseCode}");
    failureLog(
        "FailureDetailResponse - responseMessage: ${updatedResponse.responseMessage}");
    failureLog(
        "FailureDetailResponse - responseOutput available: ${updatedResponse.responseOutput != null}");
    failureLog(
        "FailureDetailResponse - failureRectificationJson available: ${updatedResponse.failureRectificationJson != null}");

    if (updatedResponse.responseOutput != null) {
      final output = updatedResponse.responseOutput!;
      failureLog("Response Output Details:");
      failureLog("  - CreateVMModel: ${output.getCreateVMModel != null}");
      failureLog(
          "  - DepartmentList: ${output.getDepartmentList?.length ?? 0} items");
      failureLog("  - UserList: ${output.getUserList?.length ?? 0} items");
      failureLog("  - ObjectData: ${output.getObjectData?.length ?? 0} items");
      failureLog(
          "  - MaterialData: ${output.getMaterialData?.length ?? 0} items");
      failureLog(
          "  - NotificationHistory: ${output.getNotificationHistory?.length ?? 0} items");
      failureLog(
          "  - JoinInspectionHistory: ${output.getJoinInspectionHistory?.length ?? 0} items");
    }

    if (failureDetailResponse.responseOutput != null) {
      final output = failureDetailResponse.responseOutput!;
      failureLog("Response Output Details:");
      failureLog("  - CreateVMModel: ${output.getCreateVMModel != null}");
      failureLog(
          "  - DepartmentList: ${output.getDepartmentList?.length ?? 0} items");
      failureLog("  - UserList: ${output.getUserList?.length ?? 0} items");
      failureLog("  - ObjectData: ${output.getObjectData?.length ?? 0} items");
      failureLog(
          "  - MaterialData: ${output.getMaterialData?.length ?? 0} items");
      failureLog(
          "  - NotificationHistory: ${output.getNotificationHistory?.length ?? 0} items");
      failureLog(
          "  - JoinInspectionHistory: ${output.getJoinInspectionHistory?.length ?? 0} items");
    }

    failureLog("========================================");

    return updatedResponse;
  }

  /// Submits the JE failure update with optional image files.
  Future<void> updateJEFailure(
      Map<String, dynamic> payload, {
        List<http.MultipartFile> files = const [],
      }) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.updateChangeNotificationJE,
      headers: headers,
      fields: {'ChangeNotifictionJEVM': jsonEncode(payload)},
      files: files,
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to update failure: ${response.body}');
    }
  }

  /// IBL request form lists (web: getAllDDLRSTIBLPage): IBL lines and train sets.
  /// The last answer is kept so the form still opens without internet.
  Future<({List<LabelValue> lines, List<LabelValue> trainSets})> getIblLookups() async {
    const cacheKey = 'iblRequestLookups';
    final db = LocalDatabaseService();
    List<LabelValue> parse(dynamic raw) {
      final list = raw is Map ? raw.values.toList() : (raw is List ? raw : const []);
      final out = <LabelValue>[
        for (final e in list)
          if (e is Map) LabelValue.fromJson(Map<String, dynamic>.from(e))
      ];
      out.sort((a, b) => (int.tryParse(a.value ?? '') ?? 0)
          .compareTo(int.tryParse(b.value ?? '') ?? 0));
      return out;
    }

    Map<String, dynamic>? output;
    try {
      final response = await _apiClient.post(
        AppUrls.getIblRequestDetails,
        headers: await _authHeaders(),
        body: {'Id': '0', 'UserId': await _userId(), 'Action': 'getAllDDLRSTIBLPage'},
      );
      if (response.statusCode == 200) {
        final body = jsonDecode(response.body) as Map<String, dynamic>;
        if (body['responseOutput'] is Map) {
          output = Map<String, dynamic>.from(body['responseOutput'] as Map);
          await db.setAppSetting(cacheKey, jsonEncode(output));
        }
      }
    } catch (e) {
      failureLog('getIblLookups: server not reached: $e');
    }
    if (output == null) {
      final saved = await db.getAppSetting(cacheKey);
      if (saved != null && saved.isNotEmpty) {
        output = Map<String, dynamic>.from(jsonDecode(saved) as Map);
      }
    }
    return (
    lines: parse(output?['getTrainLineList']),
    trainSets: parse(output?['getTrainSetList']),
    );
  }

  /// Creates the IBL request. Returns the server's responseMessage
  /// ("Success", "Line Busy", ...).
  Future<String> insertIblRequest(Map<String, dynamic> request) async {
    final response = await _apiClient.postMultipart(
      AppUrls.insertIblRequest,
      headers: await _authHeaders(),
      fields: {'IBLRequestDetails': jsonEncode(request)},
      files: const [],
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return '${body['responseMessage'] ?? ''}';
  }
  /// SIC person submits a check sheet (web: SaveSICCheckListsDetails).
  Future<String> saveSicCheckList(Map<String, dynamic> body) async {
    final response = await _apiClient.post(AppUrls.saveSicCheckListsDetails, body: body);
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final b = jsonDecode(response.body) as Map<String, dynamic>;
    return '${b['responseMessage'] ?? ''}';
  }

  /// Returns the fault list for the given object-part ID.
  Future<List<LabelValue>> getFaults(String objectPartId) async {
    final response = await _apiClient.post(
      AppUrls.getFaultMaster,
      body: {'ObjectCodeId': objectPartId, 'FaultCodeId': 0},
    );
    if (response.statusCode != 200) return [];
    final result = FailureDetailResponse.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>);
    if (result.responseCode == 200 && result.responseOutput != null) {
      return result.responseOutput!.getFaultData ?? [];
    }
    return [];
  }

  /// Returns root-cause and action-taken lists for a given object/fault pair.
  Future<({List<LabelValue> rootCauses, List<LabelValue> actionTaken})>
  getRootCauseAndAction(String objectCodeId, String faultCodeId) async {
    final response = await _apiClient.post(
      AppUrls.getRootCauseAndActionList,
      body: {'ObjectCodeId': objectCodeId, 'FaultCodeId': faultCodeId},
    );
    final result = FailureDetailResponse.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>);
    if (result.responseCode == 200 && result.responseOutput != null) {
      return (
      rootCauses: result.responseOutput!.getRootCausetData ?? <LabelValue>[],
      actionTaken: result.responseOutput!.getActionData ?? <LabelValue>[],
      );
    }
    throw Exception(result.responseMessage ?? 'Failed to load RCA data');
  }

  // ── Station Failure ───────────────────────────────────────────────────────

  /// Gets functional location details for maintenance form
  Future<FunctionalLocationDetailsResponse> getFunctionalLocationDetails(
      String functionLocationId) async {
    failureLog("functionLocationId==+$functionLocationId");
    final response = await _apiClient.post(
      AppUrls.getFunctionEqDetailsById,
      body: {'FunctionLocationId': functionLocationId},
    );

    if (response.statusCode != 200) {
      throw Exception(
          'Failed to load functional location details: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return FunctionalLocationDetailsResponse.fromJson(responseBody);
  }

  /// Gets subsystems for a given system (reusing existing JE API)
  Future<SubsystemsResponse> getSubsystems(String system) async {
    final response = await _apiClient.post(
      AppUrls.jeChangeNotification,
      body: {'System': system},
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to load subsystems: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return SubsystemsResponse.fromJson(responseBody);
  }

  /// Gets person responsible users for a department (reusing existing API)
  Future<PersonResponsibleResponse> getPersonResponsible(
      int departmentId) async {
    final response = await _apiClient.post(
      AppUrls.getFunctionLocEquipmentNoByDeptId,
      body: {'DeptId': departmentId},
    );

    if (response.statusCode != 200) {
      throw Exception(
          'Failed to load person responsible: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return PersonResponsibleResponse.fromJson(responseBody);
  }

  /// Gets users by department ID (reusing existing API)
  Future<PersonResponsibleResponse> getUsersByDepartmentId(
      int departmentId, String userId) async {
    final response = await _apiClient.post(
      AppUrls.getFunctionLocEquipmentNoByDeptId,
      body: {'DeptId': departmentId, 'UserId': userId},
    );

    if (response.statusCode != 200) {
      throw Exception('Failed to load users: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return PersonResponsibleResponse.fromJson(responseBody);
  }

  /// Gets nature of work data for department ID 3 (placeholder for now)
  Future<NatureOfWorkResponse> getNatureOfWorkData(int departmentId) async {
    // For now, return a mock response since the specific API may not exist
    return NatureOfWorkResponse(
      natureOfWorkList: [
        LabelValue(label: 'Routine Maintenance', value: '1'),
        LabelValue(label: 'Breakdown Maintenance', value: '2'),
        LabelValue(label: 'Preventive Maintenance', value: '3'),
      ],
      failureTypeList: [
        LabelValue(label: 'Major', value: '1'),
        LabelValue(label: 'Minor', value: '2'),
        LabelValue(label: 'Critical', value: '3'),
      ],
    );
  }

  /// Gets lookup data for creating a new notification
  /// Returns getNatureOfWorkList and getNotificationTypeList for dropdowns
  Future<FailureDetailResponse> getLookupCreateCorrNotification() async {
    final userId = await _userId();
    failureLog(
        "getLookupCreateCorrNotification: Starting API call with userId=$userId");

    try {
      final response = await _apiClient
          .get(
        '${AppUrls.getLookupCreateCorrNotification}?AssgineUserId=$userId',
      )
          .timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          failureLog(
              "getLookupCreateCorrNotification: Request timed out after 60 seconds");
          throw Exception('Request timed out after 60 seconds');
        },
      );

      failureLog(
          "getLookupCreateCorrNotification: Response status: ${response.statusCode}");
      failureLog(
          "getLookupCreateCorrNotification: Response body: ${response.body}");

      if (response.statusCode != 200) {
        throw Exception('Failed to load lookup data: ${response.statusCode}');
      }

      return FailureDetailResponse.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>,
      );
    } catch (e) {
      failureLog("getLookupCreateCorrNotification: Error occurred: $e");
      rethrow;
    }
  }

  /// Creates a new station failure. Returns the created failure number. The
  /// "before" images go in `beforImage` (spelling is the server's).
  Future<String?> createStationFailure(
    Map<String, dynamic> payload, {
    List<http.MultipartFile> files = const [],
  }) async {
    final headers = await _authHeaders();
    failureLog(
        "createStationFailure: API endpoint: ${AppUrls.createStationFailure}");
    failureLog("createStationFailure: Request payload: $payload");
    final response = await _apiClient.postMultipart(
      AppUrls.createStationFailure,
      headers: headers,
      fields: {'StationFailureCreationDetails': jsonEncode(payload)},
      files: files,
    );
    failureLog("createStationFailure: Response status: ${response.statusCode}");
    failureLog("createStationFailure: Response body: ${response.body}");
    if (response.statusCode != 200) {
      throw Exception('Failed to create station failure: ${response.body}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog("createStationFailure: Parsed response: $body");
    if (body['responseCode'] != 200) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to create station failure');
    }
    return body['responseOutput']?.toString();
  }

  /// Reported To (getRoleList), Line (getLineList) and Train Set
  /// (getTrainSetList) for the OCC create / update forms.
  Future<Map<String, dynamic>> getOccDeptLocationLookups() async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getOccDeptLocationLookups,
      headers: headers,
      body: {
        'LocationId': 0,
        'UserId': userId,
        'DepartmentIds': '',
        'Action': 'Get_Failure_Dept_Location_User',
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(body['responseMessage'] ?? 'Failed to load OCC lookups');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  // ── Section Incharge maintenance failure create: dropdowns (API only) ─────

  /// Raw `responseOutput` of GetLookupCreateCorrNotification: priority
  /// (getPriorityType), department, location (getLocationType), notification
  /// type, nature of work, failure category (getCorrNotificationTypeList).
  Future<Map<String, dynamic>> getLookupCreateCorrNotificationRaw() async {
    final userId = await _userId();
    final response = await _apiClient.get(
      '${AppUrls.getLookupCreateCorrNotification}?AssgineUserId=$userId',
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(body['responseMessage'] ?? 'Failed to load lookups');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// Person Responsible options for a department (getAssgineUserList).
  Future<List<LabelValue>> getAssgineUsersByDept({
    required int deptId,
    int locationTypeId = 0,
  }) async {
    final userId = await _userId();
    final response = await _apiClient.get(
      '${AppUrls.getFunctionLocEquipmentNoByDeptId}'
      '?deptId=$deptId&locationTypeId=$locationTypeId&createdBy=$userId',
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final out = body['responseOutput'];
    final rows = out is Map ? out['getAssgineUserList'] : null;
    if (rows is! List) return [];
    return rows
        .whereType<Map>()
        .map((e) => LabelValue(
      label: e['label']?.toString().trim() ?? '',
      value: e['value']?.toString() ?? '',
    ))
        .where((u) =>
    (u.label ?? '').isNotEmpty && u.value != '0' && (u.value ?? '').isNotEmpty)
        .toList();
  }

  // ── Station failure dropdowns (API only, no local data) ───────────────────

  /// Priority, department, location, reported-by and failure-category lists
  /// for the Station create / update form (the raw `responseOutput` map).
  Future<Map<String, dynamic>> getStationFailureLookups() async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getStationFailureLookups,
      headers: headers,
      body: {
        'LocationId': 0,
        'UserId': userId,
        'DepartmentIds': '',
        'Action': 'Get_Failure_Dept_Location_User',
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load station lookups');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// Priority, department, location, reported-by and failure-category lists
  /// for the Depot create form (the raw `responseOutput` map).
  Future<Map<String, dynamic>> getDepotFailureLookups() async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getDepotFailureLookups,
      headers: headers,
      body: {
        'LocationId': 0,
        'DepotId': 0,
        'UserId': userId,
        'DepartmentIds': '',
        'Action': 'Get_Failure_Dept_Location_User',
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load depot lookups');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// One call of GetFailureStandDropDownDataNew; returns its `data` map.
  Future<Map<String, dynamic>> _failureStandDropDown({
    required String action,
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
    String system = '',
    String? subSystem,
    int failureCategoryId = 0,
    int causeOfFailureId = 0,
  }) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getFailureStandDropDownData,
      headers: headers,
      body: {
        'userId': userId,
        'system': system,
        if (subSystem != null) 'subSystem': subSystem,
        'locationTypeId': locationTypeId,
        'funcLocId': funcLocId,
        'action': action,
        'failureCategoryId': failureCategoryId,
        'causeOfFailureId': causeOfFailureId,
        'departmentIds': departmentIds,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final data = body['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// Functional locations for a department + location:
  /// [{funcLocId, functionalLocation, frequency}].
  Future<List<Map<String, dynamic>>> getStationFunctionalLocations({
    required int locationTypeId,
    required String departmentIds,
  }) async {
    final data = await _failureStandDropDown(
      action: 'GetFunctionalLocation',
      locationTypeId: locationTypeId,
      funcLocId: 0,
      departmentIds: departmentIds,
    );
    final rows = data['funcLocations'];
    if (rows is! List) return [];
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Equipment numbers of a functional location:
  /// [{equipId, equipmentDetail, functionalLocation}].
  Future<List<Map<String, dynamic>>> getEquipmentNumbersByFuncLoc({
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
  }) async {
    final data = await _failureStandDropDown(
      action: 'GetEquipmentNumber',
      locationTypeId: locationTypeId,
      funcLocId: funcLocId,
      departmentIds: departmentIds,
    );
    final rows = data['equipmentNumbers'];
    if (rows is! List) return [];
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// System / Sub System pairs for a functional location:
  /// [{system, subSystem}].
  Future<List<Map<String, dynamic>>> getSystemSubsystemsByFuncLoc({
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
  }) async {
    final data = await _failureStandDropDown(
      action: 'GetSystemSubSystemByFuncLoc',
      locationTypeId: locationTypeId,
      funcLocId: funcLocId,
      departmentIds: departmentIds,
    );
    final rows = data['subsystemsOnFuncLocs'];
    if (rows is! List) return [];
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  // ── JE RCA dropdowns (GetFailureStandDropDownDataNew) ─────────────────────

  List<Map<String, dynamic>> _rows(Map<String, dynamic> data, String key) {
    final rows = data[key];
    if (rows is! List) return [];
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Failure categories for a system / sub system:
  /// [{failureCategoryId, failureCategory, systems, ...}].
  Future<List<Map<String, dynamic>>> getRcaFailureCategories({
    required String system,
    required String subSystem,
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
  }) async =>
      _rows(
          await _failureStandDropDown(
            action: 'GetFailureCategory',
            system: system,
            subSystem: subSystem,
            locationTypeId: locationTypeId,
            funcLocId: funcLocId,
            departmentIds: departmentIds,
          ),
          'failureCategories');

  /// Causes of a failure category: [{causeOfFailureId, cause, ...}].
  Future<List<Map<String, dynamic>>> getRcaCauses({
    required String system,
    required String subSystem,
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
    required int failureCategoryId,
  }) async =>
      _rows(
          await _failureStandDropDown(
            action: 'GetCauseOfFailure',
            system: system,
            subSystem: subSystem,
            locationTypeId: locationTypeId,
            funcLocId: funcLocId,
            departmentIds: departmentIds,
            failureCategoryId: failureCategoryId,
          ),
          'causeOfFailures');

  /// Root causes of a cause: [{rootCauseId, rootCause, ...}].
  Future<List<Map<String, dynamic>>> getRcaRootCauses({
    required String system,
    required String subSystem,
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
    required int failureCategoryId,
    required int causeOfFailureId,
  }) async =>
      _rows(
          await _failureStandDropDown(
            action: 'GetRootCauseOfFailure',
            system: system,
            subSystem: subSystem,
            locationTypeId: locationTypeId,
            funcLocId: funcLocId,
            departmentIds: departmentIds,
            failureCategoryId: failureCategoryId,
            causeOfFailureId: causeOfFailureId,
          ),
          'rootCauses');

  /// Actions taken for a failure category: [{actionTakenId, actionTakenText}].
  Future<List<Map<String, dynamic>>> getRcaActionTakens({
    required String system,
    required String subSystem,
    required int locationTypeId,
    required int funcLocId,
    required String departmentIds,
    required int failureCategoryId,
  }) async =>
      _rows(
          await _failureStandDropDown(
            action: 'GetActionTaken',
            system: system,
            subSystem: subSystem,
            locationTypeId: locationTypeId,
            funcLocId: funcLocId,
            departmentIds: departmentIds,
            failureCategoryId: failureCategoryId,
          ),
          'actionTakens');

  /// System -> Sub System options for the OCC role. Returns the
  /// `subsystemsForOccs` rows: [{system: "...", subSystem: ["...", ...]}].
  Future<List<Map<String, dynamic>>> getOccSystemSubsystems(
      {String departmentIds = ''}) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getFailureStandDropDownData,
      headers: headers,
      body: {
        'userId': userId,
        'system': '',
        'locationTypeId': 0,
        'funcLocId': 0,
        'action': 'GetSystemSubSystemForOcc',
        'failureCategoryId': 0,
        'causeOfFailureId': 0,
        'departmentIds': departmentIds,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final data = body['data'];
    final rows = data is Map ? data['subsystemsForOccs'] : null;
    if (rows is! List) return [];
    return rows
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// FMC user's OCC failure inbox. Returns the raw rows; the response may be a
  /// plain list or an object that holds the list, so both are handled.
  ///
  /// [action] defaults to the FMC inbox ('FailureInboxList'); the OCC role's
  /// own list uses 'FailureList'.
  Future<List<Map<String, dynamic>>> getOccFailureInbox(
      {String action = 'FailureInboxList'}) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getOccFailureInbox,
      headers: headers,
      body: {
        'action': action,
        'userId': userId,
        'startDate': null,
        'endDate': null,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200) {
      throw Exception(body['responseMessage'] ?? 'Failed to load failures');
    }
    final out = body['responseOutput'];
    Iterable? rows;
    if (out is List) {
      rows = out;
    } else if (out is Map) {
      for (final k in const [
        'failureInboxList', 'failureList', 'inboxList', 'getFailureList', 'list'
      ]) {
        if (out[k] is List) {
          rows = out[k] as List;
          break;
        }
      }
      if (rows == null) {
        final lists = out.values.whereType<List>().toList();
        if (lists.isNotEmpty) rows = lists.first;
      }
    }
    return (rows ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Loads one OCC failure (plus its lookups, history and images) for the FMC
  /// update screen. `id` is the failure's id string from the list.
  Future<Map<String, dynamic>> getOccFailureById(String id) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getOccFailureLookups,
      headers: headers,
      body: {
        'Id': id,
        'UserId': userId,
        'DepartmentIds': '',
        'Action': '',
        'LocationId': 0,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load OCC failure details');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// Creates an OCC failure. Mirrors the web page: the JSON goes in the
  /// `FailureCreationDetails` field and "before" images in `beforImage`
  /// (spelling is the server's). Returns the generated failure number.
  Future<String?> createOccFailure(
    Map<String, dynamic> payload, {
    List<http.MultipartFile> files = const [],
  }) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.createOccFailure,
      headers: headers,
      fields: {'FailureCreationDetails': jsonEncode(payload)},
      files: files,
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to create OCC failure: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseMessage'] != 'Success' && body['responseCode'] != 200) {
      throw Exception(
          body['responseMessage']?.toString() ?? 'Failed to create OCC failure');
    }
    return body['responseOutput']?.toString();
  }

  /// Updates an existing station failure.
  Future<void> updateStationFailure(Map<String, dynamic> payload) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.insertChangeDepartmentFailure,
      headers: headers,
      fields: {'StationFailureCreationDetails': jsonEncode(payload)},
    );
    failureLog("response---${jsonDecode(response.body)}");
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200) {
      throw Exception(body['responseMessage'] ?? 'Failed to update');
    }
  }

  /// Returns station names for the station picker popup.
  Future<List<LabelValue>> getStationNames() async {
    // First try to load from local database
    try {
      final dbService = LocalDatabaseService();
      final localStations = await dbService.getStations();
      if (localStations.isNotEmpty) {
        failureLog(
            "getStationNames: Loaded ${localStations.length} stations from local DB");
        return localStations
            .map((e) => LabelValue(
          label: e['stationLabel']?.toString() ?? '',
          value: e['stationValue']?.toString() ?? '',
        ))
            .toList();
      }
    } catch (e) {
      failureLog("getStationNames: Error loading from local DB: $e");
    }

    // Fallback to API if local data is not available
    failureLog("getStationNames: No local data, fetching from API");
    final userId = await AuthManager().getUserId() ?? '1';
    final response =
    await _apiClient.get('${AppUrls.getStationName}?AssgineUserId=$userId');
    if (response.statusCode != 200) return [];
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] == 200 && body['responseOutput'] != null) {
      final stations = (body['responseOutput'] as List)
          .map((e) => LabelValue(
        label: e['label']?.toString() ?? '',
        value: e['value']?.toString() ?? '',
      ))
          .toList();

      // Save stations to local database for offline access
      try {
        final dbService = LocalDatabaseService();
        final stationMaps = stations
            .map((s) => {
          'label': s.label,
          'value': s.value,
        })
            .toList();
        await dbService.insertStations(stationMaps);
        failureLog(
            "getStationNames: Saved ${stations.length} stations to local DB");
      } catch (e) {
        failureLog("getStationNames: Error saving to local DB: $e");
      }

      return stations;
    }
    return [];
  }

  // ── Depot Failure (DCC) ───────────────────────────────────────────────────

  /// Returns depots for the depot picker popup.
  Future<List<LabelValue>> getDepotNames() async {
    final userId = await _userId();
    final response =
    await _apiClient.get('${AppUrls.getDepotLookup}?UserId=$userId');
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] == 200 && body['responseOutput'] is List) {
      return (body['responseOutput'] as List)
          .whereType<Map>()
          .map((e) => LabelValue(
        label: e['label']?.toString() ?? '',
        value: e['value']?.toString() ?? '',
      ))
          .toList();
    }
    return [];
  }

  /// Saves the depot the DCC user picked.
  Future<bool> saveUserDepot(int depotId) async {
    final userId = await _userId();
    final response = await _apiClient.post(
      AppUrls.insertUserDepotSelection,
      body: {'CreatedBy': userId, 'DepotId': depotId},
    );
    if (response.statusCode != 200) return false;
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return body['responseCode'] == 200 || body['success'] == true;
  }

  /// Depot Re-open / Close (same endpoint the web depot list uses).
  /// [action] is UPDATE_REOPEN_OCC_DEPOT or UPDATE_CLOSED_OCC_DEPOT.
  Future<Map<String, dynamic>> updateDepotStatus({
    required int id,
    required String action,
    required String description,
    required int statusId,
  }) async {
    final userId = await _userId();
    final userName = await _userName();
    final response = await _apiClient.post(
      AppUrls.updateDepotAcknowledgeStatus,
      body: {
        'Action': action,
        'Id': id,
        'CreatedBy': userId,
        'Description': description,
        'CreatedByName': userName,
        'StatusId': statusId,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Loads one depot failure (details, history, images). `id` is the
  /// encrypted failure id from the depot list.
  Future<Map<String, dynamic>> getDepotFailureById(String id) async {
    final userId = await _userId();
    final response = await _apiClient.post(
      AppUrls.getDepotFailureById,
      body: {
        'Id': id,
        'UserId': userId,
        'DepartmentIds': '',
        'Action': '',
        'LocationId': 0,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load depot failure details');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// Creates a depot failure. The JSON goes in `DepotFailureCreationDetails`
  /// and "before" images in `beforImage` (spelling is the server's).
  Future<String?> createDepotFailure(
      Map<String, dynamic> payload, {
        List<http.MultipartFile> files = const [],
      }) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.createDepotFailure,
      headers: headers,
      fields: {'DepotFailureCreationDetails': jsonEncode(payload)},
      files: files,
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to create depot failure: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseMessage'] != 'Success' && body['responseCode'] != 200) {
      throw Exception(
          body['responseMessage']?.toString() ?? 'Failed to create depot failure');
    }
    return body['responseOutput']?.toString();
  }

  /// Depot failure list for the selected depot. Returns the raw rows; the
  /// response may be a plain list or an object holding the list.
  Future<List<Map<String, dynamic>>> getDepotFailureList(int depotId) async {
    final userId = await _userId();
    final response = await _apiClient.post(
      AppUrls.getDepotFailureList,
      body: {
        'locationId': 0,
        'depotId': depotId,
        'userId': userId,
        'departmentIds': '',
        'action': '',
        'id': '',
        'startDate': null,
        'endDate': null,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200) {
      throw Exception(body['responseMessage'] ?? 'Failed to load depot failures');
    }
    final out = body['responseOutput'];
    Iterable? rows;
    if (out is List) {
      rows = out;
    } else if (out is Map) {
      for (final k in const [
        'depotFailureList', 'failureList', 'failureInboxList', 'list'
      ]) {
        if (out[k] is List) {
          rows = out[k] as List;
          break;
        }
      }
      if (rows == null) {
        final lists = out.values.whereType<List>().toList();
        if (lists.isNotEmpty) rows = lists.first;
      }
    }
    return (rows ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  /// Station Controller failure details (OCCMaintainance/getStationFailureCreationById).
  Future<Map<String, dynamic>> getStationFailureCreationById(String id) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getStationFailureCreationById,
      headers: headers,
      body: {
        'Id': id,
        'UserId': userId,
        'DepartmentIds': '',
        'Action': '',
        'LocationId': 0,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] is! Map) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load station failure details');
    }
    return Map<String, dynamic>.from(body['responseOutput'] as Map);
  }

  /// Returns station failure details for a given failure ID.
  Future<Map<String, dynamic>> getStationFailureDetails(String id) async {
    final userId = await _userId();
    final response = await _apiClient.post(
      AppUrls.insertChangeDepartmentFailure,
      body: {'Id': id, 'UserId': userId, 'Action': 'GetStationFailureDetails'},
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load station failure details');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// mobileAppAPI/GetAllFailuresTransactionData: every failure list of the
  /// logged-in user in one call (GET with a JSON body). Without
  /// [lastSyncDate] it asks for everything (syncType ALL); with it, only what
  /// changed since that date (syncType Incremental).
  /// stationRecords: {failure, documents, history, assignments}
  /// siRecords:      {siFailure, siNewRca, siOldRca, siMeasurementPoint,
  ///                  siMaterialReq, correctiveNotificationActionUserHistory, ...}
  Future<({
  List<Map<String, dynamic>> stationRecords,
  List<Map<String, dynamic>> siRecords,
  List<Map<String, dynamic>> jeRecords,
  List<Map<String, dynamic>> jiRecords,
  List<Map<String, dynamic>> depotRecords,
  List<Map<String, dynamic>> occRecords,
  List<Map<String, dynamic>> fmcRecords,
  String? downloadedAt
  })> getFailureTransactions({String? lastSyncDate}) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final requestBody = <String, dynamic>{
      'userId': userId,
      if (lastSyncDate != null) 'lastSyncDate': lastSyncDate,
      'syncType': lastSyncDate == null ? 'ALL' : 'Incremental',
    };
    // The server answers a POST (as in Postman). A server that only knows the
    // old GET-with-a-body form says 405 / 404: then that form is used.
    var response = await _apiClient.post(
      AppUrls.getAllFailuresTransactionData,
      headers: headers,
      body: requestBody,
    );
    if (response.statusCode == 405 || response.statusCode == 404) {
      failureLog('getFailureTransactions: POST gave ${response.statusCode}, '
          'trying GET with a body');
      response = await _apiClient.getWithBody(
        AppUrls.getAllFailuresTransactionData,
        headers: headers,
        body: requestBody,
      );
    }
    // 204 / an empty body: the server had nothing to send (no changes).
    if (response.statusCode == 204 ||
        (response.statusCode == 200 && response.body.trim().isEmpty)) {
      return (
      stationRecords: <Map<String, dynamic>>[],
      siRecords: <Map<String, dynamic>>[],
      jeRecords: <Map<String, dynamic>>[],
      jiRecords: <Map<String, dynamic>>[],
      depotRecords: <Map<String, dynamic>>[],
      occRecords: <Map<String, dynamic>>[],
      fmcRecords: <Map<String, dynamic>>[],
      downloadedAt: null
      );
    }
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    if (json['success'] != true) {
      throw Exception(json['message'] ?? 'Failed to load failures');
    }
    final data = json['data'];

    List<Map<String, dynamic>> records(String listKey, String itemKey) {
      final list = data is Map ? data[listKey] : null;
      final out = <Map<String, dynamic>>[];
      if (list is List) {
        for (final e in list) {
          if (e is Map && e[itemKey] is Map) {
            out.add(Map<String, dynamic>.from(e));
          }
        }
      }
      return out;
    }

    // occFailures / fmcFailures: every item is kept, whatever its actionType
    // (OCC, FMC, TPC, CSS) or wrapper key: the failure is the "failure" map, or
    // else the first map that has an id, or the item itself.
    List<Map<String, dynamic>> occRecords(String listKey) {
      final list = data is Map ? data[listKey] : null;
      final out = <Map<String, dynamic>>[];
      if (list is! List) return out;
      for (final e in list) {
        if (e is! Map) continue;
        final item = Map<String, dynamic>.from(e);
        Map? failure = item['failure'] is Map ? item['failure'] as Map : null;
        failure ??= item.values
            .whereType<Map>()
            .firstWhere((m) => m['id'] != null, orElse: () => const {});
        if (failure.isEmpty && item['id'] != null) failure = item;
        if (failure == null || failure['id'] == null) {
          failureLog('getFailureTransactions: $listKey item skipped, no id: ${item.keys.toList()}');
          continue;
        }
        out.add({...item, 'failure': Map<String, dynamic>.from(failure)});
      }
      return out;
    }

    // jeJointInspectionList: each item holds the failure under "jEjointInspection"
    // (the JE screen model: notificationID, failureDescriptions, personResponsible
    // ...). It is kept as jeFailure, with the names the app reads added.
    Future<List<Map<String, dynamic>>> jointRecords() async {
      final list = data is Map ? data['jeJointInspectionList'] : null;
      final out = <Map<String, dynamic>>[];
      if (list is! List) return out;
      final db = LocalDatabaseService();
      String? iso(dynamic v) {
        final t = '${v ?? ''}'.trim();
        final m = RegExp(r'^(\d{1,2})/(\d{1,2})/(\d{4})(?:\s+(\d{1,2}):(\d{2}))?').firstMatch(t);
        if (m == null) return t.isEmpty ? null : t;
        String two(String? x) => (x ?? '0').padLeft(2, '0');
        return '${m[3]}-${two(m[1])}-${two(m[2])}T${two(m[4])}:${two(m[5])}:00';
      }

      for (final e in list) {
        if (e is! Map) continue;
        Map? failure;
        for (final v in e.values) {
          if (v is Map && v.keys.any((k) => '$k'.toLowerCase() == 'notificationid')) {
            failure = v;
            break;
          }
        }
        if (failure == null) continue;
        final f = Map<String, dynamic>.from(failure);
        dynamic any(List<String> keys) {
          for (final k in keys) {
            for (final entry in f.entries) {
              if (entry.key.toLowerCase() == k.toLowerCase() && entry.value != null) {
                return entry.value;
              }
            }
          }
          return null;
        }

        void alias(String key, dynamic value) {
          if (f[key] == null && value != null) f[key] = value;
        }

        final nid = int.tryParse('${any(['notificationId', 'id'])}');
        if (nid == null) continue;
        alias('notificationId', nid);
        alias('failureDescription', any(['failureDescriptions', 'failureDescription', 'description']));
        alias('description', f['failureDescription']);
        alias('assignedUserId', int.tryParse('${any(['personResponsible'])}'));
        alias('actualFailureOccuranceOn', iso(any(['actualFailureOccuranceOn'])));
        f['actualFailureOccuranceOn'] = iso(f['actualFailureOccuranceOn']);
        alias('failureAttendedDate', iso(any(['failureAttendedOn', 'failureAttendedDate'])));
        alias('actualFailureRectifiedDate', iso(any(['actualFailureRectifiedOn'])));
        alias('functionalLocation', any(['functionalLocationName']));
        alias('equipmentDescription', any(['equipmentName']));
        alias('locationName', any(['locationTypeName']));
        alias('systems', any(['system']));
        alias('subSystems', any(['subSystem']));
        alias('freq', any(['frequency']));
        if (f['status'] is String) alias('statusName', f['status']);
        final deptId = int.tryParse('${any(['deptId'])}') ?? 0;
        final flId = int.tryParse('${any(['functionLocationId'])}') ?? 0;
        try {
          if (deptId > 0) alias('deptName', await db.getDeptNameById(deptId));
          if (flId > 0) {
            final fl = await db.getFailureFunctionalLocationRow(flId);
            final code = fl?['FuncLocation']?.toString().trim() ?? '';
            if (code.isNotEmpty) alias('functionalLocation', code);
          }
        } catch (_) {}
        // The joint inspection asked (department, user, remark) is on the failure.
        final jiDept = int.tryParse('${any(['deptId_JI'])}') ?? 0;
        final jiUser = int.tryParse('${any(['assignedUserId_JI'])}') ?? 0;
        String? jiDeptName;
        String? jiUserName;
        try {
          if (jiDept > 0) jiDeptName = await db.getDeptNameById(jiDept);
          if (jiUser > 0) jiUserName = await db.getUserNameById(jiUser);
          final person = int.tryParse('${any(['personResponsible'])}') ?? 0;
          if (person > 0) alias('assignedUserName', await db.getUserNameById(person));
        } catch (_) {}
        final item = Map<String, dynamic>.from(e);
        if (item['joinInspectionHistory'] is! List && jiDept > 0) {
          item['joinInspectionHistory'] = [
            {
              'deptId': jiDept,
              'assignedTo': jiUser,
              'remark': any(['remark_JI']),
              'userRemark': any(['userRemark_JI']),
              'deptName': jiDeptName,
              'assginedUser': jiUserName,
            }
          ];
        }
        if (item['jeNotificationHistory'] is! List && item['jiNotificationHistory'] is List) {
          item['jeNotificationHistory'] = item['jiNotificationHistory'];
        }
        out.add({...item, 'jeFailure': f});
      }
      return out;
    }

    return (
    stationRecords: records('stationFailures', 'failure'),
    siRecords: records('siFailureList', 'siFailure'),
    jeRecords: records('jeInboxFailureList', 'jeFailure'),
    jiRecords: await jointRecords(),
    depotRecords: records('depotFailuresList', 'depotFailures'),
    occRecords: occRecords('occFailures'),
    fmcRecords: occRecords('fmcFailures'),
    downloadedAt: data is Map ? data['downloadedAt']?.toString() : null,
    );
  }

  /// Fetches station failure list from API with data
  /// If lastSyncDate is null, fetches all data. If provided, fetches only data after that date.
  Future<List<Map<String, dynamic>>> getStationFailureListWithData(
      {String? lastSyncDate}) async {
    final userId = await _userId();
    failureLog(
        "getStationFailureListWithData: Calling API with UserId=$userId, lastSyncDate=$lastSyncDate");
    failureLog(
        "getStationFailureListWithData: API endpoint: ${AppUrls.getStationFailureListWithData}");

    final body = <String, dynamic>{'UserId': userId};
    // if (lastSyncDate != null) {
    //   body['lastSyncDate'] = lastSyncDate;
    // }

    try {
      failureLog(
          "getStationFailureListWithData: About to call _apiClient.post() with 10 second timeout");
      final response = await _apiClient
          .post(
        AppUrls.getStationFailureListWithData,
        body: body,
      )
          .timeout(const Duration(seconds: 10), onTimeout: () {
        failureLog("getStationFailureListWithData: TIMEOUT after 10 seconds");
        throw Exception('Request timed out after 10 seconds');
      });
      failureLog("getStationFailureListWithData: API call completed");

      failureLog(
          "getStationFailureListWithData: Response status: ${response.statusCode}");
      failureLog(
          "getStationFailureListWithData: Response body: ${response.body}");

      if (response.statusCode != 200) {
        failureLog(
            "getStationFailureListWithData: API call failed with status ${response.statusCode}");
        throw Exception('Server error: ${response.statusCode}');
      }

      final bodyJson = jsonDecode(response.body) as Map<String, dynamic>;
      failureLog(
          "getStationFailureListWithData: Parsed response: success=${bodyJson['success']}, message=${bodyJson['message']}");

      // Handle the actual response structure: {success: true, message: "...", data: {stationFailureList: []}}
      if (bodyJson['success'] == true && bodyJson['data'] != null) {
        final data = bodyJson['data'] as Map<String, dynamic>;
        final failureList = data['stationFailureList'];
        failureLog(
            "getStationFailureListWithData: stationFailureList type: ${failureList.runtimeType}");

        if (failureList is List) {
          failureLog(
              "getStationFailureListWithData: Returning list with ${failureList.length} items");
          return failureList.cast<Map<String, dynamic>>();
        }
      }

      failureLog(
          "getStationFailureListWithData: No valid data found in response");
      return [];
    } catch (e) {
      failureLog("getStationFailureListWithData: Exception occurred: $e");
      failureLog(
          "getStationFailureListWithData: Exception type: ${e.runtimeType}");
      rethrow;
    }
  }

  // ── Joint Inspection ──────────────────────────────────────────────────────

  /// Returns the joint inspection history for a notification.
  Future<List<JointInspectionHistory>> getJIHistory(int notifId) async {
    final headers = await _authHeaders();
    final userName = await _userName();
    final body = {
      'Type': 'GetJoinInspectionHistory',
      'NotificationId': notifId,
      'CreatedByName': userName,
    };
    final response = await _apiClient.postMultipart(
      AppUrls.addUpdateDeleteJointInspection,
      headers: headers,
      fields: {'JoinInspectionHistory': jsonEncode(body)},
    );
    if (response.statusCode != 200) return [];
    final jsonBody = jsonDecode(response.body) as Map<String, dynamic>;
    if (jsonBody['responseCode'] == 200) {
      return _mapJIHistory(jsonBody['responseOutput'] as List? ?? []);
    }
    return [];
  }

  /// Adds a new joint inspection entry. Returns updated history list.
  Future<List<JointInspectionHistory>> addJIEntry(
      Map<String, dynamic> body) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.addUpdateDeleteJointInspection,
      headers: headers,
      fields: {'JoinInspectionHistory': jsonEncode(body)},
    );
    if (response.statusCode != 200) throw Exception('Failed to add.');
    final jsonBody = jsonDecode(response.body) as Map<String, dynamic>;
    if (jsonBody['responseCode'] == 200) {
      return _mapJIHistory(jsonBody['responseOutput'] as List? ?? []);
    }
    throw Exception(jsonBody['responseMessage'] ?? 'Failed to add.');
  }

  /// Updates an existing joint inspection entry. Returns updated list.
  Future<List<JointInspectionHistory>> updateJIEntry(
      Map<String, dynamic> body) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.addUpdateDeleteJointInspection,
      headers: headers,
      fields: {'JoinInspectionHistory': jsonEncode(body)},
    );
    if (response.statusCode != 200) throw Exception('Failed to update.');
    final jsonBody = jsonDecode(response.body) as Map<String, dynamic>;
    if (jsonBody['responseCode'] == 200) {
      return _mapJIHistory(jsonBody['responseOutput'] as List? ?? []);
    }
    throw Exception(jsonBody['responseMessage'] ?? 'Failed to update.');
  }

  /// Deletes a joint inspection entry. Returns updated list (null if none).
  Future<List<JointInspectionHistory>?> deleteJIEntry(
      int jiId, int notifId) async {
    final headers = await _authHeaders();
    final userName = await _userName();
    final body = {
      'JIId': jiId,
      'Type': 'DeleteJointInspection',
      'NotificationId': notifId,
      'CreatedByName': userName,
    };
    final response = await _apiClient.postMultipart(
      AppUrls.addUpdateDeleteJointInspection,
      headers: headers,
      fields: {'JoinInspectionHistory': jsonEncode(body)},
    );
    if (response.statusCode != 200) throw Exception('Failed to delete.');
    final jsonBody = jsonDecode(response.body) as Map<String, dynamic>;
    if (jsonBody['responseCode'] == 200) {
      final output = jsonBody['responseOutput'] as List?;
      return output != null ? _mapJIHistory(output) : null;
    }
    throw Exception(jsonBody['responseMessage'] ?? 'Failed to delete.');
  }

  /// Loads JI screen details for the JE joint-inspection view.
  Future<FailureDetailResponse> getJIScreenDetails(String failureNo) async {
    final userId = await _userId();
    final response = await _apiClient.get(
      '${AppUrls.getJointInspectionJEScreenDetails}'
          '?notificationID=$failureNo&userId=$userId',
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    return FailureDetailResponse.fromJson(
        jsonDecode(response.body) as Map<String, dynamic>);
  }
  /// Raw JSON version so jeScreenDetails is not lost.
  Future<Map<String, dynamic>> getJIScreenDetailsRaw(String failureNo) async {
    final userId = await _userId();
    final response = await _apiClient.get(
      '${AppUrls.getJointInspectionJEScreenDetails}'
          '?notificationID=$failureNo&userId=$userId',
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }
  /// Submits joint-inspection JE screen data. Returns the response message.
  Future<String> submitJIScreenData(Map<String, dynamic> payload) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.saveJointInspectionScreenDetails,
      headers: headers,
      fields: {'SaveJointInspectionScreenData': jsonEncode(payload)},
    );
    if (response.statusCode != 200) {
      throw Exception('Submission failed. Status: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] == 200) {
      return body['responseMessage'] ??
          'Joint Inspection Details Updated Successfully';
    }
    throw Exception(body['responseMessage'] ?? 'Submission failed');
  }

  /// Returns the user list for joint inspection dept selection.
  Future<List<LabelValue>> getJIUsers(String deptId) async {
    final createdBy = await _userId();
    final response = await _apiClient.get(
      '${AppUrls.getFunctionLocEquipmentNoByDeptIdJI}'
          '?deptId=$deptId&createdBy=$createdBy',
    );
    if (response.statusCode != 200) return [];
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final result = FailureDetailResponse.fromJson(body);
    if (result.responseCode != 200 || result.responseOutput == null) return [];
    final outputJson = body['responseOutput'] as Map<String, dynamic>?;
    if (outputJson == null) return [];
    final userListJson = (outputJson['getAssgineUserList'] ??
        outputJson['getUserList'] ??
        outputJson['userList'] ??
        outputJson['getUsers'] ??
        outputJson['getUserData']) as List?;
    if (userListJson == null) return [];
    return userListJson
        .map((e) => LabelValue.fromJson(e as Map<String, dynamic>))
        .where((u) =>
    u.value != '0' && u.label?.trim().toLowerCase() != 'select user')
        .toList();
  }

  /// Returns the master department list for joint inspection
  // Future<List<LabelValue>> getDeptMasterData() async {
  //   final response = await _apiClient.post(
  //     AppUrls.getMasterData,
  //     body: {'action': 'GetDeptMasterData'},
  //   );
  //   failureLog("getDeptMasterData statusCode: ${response.statusCode}");
  //   if (response.statusCode != 200) return [];
  //
  //   final body = jsonDecode(response.body) as Map<String, dynamic>;
  //   failureLog("getDeptMasterData response keys: ${body.keys.toList()}");
  //   failureLog("getDeptMasterData full response: $body");
  //
  //   // Try different response structures
  //   if (body['responseCode'] == 200 && body['responseOutput'] != null) {
  //     final departments = body['responseOutput'] as List?;
  //     if (departments != null) {
  //       failureLog("getDeptMasterData found departments in responseOutput: ${departments.length} items");
  //       return departments
  //           .map((e) => LabelValue(
  //                 label: e['deptName']?.toString() ?? e['label']?.toString() ?? '',
  //                 value: e['deptId']?.toString() ?? e['value']?.toString() ?? '',
  //               ))
  //           .toList();
  //     }
  //   }
  //
  //   if (body['success'] == true && body['data'] != null) {
  //     final departments = body['data']['departments'] as List?;
  //     if (departments != null) {
  //       failureLog("getDeptMasterData found departments in data.departments: ${departments.length} items");
  //       return departments
  //           .map((e) => LabelValue(
  //                 label: e['deptName']?.toString() ?? '',
  //                 value: e['deptId']?.toString() ?? '',
  //               ))
  //           .toList();
  //     }
  //   }
  //
  //   failureLog("getDeptMasterData: No departments found in response");
  //   return [];
  // }

  // ── RST List ──────────────────────────────────────────────────────────────

  /// Returns the RST notification inbox list for JE
  Future<Map<String, dynamic>> getRstList() async {
    final userId = await _userId();
    final response = await _apiClient.post(
      AppUrls.rstNotificationInbox,
      body: {
        "Id": "0",
        "UserId": userId,
        "Action": "getRSTNotificationInboxJE"
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(body['responseMessage'] ?? 'Failed to load RST list');
    }
    return body;
  }




  /// The web's RST Corrective List (getRSTNotificationListPPIO): its rows carry
  /// notificationEncryptId, which the close / delete calls need. Returns the
  /// encrypted id of [notificationId], or null if the list has no such row.
  Future<String?> findRstEncryptedId(int notificationId) async {
    final userId = await _userId();
    final today = DateTime.now();
    String d(DateTime t) => DateFormat('yyyy-MM-dd').format(t);
    // The web builds this body in rstNotificationListPpioPayload (not known
    // here): try the likely shapes until the server accepts one.
    final bodies = <Map<String, dynamic>>[
      {'Id': '0', 'UserId': userId, 'Action': 'getRSTNotificationListPPIO'},
      {
        'Id': '0',
        'UserId': userId,
        'Action': 'getRSTNotificationListPPIO',
        'StartDate': '',
        'EndDate': '',
      },
      {
        'Id': '0',
        'UserId': userId,
        'Action': 'getRSTNotificationListPPIO',
        'StartDate': d(today.subtract(const Duration(days: 365))),
        'EndDate': d(today),
      },
    ];
    for (final b in bodies) {
      final response = await _apiClient.post(AppUrls.rstNotificationListPpio, body: b);
      if (response.statusCode != 200) continue;
      final body = jsonDecode(response.body);
      final out = body is Map ? body['responseOutput'] : null;
      final rows = out is Map ? out.values : (out is List ? out : const []);
      for (final r in rows) {
        if (r is Map && '${r['notificationId']}' == '$notificationId') {
          final v = '${r['notificationEncryptId'] ?? ''}'.trim();
          if (v.isNotEmpty) return v;
        }
      }
      if (rows.isNotEmpty) return null; // list accepted, failure not in it
    }
    return null;
  }

  // ── RST (offline copy + create / assign / queued replay) ───────────────────

  /// mobileAppAPI/GetRstFailureTrasactionDetails: every RST failure of the
  /// logged-in user with its details, in one call. Without [lastSyncDate] it
  /// asks for everything (syncType ALL), with it only what changed
  /// (Incremental). Each record is {failure, documents, history, sicDetails,
  /// joinInspectionDetails, workAllotedDetails, objectANDFault..., ...}.
  Future<({List<Map<String, dynamic>> records, String? downloadedAt})>
  getRstFailureTransactions({String? lastSyncDate}) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getRstFailureTransactions,
      headers: headers,
      body: {
        'userId': userId,
        if (lastSyncDate != null) 'lastSyncDate': lastSyncDate,
        'syncType': lastSyncDate == null ? 'ALL' : 'Incremental',
      },
    );
    // 204 / an empty body: the server had nothing to send (no changes).
    if (response.statusCode == 204 ||
        (response.statusCode == 200 && response.body.trim().isEmpty)) {
      return (records: <Map<String, dynamic>>[], downloadedAt: null);
    }
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    if (json['success'] != true) {
      throw Exception(json['message'] ?? 'Failed to load RST failures');
    }
    final data = json['data'];
    final list = data is Map ? data['rstFailures'] : null;
    final out = <Map<String, dynamic>>[];
    if (list is List) {
      for (final e in list) {
        if (e is Map && e['failure'] is Map) {
          out.add(Map<String, dynamic>.from(e));
        }
      }
    }
    return (
    records: out,
    downloadedAt: data is Map ? data['downloadedAt']?.toString() : null
    );
  }

  /// The dropdown lists of the RST forms (the web's getRSTNotificationDetailsById
  /// with an [action]: getAllDDLRSTPage for the create page,
  /// getRSTNotificationDetailsById for an existing failure (Part B lists),
  /// getJoinInspectionUserDetails for the users of a department). Returns
  /// responseOutput.
  Future<Map<String, dynamic>> getRstLookups(String id, String action) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getRstDetailsById,
      headers: headers,
      body: {'Id': id, 'UserId': userId, 'Action': action},
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseOutput'] is! Map) {
      throw Exception(body['responseMessage'] ?? 'Failed to load RST lists');
    }
    return Map<String, dynamic>.from(body['responseOutput'] as Map);
  }

  /// Functional locations and equipment of a department (RST create form).
  Future<Map<String, dynamic>> getRstDepartmentLists(String deptId) async {
    final userId = await _userId();
    final headers = await _authHeaders();
    final response = await _apiClient.post(
      AppUrls.getRstDepartmentLists,
      headers: headers,
      body: {
        'DepartmentId': deptId,
        'UserId': userId,
        'Action': 'getEquipmentListAndFunctinalListByDeptId',
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseOutput'] is! Map) {
      throw Exception(body['responseMessage'] ?? 'Failed to load locations');
    }
    return Map<String, dynamic>.from(body['responseOutput'] as Map);
  }

  /// Sends one RST call (create, update, assign, accept, RCA / material,
  /// completion, close, delete). [fields] is the multipart text fields (the
  /// JSON in the field the endpoint reads), or a plain JSON [jsonBody] for the
  /// calls the web sends as JSON. [files] is [(field, path)]. Returns the
  /// server's answer (the new failure number for a create).
  Future<String?> sendRstCall(
      String endpoint, {
        Map<String, String>? fields,
        Map<String, dynamic>? jsonBody,
        List<http.MultipartFile> files = const [],
      }) async {
    final headers = await _authHeaders();
    final http.Response response;
    if (jsonBody != null) {
      response = await _apiClient.post(endpoint, headers: headers, body: jsonBody);
    } else {
      response = await _apiClient.postMultipart(
        endpoint,
        headers: headers,
        fields: fields ?? const {},
        files: files,
      );
    }
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog('sendRstCall $endpoint response---$body');
    if (body['responseCode'] == 200 ||
        body['responseMessage'] == 'Success' ||
        body['success'] == true) {
      return (body['responseOutput'] ??
          body['responseMessage'] ??
          body['message'] ??
          'Submitted successfully')
          .toString();
    }
    throw Exception(
        body['responseMessage'] ?? body['message'] ?? 'Submission failed');
  }
  /// Returns the full RST failure response (rstFetchData + related lists)
  Future<RstFailureFullResponse> getRstFailureFullData(
      int notificationId) async {
    final response = await _apiClient.post(
      '${AppUrls.getRSTFailureData}?NotificationId=$notificationId',
      body: {},
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog("body===$body");
    failureLog("documnents====${body['data']['documents']}");
    if (body['success'] != true || body['data'] == null) {
      throw Exception(body['message'] ?? 'Failed to load RST failure data');
    }
    return RstFailureFullResponse.fromJson(
        body['data'] as Map<String, dynamic>);
  }

  /// Returns MCD required quantity for RST material selection
  Future<Map<String, dynamic>> getMCDRequiredQuantity(
      int objectCodeId, int faultCodeId) async {
    final response = await _apiClient.post(
      AppUrls.getMCDRequiredQuantity,
      body: {'ObjectCodeId': objectCodeId, 'FaultCodeId': faultCodeId},
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(
          body['responseMessage'] ?? 'Failed to load MCD required quantity');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  /// Returns material balanced quantity for RST store location selection
  Future<Map<String, dynamic>> getMaterialBalancedQty(
      int materialId, int storageLocationId, int userId) async {
    final response = await _apiClient.post(
      AppUrls.getMaterialBalancedQty,
      body: {
        'MaterialId': materialId,
        'StorageLocationId': storageLocationId,
        'CommonText': 'GetByMaterialAndStorageId',
        'UserId': userId,
      },
    );
    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200 || body['responseOutput'] == null) {
      throw Exception(body['responseMessage'] ??
          'Failed to load material balanced quantity');
    }
    return body['responseOutput'] as Map<String, dynamic>;
  }

  // ── RST Master Data ─────────────────────────────────────────────────────────

  // /// Fetches and stores RST failure types locally
  // Future<void> fetchRstFailureTypes() async {
  //   final dbService = LocalDatabaseService();
  //   final response = await _apiClient.post(
  //     AppUrls.getMasterData,
  //     body: {'action': 'GetRSTFailureTypeData'},
  //   );
  //   if (response.statusCode == 200) {
  //     final body = jsonDecode(response.body) as Map<String, dynamic>;
  //     if (body['success'] == true && body['data'] != null) {
  //       final failureTypes = (body['data']['failureTypes'] as List?)
  //               ?.map((e) => RstFailureType.fromJson(e as Map<String, dynamic>))
  //               .toList() ??
  //           [];
  //       await dbService.insertRstFailureTypes(failureTypes);
  //     }
  //   }
  // }
  //
  // /// Fetches and stores RST object parts locally
  // Future<void> fetchRstObjectParts() async {
  //   final dbService = LocalDatabaseService();
  //   final response = await _apiClient.post(
  //     AppUrls.getMasterData,
  //     body: {'action': 'GetObjectPartForRST'},
  //   );
  //   if (response.statusCode == 200) {
  //     final body = jsonDecode(response.body) as Map<String, dynamic>;
  //     if (body['success'] == true && body['data'] != null) {
  //       final objectParts = (body['data']['objectParts'] as List?)
  //               ?.map((e) => RstObjectPart.fromJson(e as Map<String, dynamic>))
  //               .toList() ??
  //           [];
  //       await dbService.insertRstObjectParts(objectParts);
  //     }
  //   }
  // }
  //
  // /// Fetches and stores RST materials locally
  // Future<void> fetchRstMaterials() async {
  //   final dbService = LocalDatabaseService();
  //   final response = await _apiClient.post(
  //     AppUrls.getMasterData,
  //     body: {'action': 'GetMaterialMasterData'},
  //   );
  //   if (response.statusCode == 200) {
  //     final body = jsonDecode(response.body) as Map<String, dynamic>;
  //     if (body['success'] == true && body['data'] != null) {
  //       final materials = (body['data']['materials'] as List?)
  //               ?.map((e) => RstMaterial.fromJson(e as Map<String, dynamic>))
  //               .toList() ??
  //           [];
  //       await dbService.insertRstMaterials(materials);
  //     }
  //   }
  // }
  //
  // /// Fetches and stores RST storage locations locally
  // Future<void> fetchRstStorageLocations() async {
  //   final dbService = LocalDatabaseService();
  //   final response = await _apiClient.post(
  //     AppUrls.getMasterData,
  //     body: {'action': 'GetStorageLocationData'},
  //   );
  //   if (response.statusCode == 200) {
  //     final body = jsonDecode(response.body) as Map<String, dynamic>;
  //     if (body['success'] == true && body['data'] != null) {
  //       final storageLocations = (body['data']['storageLocations'] as List?)
  //           ?.map((e) => LabelValue(
  //         label: e['storageLocation']?.toString() ?? '',   // ✅ correct source field
  //         value: e['storageRowId']?.toString() ?? '',       // ✅ correct source field
  //       ))
  //           .toList() ??
  //           [];
  //       await dbService.insertRstStorageLocations(storageLocations);
  //     }
  //   }
  // }
  // /// Fetches and stores RST train statuses locally
  // Future<void> fetchRstTrainStatuses() async {
  //   final dbService = LocalDatabaseService();
  //   final response = await _apiClient.post(
  //     AppUrls.getMasterData,
  //     body: {'action': 'GetRSTTrainStatusData'},
  //   );
  //   if (response.statusCode == 200) {
  //     final body = jsonDecode(response.body) as Map<String, dynamic>;
  //     if (body['success'] == true && body['data'] != null) {
  //       final trainStatuses = (body['data']['trainStatuses'] as List?)
  //               ?.map((e) => RstTrainStatus.fromJson(e as Map<String, dynamic>))
  //               .toList() ??
  //           [];
  //       await dbService.insertRstTrainStatuses(trainStatuses);
  //     }
  //   }
  // }

  Future<String> updateRstNotificationAccept({
    required int notificationId,
    required List<Map<String, dynamic>> dataWorkAlloted,
    required bool isWorkAllotedAccept,
    required bool isPowerBlockReq,
  }) async {
    final userId = await _userId();
    final headers = await _authHeaders();

    final payload = {
      "Id": notificationId,
      "DataWorkAlloted": dataWorkAlloted,
      "IsWorkAllotedAccept": isWorkAllotedAccept,
      "UserId": userId,
      "IsPowerBlockReq": isPowerBlockReq,
    };
    final response = await _apiClient.postMultipart(
      AppUrls.updateRSTNotificationAccept,
      headers: headers,
      fields: {'RSTUpdateNotificationAccept': jsonEncode(payload)},
    );

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog("body---$body");
    if (body['responseCode'] == 200 || body['success'] == true) {
      return (body['responseMessage'] ??
          body['message'] ??
          'Submitted successfully')
          .toString();
    }
    throw Exception(
        body['responseMessage'] ?? body['message'] ?? 'Submission failed');
  }

  /// Submits Part D (RCA + material required/dismantle/swapped) for an RST notification.
  Future<String> updateNotificationRSTRCAMaterialJE(
      Map<String, dynamic> payload) async {
    final headers = await _authHeaders();
    final response = await _apiClient.postMultipart(
      AppUrls.updateNotificationRSTRCAMaterialJE,
      headers: headers,
      fields: {'ChangeRSTNotifictionJEVM': jsonEncode(payload)},
    );

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog("updateNotificationRSTRCAMaterialJE response---$body");
    if (body['responseCode'] == 200 || body['success'] == true) {
      return (body['responseMessage'] ??
          body['message'] ??
          'Submitted successfully')
          .toString();
    }
    throw Exception(
        body['responseMessage'] ?? body['message'] ?? 'Submission failed');
  }

  String _formatDdMmYyyyHm(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return "${two(dt.day)}/${two(dt.month)}/${dt.year} ${two(dt.hour)}:${two(dt.minute)}";
  }

  /// Submits Part E (work completion) for an RST notification.
  Future<String> updateRstNotificationCompletion({
    required int notificationId,
    required String trainStatusId,
    required DateTime actualWorkStart,
    required DateTime actualWorkComplete,
    List<http.MultipartFile> afterImages = const [],
    List<http.MultipartFile> rcaImages = const [],
  }) async {
    final userId = await _userId();
    final headers = await _authHeaders();

    final payload = {
      "Id": notificationId,
      "IsWorkCompletion": true,
      "TrainStatusId": trainStatusId,
      "ActualWorkStartDate": _formatDdMmYyyyHm(actualWorkStart),
      "ActualWorkCompleteDate": _formatDdMmYyyyHm(actualWorkComplete),
      "UserId": userId,
      "CreatedBy": userId,
    };

    final response = await _apiClient.postMultipart(
      AppUrls.updateRSTNotificationCompletion,
      headers: headers,
      fields: {'RSTWorkCompletionDetails': jsonEncode(payload)},
      files: [...afterImages, ...rcaImages],
    );

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    failureLog("updateRstNotificationCompletion response---$body");
    if (body['responseCode'] == 200 || body['success'] == true) {
      return (body['responseMessage'] ??
          body['message'] ??
          'Submitted successfully')
          .toString();
    }
    throw Exception(
        body['responseMessage'] ?? body['message'] ?? 'Submission failed');
  }

  /// Fetches all RST master data
  // Future<void> fetchRstMasterData() async {
  //   await Future.wait([
  //     fetchRstFailureTypes(),
  //     fetchRstObjectParts(),
  //     fetchRstMaterials(),
  //     fetchRstTrainStatuses(),
  //     fetchRstStorageLocations(),
  //   ]);
  // }

  /// Fetches asset data by functional location ID for QR scan
  Future<AssetQrResponse> getAssetDataByFuncLocId(String funcLocId) async {
    final userId = await _userId();
    failureLog(
        "getAssetDataByFuncLocId: Calling API with funcLocId=$funcLocId, userId=$userId");

    final response = await _apiClient.post(
      AppUrls.getAllDataByFuncLocId,
      body: {"CreatedBy": userId, "FuncLocId": funcLocId, "IsSearchFilter": 0},
    );

    failureLog(
        "getAssetDataByFuncLocId: Response status: ${response.statusCode}");
    failureLog("getAssetDataByFuncLocId: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    return AssetQrResponse.fromJson(body);
  }

  // ── Section Incharge API Methods ─────────────────────────────────────────────

  /// Assign user to notification
  Future<bool> assignUserNotification({
    required String notificationId,
    required int assignedUserId,
    required String description,
  }) async {
    final userId = await _userId();
    // The web sends the person's display name as CreatedByName.
    final fullName = (await AuthManager().getFullName())?.trim() ?? '';
    final userName = fullName.isNotEmpty ? fullName : await _userName();

    // Same body as the web page (BreakdownMaintainance/updateAssignUserNotification).
    final body = {
      'JobCardNo': notificationId.toString(),
      'AssignedUserId': assignedUserId,
      'CreatedBy': userId,
      'Description': description,
      'CreatedByName': userName,
    };

    failureLog("assignUserNotification: Request body: $body");

    final response = await _apiClient.post(
      AppUrls.updateAssignUserNotification,
      body: body,
    );

    failureLog(
        "assignUserNotification: Response status: ${response.statusCode}");
    failureLog("assignUserNotification: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return responseBody['responseCode'] == 200 &&
        responseBody['responseOutput'] == true;
  }

  /// Reject notification for duplicate
  Future<bool> rejectNotification({
    required int notificationId,
    required String description,
  }) async {
    final userId = await _userId();
    final userName = await _userName();

    final body = {
      'jobCardNo': notificationId.toString(),
      'CreatedBy': userId,
      'CreatedByName': userName,
      'Description': description,
    };

    failureLog("rejectNotification: Request body: $body");

    final response = await _apiClient.post(
      AppUrls.updateStatusNotificationReject,
      body: body,
    );

    failureLog("rejectNotification: Response status: ${response.statusCode}");
    failureLog("rejectNotification: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return responseBody['responseCode'] == 200 &&
        responseBody['responseOutput'] == true;
  }

  /// Delete notification
  Future<bool> deleteNotification({
    required int notificationId,
    required String description,
  }) async {
    final userId = await _userId();
    final userName = await _userName();

    final body = {
      'jobCardNo': notificationId.toString(),
      'CreatedBy': userId,
      'CreatedByName': userName,
      'Description': description,
    };

    failureLog("deleteNotification: Request body: $body");

    final response = await _apiClient.post(
      AppUrls.updateStatusNotificationDelete,
      body: body,
    );

    failureLog("deleteNotification: Response status: ${response.statusCode}");
    failureLog("deleteNotification: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return responseBody['responseCode'] == 200 &&
        responseBody['responseOutput'] == true;
  }

  /// Send for correction with user assignment
  Future<bool> sendForCorrection({
    required int notificationId,
    required int assignedUserId,
    required String description,
  }) async {
    final userId = await _userId();
    final userName = await _userName();

    final body = {
      'jobCardNo': notificationId.toString(),
      'AssignedUserId': assignedUserId,
      'CreatedBy': userId,
      'CreatedByName': userName,
      'Description': description,
    };

    failureLog("sendForCorrection: Request body: $body");

    final response = await _apiClient.post(
      AppUrls.updateAssignUserNotificationCorrection,
      body: body,
    );

    failureLog("sendForCorrection: Response status: ${response.statusCode}");
    failureLog("sendForCorrection: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return responseBody['responseCode'] == 200 &&
        responseBody['responseOutput'] == true;
  }

  // ── Maintenance Form Submission (Section Incharge) ────────────────────────────────────────

  /// Submits maintenance failure notification for Section Incharge
  Future<Map<String, dynamic>> submitMaintenanceNotificationForm(
      Map<String, dynamic> formData,
      {List<http.MultipartFile> files = const []}) async {
    final userId = await _userId();
    final userName = await _userName();

    failureLog("========================================");
    failureLog("MAINTENANCE FORM SUBMISSION API CALL");
    failureLog("========================================");
    failureLog("API URL: ${AppUrls.createNotificationDetails}");
    failureLog("Request Body: $formData");
    failureLog("UserId: $userId, UserName: $userName");

    final requestBody = {
      'Description': formData['failureDescription'] ?? '',
      'NatureOfWorkId': formData['natureOfWorkId'] ?? 0,
      'TrainRunningKM': formData['trainRunningKM'],
      'NotificationTypeId': formData['notificationTypeId'] ?? 0,
      'FunctionLocationId': formData['functionLocationId'] ?? 0,
      'EquipmentId': formData['equipmentId'] ?? 0,
      'ActualFailureOccuranceOn':
      formData['actualFailureOccuranceOn'] ?? '',
      'AssignedUserId': formData['assignedUserId'] ?? userId,
      'IsServiceAffected': formData['isServiceAffected'] ?? false,
      'TrainDelayInMin': formData['trainDelayInMin'] ?? 0,
      'TrainDelayInNo': formData['trainDelayInNo'] ?? 0,
      'NoOfTranWithdrawal': formData['noOfTranWithdrawal'] ?? 0,
      'NoOfTranCancel': formData['noOfTranCancel'] ?? 0,
      'NoOfTrainReplace': formData['noOfTrainReplace'] ?? 0,
      'IsPassengerDeboarding':
      formData['isPassengerDeboarding'] ?? false,
      'NoofTrainDeboarded':
      formData['noofTrainDeboarded'] ?? 0,
      'IsOHEReq': formData['isOHEReq'] ?? false,
      'IsSICReq': formData['isSICReq'] ?? false,
      'IsJointInspectionReq':
      formData['isJointInspectionReq'] ?? false,
      'AssignedUserId_JI':
      formData['assignedUserId_JI'],
      'DeptId_JI':
      formData['deptId_JI'],
      'DeptId': formData['deptId'] ?? 0,
      'Remark_JE': formData['remarkJE'] ?? 0,
      'CreatedBy': userId,
      'IsPassengerAffected':
      formData['isPassengerAffected'] ?? false,
      'NoOfPassengerAffected':
      formData['noOfPassengerAffected'],
      'TrappedDuration':
      formData['trappedDuration'],
      'RescuedDuration':
      formData['rescuedDuration'],
      'LocationTypeId':
      formData['locationTypeId'] ?? '',
      'SystemDowntime':
      formData['systemDowntime'] ?? '',
      'MeasurementPointIds':
      formData['measurementPointIds'] ?? '',
      'PriorityId':
      formData['priorityId'] ?? 0,
      'AssignedUseeName':
      formData['assignedUseeName'] ?? userName,
      'LocationFailure':
      formData['locationFailure'] ?? '',
      'Corr_NotificationTypeId':
      formData['corrNotificationTypeId'] ?? 0,
      'System':
      formData['system'] ?? '',
      'SubSystem':
      formData['subSystem'] ?? '',
      'Frequency':
      formData['frequency'] ?? 0,
    };

    failureLog("Formatted Request Body: $requestBody");

    // ACTUAL API CALL
    final failureNo = await createMaintenanceFailure(requestBody, files: files);

    failureLog("Created Maintenance Failure No: $failureNo");

    return {
      'responseCode': 200,
      'responseMessage': 'Success',
      'responseOutput': failureNo,
    };
  }


  /// Section Incharge failure details. They come from the local copy synced
  /// from GetAllFailuresTransactionData (siFailureList has the full details),
  /// so no details call is made for a failure that is in it. Only a failure
  /// that is not in the local copy is looked up on the server.
  Future<FailureDetailResponse> getMaintenanceFailureDetails(
      List<String> ids, {bool allowLocal = true}) async {
    final local = allowLocal ? await _siLocalDetails(ids) : null;
    if (local != null) return local.response;

    final userId = await _userId();
    FailureDetailResponse? last;
    try {
      for (final id in ids.where((e) => e.trim().isNotEmpty).toSet()) {
        for (final uid in {userId, 0}) {
          final body = {'AssignedUserId': uid, 'Id': id};
          failureLog('SI details try: $body');
          final response =
          await _apiClient.post(AppUrls.jeChangeNotification, body: body);
          if (response.statusCode != 200) continue;
          final parsed = FailureDetailResponse.fromJson(
              jsonDecode(response.body) as Map<String, dynamic>);
          last = parsed;
          if (parsed.responseOutput?.getCreateVMModel != null) {
            failureLog('SI details: model found with $body');
            return parsed;
          }
        }
      }
    } catch (e) {
      if (local != null && isNetworkError(e)) {
        failureLog('SI details: server not reached, using the local copy');
        return local.response;
      }
      rethrow;
    }
    if (local != null) return local.response;
    if (last != null) return last;
    throw Exception('No response for failure details');
  }

  /// The create-form body (what is sent to the server) in the names and types
  /// the details model reads. The body carries some ids as text (for example
  /// locationTypeId) and the model reads them as numbers, so each value is
  /// converted; one wrong type would make the whole model unreadable.
  static Map<String, dynamic> normalizeMaintenanceForm(Map<String, dynamic> f) {
    final m = Map<String, dynamic>.from(f);
    m['description'] = f['failureDescription'];
    m['corr_NotificationTypeId'] = f['corrNotificationTypeId'];
    final remark = f['remarkJE'];
    if (remark is String && remark.trim().isNotEmpty) m['remark_JE'] = remark;
    for (final k in const [
      'natureOfWorkId', 'notificationTypeId', 'functionLocationId', 'equipmentId',
      'assignedUserId', 'deptId', 'priorityId', 'locationTypeId',
      'corr_NotificationTypeId', 'trainDelayInMin', 'trainDelayInNo',
      'noOfTranCancel', 'noOfTranWithdrawal', 'noOfTrainReplace',
      'noofTrainDeboarded', 'noOfPassengerAffected', 'frequency',
    ]) {
      if (m.containsKey(k)) {
        final v = m[k];
        m[k] = v is int ? v : (v is num ? v.toInt() : int.tryParse('${v ?? ''}'));
      }
    }
    for (final k in const [
      'isServiceAffected', 'isOHEReq', 'isJointInspectionReq', 'isSICReq',
      'isPassengerDeboarding', 'isPassengerAffected',
    ]) {
      if (m.containsKey(k)) {
        final v = m[k];
        m[k] = v is bool ? v : ('$v'.toLowerCase() == 'true');
      }
    }
    // The ones the model does not read at all are left out.
    for (final k in const ['assignedUserId_JI', 'deptId_JI', 'remarkJE', 'labels']) {
      m.remove(k);
    }
    return m;
  }

  /// A maintenance failure created offline and not sent yet, as a details
  /// response built from its saved form (queue id = -list row id).
  Future<({FailureDetailResponse response, Map<String, dynamic> labels})?>
      offlineCreatedDetails(int queueId, {String? failureNo}) async {
    final p = await LocalDatabaseService().getPendingSubmissionPayload(queueId);
    final form = p?['formData'];
    if (form is! Map) return null;
    final labels = p?['labels'] is Map
        ? Map<String, dynamic>.from(p!['labels'] as Map)
        : <String, dynamic>{};
    final si = normalizeMaintenanceForm(Map<String, dynamic>.from(form));
    // Names the model reads that the form body does not carry.
    si['funcLocation'] = labels['funcLocation'];
    si['equipmentName'] = labels['equipmentName'];
    si['locationName'] = labels['locationName'];
    si['priorityType'] = labels['priorityType'];
    si['notificationCode'] = failureNo;
    si['mainStatusName'] = 'Pending Sync';
    si['statusId'] = 0;
    try {
      final response = FailureDetailResponse.fromJson({
        'responseCode': 200,
        'responseMessage': 'Success',
        'responseOutput': {
          'getCreateVMModel': si,
          'getNotificationActionUserHistory': const [],
          'getNotificationHistory': const [],
          'getMaterialReqDetails': const [],
          // The measurement points chosen on the form.
          'measurementPoint': [
            for (final id in '${form['measurementPointIds'] ?? ''}'.split(','))
              if ((int.tryParse(id.trim()) ?? 0) > 0)
                {'measId': int.parse(id.trim()), 'isRequired': true},
          ],
        },
      });
      return (response: response, labels: labels);
    } catch (e) {
      failureLog('offlineCreatedDetails: could not read the saved form: $e');
      return null;
    }
  }

  /// The failure from the local copy as a details response (siFailure has the
  /// same fields as the details model).
  Future<({FailureDetailResponse response, bool pending})?> _siLocalDetails(
      List<String> ids) async {
    int? notificationId;
    String? code;
    for (final raw in ids) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      final n = int.tryParse(t);
      if (n != null && n > 0) {
        notificationId ??= n;
      } else if (t.contains('/')) {
        code ??= t;
      }
    }
    final row = await LocalDatabaseService()
        .findSiFailure(notificationId: notificationId, code: code);
    if (row == null) return null;
    final rec = row['record'] as Map<String, dynamic>;
    final si = await SiNormalize.normalize(
        Map<String, dynamic>.from(rec['siFailure'] as Map), rec);
    // The encrypted id (details model "Id"): from the sync's siFailure, or
    // the one kept with the local copy.
    final token = encryptedIdFromSiFailure(
            si, int.tryParse('${si['notificationId']}') ?? 0) ??
        rec['encryptedId']?.toString();
    if ((token ?? '').isNotEmpty) si['Id'] = token;

    List<dynamic> list(String key) => rec[key] is List ? rec[key] as List : const [];
    final materials = list('siMaterialReq').where((m) {
      return m is Map &&
          ((int.tryParse('${m['materialid']}') ?? 0) > 0 ||
              (num.tryParse('${m['quantity']}') ?? 0) > 0);
    }).toList();

    // RCA rows in the shape the form reads from FailureRectificationJson.
    final rca = [
      for (final r in list('siNewRca'))
        if (r is Map)
          {
            ...Map<String, dynamic>.from(r),
            'system': si['systems'] ?? si['system'],
            'subsystem': si['subSystems'] ?? si['subSystem'],
          }
    ];

    final response = FailureDetailResponse.fromJson({
      'responseCode': 200,
      'responseMessage': 'Success',
      'responseOutput': {
        'getCreateVMModel': si,
        'getNotificationActionUserHistory':
        list('correctiveNotificationActionUserHistory'),
        'getNotificationHistory': list('siNotificationHistory'),
        'getMaterialReqDetails': materials,
        'getMaterialDismantleDetails': list('siMaterialDismentle').isNotEmpty
            ? list('siMaterialDismentle')
            : list('siMaterialDismantle'),
        'measurementPoint': () {
          final saved = list('siMeasurementPoint');
          // An update saved offline (not sent yet): the points ticked on the
          // form are in the local copy as MeasurementPointIds.
          if (row['pendingAction'] == null ||
              !si.containsKey('measurementPointIds')) {
            return saved;
          }
          final ids = <int>{
            for (final t in '${si['measurementPointIds'] ?? ''}'.split(','))
              if ((int.tryParse(t.trim()) ?? 0) > 0) int.parse(t.trim()),
          };
          return [
            for (final m in saved)
              if (m is Map && ids.contains(int.tryParse('${m['measId']}')))
                m,
            for (final id in ids)
              if (!saved.any(
                  (m) => m is Map && int.tryParse('${m['measId']}') == id))
                {'measId': id, 'isRequired': true},
          ];
        }(),
        // The pictures sent with the failure (server address, saved on the
        // device once seen).
        'getImageBefor': [
          for (final d in [...list('siDoc'), ...list('documents')])
            if (d is Map && '${d['fileName'] ?? ''}'.trim().isNotEmpty)
              {
                ...Map<String, dynamic>.from(d),
                'fileName': '${d['fileName']}'.trim().startsWith('http')
                    ? '${d['fileName']}'.trim()
                    : '${AppUrls.imageUrl}${'${d['fileName']}'.trim().replaceFirst(RegExp(r'^/+'), '')}',
              }
        ],
      },
    });
    return (
    response: FailureDetailResponse(
      responseCode: response.responseCode,
      responseMessage: response.responseMessage,
      responseOutput: response.responseOutput,
      failureRectificationJson: rca.isEmpty ? null : jsonEncode(rca),
    ),
    pending: row['pendingAction'] != null,
    );
  }


  Future<Map<String, dynamic>> updateMaintenanceFailure(
      Map<String, dynamic> payload,
      {List<http.MultipartFile> files = const []}) async {
    final headers = await _authHeaders();

    failureLog("updateMaintenanceFailure: API endpoint: ${AppUrls.editNotificationDetails}");
    failureLog("updateMaintenanceFailure: Request payload: $payload");

    final response = await _apiClient.postMultipart(
      AppUrls.editNotificationDetails,
      headers: headers,
      fields: {
        'CreateNotificationVM': jsonEncode(payload),
      },
      files: files,
    );

    failureLog("updateMaintenanceFailure: Response status: ${response.statusCode}");
    failureLog("updateMaintenanceFailure: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Failed to update maintenance failure: ${response.body}');
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['responseCode'] != 200) {
      throw Exception(
        body['responseMessage'] ?? 'Failed to update maintenance failure',
      );
    }
    return body;
  }

  Future<String?> createMaintenanceFailure(
      Map<String, dynamic> payload,
      {List<http.MultipartFile> files = const []}) async {
    final headers = await _authHeaders();

    failureLog(
        "createMaintenanceFailure: API endpoint: ${AppUrls.createNotificationDetails}");
    failureLog("createMaintenanceFailure: Request payload: $payload");

    final response = await _apiClient.postMultipart(
      AppUrls.createNotificationDetails,
      headers: headers,
      fields: {
        'CreateNotificationVM': jsonEncode(payload),
      },
      files: files,
    );

    failureLog(
        "createMaintenanceFailure: Response status: ${response.statusCode}");
    failureLog(
        "createMaintenanceFailure: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception(
        'Failed to create maintenance failure: ${response.body}',
      );
    }

    final body = jsonDecode(response.body) as Map<String, dynamic>;

    if (body['responseCode'] != 200) {
      throw Exception(
        body['responseMessage'] ??
            'Failed to create maintenance failure',
      );
    }

    return body['responseOutput']?.toString();
  }

  /// Updates Station Acknowledge Status (Accept / Deny / Re-open / Close)
  Future<Map<String, dynamic>> updateStationAcknowledgeStatus({
    required int id,
    required String action,
    required String description,
    required int statusId,
    required int createdBy,
    required String createdByName,
  }) async {
    final response = await _apiClient.post(
      AppUrls.updateStationAcknowledgeStatus,
      body: {
        "Id": id,
        "StatusId": statusId,
        "Action": action,
        "CreatedBy": createdBy,
        "CreatedByName": createdByName,
        "Description": description,
      },
    );

    failureLog(
        "updateStationAcknowledgeStatus: Status ${response.statusCode}, Body: ${response.body}");

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    }
    throw Exception('Server error: ${response.statusCode}');
  }


  Future<bool> closeNotification({
    required String jobCardNo,
    required int assignedUserId,
  }) async {
    final userId = await _userId();

    final body = {
      'JobCardNo': jobCardNo,
      'AssignedUserId': assignedUserId,
      'CreatedBy': userId,
    };

    failureLog("closeNotification: Request body: $body");

    final response = await _apiClient.post(
      AppUrls.updateCloseStatusNotification,
      body: body,
    );

    failureLog("closeNotification: Response status: ${response.statusCode}");
    failureLog("closeNotification: Response body: ${response.body}");

    if (response.statusCode != 200) {
      throw Exception('Server error: ${response.statusCode}');
    }

    final responseBody = jsonDecode(response.body) as Map<String, dynamic>;
    return responseBody['responseCode'] == 200 &&
        responseBody['responseOutput'] == true;
  }
}
