import 'package:flutter/material.dart';
import 'package:house_style/house_style.dart';

const recallAppName = 'Recall';
const recallPageWidth = 820.0;
const recallStudyWorkspaceWidth = 1280.0;

double recallPageMargin(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= HsLayout.wideFrom
    ? HsLayout.pageMarginWide
    : HsLayout.pageMargin;
