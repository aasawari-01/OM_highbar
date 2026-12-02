

import 'package:flutter/material.dart';
import '../../constants/colors.dart';
import '../../constants/app_constants.dart';
import 'cust_text.dart';

class CustSection extends StatelessWidget {
  final String title;
  final Widget child;
  final Widget? trailing;
  final bool isVisible;
  /// Optional status chip next to the title: Completed / In Process / Pending.
  final String? status;

  /// Block taps inside the body (read-only part) while the header, with its
  /// collapse arrow, stays usable.
  final bool lockChild;

  const CustSection({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.isVisible = true,
    this.status,
    this.lockChild = false,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppConstants.sectionSpacing),
      child: Container(
        margin: const EdgeInsets.only(left:AppConstants.screenPadding,right: AppConstants.screenPadding),
        decoration: BoxDecoration(
          color: AppColors.white1,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: AppColors.black.withValues(alpha: 0.2),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.all(AppConstants.verticalPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: CustText(
                    name: title,
                    size: AppConstants.textSize,
                    fontWeightName: FontWeight.w600,
                    color: AppColors.orangeColor,
                  ),
                ),
                if (status != null) ...[
                  _chip(status!),
                  const SizedBox(width: 8),
                ],
                if (trailing != null) trailing!,
              ],
            ),
            if (isVisible) ...[
              const SizedBox(height: AppConstants.elementSpacing),
              lockChild ? AbsorbPointer(child: child) : child,
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(String s) {
    final key = s.toLowerCase().replaceAll(' ', '');
    final color = key == 'completed'
        ? AppColors.green
        : key == 'inprocess'
        ? AppColors.orangeColor
        : AppColors.textDarkSecondary;
    return Container(
      // Same shape as the status chips of the failure lists (radius 8).
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color),
      ),
      child: CustText(name: s, size: 13, color: color),
    );
  }
}



// import 'package:flutter/material.dart';
// import '../../constants/colors.dart';
// import '../../constants/app_constants.dart';
// import 'cust_text.dart';

// class CustSection extends StatelessWidget {
//   final String title;
//   final Widget child;
//   final Widget? trailing;
//   final bool isVisible;
//
//   const CustSection({
//     super.key,
//     required this.title,
//     required this.child,
//     this.trailing,
//     this.isVisible = true,
//   });
//
//   @override
//   Widget build(BuildContext context) {
//     return Padding(
//       padding: const EdgeInsets.only(bottom: AppConstants.sectionSpacing),
//       child: Container(
//         margin: const EdgeInsets.only(left:AppConstants.screenPadding,right: AppConstants.screenPadding),
//         decoration: BoxDecoration(
//           color: AppColors.white1,
//           borderRadius: BorderRadius.circular(12),
//           boxShadow: [
//             BoxShadow(
//               color: AppColors.black.withValues(alpha: 0.2),
//               blurRadius: 8,
//               offset: const Offset(0, 2),
//             ),
//           ],
//         ),
//         padding: const EdgeInsets.all(AppConstants.verticalPadding),
//         child: Column(
//           crossAxisAlignment: CrossAxisAlignment.start,
//           children: [
//             Row(
//               mainAxisAlignment: MainAxisAlignment.spaceBetween,
//               children: [
//                 Expanded(
//                   child: CustText(
//                    name: title,
//                     size: AppConstants.textSize,
//                     fontWeightName: FontWeight.w600,
//                     color: AppColors.orangeColor,
//                   ),
//                 ),
//                 if (trailing != null) trailing!,
//               ],
//             ),
//             if (isVisible) ...[
//               const SizedBox(height: AppConstants.elementSpacing),
//               child,
//             ],
//           ],
//         ),
//       ),
//     );
//   }
// }
