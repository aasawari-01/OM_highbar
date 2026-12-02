import 'package:om_mobile/feature/failure/view/shared/attachment_cropper.dart';
import 'package:path/path.dart' as p;
import 'package:om_mobile/feature/failure/view/shared/failure_toast.dart';
import 'package:om_mobile/feature/failure/service/failure_log.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:om_mobile/constants/app_constants.dart';
import 'package:om_mobile/constants/colors.dart';
import 'package:om_mobile/utils/widgets/cust_text.dart';
import 'package:om_mobile/utils/widgets/custom_app_bar.dart';
import 'package:om_mobile/utils/widgets/cust_dropdown.dart';
import 'package:om_mobile/utils/widgets/cust_textfield.dart';
import 'package:om_mobile/utils/widgets/cust_toggle.dart';
import 'package:om_mobile/utils/widgets/cust_button.dart';
import 'package:om_mobile/utils/widgets/cust_data_card.dart';
import 'package:om_mobile/utils/widgets/cust_section.dart';
import '../../../../utils/widgets/cust_date_time_picker.dart';
import '../../../../utils/widgets/cust_loader.dart';
import '../../../../utils/widgets/horizontal_paginated_view.dart';
import '../../controller/rst_failure_controller.dart';
import 'sic_checklist_screen.dart';
import 'package:om_mobile/utils/widgets/sync_icon_button.dart';
import '../../service/rst_offline_service.dart';
import '../shared/failure_confirm.dart';
import '../shared/failure_image_viewer.dart';
import '../../../../service/master_data_sync_service.dart';

class RstFailureScreen extends StatefulWidget {
  final int? notificationId;

  /// The PPIO creates a new failure (Part A only).
  final bool createMode;

  /// Opened from the SIC Inbox: only Part F (SIC check sheet) is active.
  final bool sicMode;
  const RstFailureScreen(
      {super.key, this.notificationId, this.createMode = false, this.sicMode = false});

  @override
  State<RstFailureScreen> createState() => _RstFailureScreenState();
}

class _RstFailureScreenState extends State<RstFailureScreen> {
  late final RstFailureController controller;
  final _matReqFormKeys = <int, GlobalKey<FormState>>{};
  final _partCFormKey = GlobalKey<FormState>();
  final _partDFormKey = GlobalKey<FormState>();
  // Each "Add" block validates only its own fields.
  GlobalKey<FormState> _faultFormKey = GlobalKey<FormState>();
  GlobalKey<FormState> _materialFormKey = GlobalKey<FormState>();
  GlobalKey<FormState> _dismantleFormKey = GlobalKey<FormState>();
  final _partEFormKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    failureLog("_RstFailureScreenState.initState: CALLED");
    failureLog("_RstFailureScreenState.initState: notificationId=${widget.notificationId}");
    
    if (Get.isRegistered<RstFailureController>()) {
      failureLog("_RstFailureScreenState.initState: Deleting existing controller");
      Get.delete<RstFailureController>();
    }
    controller = Get.put(RstFailureController());
    if (widget.sicMode) controller.enterSicMode();
    failureLog("_RstFailureScreenState.initState: Controller created");

    if (widget.createMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) => controller.initCreate());
    } else if (widget.notificationId != null) {
      failureLog("_RstFailureScreenState.initState: Scheduling fetchRstFailureData with id=${widget.notificationId}");
      WidgetsBinding.instance.addPostFrameCallback((_) {
        failureLog("_RstFailureScreenState.initState: Calling fetchRstFailureData");
        controller.fetchRstFailureData(widget.notificationId!);
      });
    } else {
      failureLog("_RstFailureScreenState.initState: notificationId is null, skipping fetch");
    }
  }

  void _showUploadPopup(List<Map<String, dynamic>> targetList) {
    Get.dialog(
      Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 40),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.topRight,
                child: GestureDetector(
                  onTap: () => Get.back(),
                  child: const Icon(Icons.close, color: Colors.black, size: 24),
                ),
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _uploadPopupOption(
                    icon: TablerIcons.camera,
                    onTap: () async {
                      try {
                        Get.back();
                        final ImagePicker picker = ImagePicker();
                        final XFile? image =
                        await picker.pickImage(source: ImageSource.camera);
                        if (image != null) {
                          final path = await AttachmentCropper.crop(image.path);
                          final sizeInMb = await File(path).length() / (1024 * 1024);
                          targetList.add({
                            'name': path == image.path ? image.name : p.basename(path),
                            'size': '${sizeInMb.toStringAsFixed(1)} MB',
                            'path': path,
                            'url': '',
                            'isNetwork': false,
                          });
                        }
                      } catch (e) {
                        failureLog("Error picking image: $e");
                        FailureToast.show("Error",
                            "Could not capture photo. Please check camera permissions.");
                      }
                    },
                  ),
                  const SizedBox(width: 30),
                  _uploadPopupOption(
                    icon: TablerIcons.paperclip,
                    onTap: () async {
                      try {
                        Get.back();
                        final FilePickerResult? result =
                        await FilePicker.platform.pickFiles();
                        if (result != null) {
                          for (var file in result.files) {
                            // Images can be cropped; other files are kept as they are.
                            final picked = file.path;
                            final path = picked == null
                                ? null
                                : await AttachmentCropper.crop(picked);
                            final bytes = path == null || path == picked
                                ? file.size
                                : await File(path).length();
                            final sizeInMb = bytes / (1024 * 1024);
                            targetList.add({
                              'name': path == null || path == picked
                                  ? file.name
                                  : p.basename(path),
                              'size': '${sizeInMb.toStringAsFixed(1)} MB',
                              'path': path,
                              'url': '',
                              'isNetwork': false,
                            });
                          }
                        }
                      } catch (e) {
                        failureLog("Error picking file: $e");
                        FailureToast.show("Error", "Could not pick file.");
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: 20),
              CustText.body(
                "Take Photos or Upload Files",
                size: 16,
                color: AppColors.textMutedLight,
                fontWeightName: FontWeight.w600,
              ),
              const SizedBox(height: AppConstants.labelSpacing),
            ],
          ),
        ),
      ),
    );
  }

  Widget _uploadPopupOption({required IconData icon, required VoidCallback onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 50,
        height: 50,
        decoration: BoxDecoration(
          color: AppColors.buttonOutlineColor,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(
          child: Icon(icon, color: Colors.black, size: 25),
        ),
      ),
    );
  }

  Widget _buildUploadButton(List<Map<String, dynamic>> targetList) {
    return CustOutlineButton(
      name: "Upload",
      size: 100,
      sHeight: 25,
      fontSize: AppConstants.buttonFontSize,
      borderColor: AppColors.orangeColor,
      textDarkPrimary: AppColors.orangeColor,
      onSelected: (_) => _showUploadPopup(targetList),
    );
  }
  Widget _buildAttachmentRow(String label, List<Map<String, dynamic>> targetList) {
    return Obx(() {
      final hasFiles = targetList.isNotEmpty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CustText.body(label, size: 12),
              const SizedBox(width: AppConstants.elementSpacing),
              _buildUploadButton(targetList),
            ],
          ),
          if (hasFiles) ...[
            const SizedBox(height: AppConstants.elementSpacing),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: targetList
                  .map<Widget>((file) => _buildAttachmentItem(
                  file['name']?.toString() ?? 'Unknown',
                  file['size']?.toString() ?? '',
                  targetList,
                  file))
                  .toList(),
            ),
          ],
        ],
      );
    });
  }
  Widget _buildAttachmentItem(String name, String size,
      List<Map<String, dynamic>> targetList, Map<String, dynamic> file) {
    return GestureDetector(
      onTap: () => _showFilePreview(file),
      child: Container(
        width: (MediaQuery.of(context).size.width - 44) / 2,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: const Color(0xFFF7F7F7),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Container(
              height: 30,
              width: 30,
              decoration: BoxDecoration(
                color: const Color(0xFFE2E8F7),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(TablerIcons.photo,
                  color: AppColors.textMutedLight, size: 18),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CustText(name: name, size: 14, color: Colors.black87, maxLines: 1),
                  CustText(name: size, size: 12, color: Colors.black54),
                ],
              ),
            ),
            // Files already saved on the server cannot be removed (as on the
            // web); only files added in this session can.
            if (!controller.isViewOnly.value && file['isNetwork'] != true)
              GestureDetector(
                onTap: () => targetList.remove(file),
                child: const Icon(Icons.close, size: 20, color: Colors.black54),
              ),
          ],
        ),
      ),
    );
  }

  void _showFilePreview(Map<String, dynamic> file) {
    final String path = file['path'] ?? '';
    final String url = file['url'] ?? '';
    final bool isNetwork = file['isNetwork'] == true;
    final String name = file['name'] ?? 'File Preview';
    final lowerName = '$name $path $url'.toLowerCase();
    final bool isImage = RegExp(r'\.(jpe?g|png|gif|bmp|webp|heic|heif)(\s|\?|$)')
        .hasMatch(lowerName);

    // Pictures open in the shared full-screen viewer (zoom, local file or
    // server picture, kept copy when offline, no crash on a broken file).
    if (isImage) {
      final source = isNetwork ? url : path;
      if (source.trim().isNotEmpty) {
        FailureImageViewer.show(source);
        return;
      }
    }

    Get.dialog(
      Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(20),
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppBar(
                backgroundColor: Colors.transparent,
                elevation: 0,
                title: CustText(
                    name: name, size: 16, color: Colors.black, fontWeightName: FontWeight.bold),
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.black),
                  onPressed: () => Get.back(),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16.0),
                child: isImage
                    ? (isNetwork == true
                    ? Image.network(
                  url,
                  fit: BoxFit.contain,
                )
                    : Image.file(
                  File(path),
                  fit: BoxFit.contain,
                ))
                    : Column(
                  children: [
                    const Icon(
                      TablerIcons.file_description,
                      size: 80,
                      color: Colors.grey,
                    ),
                    const SizedBox(height: 16),
                    CustText(
                      name: "Preview not available for this file type",
                      size: 14,
                      color: Colors.grey,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
  /// After a successful Add the fields are emptied; reset the form so they do
  /// not show "required" errors for being empty.
  void _clearFormErrors(GlobalKey<FormState> key, bool Function() wasAdded) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !wasAdded()) return;
      // A brand-new Form (new key) starts with no errors and empty fields.
      setState(() {
        final fresh = GlobalKey<FormState>();
        if (identical(key, _faultFormKey)) {
          _faultFormKey = fresh;
        } else if (identical(key, _materialFormKey)) {
          _materialFormKey = fresh;
        } else if (identical(key, _dismantleFormKey)) {
          _dismantleFormKey = fresh;
        }
      });
    });
  }

  Future<void> _confirmDelete(String question, VoidCallback onYes) async {
    final yes = await showFailureConfirm(question, title: 'Delete', destructive: true);
    if (yes) onYes();
  }

  Widget _buildToggleSwitch(String title, bool value, ValueChanged<bool> onChanged, {bool? enabled}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          CustText.body(title, color: AppColors.orangeColor, fontWeightName: FontWeight.w500),
          YesNoToggle(
            value: value,
            onChanged: onChanged,
            enabled: enabled ?? !controller.isViewOnly.value,
          ),
        ],
      ),
    );
  }

  Widget _buildPartA() {
    return Obx(() => CustSection(
      title: widget.createMode ? 'Failure Information' : 'Part A',
      status: controller.partStatus('A'),
      isVisible: controller.isPartAExpanded.value,
      trailing: GestureDetector(
        onTap: () => controller.isPartAExpanded.toggle(),
        child: Icon(
          controller.isPartAExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          color: Colors.grey,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!widget.createMode) ...[
            CustText.body("Failure Creation By PPIO/RSC", color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
            const SizedBox(height: AppConstants.elementSpacing),
          ],
          Row(
            children: [
              Expanded(
                child: CustDropdown(
                  label: "Priority",
                  hint: "Select",
                  items: controller.priorityStrings,
                  selectedValue: controller.selectedPriority.value,
                  onChanged: controller.onPriorityChanged,
                  enabled: !controller.isViewOnly.value,
                ),
              ),
              const SizedBox(width: AppConstants.elementSpacing),
              Expanded(
                child: CustDropdown(
                  label: "Department",
                  hint: "Select",
                  items: controller.departmentStrings,
                  selectedValue: controller.selectedDepartment.value,
                  onChanged: controller.onDepartmentChanged,
                  enabled: !controller.isViewOnly.value,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          CustDropdown(
            label: "Failure Type",
            hint: "Select",
            items: controller.notificationTypeStrings,
            selectedValue: controller.selectedFailureType.value,
            onChanged: controller.onFailureTypeChanged,
            enabled: !controller.isViewOnly.value,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          // Existing failure: its earlier descriptions (read-only), then a box
          // for a new one while the failure can still be edited (web).
          // Same look as the other failure forms: label, a bordered box of the
          // earlier descriptions (text, then author left / date right), and the
          // box for a new one below it.
          if (!widget.createMode) ...[
            CustText.formLabel("Failure Description:"),
            if (controller.descriptionHistory.isNotEmpty) ...[
              const SizedBox(height: AppConstants.labelSpacing),
              Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  children: [
                    for (var i = 0; i < controller.descriptionHistory.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: Colors.grey.shade200),
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CustText(
                              name: controller.descriptionHistory[i]['description'] ?? '',
                              size: 13,
                              color: AppColors.textDarkPrimary,
                            ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: CustText(
                                    name: (controller.descriptionHistory[i]['createdBy'] ?? '').isEmpty
                                        ? 'Unknown User'
                                        : controller.descriptionHistory[i]['createdBy']!,
                                    size: 11,
                                    color: AppColors.textDarkSecondary,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                CustText(
                                  name: controller.descriptionHistory[i]['createdOn'] ?? '',
                                  size: 11,
                                  color: AppColors.textDarkSecondary,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: AppConstants.labelSpacing),
          ],
          if (widget.createMode || !controller.isViewOnly.value)
            CustomTextField(
              label: widget.createMode ? "Failure Description" : null,
              hintText: "Enter description",
              controller: controller.failureDescriptionController,
              maxLines: 4,
              enabled: !controller.isViewOnly.value,
              readOnly: controller.isViewOnly.value,
            ),
          const SizedBox(height: AppConstants.elementSpacing),
          // Appears once a department is chosen (as on the web).
          if (controller.showLocationFilter.value && !controller.isViewOnly.value) ...[
            CustDropdown(
              label: "Search By Superior Functional Location OR Asset Tag",
              hint: "Select",
              items: RstFailureController.searchByOptions,
              selectedValue: controller.selectedSearchBy.value,
              onChanged: controller.onSearchByChanged,
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            if (controller.selectedSearchBy.value != null) ...[
              Row(
                children: [
                  Expanded(
                    child: CustDropdown(
                      label: "Line",
                      hint: "Select",
                      items: controller.planningPlantStrings,
                      selectedValue: controller.selectedPlanningPlant.value,
                      onChanged: controller.onPlanningPlantChanged,
                      enabled: controller.selectedSearchBy.value != null,
                    ),
                  ),
                  const SizedBox(width: AppConstants.elementSpacing),
                  Expanded(
                    child: CustDropdown(
                      label: "TrainSet No",
                      hint: "Select",
                      items: controller.trainSetNoFilterStrings,
                      selectedValue: controller.selectedTrainSetNoFilter.value,
                      onChanged: controller.onTrainSetNoChanged,
                      enabled: controller.selectedPlanningPlant.value != null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              Row(
                children: [
                  Expanded(
                    child: CustDropdown(
                      label: "Room",
                      hint: "Select",
                      items: controller.roomFilterStrings,
                      selectedValue: controller.selectedRoomFilter.value,
                      onChanged: controller.onRoomChanged,
                      enabled: controller.selectedTrainSetNoFilter.value != null,
                    ),
                  ),
                  const SizedBox(width: AppConstants.elementSpacing),
                  Expanded(
                    child: CustDropdown(
                      label: "System",
                      hint: "Select",
                      items: controller.systemFilterStrings,
                      selectedValue: controller.selectedSystemFilter.value,
                      onChanged: controller.onSystemChanged,
                      enabled: controller.selectedRoomFilter.value != null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
            ],
          ],
          CustDropdown(
            label: "Functional Location *",
            hint: "Select",
            items: controller.functionalLocationStrings,
            selectedValue: controller.selectedFunctionalLocation.value,
            onChanged: controller.onFunctionalLocationChanged,
            enabled: !controller.isViewOnly.value,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          CustDropdown(
            label: "Equipment Name",
            hint: "Select",
            items: controller.equipmentStrings,
            selectedValue: controller.selectedEquipmentName.value,
            onChanged: (v) => controller.selectedEquipmentName.value = v,
            enabled: !controller.isViewOnly.value,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          CustDropdown(
            label: "Nature of Work",
            hint: "Select",
            items: controller.natureOfWorkStrings,
            selectedValue: controller.selectedNatureOfWork.value,
            onChanged: controller.onNatureOfWorkChanged,
            enabled: !controller.isViewOnly.value,
          ),
          // Actual failure occurrence for a DEQ failure (Nature of Work 27).
          Obx(() => controller.selectedNatureOfWorkId.value == '27'
              ? Padding(
                  padding: const EdgeInsets.only(top: AppConstants.elementSpacing),
                  child: CustDateTimePicker(
                    label: "Actual Failure Occurrence On",
                    hint: "DD/MM/YYYY hh:mm",
                    selectedDateTime: controller.actualFailureOccuranceOn.value,
                    enabled: !controller.isViewOnly.value,
                    lastDate: DateTime.now(),
                    onDateTimeSelected: (dt) => controller.actualFailureOccuranceOn.value = dt,
                  ),
                )
              : const SizedBox.shrink()),
          // Main Line Fault Fields (shown when WorkNatureId == 10)
          Obx(() => controller.selectedNatureOfWorkId.value == '10' ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Location of Failure",
                hintText: "Enter location",
                controller: controller.locationOfFailureController,
                enabled: !controller.isViewOnly.value,
                readOnly: controller.isViewOnly.value,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustDateTimePicker(
                label: "Actual Failure Occurrence On",
                hint: "DD/MM/YYYY hh:mm",
                selectedDateTime: controller.actualFailureOccuranceOn.value,
                enabled: !controller.isViewOnly.value,
                lastDate: DateTime.now(),
                onDateTimeSelected: (dt) => controller.actualFailureOccuranceOn.value = dt,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Main Line Action Taken By",
                hintText: "Enter name",
                controller: controller.mainLineActionTakenByController,
                enabled: !controller.isViewOnly.value,
                readOnly: controller.isViewOnly.value,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Train Operator Name",
                hintText: "Enter name",
                controller: controller.trainOperatorNameController,
                enabled: !controller.isViewOnly.value,
                readOnly: controller.isViewOnly.value,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Main Line Action Taken",
                hintText: "Enter action",
                controller: controller.mainLineActionController,
                maxLines: 3,
                enabled: !controller.isViewOnly.value,
                readOnly: controller.isViewOnly.value,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
            ],
          ) : const SizedBox.shrink()),
          // Service Affected, Train Replace and Passenger Deboarding belong to
          // the Main Line Fault block on the web: only shown for that nature.
          if (controller.selectedNatureOfWorkId.value == '10') ...[
          // Service Affected Toggle
          _buildToggleSwitch("Service Affected", controller.isServiceAffected.value, (val) => controller.isServiceAffected.value = val),
          Obx(() => controller.isServiceAffected.value ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: AppConstants.elementSpacing),
              Row(
                children: [
                  Expanded(
                    child: CustomTextField(
                      label: "Train Delay In Min",
                      hintText: "Enter minutes",
                      controller: controller.trainDelayInMinController,
                      keyboardType: TextInputType.number,
                      enabled: !controller.isViewOnly.value,
                      readOnly: controller.isViewOnly.value,
                    ),
                  ),
                  const SizedBox(width: AppConstants.elementSpacing),
                  Expanded(
                    child: CustomTextField(
                      label: "Train Delay In No",
                      hintText: "Enter number",
                      controller: controller.trainDelayInNoController,
                      keyboardType: TextInputType.number,
                      enabled: !controller.isViewOnly.value,
                      readOnly: controller.isViewOnly.value,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              Row(
                children: [
                  Expanded(
                    child: CustomTextField(
                      label: "No Of Train Cancel",
                      hintText: "Enter number",
                      controller: controller.noOfTrainCancelController,
                      keyboardType: TextInputType.number,
                      enabled: !controller.isViewOnly.value,
                      readOnly: controller.isViewOnly.value,
                    ),
                  ),
                  const SizedBox(width: AppConstants.elementSpacing),
                  Expanded(
                    child: CustomTextField(
                      label: "Train Withdrawal(NOS)",
                      hintText: "Enter number",
                      controller: controller.noOfTrainWithdrawalController,
                      keyboardType: TextInputType.number,
                      enabled: !controller.isViewOnly.value,
                      readOnly: controller.isViewOnly.value,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              // Commented out as per user request
              // CustomTextField(
              //   label: "No Of Train Replace",
              //   hintText: "Enter number",
              //   controller: controller.noOfTrainReplaceController,
              //   keyboardType: TextInputType.number,
              //   enabled: !controller.isViewOnly.value,
              //   readOnly: controller.isViewOnly.value,
              // ),
            ],
          ) : const SizedBox.shrink()),
          if (controller.isServiceAffected.value) ...[
          // Train Replace Toggle
          _buildToggleSwitch("Train Replace", controller.isTrainReplace.value, (val) => controller.isTrainReplace.value = val),
          // Passenger Deboarding Toggle
          _buildToggleSwitch("Passenger Deboarding", controller.isPassengerDeboarding.value, (val) => controller.isPassengerDeboarding.value = val),
          Obx(() => controller.isPassengerDeboarding.value ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "No of Train Deboarded",
                hintText: "Enter number",
                controller: controller.noOfTrainDeboardedController,
                keyboardType: TextInputType.number,
                enabled: !controller.isViewOnly.value,
                readOnly: controller.isViewOnly.value,
              ),
            ],
          ) : const SizedBox.shrink()),
          ],
          ],
          const SizedBox(height: AppConstants.sectionSpacing),
          CustText(
            name: "Attachments: ",
            size: AppConstants.textSize,
            fontWeightName: FontWeight.w500,
            color: AppColors.textMutedLight,
          ),
          const SizedBox(height: AppConstants.labelSpacing),
          controller.isViewOnly.value
              ? _buildViewOnlyImageRow("Before", controller.beforeFiles)
              : _buildAttachmentRow("Before", controller.beforeFiles),
          const SizedBox(height: AppConstants.sectionSpacing),
          CustDropdown(
            label: "Do not Report",
            hint: "Select",
            items: const ['Yes', 'No'],
            selectedValue: controller.selectedDoNotReport.value,
            onChanged: (v) => controller.selectedDoNotReport.value = v,
            enabled: !controller.isViewOnly.value,
          ),
        ],
      ),
    ));
  }

  Widget _buildPartB() {
    return Obx(() => CustSection(
      title: 'Part B',
      status: controller.partStatus('B'),
      isVisible: controller.isPartBExpanded.value,
      trailing: GestureDetector(
        onTap: () => controller.isPartBExpanded.toggle(),
        child: Icon(
          controller.isPartBExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          color: Colors.grey,
        ),
      ),
      child: AbsorbPointer(
        absorbing: !controller.canEditPartB,
        child: Opacity(
          opacity: 1, // read-only parts look the same as Part A
          child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CustText.body("Failure Assignment By PPIO", color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
          const SizedBox(height: AppConstants.elementSpacing),
          CustDropdown(
            label: "Responsible Person",
            hint: "Select",
            items: controller.responsiblePersonStrings,
            selectedValue: controller.selectedResponsiblePerson.value,
            onChanged: (v) => controller.selectedResponsiblePerson.value = v,
            enabled: controller.canEditPartB,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          CustomTextField(
            label: "Train Running KM",
            hintText: "Enter KM",
            controller: controller.trainRunningKmController,
            keyboardType: TextInputType.number,
            enabled: controller.canEditPartB,
            readOnly: !controller.canEditPartB,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          // Locked once a SIC row is added (web), so it cannot be set back to No.
          _buildToggleSwitch("SIC Type", controller.isSicType.value, (val) {
                if (controller.sicTypeList.isNotEmpty && !val) {
                  FailureToast.error('Delete the added SIC details before setting SIC Required to No.');
                  return;
                }
                controller.isSicType.value = val;
              },
              enabled: controller.canEditPartB),
          if (controller.isSicType.value) ...[
            const SizedBox(height: AppConstants.elementSpacing),
            if (controller.canEditPartB) ...[
              CustDropdown(
                label: "SIC Type",
                hint: "Select",
                items: controller.sicTypeStrings,
                selectedValue: controller.selectedSicType.value,
                onChanged: (v) => controller.selectedSicType.value = v,
                enabled: true,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustDropdown(
                label: "Responsible Person",
                hint: "Select",
                items: controller.sicPersonStrings,
                selectedValue: controller.selectedSicResponsiblePerson.value,
                onChanged: (v) => controller.selectedSicResponsiblePerson.value = v,
                enabled: true,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (controller.editingSicIndex.value != null) ...[
                    CustOutlineButton(
                      name: "Cancel",
                      size: 100,
                      onSelected: (_) => controller.cancelSicEdit(),
                    ),
                    const SizedBox(width: 12),
                  ],
                  CustButton(
                    name: controller.editingSicIndex.value != null ? "Update" : "Add",
                    size: 100,
                    color1: AppColors.orangeColor,
                    color2: AppColors.orangeColor,
                    textDarkPrimary: Colors.white,
                    onSelected: (_) => controller.addSicType(),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
            ],
            Obx(() => controller.sicTypeList.isNotEmpty
                ? Column(
              children: controller.sicTypeList.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                return CustDataCard(
                  items: [
                    DataCardItem(label: 'SIC Type', value: item['sicType'] ?? ""),
                    DataCardItem(label: 'Responsible Person', value: item['responsiblePerson'] ?? "", isFullWidth: true),
                  ],
                  onEdit: () {
                    if (!controller.canEditPartB) return;
                    controller.editSicType(index);
                  },
                  onDelete: controller.canEditPartB
                      ? () => _confirmDelete('Do you want to delete this SIC detail?',
                          () => controller.removeSicType(index))
                      : null,
                );
              }).toList(),
            )
                : const SizedBox.shrink()),
          ],
          const SizedBox(height: AppConstants.elementSpacing),
          _buildToggleSwitch("Joint Inspection Required", controller.isJointInspection.value, (val) {
                if (controller.jointInspectionList.isNotEmpty && !val) {
                  FailureToast.error('Delete the added joint inspections before setting Joint Inspection Required to No.');
                  return;
                }
                controller.isJointInspection.value = val;
              },
              enabled: controller.canEditPartB),
          if (controller.isJointInspection.value) ...[
            const SizedBox(height: AppConstants.elementSpacing),
            if (controller.canEditPartB) ...[
              CustDropdown(
                label: "Joint Inspection Department",
                hint: "Select",
                items: controller.jointDeptStrings,
                selectedValue: controller.selectedJointInspectionDept.value,
                onChanged: controller.onJointDeptChanged,
                enabled: true,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustDropdown(
                label: "Responsible Person",
                hint: "Select",
                items: controller.jointUserStrings,
                selectedValue: controller.selectedJointInspectionResponsiblePerson.value,
                onChanged: (v) => controller.selectedJointInspectionResponsiblePerson.value = v,
                enabled: true,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Remark",
                hintText: "Enter remark",
                controller: controller.jointInspectionRemarksController,
                maxLines: 3,
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (controller.editingJointIndex.value != null) ...[
                    CustOutlineButton(
                      name: "Cancel",
                      size: 100,
                      onSelected: (_) => controller.cancelJointEdit(),
                    ),
                    const SizedBox(width: 12),
                  ],
                  CustButton(
                    name: controller.editingJointIndex.value != null ? "Update" : "Add",
                    size: 100,
                    color1: AppColors.orangeColor,
                    color2: AppColors.orangeColor,
                    textDarkPrimary: Colors.white,
                    onSelected: (_) => controller.addJointInspection(),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
            ],
            Obx(() => controller.jointInspectionList.isNotEmpty
                ? Column(
              children: controller.jointInspectionList.asMap().entries.map((entry) {
                final index = entry.key;
                final item = entry.value;
                return CustDataCard(
                  items: [
                    DataCardItem(label: 'Department', value: item['department'] ?? ""),
                    DataCardItem(label: 'Responsible Person', value: item['responsiblePerson'] ?? ""),
                    DataCardItem(label: 'Remark', value: item['remark'] ?? "", isFullWidth: true),
                    DataCardItem(label: 'Status', value: item['status'] ?? "", isFullWidth: true),
                  ],
                  onEdit: () {
                    if (!controller.canEditPartB ||
                        !(item['statusId'] == '40' || item['id'] == '0')) {
                      FailureToast.show('Not allowed',
                          'Only a pending joint inspection can be edited.');
                      return;
                    }
                    controller.editJointInspection(index);
                  },
                  onDelete: controller.canEditPartB && (item['statusId'] == '40' || item['id'] == '0')
                      ? () => _confirmDelete('Do you want to delete this joint inspection?',
                          () => controller.removeJointInspection(index))
                      : null,
                );
              }).toList(),
            )
                : const SizedBox.shrink()),
          ],
        ],
      ),
        ),
      ),
    ));
  }

  /// Cancel / Submit for the parts the PPIO can fill in. Shown once: right
  /// after Part A when only A is open (create), or after Part B when B is open
  /// (A and B are then submitted together).
  Widget _buildActionBar({required bool forPartA}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppConstants.screenPadding, 0, AppConstants.screenPadding, AppConstants.sectionSpacing),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          SizedBox(
            width: 130,
            child: CustOutlineButton(
              name: "Cancel",
              size: double.infinity,
              sHeight: AppConstants.buttonHeight,
              borderRadius: AppConstants.inputRadius,
              onSelected: (_) => Get.back(),
            ),
          ),
          const SizedBox(width: AppConstants.elementSpacing),
          SizedBox(
            width: 130,
            child: CustButton(
              // An existing failure is updated (web: "Update"); a new one is submitted.
              name: controller.createMode.value ? "Submit" : "Update",
              size: double.infinity,
              sHeight: AppConstants.buttonHeight,
              borderRadius: AppConstants.inputRadius,
              onSelected: (_) {
                if (controller.createMode.value) {
                  controller.submitPpioParts();
                } else if (forPartA) {
                  controller.submitPartA();
                } else {
                  controller.submitPartB();
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(dynamic dateValue) {
    if (dateValue == null) return "";
    
    // If it's already a DateTime
    if (dateValue is DateTime) {
      return DateFormat('dd/MM/yyyy hh:mm a').format(dateValue);
    }
    
    // If it's a string, try to parse it
    if (dateValue is String) {
      try {
        // Try parsing with various formats
        try {
          final dt = DateTime.parse(dateValue); // ISO8601 format
          return DateFormat('dd/MM/yyyy hh:mm a').format(dt);
        } catch (e) {
          try {
            final dt = DateFormat('dd-MM-yyyy HH:mm').parse(dateValue);
            return DateFormat('dd/MM/yyyy hh:mm a').format(dt);
          } catch (e2) {
            try {
              final dt = DateFormat('dd/MM/yyyy HH:mm').parse(dateValue);
              return DateFormat('dd/MM/yyyy hh:mm a').format(dt);
            } catch (e3) {
              try {
                DateFormat('dd/MM/yyyy hh:mm a').parse(dateValue);
                return dateValue; // Already in correct format
              } catch (e4) {
                try {
                  final dt = DateFormat('MM/dd/yyyy HH:mm:ss').parse(dateValue);
                  return DateFormat('dd/MM/yyyy hh:mm a').format(dt);
                } catch (e5) {
                  // Return as-is if parsing fails
                  return dateValue;
                }
              }
            }
          }
        }
      } catch (e) {
        return dateValue;
      }
    }
    
    return "";
  }

  Widget _buildPartC() {
    return Obx(() => CustSection(
      title: 'Part C',
      lockChild: !controller.canEditPartsCDE,
      status: controller.partStatus('C'),
      isVisible: controller.isPartCExpanded.value,
      trailing: GestureDetector(
        onTap: () => controller.isPartCExpanded.toggle(),
        child: Icon(
          controller.isPartCExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          color: Colors.grey,
        ),
      ),
      child: Form(
        key: _partCFormKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CustText.body("Acceptance of Failure (To Be Filled by Nominated Work Supervisor)", color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
            const SizedBox(height: AppConstants.elementSpacing),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(
                  value: controller.isAcceptResponsibility.value,
                  onChanged: (val) => controller.isAcceptResponsibility.value = val ?? false,
                  activeColor: AppColors.orangeColor,
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 10.0),
                    child: CustText.body("I Hereby declare, that I accept the responsibility to carry out the work on the equipement detailed on this Job Card only, and no attempet shall be made by me or by any person under my control, to", size: 12),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CustText.body("Power Block Required", color: AppColors.orangeColor, fontWeightName: FontWeight.w500),
                  YesNoToggle(value: controller.isPowerBlockRequired.value, onChanged: (val) => controller.isPowerBlockRequired.value = val, enabled: true),
                ],
              ),
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            CustText.body("Allotment of Work to Maintainer", fontWeightName: FontWeight.w600),
            const SizedBox(height: AppConstants.elementSpacing),
            Row(
              children: [
                Expanded(
                  child: CustDropdown(
                    label: "Name *",
                    hint: "Select",
                    items: controller.maintainerUserStrings,
                    selectedValue: controller.selectedMaintainerName.value,
                    onChanged: (v) => controller.selectedMaintainerName.value = v,
                    enabled: true,
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please select a name';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: AppConstants.elementSpacing),
                Expanded(
                  child: CustomTextField(
                    label: "Work Alloted *",
                    hintText: "Enter work",
                    controller: controller.workAllotedController,
                    enabled: true,
                    readOnly: false,
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please enter work alloted';
                      }
                      return null;
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            const SizedBox(height: AppConstants.elementSpacing),
            Obx(() => controller.editingWorkAllotedIndex.value >= 0
                ? Row(
              children: [
                Expanded(
                  child: CustButton(
                    name: "Save",
                    size: 100,
                    onSelected: (_) {
                      if (_partCFormKey.currentState?.validate() ?? false) {
                        controller.saveWorkAlloted();
                      }
                    },
                  ),
                ),
                const SizedBox(width: AppConstants.elementSpacing),
                Expanded(
                  child: CustOutlineButton(
                    name: "Cancel",
                    size: 100,
                    onSelected: (_) => controller.cancelEditWorkAlloted(),
                  ),
                ),
              ],
            )
                : CustButton(
              name: "Add",
              size: 100,
              onSelected: (_) {
                if (_partCFormKey.currentState?.validate() ?? false) {
                  controller.saveWorkAlloted();
                }
              },
            )),
          const SizedBox(height: AppConstants.elementSpacing),
          Obx(() => controller.workAllotedList.isNotEmpty
              ? Column(
            children: controller.workAllotedList.asMap().entries.map((entry) {
              final index = entry.key;
              final item = entry.value;
              return CustDataCard(
                items: [
                  DataCardItem(label: 'Name', value: item['name'] ?? ""),
                  DataCardItem(label: 'Work Alloted', value: item['workAlloted'] ?? "", isFullWidth: true),
                ],
                onEdit: () => controller.startEditWorkAlloted(index),
                onDelete: () => _confirmDelete(
                    'Do you want to delete this work allotment?',
                    () => controller.removeWorkAlloted(index)),
              );
            }).toList(),
          )
              : const SizedBox.shrink()),
          const SizedBox(height: AppConstants.elementSpacing),
          Align(
            alignment: Alignment.centerRight,
            child: CustButton(
            name: "Submit",
            size: 100,
            color1: AppColors.orangeColor,
            color2: AppColors.orangeColor,
            textDarkPrimary: Colors.white,
            onSelected: (_) => controller.submitPartC(),
            ),
          ),
        ],
      ),
      ),
    ));
  }

  Widget _buildRcaDetailCard(Map<String, dynamic> item, int index) {
    return Obx(() {
      final bool isExpanded = controller.isExpandedRca[index] ?? false;
      final rcaItem = controller.rcaDetailsList.firstWhereOrNull(
            (r) => RstFailureController.sameFault(r, item),
      );
      final List<Map<String, dynamic>> rootCauses =
          (rcaItem?['rootCauses'] as List<Map<String, dynamic>>?) ?? [];
      final List<Map<String, dynamic>> actionTakens =
          (rcaItem?['actionTakens'] as List<Map<String, dynamic>>?) ?? [];

      return Container(
        margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(
          color: AppColors.white1,
          borderRadius: BorderRadius.circular(AppConstants.cardRadius),
          border: Border.all(color: AppColors.textFieldFillColor.withValues(alpha: 0.5)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CustText.detailLabel("Object Part"),
                        const SizedBox(height: AppConstants.labelSpacing),
                        CustText.detailValue(item['objectPart'] ?? ""),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        icon: const Icon(TablerIcons.trash, color: Colors.grey, size: 24),
                        onPressed: () => _confirmDelete(
                            'Do you want to delete this failure rectification detail?',
                            () => controller.removeFault(index)),
                      ),
                      IconButton(
                        icon: Icon(
                          isExpanded ? TablerIcons.chevron_up : TablerIcons.chevron_down,
                          color: AppColors.orangeColor,
                        ),
                        onPressed: () => controller.toggleRcaExpansion(index),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (isExpanded) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ((item['objectPartText'] ?? '').toString().isNotEmpty) ...[
                      CustText.detailLabel("Object Text"),
                      const SizedBox(height: AppConstants.labelSpacing),
                      CustText.detailValue(item['objectPartText']),
                      const SizedBox(height: AppConstants.elementSpacing),
                    ],
                    CustText.detailLabel("Fault"),
                    const SizedBox(height: AppConstants.labelSpacing),
                    CustText.detailValue(item['fault'] ?? ""),
                    if ((item['faultText'] ?? '').toString().isNotEmpty) ...[
                      const SizedBox(height: AppConstants.elementSpacing),
                      CustText.detailLabel("Fault Text"),
                      const SizedBox(height: AppConstants.labelSpacing),
                      CustText.detailValue(item['faultText']),
                    ],
                    if (rootCauses.isNotEmpty || actionTakens.isNotEmpty) ...[
                      const SizedBox(height: 16),
                      DefaultTabController(
                        length: 2,
                        child: Column(
                          children: [
                            TabBar(
                              labelColor: AppColors.orangeColor,
                              unselectedLabelColor: Colors.grey,
                              indicatorColor: AppColors.orangeColor,
                              indicatorSize: TabBarIndicatorSize.tab,
                              tabs: const [
                                Tab(text: "Root Cause"),
                                Tab(text: "Action Taken"),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Builder(
                              builder: (context) {
                                final tabController = DefaultTabController.of(context);
                                return AnimatedBuilder(
                                  animation: tabController,
                                  builder: (context, _) {
                                    final bool isRootCauseTab = tabController.index == 0;
                                    final currentList = isRootCauseTab ? rootCauses : actionTakens;
                                    final currentLabel = isRootCauseTab ? "Root Cause" : "Action Taken";

                                    return Column(
                                      children: currentList.asMap().entries.map((entry) => _buildRcaSubItem(
                                        label: currentLabel,
                                        value: entry.value[isRootCauseTab ? 'rootCause' : 'actionTaken'] ?? '',
                                        text: entry.value[isRootCauseTab ? 'rootCauseText' : 'actionTakenText'] ?? '',
                                      )).toList(),
                                    );
                                  },
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: CustButton(
                name: "Add RCA",
                size: 100,
                fontSize: AppConstants.buttonFontSize,
                onSelected: (_) async {
                  final objectPartId = item['objectPartId'] ?? "0"; // ✅ from the entry itself
                  final faultId = item['faultId'] ?? "0";           // ✅ from the entry itself
                  await controller.fetchRootCauseAndAction(objectPartId, faultId);
                  _showAddRcaPopup(index);
                },
              ),
            ),
          ],
        ),
      );
    });
  }

  Widget _buildRcaSubItem({
    required String label,
    required String value,
    required String text,
    VoidCallback? onDelete,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F9FB),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CustText.detailLabel(label),
                const SizedBox(height: AppConstants.labelSpacing),
                CustText.detailValue(value),
                if (text.isNotEmpty) ...[
                  const SizedBox(height: AppConstants.elementSpacing),
                  CustText.detailLabel("$label Text"),
                  const SizedBox(height: AppConstants.labelSpacing),
                  CustText.detailValue(text),
                ],
              ],
            ),
          ),
          if (onDelete != null) ...[
            const SizedBox(width: 12),
            GestureDetector(
              onTap: onDelete,
              child: const Icon(TablerIcons.trash, color: Colors.red, size: 20),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPartD() {
    return Obx(() => CustSection(
      title: 'Part D',
      lockChild: !controller.canEditPartsCDE,
      status: controller.partStatus('D'),
      isVisible: controller.isPartDExpanded.value,
      trailing: GestureDetector(
        onTap: () => controller.isPartDExpanded.toggle(),
        child: Icon(
          controller.isPartDExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          color: Colors.grey,
        ),
      ),
      child: Form(
        key: _partDFormKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CustText.body("Work Details & Work Completion Report to be filled by Work Supervisor", color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
            const SizedBox(height: AppConstants.elementSpacing),
            CustDropdown(
              label: "Failure Type *",
              hint: "Select",
              items: controller.rstFailureTypeStrings,
              selectedValue: controller.selectedPartDFailureTypeLabel,
              onChanged: (v) => controller.onPartDFailureTypeChanged(v),
              enabled: true,
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return 'Please select failure type';
                }
                return null;
              },
            ),
          const SizedBox(height: AppConstants.elementSpacing),
          // Notification History removed
          const SizedBox(height: AppConstants.elementSpacing),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CustText.body("Failure Rectification Details: *", color: AppColors.orangeColor, fontWeightName: FontWeight.w500),
                YesNoToggle(value: controller.isFailureRectification.value, onChanged: (val) => controller.isFailureRectification.value = val, enabled: true),
              ],
            ),
          ),
          if (controller.isFailureRectification.value) ...[
            Form(
              key: _faultFormKey,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
            CustDropdown(
              label: "Object Part:",
              hint: "Select Object",
              items: [...controller.rstObjectPartStrings, "Other"],
              selectedValue: controller.selectedObjectPart.value,
              onChanged: (v) {
                controller.selectedObjectPart.value = v;
                controller.selectedFault.value = null;
                if (v != null && v != "Other") {
                  final objectPart = controller.rstObjectPartList.firstWhereOrNull((e) => e.label == v);
                  if (objectPart != null && objectPart.value != null) {
                    controller.fetchFaults(objectPart.value!);
                  }
                } else if (v == "Other") {
                  controller.faultDropdownList.clear();
                }
              },
              enabled: true,
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return 'Please select object part';
                }
                return null;
              },
            ),
            if (controller.selectedObjectPart.value == "Other") ...[
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Object Part Text:",
                hintText: "Enter Object Part",
                controller: controller.objectPartTextController,
                enabled: true,
                readOnly: false,
              ),
            ],
            const SizedBox(height: AppConstants.elementSpacing),
            CustDropdown(
              label: "Fault:",
              hint: "Select Fault",
              items: [...controller.faultStrings, "Other"],
              selectedValue: controller.selectedFault.value,
              onChanged: (v) {
                controller.selectedFault.value = v;
                if (v != null && v != "Other" && controller.selectedObjectPart.value != null && controller.selectedObjectPart.value != "Other") {
                  final objectPart = controller.rstObjectPartList.firstWhereOrNull((e) => e.label == controller.selectedObjectPart.value);
                  final fault = controller.faultDropdownList.firstWhereOrNull((e) => e.label == v);
                  if (objectPart != null && fault != null && objectPart.value != null && fault.value != null) {
                    controller.fetchRootCauseAndAction(objectPart.value!, fault.value!);
                  }
                }
              },
              enabled: true,
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return 'Please select fault';
                }
                return null;
              },
            ),
            if (controller.selectedFault.value == "Other") ...[
              const SizedBox(height: AppConstants.elementSpacing),
              CustomTextField(
                label: "Fault Text:",
                hintText: "Enter Fault",
                controller: controller.faultTextController,
                enabled: true,
                readOnly: false,
              ),
            ],
            const SizedBox(height: AppConstants.elementSpacing),
            CustButton(
              name: "Add",
              size: 100,
              color1: AppColors.orangeColor,
              color2: AppColors.orangeColor,
              textDarkPrimary: Colors.white,
              onSelected: (_) {
                if (_faultFormKey.currentState?.validate() ?? false) {
                  controller.addFault();
                  _clearFormErrors(_faultFormKey, () => controller.selectedObjectPart.value == null);
                }
              },
            ),
                ],
              ),
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            if (controller.faultList.isNotEmpty)
              Column(
                children: controller.faultList.asMap().entries
                    .map((entry) => _buildRcaDetailCard(entry.value, entry.key))
                    .toList(),
              ),
          ],
          const SizedBox(height: AppConstants.elementSpacing),
          CustomTextField(
            label: "Details of activity Carried Out *",
            hintText: "Enter details",
            controller: controller.activityCarriedOutController,
            maxLines: 3,
            enabled: true,
            readOnly: false,
            validator: (value) {
              if (value == null || value.isEmpty) {
                return 'Please enter details of activity carried out';
              }
              return null;
            },
          ),

          const SizedBox(height: AppConstants.elementSpacing),

          // ── Material Required toggle ────────────────────────────────
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CustText.body("Material Required", color: AppColors.orangeColor, fontWeightName: FontWeight.w500),
                YesNoToggle(
                  value: controller.isMaterialRequired.value,
                  onChanged: (val) => controller.isMaterialRequired.value = val,
                  enabled: true,
                ),
              ],
            ),
          ),

          if (controller.isMaterialRequired.value) ...[
            const SizedBox(height: AppConstants.elementSpacing),
            Form(
              key: _materialFormKey,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
            Row(
              children: [
                Expanded(
                  child: CustDropdown(
                    label: "Material Code & Description: *",
                    hint: "Select...",
                    items: controller.rstMaterialStrings,
                    selectedValue: controller.selectedMaterialCode.value,
                    onChanged: (v) {
                      // Keep the store location the user already chose (as on the
                      // other failure forms); only the unit and balance follow
                      // the new material.
                      controller.selectedMaterialCode.value = v;
                      controller.uomController.clear();
                      controller.balanceQtyController.text = '0.00';

                      if (v != null) {
                        final material = controller.rstMaterialList.firstWhereOrNull((e) => e.label == v);
                        final materialRowId = int.tryParse(material?.value ?? '') ?? 0;
                        if (materialRowId > 0) {
                          controller.fetchMCDRequiredQuantity(materialRowId, 0);
                          final store = controller.storageLocationList
                              .firstWhereOrNull((e) => e.label == controller.selectedStoreLocation.value);
                          final storeId = int.tryParse(store?.value ?? '') ?? 0;
                          if (storeId > 0) {
                            controller.fetchMaterialBalancedQty(materialRowId, storeId);
                          }
                        }
                      }
                    },
                    enabled: true,
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please select material code';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: AppConstants.elementSpacing),
                Expanded(
                  child: CustomTextField(
                    label: "Unit of Measurement:",
                    hintText: "Unit of Measurement",
                    controller: controller.uomController,
                    enabled: false,
                    readOnly: true,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            Row(
              children: [
                Expanded(
                  child: CustDropdown(
                    label: "Store Location: *",
                    hint: "Select...",
                    items: controller.storageLocationStrings,
                    selectedValue: controller.selectedStoreLocation.value,
                    onChanged: (v) {
                      controller.selectedStoreLocation.value = v;
                      controller.balanceQtyController.clear();
                      if (v != null && controller.selectedMaterialCode.value != null) {
                        final material = controller.rstMaterialList.firstWhereOrNull((e) => e.label == controller.selectedMaterialCode.value);
                        if (material != null && material.value != null) {
                          final materialId = int.tryParse(material.value!) ?? 0;
                          final storageLocation = controller.storageLocationList.firstWhereOrNull((e) => e.label == v);
                          if (storageLocation != null && storageLocation.value != null) {
                            final storageLocationId = int.tryParse(storageLocation.value!) ?? 0;
                            if (materialId > 0 && storageLocationId > 0) {
                              controller.fetchMaterialBalancedQty(materialId, storageLocationId);
                            }
                          }
                        }
                      }
                    },
                    enabled: true,
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return 'Please select store location';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: AppConstants.elementSpacing),
                Expanded(
                  child: CustomTextField(
                    label: "Balance Quantity:",
                    hintText: "Balance Quantity",
                    controller: controller.balanceQtyController,
                    enabled: false,
                    readOnly: true,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            CustomTextField(
              label: "Required Quantity: *",
              hintText: "Enter Required Quantity",
              controller: controller.requiredQuantityController,
              keyboardType: TextInputType.number,
              enabled: true,
              readOnly: false,
              validator: (value) {
                if (value == null || value.isEmpty) {
                  return 'Please enter required quantity';
                }
                // Same as the other failure forms: any positive number (the
                // balance is informational and is 0.00 while offline).
                final qty = double.tryParse(value.trim());
                if (qty == null || qty <= 0) {
                  return 'Please enter a valid quantity';
                }
                return null;
              },
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            CustButton(
              name: controller.editingMaterialRequiredIndex.value >= 0 ? "Update Material" : "Add Material",
              size: 150,
              color1: AppColors.orangeColor,
              color2: AppColors.orangeColor,
              textDarkPrimary: Colors.white,
              onSelected: (_) {
                if (_materialFormKey.currentState?.validate() ?? false) {
                  controller.addMaterialRequired();
                  _clearFormErrors(_materialFormKey, () => controller.selectedMaterialCode.value == null);
                }
              },
            ),
                ],
              ),
            ),
            const SizedBox(height: AppConstants.elementSpacing),

            // ── Material Required list (same card design as CreateFailureScreen) ──
            if (controller.materialRequiredList.isNotEmpty)
              Column(
                children: controller.materialRequiredList.asMap().entries.map((entry) {
                  final index = entry.key;
                  final item = entry.value;
                  return Obx(() {
                    final isExpanded = controller.isExpandedMaterial[index] ?? false;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color: AppColors.white1,
                        borderRadius: BorderRadius.circular(AppConstants.cardRadius),
                        border: Border.all(color: AppColors.textFieldFillColor.withValues(alpha: 0.5)),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 10, offset: const Offset(0, 4))],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      CustText.detailLabel("Material Description"),
                                      const SizedBox(height: AppConstants.labelSpacing),
                                      CustText.detailValue(item['materialCode'] ?? ""),
                                    ],
                                  ),
                                ),
                                Row(
                                  children: [
                                    IconButton(
                                      icon: const Icon(TablerIcons.pencil, color: AppColors.orangeColor, size: 20),
                                      onPressed: () => controller.startEditMaterialRequired(index),
                                      padding: const EdgeInsets.only(right: 12),
                                      constraints: const BoxConstraints(),
                                    ),
                                    IconButton(
                                      icon: const Icon(TablerIcons.trash, color: Colors.grey, size: 20),
                                      onPressed: () => controller.removeMaterialRequired(index),
                                      padding: const EdgeInsets.only(right: 12),
                                      constraints: const BoxConstraints(),
                                    ),
                                    IconButton(
                                      icon: Icon(isExpanded ? TablerIcons.chevron_up : TablerIcons.chevron_down, color: AppColors.orangeColor, size: 20),
                                      onPressed: () => controller.toggleMaterialExpansion(index),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          // ── Used Qty, wrapped in its own Form + validator, same pattern as CreateFailureScreen ──
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Form(
                              key: _matReqFormKeys.putIfAbsent(index, () => GlobalKey<FormState>()),
                              child: Builder(builder: (context) {
                                final ctrl = controller.usedQtyControllers.putIfAbsent(index, () => TextEditingController());
                                final focusNode = controller.usedQtyFocusNodes.putIfAbsent(index, () => FocusNode());
                                if (ctrl.text != (item['usedQty'] ?? '')) {
                                  ctrl.text = item['usedQty'] ?? '';
                                }
                                return CustomTextField(
                                  key: ValueKey('rst_used_qty_$index'),
                                  label: "Used Qty",
                                  hintText: "Enter Used Quantity",
                                  controller: ctrl,
                                  focusNode: focusNode,
                                  keyboardType: TextInputType.number,
                                  enabled: true,
                                  autofocus: false,
                                  onChanged: (val) {
                                    final usedQty = int.tryParse(val) ?? 0;
                                    final requiredQty = int.tryParse(item['requiredQty'] ?? '0') ?? 0;
                                    if (usedQty > requiredQty) {
                                      controller.materialRequiredList[index]['usedQty'] = "";
                                      ctrl.clear();
                                      FailureToast.show(
                                        'Invalid Quantity',
                                        'Used Quantity cannot be greater than Required Quantity.',
                                        backgroundColor: AppColors.darkRed,
                                        colorText: Colors.white,
                                        snackPosition: SnackPosition.BOTTOM,
                                        duration: const Duration(seconds: 3),
                                      );
                                      return;
                                    }
                                    controller.materialRequiredList[index]['usedQty'] = val;
                                  },
                                  validator: (val) {
                                    if (val == null || val.trim().isEmpty) {
                                      return "Used Quantity is required";
                                    }
                                    return null;
                                  },
                                );
                              }),
                            ),
                          ),
                          const SizedBox(height: AppConstants.elementSpacing),
                          if (isExpanded)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0).copyWith(bottom: 16),
                              child: LayoutBuilder(builder: (context, constraints) {
                                final double width = (constraints.maxWidth - 10) / 2;
                                Widget buildCol(String label, String value) => SizedBox(
                                  width: width,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      CustText.detailLabel(label),
                                      const SizedBox(height: 2),
                                      CustText.detailValue(value),
                                    ],
                                  ),
                                );
                                return Wrap(
                                  runSpacing: 10,
                                  spacing: 10,
                                  children: [
                                    buildCol("Store Location", item['storeLocation'] ?? ''),
                                    buildCol("Unit of Measurement", item['uom'] ?? ''),
                                    buildCol("Balance Quantity", item['balanceQty'] ?? ''),
                                    buildCol("Required Quantity", item['requiredQty'] ?? ''),
                                    buildCol("Issued Qty", item['issuedQty'] ?? '0'),
                                  ],
                                );
                              }),
                            ),
                        ],
                      ),
                    );
                  });
                }).toList(),
              ),
          ],

          const SizedBox(height: AppConstants.elementSpacing),

          // ── Material Dismantle toggle ───────────────────────────────
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CustText.body("Material Dismantle: *", color: AppColors.orangeColor, fontWeightName: FontWeight.w500),
                YesNoToggle(value: controller.isMaterialDismantle.value, onChanged: (val) => controller.isMaterialDismantle.value = val, enabled: true),
              ],
            ),
          ),

          if (controller.isMaterialDismantle.value) ...[
            const SizedBox(height: AppConstants.elementSpacing),
            Form(
              key: _dismantleFormKey,
              autovalidateMode: AutovalidateMode.onUserInteraction,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
            Obx(() {
              final sparePartItems = controller.materialRequiredList
                  .map((e) => e['materialCode']?.toString() ?? '')
                  .where((e) => e.isNotEmpty)
                  .toList();
              return CustDropdown(
                label: "Material Code & Description: *",
                hint: "Select...",
                items: sparePartItems,
                selectedValue: controller.selectedDismantleMaterialCode.value,
                enabled: sparePartItems.isNotEmpty,
                onChanged: (v) => controller.selectedDismantleMaterialCode.value = v,
                validator: (value) {
                  if (value == null || value.isEmpty) {
                    return 'Please select material code';
                  }
                  return null;
                },
              );
            }),
            const SizedBox(height: AppConstants.elementSpacing),
            CustomTextField(
              label: "Old Serial Number: *",
              hintText: "Enter Old Series Number",
              controller: controller.oldSerialNumberController,
              enabled: true,
              readOnly: false,
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            // ✅ CustDateTimePicker — matches CreateFailureScreen exactly
            Obx(() => CustDateTimePicker(
              label: "Old Serial No Dismantle Date: *",
              hint: "DD/MM/YYYY hh:mm",
              selectedDateTime: controller.oldSerialDismantleDate.value,
              enabled: true,
              lastDate: DateTime.now(),
              onDateTimeSelected: (dt) => controller.oldSerialDismantleDate.value = dt,
            )),
            const SizedBox(height: AppConstants.elementSpacing),
            CustomTextField(
              label: "New Serial Number: *",
              hintText: "Enter New Series Number",
              controller: controller.newSerialNumberController,
              enabled: true,
              readOnly: false,
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            // ✅ CustDateTimePicker — matches CreateFailureScreen exactly
            Obx(() => CustDateTimePicker(
              label: "New Serial No Installation Date: *",
              hint: "DD/MM/YYYY hh:mm",
              selectedDateTime: controller.newSerialInstallationDate.value,
              enabled: true,
              lastDate: DateTime.now(),
              onDateTimeSelected: (dt) => controller.newSerialInstallationDate.value = dt,
            )),
            const SizedBox(height: AppConstants.elementSpacing),
            CustButton(
              name: controller.editingDismantleMaterialIndex.value >= 0 ? "Update" : "Add",
              size: 100,
              onSelected: (_) {
                if (_dismantleFormKey.currentState?.validate() ?? false) {
                  controller.addDismantleMaterial();
                  _clearFormErrors(_dismantleFormKey, () => controller.selectedDismantleMaterialCode.value == null);
                }
              },
            ),
                ],
              ),
            ),
            const SizedBox(height: AppConstants.elementSpacing),

            // ── Material Dismantle list — same card design as CreateFailureScreen ──
            if (controller.dismantleMaterialList.isNotEmpty)
              Column(
                children: controller.dismantleMaterialList.asMap().entries.map((entry) {
                  final index = entry.key;
                  final item = entry.value;
                  return Obx(() {
                    final isExpanded = controller.isExpandedDismantle[index] ?? false;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      decoration: BoxDecoration(
                        color: AppColors.white1,
                        borderRadius: BorderRadius.circular(AppConstants.cardRadius),
                        border: Border.all(color: AppColors.textFieldFillColor.withValues(alpha: 0.5)),
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 10, offset: const Offset(0, 4))],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      CustText.detailLabel("Material Description"),
                                      const SizedBox(height: AppConstants.labelSpacing),
                                      CustText.detailValue(item['materialCode'] ?? ""),
                                    ],
                                  ),
                                ),
                                Row(
                                  children: [
                                    IconButton(
                                      icon: const Icon(TablerIcons.pencil, color: AppColors.orangeColor, size: 20),
                                      onPressed: () => controller.startEditDismantleMaterial(index),
                                      padding: const EdgeInsets.only(right: 12),
                                      constraints: const BoxConstraints(),
                                    ),
                                    IconButton(
                                      icon: const Icon(TablerIcons.trash, color: Colors.grey, size: 20),
                                      onPressed: () => controller.removeDismantleMaterial(index),
                                      padding: const EdgeInsets.only(right: 12),
                                      constraints: const BoxConstraints(),
                                    ),
                                    IconButton(
                                      icon: Icon(isExpanded ? TablerIcons.chevron_up : TablerIcons.chevron_down, color: AppColors.orangeColor, size: 20),
                                      onPressed: () => controller.toggleDismantleExpansion(index),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          if (isExpanded)
                            Padding(
                              padding: const EdgeInsets.only(left: 16, right: 16, bottom: 16),
                              child: LayoutBuilder(builder: (context, constraints) {
                                final double width = (constraints.maxWidth - 10) / 2;
                                Widget buildCol(String label, String value) => SizedBox(
                                  width: width,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      CustText.detailLabel(label),
                                      const SizedBox(height: 2),
                                      CustText.detailValue(value),
                                    ],
                                  ),
                                );
                                return Wrap(
                                  runSpacing: 10,
                                  spacing: 10,
                                  children: [
                                    buildCol("Old Serial Number", item['oldSerial'] ?? ""),
                                    buildCol("Dismantle Date", _formatDate(item['oldDismantleDate'])),
                                    buildCol("New Serial Number", item['newSerial'] ?? ""),
                                    buildCol("Installation Date", _formatDate(item['newInstallDate'])),
                                  ],
                                );
                              }),
                            ),
                        ],
                      ),
                    );
                  });
                }).toList(),
              ),
          ],

          const SizedBox(height: AppConstants.elementSpacing),
          Align(
            alignment: Alignment.centerRight,
            child: CustButton(
            name: "Submit",
            size: 100,
            color1: AppColors.orangeColor,
            color2: AppColors.orangeColor,
            textDarkPrimary: Colors.white,
            onSelected: (_) {
              // Explicit Part D rules instead of the field validators, so a
              // dropdown never shows a stale "please select" error on Submit.
              final problem = controller.partDValidationError();
              if (problem != null) {
                FailureToast.error(problem);
                return;
              }
              // Each material's Used Qty (live check + form validators).
              final allValid = _matReqFormKeys.values.every((key) => key.currentState?.validate() ?? true);
              if (!allValid) return;
              if (!controller.validateMaterialRequiredUsedQty()) return;
              controller.submitPartD();
            },
            ),
          ),
        ],
      ),
      ),
    ));
  }

  Widget _buildPartE() {
    return Obx(() => CustSection(
      title: 'Part E',
      lockChild: !controller.canEditPartsCDE,
      status: controller.partStatus('E'),
      isVisible: controller.isPartEExpanded.value,
      trailing: GestureDetector(
        onTap: () => controller.isPartEExpanded.toggle(),
        child: Icon(
          controller.isPartEExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          color: Colors.grey,
        ),
      ),
      child: Form(
        key: _partEFormKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CustText.body("Work Completion Report(To be Filled by work Supervisor)", color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
            const SizedBox(height: AppConstants.elementSpacing),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: controller.isPersonsWithdrawn.value,
                onChanged: (val) => controller.isPersonsWithdrawn.value = val ?? false,
                activeColor: AppColors.orangeColor,
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 10.0),
                  child: CustText.body(
                    "I Hereby declare, that all persons have beeen withdrawn and all the equipement affected as detailed in Part A above have been restored to normal.",
                    size: 12,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppConstants.elementSpacing),

          // ── Actual Work Start / Complete, stacked vertically ──
          CustDateTimePicker(
            label: "Actual Work Start *",
            hint: "DD/MM/YYYY hh:mm",
            selectedDateTime: controller.actualWorkStart.value,
            enabled: true,
            lastDate: DateTime.now(),
            onDateTimeSelected: (dt) {
              controller.actualWorkStart.value = dt;
              // A completion earlier than the new start is no longer valid.
              final done = controller.actualWorkComplete.value;
              if (done != null && dt != null && done.isBefore(dt)) {
                controller.actualWorkComplete.value = null;
              }
            },
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          CustDateTimePicker(
            label: "Actual Work Complete *",
            hint: "DD/MM/YYYY hh:mm",
            selectedDateTime: controller.actualWorkComplete.value,
            enabled: true,
            lastDate: DateTime.now(),
            onDateTimeSelected: (dt) => controller.actualWorkComplete.value = dt,
          ),
          const SizedBox(height: AppConstants.elementSpacing),

          CustDropdown(
            key: ValueKey('trainStatus${controller.trainStatusResetKey.value}'),
            label: "Train Status *",
            hint: "Select",
            items: controller.rstTrainStatusStrings,
            selectedValue: controller.selectedTrainStatus.value,
            onChanged: controller.onTrainStatusChanged,
            enabled: true,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
          CustText(
            name: "Attachments: ",
            size: AppConstants.textSize,
            fontWeightName: FontWeight.w500,
            color: AppColors.black,
          ),
          const SizedBox(height: AppConstants.elementSpacing),
            _buildAttachmentRow(
              "After Images",
              controller.afterFiles,
            ),
            const SizedBox(height: AppConstants.elementSpacing),
            _buildAttachmentRow(
              "RCA Images",
              controller.uploadRcaFiles,
            ),
            const SizedBox(height: AppConstants.sectionSpacing),

          // ── Handover Details — stacked cards, matches app's list pattern ──
          CustText.body("Handover Details", fontWeightName: FontWeight.w600),
          const SizedBox(height: AppConstants.elementSpacing),
          _buildHandoverDetailsPaginated(),
          const SizedBox(height: AppConstants.elementSpacing),
          Align(
            alignment: Alignment.centerRight,
            child: CustButton(
            name: "Submit",
            size: 100,
            color1: AppColors.orangeColor,
            color2: AppColors.orangeColor,
            textDarkPrimary: Colors.white,
            onSelected: (_) {
              if (!controller.isPersonsWithdrawn.value) {
                FailureToast.error("Please accept the declaration");
                return;
              }
              // Part E's rules are checked in submitPartE (as on the web), so
              // no field shows a stale validation error.
              controller.submitPartE();
            },
            ),
          ),
        ],
      ),
      ),
    ));
  }
  Widget _buildHandoverDetailsPaginated() {
    return Obx(() {
      if (controller.assignmentHistoryList.isEmpty) {
        return const SizedBox.shrink();
      }
      final items = controller.assignmentHistoryList.map((item) {
        final status = item['statusName'] ?? '';
        return Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.white1,
            borderRadius: BorderRadius.circular(AppConstants.cardRadius),
            border: Border.all(color: AppColors.textFieldFillColor.withValues(alpha: 0.5)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        CustText.detailLabel("HandOver Details"),
                        const SizedBox(height: AppConstants.labelSpacing),
                        CustText.detailValue(item['assgineUserName'] ?? ""),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: (status == 'Assigned' ? AppColors.orangeColor : Colors.green).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      status,
                      style: TextStyle(
                        color: status == 'Assigned' ? AppColors.orangeColor : Colors.green,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppConstants.elementSpacing),
              CustText.detailLabel("Submission Date & Time"),
              const SizedBox(height: AppConstants.labelSpacing),
              CustText.detailValue(item['createdOn'] ?? ""),
            ],
          ),
        );
      }).toList();

      return HorizontalPaginatedView(items: items);
    });
  }

  Widget _buildPartF() {
    return Obx(() => CustSection(
      title: 'Part F',
      lockChild: !(controller.canEditPartsCDE || controller.sicMode),
      status: controller.partStatus('F'),
      isVisible: controller.isPartFExpanded.value,
      trailing: GestureDetector(
        onTap: () => controller.isPartFExpanded.toggle(),
        child: Icon(
          controller.isPartFExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
          color: Colors.grey,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CustText.body("SIC Completion Report (to be filled by SIC Supervisor)", color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
          const SizedBox(height: AppConstants.elementSpacing),
          _buildSicChecks(),
        ],
      ),
    ));
  }

  /// Part F body: the SIC rows chosen in Part B, each with its read-only
  /// checksheet, and the two declarations (as on the web, only when SIC is
  /// required for the failure).
  Widget _buildSicChecks() {
    return Obx(() {
      if (!controller.isSicType.value && controller.sicChecks.isEmpty) {
        return CustText.body('SIC is not required for this failure.');
      }
      if (controller.sicChecks.isEmpty) {
        return CustText.body('No SIC checklist has been assigned yet.');
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final item in controller.sicChecks)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.white1,
                borderRadius: BorderRadius.circular(AppConstants.cardRadius),
                border: Border.all(color: AppColors.textFieldFillColor.withValues(alpha: 0.5)),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 10, offset: const Offset(0, 4))],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  CustText.detailLabel('SIC Type'),
                  const SizedBox(height: 2),
                  CustText.detailValue(item['sicType'] ?? ''),
                  const SizedBox(height: 10),
                  CustText.detailLabel('SIC Responsible'),
                  const SizedBox(height: 2),
                  CustText.detailValue(item['responsiblePerson'] ?? ''),
                  const SizedBox(height: 10),
                  CustText.detailLabel('Status'),
                  const SizedBox(height: 2),
                  CustText.detailValue(item['status'] ?? ''),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: CustButton(
                      name: controller.sicMode ? 'Checksheet' : 'View Checksheet',
                      size: 160,
                      color1: AppColors.orangeColor,
                      color2: AppColors.orangeColor,
                      textDarkPrimary: Colors.white,
                      onSelected: (_) {
                        controller.openSicChecksheet(item);
                        Get.to(() => const SicChecklistScreen());
                      },
                    ),
                  ),
                ],
              ),
            ),
          _declarationRow('I Hereby declare, that SIC has been performed on concerned equipement.',
              controller.isSicWorkCompleted.value),
          _declarationRow(
              'I Hereby declare, that All the necessary follow up action as described in Part F above and final Inspection, including SIC(if any), have been completed.',
              controller.isSicWorkCompleted.value),
        ],
      );
    });
  }

  Widget _declarationRow(String text, bool checked) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            value: checked,
            onChanged: null, // read-only here, as on the web
            activeColor: AppColors.orangeColor,
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 10.0),
              child: CustText.body(text, size: 12),
            ),
          ),
        ],
      );

  /// Part G: acknowledgement of the returned job card by the PPIO (the failure
  /// is closed from the list; this shows who closed it and when).
  Widget _buildPartG() {
    return Obx(() {
      final data = controller.rstFailureData.value;
      final closed = (data?.statusId ?? 0) == 39;
      return CustSection(
        title: 'Part G',
        status: controller.partStatus('G'),
        isVisible: controller.isPartGExpanded.value,
        trailing: GestureDetector(
          onTap: () => controller.isPartGExpanded.toggle(),
          child: Icon(
            controller.isPartGExpanded.value ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
            color: Colors.grey,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CustText.body("Acknowledgement of return Job Card By PPIO",
                color: AppColors.textMutedLight, fontWeightName: FontWeight.bold),
            const SizedBox(height: AppConstants.elementSpacing),
            CustText.body("Name of PPIO: ${closed ? (data?.updatedByName ?? '') : ''}"),
            const SizedBox(height: 4),
            CustText.body("Date & Time: ${closed ? (data?.updatedDateTime ?? '') : ''}"),
          ],
        ),
      );
    });
  }

  Widget _buildViewOnlyImageRow(
      String label,
      List<Map<String,dynamic>> files,
      ) {
    return Obx(() {
      if (files.isEmpty) return const SizedBox();

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [

          CustText.body(label),

          const SizedBox(height: 10),

          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: files.map((file) {

              return GestureDetector(
                onTap: () => _showFilePreview(file),
                child: Container(
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    image: DecorationImage(
                      image: NetworkImage(file["url"]),
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
              );

            }).toList(),
          )
        ],
      );
    });
  }


  /// Read-only for roles that do not fill this part.
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.appBarColor,
      appBar: CustomAppBar(
        title: widget.createMode ? 'Create Failure' : 'RST Failure',
        showDrawer: false,
        onLeadingPressed: () => Get.back(),
        actions: const [
          Padding(
            padding: EdgeInsets.only(right: 12.0),
            child: SyncIconButton(),
          ),
        ],
      ),
      body: Stack(
        children: [
          Container(
            width: double.infinity,
            height: double.infinity,
            decoration: const BoxDecoration(
              color: AppColors.white1,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(20),
                topRight: Radius.circular(20),
              ),
            ),
            child: SafeArea(
              child: SingleChildScrollView(
                // CustSection already has the side margin (as on the other forms).
                padding: const EdgeInsets.symmetric(vertical: AppConstants.screenPadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.createMode)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(AppConstants.screenPadding, 0,
                            AppConstants.screenPadding, AppConstants.sectionSpacing),
                        child: CustText.sectionHeader("Failure Details", color: AppColors.orangeColor),
                      ),
                    Obx(() => controller.pendingAction.value == null
                        ? const SizedBox.shrink()
                        : Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(bottom: AppConstants.elementSpacing),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFF4E5),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: CustText(
                              name:
                                  'Pending: ${RstOfflineService.label(controller.pendingAction.value)} is saved on this device and is sent when the internet is back.',
                              size: 13,
                              color: AppColors.orangeColor,
                            ),
                          )),
                    // Existing failure: its number above Part A.
                    if (!widget.createMode)
                      Obx(() {
                        final code = controller.rstFailureData.value?.notificationCode ?? '';
                        if (code.isEmpty) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(left:AppConstants.elementSpacing,bottom: AppConstants.elementSpacing),
                          child: Row(
                            children: [
                              CustText(
                                  name: 'Failure No: ',
                                  size: 14,
                                  color: AppColors.textDarkSecondary),
                              CustText(
                                  name: code,
                                  size: 14,
                                  fontWeightName: FontWeight.bold,
                                  color: AppColors.orangeColor),
                            ],
                          ),
                        );
                      }),
                    _buildPartA(),
                    // Part A open (creating, or editing before assignment):
                    // Cancel / Submit (Update) right after it, as on the web.
                    Obx(() => controller.canEditPartA
                        ? _buildActionBar(forPartA: true)
                        : const SizedBox.shrink()),
                    // All parts are shown (as on the web); the ones this user
                    // cannot fill in are read-only.
                    _buildPartB(),
                    // Part B open (alone, or together with A): Cancel / Submit after it.
                    Obx(() => controller.canEditPartB
                        ? _buildActionBar(forPartA: false)
                        : const SizedBox.shrink()),
                    _buildPartC(),
                    _buildPartD(),
                    _buildPartE(),
                    _buildPartF(),
                    _buildPartG(),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ),
          ),
          Obx(() {
            final syncService = Get.find<MasterDataSyncService>();
            if (syncService.isSyncing.value) {
              return Container(
                color: Colors.black.withValues(alpha: 0.3),
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const CustLoader(),
                      const SizedBox(height: 16),
                      CustText(
                        name: syncService.syncStatus.value,
                        size: 14,
                        color: AppColors.orangeColor,
                      ),
                    ],
                  ),
                ),
              );
            }
            if (controller.isLoading.value) {
              return Container(
                color: Colors.black.withValues(alpha: 0.3),
                child: const Center(child: CustLoader()),
              );
            }
            if (controller.errorMessage.value.isNotEmpty) {
              return Container(
                color: Colors.black.withValues(alpha: 0.3),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        CustText.body(controller.errorMessage.value, color: Colors.white),
                        const SizedBox(height: 16),
                        CustButton(
                          name: "Retry",
                          size: 100,
                          color1: AppColors.orangeColor,
                          color2: AppColors.orangeColor,
                          textDarkPrimary: Colors.white,
                          onSelected: (_) {
                            if (widget.notificationId != null) {
                              controller.fetchRstFailureData(widget.notificationId!);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }
            return const SizedBox.shrink();
          }),
        ],
      ),
    );
  }

  void _showAddRcaPopup(int index) {
    controller.loadPopupFromRca(index);
    Get.dialog(
      DefaultTabController(
        length: 2,
        child: Dialog(
          backgroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          child: Container(
            width: double.infinity,
            constraints: const BoxConstraints(maxHeight: 600),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.close, color: Colors.grey, size: 20),
                        onPressed: () {
                          controller.clearPopupState();
                          Get.back();
                        },
                      ),
                    ],
                  ),
                ),
                TabBar(
                  labelColor: AppColors.orangeColor,
                  unselectedLabelColor: Colors.grey,
                  indicatorColor: AppColors.orangeColor,
                  indicatorSize: TabBarIndicatorSize.tab,
                  tabs: const [
                    Tab(text: "Root Cause"),
                    Tab(text: "Action Taken"),
                  ],
                ),
                Flexible(
                  child: TabBarView(
                    children: [
                      _buildPopupTab(
                        index: index,
                        isRootCause: true,
                        dropdownLabel: "Root Cause",
                        dropdownHint: "Select Root Cause",
                        items: controller.rootCauseList.map((e) => e.label ?? '').toList(),
                        controller: controller.popupRootCauseTextController,
                        files: controller.popupRootCauseFiles,
                        tempList: controller.tempPopupRootCauses,
                        onAddClick: () => controller.addToTempRootCauses(),
                        onSave: () {
                          controller.savePopupDataToRca(index);
                          Get.back();
                        },
                      ),
                      _buildPopupTab(
                        index: index,
                        isRootCause: false,
                        dropdownLabel: "Action Taken",
                        dropdownHint: "Select Action Taken",
                        items: controller.actionTakenList.map((e) => e.label ?? '').toList(),
                        controller: controller.popupActionTakenTextController,
                        files: controller.popupActionTakenFiles,
                        tempList: controller.tempPopupActionTakens,
                        onAddClick: () => controller.addToTempActionTakens(),
                        onSave: () {
                          controller.savePopupDataToRca(index);
                          Get.back();
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPopupTab({
    required int index,
    required bool isRootCause,
    required String dropdownLabel,
    required String dropdownHint,
    required List<String> items,
    required TextEditingController controller,
    required RxList<Map<String, dynamic>> files,
    required RxList<Map<String, dynamic>> tempList,
    required VoidCallback onAddClick,
    required VoidCallback onSave,
  }) {
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Obx(() => CustDropdown(
                  label: "$dropdownLabel *",
                  hint: dropdownHint,
                  items: items,
                  selectedValue: isRootCause
                      ? this.controller.selectedPopupRootCause.value
                      : this.controller.selectedPopupActionTaken.value,
                  onChanged: (v) {
                    if (isRootCause) {
                      this.controller.selectedPopupRootCause.value = v;
                    } else {
                      this.controller.selectedPopupActionTaken.value = v;
                    }
                  },
                )),
                Obx(() {
                  final selectedValue = isRootCause 
                      ? this.controller.selectedPopupRootCause.value 
                      : this.controller.selectedPopupActionTaken.value;
                  if (selectedValue?.toLowerCase() == "other") {
                    return Column(
                      children: [
                        const SizedBox(height: 16),
                        CustomTextField(
                          label: "$dropdownLabel Text *",
                          controller: controller,
                          hintText: "Enter $dropdownLabel Text",
                        ),
                      ],
                    );
                  }
                  return const SizedBox.shrink();
                }),
                const SizedBox(height: 8),
                Obx(() => Wrap(
                  spacing: 8,
                  children: files
                      .map((file) => Chip(
                    label: Text(file['name'], style: const TextStyle(fontSize: 10)),
                    onDeleted: () => files.remove(file),
                  ))
                      .toList(),
                )),
                const SizedBox(height: 12),
                CustButton(
                  name: "Add",
                  size: 100,
                  sHeight: 30,
                  onSelected: (_) => onAddClick(),
                ),
                const SizedBox(height: 24),
                Obx(() => Column(
                  children: tempList.asMap().entries.map((entry) {
                    final mainValue = entry.value[isRootCause ? 'rootCause' : 'actionTaken'] ?? '';
                    final textValue = entry.value[isRootCause ? 'rootCauseText' : 'actionTakenText'] ?? '';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 12),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8F9FB),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.shade200),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                CustText.body(dropdownLabel, size: 12, fontWeightName: FontWeight.w500),
                                const SizedBox(height: 4),
                                CustText.body(mainValue, size: 13),
                                if (textValue.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  CustText.body("$dropdownLabel Text", size: 12, fontWeightName: FontWeight.w500),
                                  const SizedBox(height: 4),
                                  CustText.body(textValue, size: 13),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          GestureDetector(
                            onTap: () => tempList.removeAt(entry.key),
                            child: const Icon(TablerIcons.trash, color: Colors.red, size: 20),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                )),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16.0),
          child: CustButton(
            name: "Save",
            size: double.infinity,
            sHeight: 40,
            onSelected: (_) => onSave(),
          ),
        ),
      ],
    );
  }
}

