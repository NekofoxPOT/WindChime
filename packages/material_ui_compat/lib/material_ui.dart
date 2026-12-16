// HarmonyOS adapter shim: exposes the classic Flutter Material library under the
// `package:material_ui/material_ui.dart` import path.
//
// The ohos Flutter fork (3.35.x) predates the `material_ui` package split, so this
// package simply forwards every symbol from `package:flutter/material.dart`.
// ignore_for_file: invalid_export_of_internal_element

export 'package:flutter/material.dart';
