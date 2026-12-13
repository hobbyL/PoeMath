import 'package:flutter/material.dart';

import 'package:poemath/core/widgets/app_feedback.dart';

/// Installs the same root feedback destination used by [App].
Widget appFeedbackTestBuilder(BuildContext context, Widget? child) =>
    appFeedbackTestHost(child ?? const SizedBox.shrink());

Widget appFeedbackTestHost(Widget child) => AppFeedbackHost(child: child);
