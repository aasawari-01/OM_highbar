import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../../constants/colors.dart';
import '../../../../utils/widgets/cust_popup.dart';

/// Yes / No confirmation in the app's own popup (CustPopup), the same one the
/// other failure screens use. [destructive] shows a red delete icon.
Future<bool> showFailureConfirm(
  String message, {
  String title = 'Confirm',
  bool destructive = false,
}) async {
  final ok = await Get.dialog<bool>(
    CustPopup(
      title: title,
      message: message,
      confirmText: 'Yes',
      cancelText: 'No',
      onConfirm: () => Get.back(result: true),
      onCancel: () => Get.back(result: false),
      showIcon: true,
      icon: destructive ? Icons.delete_outline : Icons.help_outline,
      iconColor: destructive ? AppColors.red : AppColors.orangeColor,
    ),
  );
  return ok == true;
}
