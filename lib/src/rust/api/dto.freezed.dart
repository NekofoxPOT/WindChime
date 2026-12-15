// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file
// ignore_for_file: type=lint, type=warning, deprecated_member_use, deprecated_member_use_from_same_package
// ignore_for_file: unused_element, deprecated_member_use, deprecated_member_use_from_same_package, use_function_type_syntax_for_parameters, unnecessary_const, avoid_init_to_null, invalid_override_different_default_values_named, prefer_expression_function_bodies, annotate_overrides, invalid_annotation_target, unnecessary_question_mark

part of 'dto.dart';

// **************************************************************************
// FreezedGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// dart format off
T _$identity<T>(T value) => value;
/// @nodoc
mixin _$LibraryEvent {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is LibraryEvent);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'LibraryEvent()';
}


}

/// @nodoc
class $LibraryEventCopyWith<$Res>  {
$LibraryEventCopyWith(LibraryEvent _, $Res Function(LibraryEvent) __);
}


/// Adds pattern-matching-related methods to [LibraryEvent].
extension LibraryEventPatterns on LibraryEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( LibraryEvent_ScanStarted value)?  scanStarted,TResult Function( LibraryEvent_ScanProgress value)?  scanProgress,TResult Function( LibraryEvent_ScanCompleted value)?  scanCompleted,TResult Function( LibraryEvent_ScanCancelled value)?  scanCancelled,TResult Function( LibraryEvent_LibraryUpdated value)?  libraryUpdated,required TResult orElse(),}){
final _that = this;
switch (_that) {
case LibraryEvent_ScanStarted() when scanStarted != null:
return scanStarted(_that);case LibraryEvent_ScanProgress() when scanProgress != null:
return scanProgress(_that);case LibraryEvent_ScanCompleted() when scanCompleted != null:
return scanCompleted(_that);case LibraryEvent_ScanCancelled() when scanCancelled != null:
return scanCancelled(_that);case LibraryEvent_LibraryUpdated() when libraryUpdated != null:
return libraryUpdated(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( LibraryEvent_ScanStarted value)  scanStarted,required TResult Function( LibraryEvent_ScanProgress value)  scanProgress,required TResult Function( LibraryEvent_ScanCompleted value)  scanCompleted,required TResult Function( LibraryEvent_ScanCancelled value)  scanCancelled,required TResult Function( LibraryEvent_LibraryUpdated value)  libraryUpdated,}){
final _that = this;
switch (_that) {
case LibraryEvent_ScanStarted():
return scanStarted(_that);case LibraryEvent_ScanProgress():
return scanProgress(_that);case LibraryEvent_ScanCompleted():
return scanCompleted(_that);case LibraryEvent_ScanCancelled():
return scanCancelled(_that);case LibraryEvent_LibraryUpdated():
return libraryUpdated(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( LibraryEvent_ScanStarted value)?  scanStarted,TResult? Function( LibraryEvent_ScanProgress value)?  scanProgress,TResult? Function( LibraryEvent_ScanCompleted value)?  scanCompleted,TResult? Function( LibraryEvent_ScanCancelled value)?  scanCancelled,TResult? Function( LibraryEvent_LibraryUpdated value)?  libraryUpdated,}){
final _that = this;
switch (_that) {
case LibraryEvent_ScanStarted() when scanStarted != null:
return scanStarted(_that);case LibraryEvent_ScanProgress() when scanProgress != null:
return scanProgress(_that);case LibraryEvent_ScanCompleted() when scanCompleted != null:
return scanCompleted(_that);case LibraryEvent_ScanCancelled() when scanCancelled != null:
return scanCancelled(_that);case LibraryEvent_LibraryUpdated() when libraryUpdated != null:
return libraryUpdated(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( BigInt jobId,  bool fullRescan)?  scanStarted,TResult Function( BigInt jobId,  int scanned,  int total,  String currentFile)?  scanProgress,TResult Function( BigInt jobId,  int added,  int updated,  int removed,  int skipped,  BigInt durationMs)?  scanCompleted,TResult Function( BigInt jobId)?  scanCancelled,TResult Function( List<LibraryScopeDto> changedScopes)?  libraryUpdated,required TResult orElse(),}) {final _that = this;
switch (_that) {
case LibraryEvent_ScanStarted() when scanStarted != null:
return scanStarted(_that.jobId,_that.fullRescan);case LibraryEvent_ScanProgress() when scanProgress != null:
return scanProgress(_that.jobId,_that.scanned,_that.total,_that.currentFile);case LibraryEvent_ScanCompleted() when scanCompleted != null:
return scanCompleted(_that.jobId,_that.added,_that.updated,_that.removed,_that.skipped,_that.durationMs);case LibraryEvent_ScanCancelled() when scanCancelled != null:
return scanCancelled(_that.jobId);case LibraryEvent_LibraryUpdated() when libraryUpdated != null:
return libraryUpdated(_that.changedScopes);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( BigInt jobId,  bool fullRescan)  scanStarted,required TResult Function( BigInt jobId,  int scanned,  int total,  String currentFile)  scanProgress,required TResult Function( BigInt jobId,  int added,  int updated,  int removed,  int skipped,  BigInt durationMs)  scanCompleted,required TResult Function( BigInt jobId)  scanCancelled,required TResult Function( List<LibraryScopeDto> changedScopes)  libraryUpdated,}) {final _that = this;
switch (_that) {
case LibraryEvent_ScanStarted():
return scanStarted(_that.jobId,_that.fullRescan);case LibraryEvent_ScanProgress():
return scanProgress(_that.jobId,_that.scanned,_that.total,_that.currentFile);case LibraryEvent_ScanCompleted():
return scanCompleted(_that.jobId,_that.added,_that.updated,_that.removed,_that.skipped,_that.durationMs);case LibraryEvent_ScanCancelled():
return scanCancelled(_that.jobId);case LibraryEvent_LibraryUpdated():
return libraryUpdated(_that.changedScopes);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( BigInt jobId,  bool fullRescan)?  scanStarted,TResult? Function( BigInt jobId,  int scanned,  int total,  String currentFile)?  scanProgress,TResult? Function( BigInt jobId,  int added,  int updated,  int removed,  int skipped,  BigInt durationMs)?  scanCompleted,TResult? Function( BigInt jobId)?  scanCancelled,TResult? Function( List<LibraryScopeDto> changedScopes)?  libraryUpdated,}) {final _that = this;
switch (_that) {
case LibraryEvent_ScanStarted() when scanStarted != null:
return scanStarted(_that.jobId,_that.fullRescan);case LibraryEvent_ScanProgress() when scanProgress != null:
return scanProgress(_that.jobId,_that.scanned,_that.total,_that.currentFile);case LibraryEvent_ScanCompleted() when scanCompleted != null:
return scanCompleted(_that.jobId,_that.added,_that.updated,_that.removed,_that.skipped,_that.durationMs);case LibraryEvent_ScanCancelled() when scanCancelled != null:
return scanCancelled(_that.jobId);case LibraryEvent_LibraryUpdated() when libraryUpdated != null:
return libraryUpdated(_that.changedScopes);case _:
  return null;

}
}

}

/// @nodoc


class LibraryEvent_ScanStarted extends LibraryEvent {
  const LibraryEvent_ScanStarted({required this.jobId, required this.fullRescan}): super._();
  

 final  BigInt jobId;
 final  bool fullRescan;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$LibraryEvent_ScanStartedCopyWith<LibraryEvent_ScanStarted> get copyWith => _$LibraryEvent_ScanStartedCopyWithImpl<LibraryEvent_ScanStarted>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is LibraryEvent_ScanStarted&&(identical(other.jobId, jobId) || other.jobId == jobId)&&(identical(other.fullRescan, fullRescan) || other.fullRescan == fullRescan));
}


@override
int get hashCode {
    return Object.hash(runtimeType,jobId,fullRescan);
}

@override
String toString() {
    return 'LibraryEvent.scanStarted(jobId: $jobId, fullRescan: $fullRescan)';
}


}

/// @nodoc
abstract mixin class $LibraryEvent_ScanStartedCopyWith<$Res> implements $LibraryEventCopyWith<$Res> {
  factory $LibraryEvent_ScanStartedCopyWith(LibraryEvent_ScanStarted value, $Res Function(LibraryEvent_ScanStarted) _then) = _$LibraryEvent_ScanStartedCopyWithImpl;
@useResult
$Res call({
 BigInt jobId, bool fullRescan
});




}
/// @nodoc
class _$LibraryEvent_ScanStartedCopyWithImpl<$Res>
    implements $LibraryEvent_ScanStartedCopyWith<$Res> {
  _$LibraryEvent_ScanStartedCopyWithImpl(this._self, this._then);

  final LibraryEvent_ScanStarted _self;
  final $Res Function(LibraryEvent_ScanStarted) _then;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? jobId = null,Object? fullRescan = null,}) {
  return _then(LibraryEvent_ScanStarted(
jobId: null == jobId ? _self.jobId : jobId // ignore: cast_nullable_to_non_nullable
as BigInt,fullRescan: null == fullRescan ? _self.fullRescan : fullRescan // ignore: cast_nullable_to_non_nullable
as bool,
  ));
}


}

/// @nodoc


class LibraryEvent_ScanProgress extends LibraryEvent {
  const LibraryEvent_ScanProgress({required this.jobId, required this.scanned, required this.total, required this.currentFile}): super._();
  

 final  BigInt jobId;
 final  int scanned;
 final  int total;
 final  String currentFile;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$LibraryEvent_ScanProgressCopyWith<LibraryEvent_ScanProgress> get copyWith => _$LibraryEvent_ScanProgressCopyWithImpl<LibraryEvent_ScanProgress>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is LibraryEvent_ScanProgress&&(identical(other.jobId, jobId) || other.jobId == jobId)&&(identical(other.scanned, scanned) || other.scanned == scanned)&&(identical(other.total, total) || other.total == total)&&(identical(other.currentFile, currentFile) || other.currentFile == currentFile));
}


@override
int get hashCode {
    return Object.hash(runtimeType,jobId,scanned,total,currentFile);
}

@override
String toString() {
    return 'LibraryEvent.scanProgress(jobId: $jobId, scanned: $scanned, total: $total, currentFile: $currentFile)';
}


}

/// @nodoc
abstract mixin class $LibraryEvent_ScanProgressCopyWith<$Res> implements $LibraryEventCopyWith<$Res> {
  factory $LibraryEvent_ScanProgressCopyWith(LibraryEvent_ScanProgress value, $Res Function(LibraryEvent_ScanProgress) _then) = _$LibraryEvent_ScanProgressCopyWithImpl;
@useResult
$Res call({
 BigInt jobId, int scanned, int total, String currentFile
});




}
/// @nodoc
class _$LibraryEvent_ScanProgressCopyWithImpl<$Res>
    implements $LibraryEvent_ScanProgressCopyWith<$Res> {
  _$LibraryEvent_ScanProgressCopyWithImpl(this._self, this._then);

  final LibraryEvent_ScanProgress _self;
  final $Res Function(LibraryEvent_ScanProgress) _then;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? jobId = null,Object? scanned = null,Object? total = null,Object? currentFile = null,}) {
  return _then(LibraryEvent_ScanProgress(
jobId: null == jobId ? _self.jobId : jobId // ignore: cast_nullable_to_non_nullable
as BigInt,scanned: null == scanned ? _self.scanned : scanned // ignore: cast_nullable_to_non_nullable
as int,total: null == total ? _self.total : total // ignore: cast_nullable_to_non_nullable
as int,currentFile: null == currentFile ? _self.currentFile : currentFile // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class LibraryEvent_ScanCompleted extends LibraryEvent {
  const LibraryEvent_ScanCompleted({required this.jobId, required this.added, required this.updated, required this.removed, required this.skipped, required this.durationMs}): super._();
  

 final  BigInt jobId;
 final  int added;
 final  int updated;
 final  int removed;
 final  int skipped;
 final  BigInt durationMs;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$LibraryEvent_ScanCompletedCopyWith<LibraryEvent_ScanCompleted> get copyWith => _$LibraryEvent_ScanCompletedCopyWithImpl<LibraryEvent_ScanCompleted>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is LibraryEvent_ScanCompleted&&(identical(other.jobId, jobId) || other.jobId == jobId)&&(identical(other.added, added) || other.added == added)&&(identical(other.updated, updated) || other.updated == updated)&&(identical(other.removed, removed) || other.removed == removed)&&(identical(other.skipped, skipped) || other.skipped == skipped)&&(identical(other.durationMs, durationMs) || other.durationMs == durationMs));
}


@override
int get hashCode {
    return Object.hash(runtimeType,jobId,added,updated,removed,skipped,durationMs);
}

@override
String toString() {
    return 'LibraryEvent.scanCompleted(jobId: $jobId, added: $added, updated: $updated, removed: $removed, skipped: $skipped, durationMs: $durationMs)';
}


}

/// @nodoc
abstract mixin class $LibraryEvent_ScanCompletedCopyWith<$Res> implements $LibraryEventCopyWith<$Res> {
  factory $LibraryEvent_ScanCompletedCopyWith(LibraryEvent_ScanCompleted value, $Res Function(LibraryEvent_ScanCompleted) _then) = _$LibraryEvent_ScanCompletedCopyWithImpl;
@useResult
$Res call({
 BigInt jobId, int added, int updated, int removed, int skipped, BigInt durationMs
});




}
/// @nodoc
class _$LibraryEvent_ScanCompletedCopyWithImpl<$Res>
    implements $LibraryEvent_ScanCompletedCopyWith<$Res> {
  _$LibraryEvent_ScanCompletedCopyWithImpl(this._self, this._then);

  final LibraryEvent_ScanCompleted _self;
  final $Res Function(LibraryEvent_ScanCompleted) _then;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? jobId = null,Object? added = null,Object? updated = null,Object? removed = null,Object? skipped = null,Object? durationMs = null,}) {
  return _then(LibraryEvent_ScanCompleted(
jobId: null == jobId ? _self.jobId : jobId // ignore: cast_nullable_to_non_nullable
as BigInt,added: null == added ? _self.added : added // ignore: cast_nullable_to_non_nullable
as int,updated: null == updated ? _self.updated : updated // ignore: cast_nullable_to_non_nullable
as int,removed: null == removed ? _self.removed : removed // ignore: cast_nullable_to_non_nullable
as int,skipped: null == skipped ? _self.skipped : skipped // ignore: cast_nullable_to_non_nullable
as int,durationMs: null == durationMs ? _self.durationMs : durationMs // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class LibraryEvent_ScanCancelled extends LibraryEvent {
  const LibraryEvent_ScanCancelled({required this.jobId}): super._();
  

 final  BigInt jobId;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$LibraryEvent_ScanCancelledCopyWith<LibraryEvent_ScanCancelled> get copyWith => _$LibraryEvent_ScanCancelledCopyWithImpl<LibraryEvent_ScanCancelled>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is LibraryEvent_ScanCancelled&&(identical(other.jobId, jobId) || other.jobId == jobId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,jobId);
}

@override
String toString() {
    return 'LibraryEvent.scanCancelled(jobId: $jobId)';
}


}

/// @nodoc
abstract mixin class $LibraryEvent_ScanCancelledCopyWith<$Res> implements $LibraryEventCopyWith<$Res> {
  factory $LibraryEvent_ScanCancelledCopyWith(LibraryEvent_ScanCancelled value, $Res Function(LibraryEvent_ScanCancelled) _then) = _$LibraryEvent_ScanCancelledCopyWithImpl;
@useResult
$Res call({
 BigInt jobId
});




}
/// @nodoc
class _$LibraryEvent_ScanCancelledCopyWithImpl<$Res>
    implements $LibraryEvent_ScanCancelledCopyWith<$Res> {
  _$LibraryEvent_ScanCancelledCopyWithImpl(this._self, this._then);

  final LibraryEvent_ScanCancelled _self;
  final $Res Function(LibraryEvent_ScanCancelled) _then;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? jobId = null,}) {
  return _then(LibraryEvent_ScanCancelled(
jobId: null == jobId ? _self.jobId : jobId // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class LibraryEvent_LibraryUpdated extends LibraryEvent {
  const LibraryEvent_LibraryUpdated({required  List<LibraryScopeDto> changedScopes}): _changedScopes = changedScopes,super._();
  

 final  List<LibraryScopeDto> _changedScopes;
 List<LibraryScopeDto> get changedScopes {
  if (_changedScopes is EqualUnmodifiableListView) return _changedScopes;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_changedScopes);
}


/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$LibraryEvent_LibraryUpdatedCopyWith<LibraryEvent_LibraryUpdated> get copyWith => _$LibraryEvent_LibraryUpdatedCopyWithImpl<LibraryEvent_LibraryUpdated>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is LibraryEvent_LibraryUpdated&&const DeepCollectionEquality().equals(other.changedScopes, _changedScopes));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_changedScopes));
}

@override
String toString() {
    return 'LibraryEvent.libraryUpdated(changedScopes: $changedScopes)';
}


}

/// @nodoc
abstract mixin class $LibraryEvent_LibraryUpdatedCopyWith<$Res> implements $LibraryEventCopyWith<$Res> {
  factory $LibraryEvent_LibraryUpdatedCopyWith(LibraryEvent_LibraryUpdated value, $Res Function(LibraryEvent_LibraryUpdated) _then) = _$LibraryEvent_LibraryUpdatedCopyWithImpl;
@useResult
$Res call({
 List<LibraryScopeDto> changedScopes
});




}
/// @nodoc
class _$LibraryEvent_LibraryUpdatedCopyWithImpl<$Res>
    implements $LibraryEvent_LibraryUpdatedCopyWith<$Res> {
  _$LibraryEvent_LibraryUpdatedCopyWithImpl(this._self, this._then);

  final LibraryEvent_LibraryUpdated _self;
  final $Res Function(LibraryEvent_LibraryUpdated) _then;

/// Create a copy of LibraryEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? changedScopes = null,}) {
  return _then(LibraryEvent_LibraryUpdated(
changedScopes: null == changedScopes ? _self._changedScopes : changedScopes // ignore: cast_nullable_to_non_nullable
as List<LibraryScopeDto>,
  ));
}


}

/// @nodoc
mixin _$QueueEvent {

 BigInt get generationId;
/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$QueueEventCopyWith<QueueEvent> get copyWith => _$QueueEventCopyWithImpl<QueueEvent>(this as QueueEvent, _$identity);



@override
bool operator ==(Object other) {
  final _this = this as QueueEvent;
  return identical(this, other) || (other.runtimeType == runtimeType&&other is QueueEvent&&(identical(other.generationId, _this.generationId) || other.generationId == _this.generationId));
}


@override
int get hashCode {
  final _this = this as QueueEvent;
  return Object.hash(runtimeType,_this.generationId);
}

@override
String toString() {
  final _this = this as QueueEvent;
  return 'QueueEvent(generationId: ${_this.generationId})';
}


}

/// @nodoc
abstract mixin class $QueueEventCopyWith<$Res>  {
  factory $QueueEventCopyWith(QueueEvent value, $Res Function(QueueEvent) _then) = _$QueueEventCopyWithImpl;
@useResult
$Res call({
 BigInt generationId
});




}
/// @nodoc
class _$QueueEventCopyWithImpl<$Res>
    implements $QueueEventCopyWith<$Res> {
  _$QueueEventCopyWithImpl(this._self, this._then);

  final QueueEvent _self;
  final $Res Function(QueueEvent) _then;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') @override $Res call({Object? generationId = null,}) {
  return _then(_self.copyWith(
generationId: null == generationId ? _self.generationId : generationId // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}

}


/// Adds pattern-matching-related methods to [QueueEvent].
extension QueueEventPatterns on QueueEvent {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( QueueEvent_Snapshot value)?  snapshot,TResult Function( QueueEvent_Reordered value)?  reordered,TResult Function( QueueEvent_Removed value)?  removed,TResult Function( QueueEvent_Cleared value)?  cleared,required TResult orElse(),}){
final _that = this;
switch (_that) {
case QueueEvent_Snapshot() when snapshot != null:
return snapshot(_that);case QueueEvent_Reordered() when reordered != null:
return reordered(_that);case QueueEvent_Removed() when removed != null:
return removed(_that);case QueueEvent_Cleared() when cleared != null:
return cleared(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( QueueEvent_Snapshot value)  snapshot,required TResult Function( QueueEvent_Reordered value)  reordered,required TResult Function( QueueEvent_Removed value)  removed,required TResult Function( QueueEvent_Cleared value)  cleared,}){
final _that = this;
switch (_that) {
case QueueEvent_Snapshot():
return snapshot(_that);case QueueEvent_Reordered():
return reordered(_that);case QueueEvent_Removed():
return removed(_that);case QueueEvent_Cleared():
return cleared(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( QueueEvent_Snapshot value)?  snapshot,TResult? Function( QueueEvent_Reordered value)?  reordered,TResult? Function( QueueEvent_Removed value)?  removed,TResult? Function( QueueEvent_Cleared value)?  cleared,}){
final _that = this;
switch (_that) {
case QueueEvent_Snapshot() when snapshot != null:
return snapshot(_that);case QueueEvent_Reordered() when reordered != null:
return reordered(_that);case QueueEvent_Removed() when removed != null:
return removed(_that);case QueueEvent_Cleared() when cleared != null:
return cleared(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function( List<QueueItemDto> items,  int totalCount,  int? currentIndex,  BigInt generationId)?  snapshot,TResult Function( int fromIndex,  int toIndex,  int? currentIndex,  BigInt generationId)?  reordered,TResult Function( int index,  int? currentIndex,  BigInt generationId)?  removed,TResult Function( BigInt generationId)?  cleared,required TResult orElse(),}) {final _that = this;
switch (_that) {
case QueueEvent_Snapshot() when snapshot != null:
return snapshot(_that.items,_that.totalCount,_that.currentIndex,_that.generationId);case QueueEvent_Reordered() when reordered != null:
return reordered(_that.fromIndex,_that.toIndex,_that.currentIndex,_that.generationId);case QueueEvent_Removed() when removed != null:
return removed(_that.index,_that.currentIndex,_that.generationId);case QueueEvent_Cleared() when cleared != null:
return cleared(_that.generationId);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function( List<QueueItemDto> items,  int totalCount,  int? currentIndex,  BigInt generationId)  snapshot,required TResult Function( int fromIndex,  int toIndex,  int? currentIndex,  BigInt generationId)  reordered,required TResult Function( int index,  int? currentIndex,  BigInt generationId)  removed,required TResult Function( BigInt generationId)  cleared,}) {final _that = this;
switch (_that) {
case QueueEvent_Snapshot():
return snapshot(_that.items,_that.totalCount,_that.currentIndex,_that.generationId);case QueueEvent_Reordered():
return reordered(_that.fromIndex,_that.toIndex,_that.currentIndex,_that.generationId);case QueueEvent_Removed():
return removed(_that.index,_that.currentIndex,_that.generationId);case QueueEvent_Cleared():
return cleared(_that.generationId);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function( List<QueueItemDto> items,  int totalCount,  int? currentIndex,  BigInt generationId)?  snapshot,TResult? Function( int fromIndex,  int toIndex,  int? currentIndex,  BigInt generationId)?  reordered,TResult? Function( int index,  int? currentIndex,  BigInt generationId)?  removed,TResult? Function( BigInt generationId)?  cleared,}) {final _that = this;
switch (_that) {
case QueueEvent_Snapshot() when snapshot != null:
return snapshot(_that.items,_that.totalCount,_that.currentIndex,_that.generationId);case QueueEvent_Reordered() when reordered != null:
return reordered(_that.fromIndex,_that.toIndex,_that.currentIndex,_that.generationId);case QueueEvent_Removed() when removed != null:
return removed(_that.index,_that.currentIndex,_that.generationId);case QueueEvent_Cleared() when cleared != null:
return cleared(_that.generationId);case _:
  return null;

}
}

}

/// @nodoc


class QueueEvent_Snapshot extends QueueEvent {
  const QueueEvent_Snapshot({required  List<QueueItemDto> items, required this.totalCount, this.currentIndex, required this.generationId}): _items = items,super._();
  

/// Full item list when queue size <= inline threshold; empty when virtualized via `query_queue_page`.
 final  List<QueueItemDto> _items;
/// Full item list when queue size <= inline threshold; empty when virtualized via `query_queue_page`.
 List<QueueItemDto> get items {
  if (_items is EqualUnmodifiableListView) return _items;
  // ignore: implicit_dynamic_type
  return EqualUnmodifiableListView(_items);
}

/// True total queue length (never truncated; supports 1k / 10k / 1M+ tracks).
 final  int totalCount;
 final  int? currentIndex;
@override final  BigInt generationId;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$QueueEvent_SnapshotCopyWith<QueueEvent_Snapshot> get copyWith => _$QueueEvent_SnapshotCopyWithImpl<QueueEvent_Snapshot>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is QueueEvent_Snapshot&&const DeepCollectionEquality().equals(other.items, _items)&&(identical(other.totalCount, totalCount) || other.totalCount == totalCount)&&(identical(other.currentIndex, currentIndex) || other.currentIndex == currentIndex)&&(identical(other.generationId, generationId) || other.generationId == generationId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,const DeepCollectionEquality().hash(_items),totalCount,currentIndex,generationId);
}

@override
String toString() {
    return 'QueueEvent.snapshot(items: $items, totalCount: $totalCount, currentIndex: $currentIndex, generationId: $generationId)';
}


}

/// @nodoc
abstract mixin class $QueueEvent_SnapshotCopyWith<$Res> implements $QueueEventCopyWith<$Res> {
  factory $QueueEvent_SnapshotCopyWith(QueueEvent_Snapshot value, $Res Function(QueueEvent_Snapshot) _then) = _$QueueEvent_SnapshotCopyWithImpl;
@override @useResult
$Res call({
 List<QueueItemDto> items, int totalCount, int? currentIndex, BigInt generationId
});




}
/// @nodoc
class _$QueueEvent_SnapshotCopyWithImpl<$Res>
    implements $QueueEvent_SnapshotCopyWith<$Res> {
  _$QueueEvent_SnapshotCopyWithImpl(this._self, this._then);

  final QueueEvent_Snapshot _self;
  final $Res Function(QueueEvent_Snapshot) _then;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? items = null,Object? totalCount = null,Object? currentIndex = freezed,Object? generationId = null,}) {
  return _then(QueueEvent_Snapshot(
items: null == items ? _self._items : items // ignore: cast_nullable_to_non_nullable
as List<QueueItemDto>,totalCount: null == totalCount ? _self.totalCount : totalCount // ignore: cast_nullable_to_non_nullable
as int,currentIndex: freezed == currentIndex ? _self.currentIndex : currentIndex // ignore: cast_nullable_to_non_nullable
as int?,generationId: null == generationId ? _self.generationId : generationId // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class QueueEvent_Reordered extends QueueEvent {
  const QueueEvent_Reordered({required this.fromIndex, required this.toIndex, this.currentIndex, required this.generationId}): super._();
  

 final  int fromIndex;
 final  int toIndex;
 final  int? currentIndex;
@override final  BigInt generationId;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$QueueEvent_ReorderedCopyWith<QueueEvent_Reordered> get copyWith => _$QueueEvent_ReorderedCopyWithImpl<QueueEvent_Reordered>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is QueueEvent_Reordered&&(identical(other.fromIndex, fromIndex) || other.fromIndex == fromIndex)&&(identical(other.toIndex, toIndex) || other.toIndex == toIndex)&&(identical(other.currentIndex, currentIndex) || other.currentIndex == currentIndex)&&(identical(other.generationId, generationId) || other.generationId == generationId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,fromIndex,toIndex,currentIndex,generationId);
}

@override
String toString() {
    return 'QueueEvent.reordered(fromIndex: $fromIndex, toIndex: $toIndex, currentIndex: $currentIndex, generationId: $generationId)';
}


}

/// @nodoc
abstract mixin class $QueueEvent_ReorderedCopyWith<$Res> implements $QueueEventCopyWith<$Res> {
  factory $QueueEvent_ReorderedCopyWith(QueueEvent_Reordered value, $Res Function(QueueEvent_Reordered) _then) = _$QueueEvent_ReorderedCopyWithImpl;
@override @useResult
$Res call({
 int fromIndex, int toIndex, int? currentIndex, BigInt generationId
});




}
/// @nodoc
class _$QueueEvent_ReorderedCopyWithImpl<$Res>
    implements $QueueEvent_ReorderedCopyWith<$Res> {
  _$QueueEvent_ReorderedCopyWithImpl(this._self, this._then);

  final QueueEvent_Reordered _self;
  final $Res Function(QueueEvent_Reordered) _then;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? fromIndex = null,Object? toIndex = null,Object? currentIndex = freezed,Object? generationId = null,}) {
  return _then(QueueEvent_Reordered(
fromIndex: null == fromIndex ? _self.fromIndex : fromIndex // ignore: cast_nullable_to_non_nullable
as int,toIndex: null == toIndex ? _self.toIndex : toIndex // ignore: cast_nullable_to_non_nullable
as int,currentIndex: freezed == currentIndex ? _self.currentIndex : currentIndex // ignore: cast_nullable_to_non_nullable
as int?,generationId: null == generationId ? _self.generationId : generationId // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class QueueEvent_Removed extends QueueEvent {
  const QueueEvent_Removed({required this.index, this.currentIndex, required this.generationId}): super._();
  

 final  int index;
 final  int? currentIndex;
@override final  BigInt generationId;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$QueueEvent_RemovedCopyWith<QueueEvent_Removed> get copyWith => _$QueueEvent_RemovedCopyWithImpl<QueueEvent_Removed>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is QueueEvent_Removed&&(identical(other.index, index) || other.index == index)&&(identical(other.currentIndex, currentIndex) || other.currentIndex == currentIndex)&&(identical(other.generationId, generationId) || other.generationId == generationId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,index,currentIndex,generationId);
}

@override
String toString() {
    return 'QueueEvent.removed(index: $index, currentIndex: $currentIndex, generationId: $generationId)';
}


}

/// @nodoc
abstract mixin class $QueueEvent_RemovedCopyWith<$Res> implements $QueueEventCopyWith<$Res> {
  factory $QueueEvent_RemovedCopyWith(QueueEvent_Removed value, $Res Function(QueueEvent_Removed) _then) = _$QueueEvent_RemovedCopyWithImpl;
@override @useResult
$Res call({
 int index, int? currentIndex, BigInt generationId
});




}
/// @nodoc
class _$QueueEvent_RemovedCopyWithImpl<$Res>
    implements $QueueEvent_RemovedCopyWith<$Res> {
  _$QueueEvent_RemovedCopyWithImpl(this._self, this._then);

  final QueueEvent_Removed _self;
  final $Res Function(QueueEvent_Removed) _then;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? index = null,Object? currentIndex = freezed,Object? generationId = null,}) {
  return _then(QueueEvent_Removed(
index: null == index ? _self.index : index // ignore: cast_nullable_to_non_nullable
as int,currentIndex: freezed == currentIndex ? _self.currentIndex : currentIndex // ignore: cast_nullable_to_non_nullable
as int?,generationId: null == generationId ? _self.generationId : generationId // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc


class QueueEvent_Cleared extends QueueEvent {
  const QueueEvent_Cleared({required this.generationId}): super._();
  

@override final  BigInt generationId;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$QueueEvent_ClearedCopyWith<QueueEvent_Cleared> get copyWith => _$QueueEvent_ClearedCopyWithImpl<QueueEvent_Cleared>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is QueueEvent_Cleared&&(identical(other.generationId, generationId) || other.generationId == generationId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,generationId);
}

@override
String toString() {
    return 'QueueEvent.cleared(generationId: $generationId)';
}


}

/// @nodoc
abstract mixin class $QueueEvent_ClearedCopyWith<$Res> implements $QueueEventCopyWith<$Res> {
  factory $QueueEvent_ClearedCopyWith(QueueEvent_Cleared value, $Res Function(QueueEvent_Cleared) _then) = _$QueueEvent_ClearedCopyWithImpl;
@override @useResult
$Res call({
 BigInt generationId
});




}
/// @nodoc
class _$QueueEvent_ClearedCopyWithImpl<$Res>
    implements $QueueEvent_ClearedCopyWith<$Res> {
  _$QueueEvent_ClearedCopyWithImpl(this._self, this._then);

  final QueueEvent_Cleared _self;
  final $Res Function(QueueEvent_Cleared) _then;

/// Create a copy of QueueEvent
/// with the given fields replaced by the non-null parameter values.
@override @pragma('vm:prefer-inline') $Res call({Object? generationId = null,}) {
  return _then(QueueEvent_Cleared(
generationId: null == generationId ? _self.generationId : generationId // ignore: cast_nullable_to_non_nullable
as BigInt,
  ));
}


}

/// @nodoc
mixin _$TrackFilterDto {





@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TrackFilterDto()';
}


}

/// @nodoc
class $TrackFilterDtoCopyWith<$Res>  {
$TrackFilterDtoCopyWith(TrackFilterDto _, $Res Function(TrackFilterDto) __);
}


/// Adds pattern-matching-related methods to [TrackFilterDto].
extension TrackFilterDtoPatterns on TrackFilterDto {
/// A variant of `map` that fallback to returning `orElse`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeMap<TResult extends Object?>({TResult Function( TrackFilterDto_All value)?  all,TResult Function( TrackFilterDto_Favorites value)?  favorites,TResult Function( TrackFilterDto_HiRes value)?  hiRes,TResult Function( TrackFilterDto_Dsd value)?  dsd,TResult Function( TrackFilterDto_External value)?  external_,TResult Function( TrackFilterDto_ByArtist value)?  byArtist,TResult Function( TrackFilterDto_ByAlbum value)?  byAlbum,TResult Function( TrackFilterDto_ByAlbumArtist value)?  byAlbumArtist,TResult Function( TrackFilterDto_ByGenre value)?  byGenre,TResult Function( TrackFilterDto_ByPlaylist value)?  byPlaylist,TResult Function( TrackFilterDto_ByFolder value)?  byFolder,required TResult orElse(),}){
final _that = this;
switch (_that) {
case TrackFilterDto_All() when all != null:
return all(_that);case TrackFilterDto_Favorites() when favorites != null:
return favorites(_that);case TrackFilterDto_HiRes() when hiRes != null:
return hiRes(_that);case TrackFilterDto_Dsd() when dsd != null:
return dsd(_that);case TrackFilterDto_External() when external_ != null:
return external_(_that);case TrackFilterDto_ByArtist() when byArtist != null:
return byArtist(_that);case TrackFilterDto_ByAlbum() when byAlbum != null:
return byAlbum(_that);case TrackFilterDto_ByAlbumArtist() when byAlbumArtist != null:
return byAlbumArtist(_that);case TrackFilterDto_ByGenre() when byGenre != null:
return byGenre(_that);case TrackFilterDto_ByPlaylist() when byPlaylist != null:
return byPlaylist(_that);case TrackFilterDto_ByFolder() when byFolder != null:
return byFolder(_that);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// Callbacks receives the raw object, upcasted.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case final Subclass2 value:
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult map<TResult extends Object?>({required TResult Function( TrackFilterDto_All value)  all,required TResult Function( TrackFilterDto_Favorites value)  favorites,required TResult Function( TrackFilterDto_HiRes value)  hiRes,required TResult Function( TrackFilterDto_Dsd value)  dsd,required TResult Function( TrackFilterDto_External value)  external_,required TResult Function( TrackFilterDto_ByArtist value)  byArtist,required TResult Function( TrackFilterDto_ByAlbum value)  byAlbum,required TResult Function( TrackFilterDto_ByAlbumArtist value)  byAlbumArtist,required TResult Function( TrackFilterDto_ByGenre value)  byGenre,required TResult Function( TrackFilterDto_ByPlaylist value)  byPlaylist,required TResult Function( TrackFilterDto_ByFolder value)  byFolder,}){
final _that = this;
switch (_that) {
case TrackFilterDto_All():
return all(_that);case TrackFilterDto_Favorites():
return favorites(_that);case TrackFilterDto_HiRes():
return hiRes(_that);case TrackFilterDto_Dsd():
return dsd(_that);case TrackFilterDto_External():
return external_(_that);case TrackFilterDto_ByArtist():
return byArtist(_that);case TrackFilterDto_ByAlbum():
return byAlbum(_that);case TrackFilterDto_ByAlbumArtist():
return byAlbumArtist(_that);case TrackFilterDto_ByGenre():
return byGenre(_that);case TrackFilterDto_ByPlaylist():
return byPlaylist(_that);case TrackFilterDto_ByFolder():
return byFolder(_that);}
}
/// A variant of `map` that fallback to returning `null`.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case final Subclass value:
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? mapOrNull<TResult extends Object?>({TResult? Function( TrackFilterDto_All value)?  all,TResult? Function( TrackFilterDto_Favorites value)?  favorites,TResult? Function( TrackFilterDto_HiRes value)?  hiRes,TResult? Function( TrackFilterDto_Dsd value)?  dsd,TResult? Function( TrackFilterDto_External value)?  external_,TResult? Function( TrackFilterDto_ByArtist value)?  byArtist,TResult? Function( TrackFilterDto_ByAlbum value)?  byAlbum,TResult? Function( TrackFilterDto_ByAlbumArtist value)?  byAlbumArtist,TResult? Function( TrackFilterDto_ByGenre value)?  byGenre,TResult? Function( TrackFilterDto_ByPlaylist value)?  byPlaylist,TResult? Function( TrackFilterDto_ByFolder value)?  byFolder,}){
final _that = this;
switch (_that) {
case TrackFilterDto_All() when all != null:
return all(_that);case TrackFilterDto_Favorites() when favorites != null:
return favorites(_that);case TrackFilterDto_HiRes() when hiRes != null:
return hiRes(_that);case TrackFilterDto_Dsd() when dsd != null:
return dsd(_that);case TrackFilterDto_External() when external_ != null:
return external_(_that);case TrackFilterDto_ByArtist() when byArtist != null:
return byArtist(_that);case TrackFilterDto_ByAlbum() when byAlbum != null:
return byAlbum(_that);case TrackFilterDto_ByAlbumArtist() when byAlbumArtist != null:
return byAlbumArtist(_that);case TrackFilterDto_ByGenre() when byGenre != null:
return byGenre(_that);case TrackFilterDto_ByPlaylist() when byPlaylist != null:
return byPlaylist(_that);case TrackFilterDto_ByFolder() when byFolder != null:
return byFolder(_that);case _:
  return null;

}
}
/// A variant of `when` that fallback to an `orElse` callback.
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return orElse();
/// }
/// ```

@optionalTypeArgs TResult maybeWhen<TResult extends Object?>({TResult Function()?  all,TResult Function()?  favorites,TResult Function()?  hiRes,TResult Function()?  dsd,TResult Function()?  external_,TResult Function( PlatformInt64 artistId)?  byArtist,TResult Function( String albumName)?  byAlbum,TResult Function( String albumArtist)?  byAlbumArtist,TResult Function( String genre)?  byGenre,TResult Function( PlatformInt64 playlistId)?  byPlaylist,TResult Function( String dirPath)?  byFolder,required TResult orElse(),}) {final _that = this;
switch (_that) {
case TrackFilterDto_All() when all != null:
return all();case TrackFilterDto_Favorites() when favorites != null:
return favorites();case TrackFilterDto_HiRes() when hiRes != null:
return hiRes();case TrackFilterDto_Dsd() when dsd != null:
return dsd();case TrackFilterDto_External() when external_ != null:
return external_();case TrackFilterDto_ByArtist() when byArtist != null:
return byArtist(_that.artistId);case TrackFilterDto_ByAlbum() when byAlbum != null:
return byAlbum(_that.albumName);case TrackFilterDto_ByAlbumArtist() when byAlbumArtist != null:
return byAlbumArtist(_that.albumArtist);case TrackFilterDto_ByGenre() when byGenre != null:
return byGenre(_that.genre);case TrackFilterDto_ByPlaylist() when byPlaylist != null:
return byPlaylist(_that.playlistId);case TrackFilterDto_ByFolder() when byFolder != null:
return byFolder(_that.dirPath);case _:
  return orElse();

}
}
/// A `switch`-like method, using callbacks.
///
/// As opposed to `map`, this offers destructuring.
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case Subclass2(:final field2):
///     return ...;
/// }
/// ```

@optionalTypeArgs TResult when<TResult extends Object?>({required TResult Function()  all,required TResult Function()  favorites,required TResult Function()  hiRes,required TResult Function()  dsd,required TResult Function()  external_,required TResult Function( PlatformInt64 artistId)  byArtist,required TResult Function( String albumName)  byAlbum,required TResult Function( String albumArtist)  byAlbumArtist,required TResult Function( String genre)  byGenre,required TResult Function( PlatformInt64 playlistId)  byPlaylist,required TResult Function( String dirPath)  byFolder,}) {final _that = this;
switch (_that) {
case TrackFilterDto_All():
return all();case TrackFilterDto_Favorites():
return favorites();case TrackFilterDto_HiRes():
return hiRes();case TrackFilterDto_Dsd():
return dsd();case TrackFilterDto_External():
return external_();case TrackFilterDto_ByArtist():
return byArtist(_that.artistId);case TrackFilterDto_ByAlbum():
return byAlbum(_that.albumName);case TrackFilterDto_ByAlbumArtist():
return byAlbumArtist(_that.albumArtist);case TrackFilterDto_ByGenre():
return byGenre(_that.genre);case TrackFilterDto_ByPlaylist():
return byPlaylist(_that.playlistId);case TrackFilterDto_ByFolder():
return byFolder(_that.dirPath);}
}
/// A variant of `when` that fallback to returning `null`
///
/// It is equivalent to doing:
/// ```dart
/// switch (sealedClass) {
///   case Subclass(:final field):
///     return ...;
///   case _:
///     return null;
/// }
/// ```

@optionalTypeArgs TResult? whenOrNull<TResult extends Object?>({TResult? Function()?  all,TResult? Function()?  favorites,TResult? Function()?  hiRes,TResult? Function()?  dsd,TResult? Function()?  external_,TResult? Function( PlatformInt64 artistId)?  byArtist,TResult? Function( String albumName)?  byAlbum,TResult? Function( String albumArtist)?  byAlbumArtist,TResult? Function( String genre)?  byGenre,TResult? Function( PlatformInt64 playlistId)?  byPlaylist,TResult? Function( String dirPath)?  byFolder,}) {final _that = this;
switch (_that) {
case TrackFilterDto_All() when all != null:
return all();case TrackFilterDto_Favorites() when favorites != null:
return favorites();case TrackFilterDto_HiRes() when hiRes != null:
return hiRes();case TrackFilterDto_Dsd() when dsd != null:
return dsd();case TrackFilterDto_External() when external_ != null:
return external_();case TrackFilterDto_ByArtist() when byArtist != null:
return byArtist(_that.artistId);case TrackFilterDto_ByAlbum() when byAlbum != null:
return byAlbum(_that.albumName);case TrackFilterDto_ByAlbumArtist() when byAlbumArtist != null:
return byAlbumArtist(_that.albumArtist);case TrackFilterDto_ByGenre() when byGenre != null:
return byGenre(_that.genre);case TrackFilterDto_ByPlaylist() when byPlaylist != null:
return byPlaylist(_that.playlistId);case TrackFilterDto_ByFolder() when byFolder != null:
return byFolder(_that.dirPath);case _:
  return null;

}
}

}

/// @nodoc


class TrackFilterDto_All extends TrackFilterDto {
  const TrackFilterDto_All(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_All);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TrackFilterDto.all()';
}


}




/// @nodoc


class TrackFilterDto_Favorites extends TrackFilterDto {
  const TrackFilterDto_Favorites(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_Favorites);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TrackFilterDto.favorites()';
}


}




/// @nodoc


class TrackFilterDto_HiRes extends TrackFilterDto {
  const TrackFilterDto_HiRes(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_HiRes);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TrackFilterDto.hiRes()';
}


}




/// @nodoc


class TrackFilterDto_Dsd extends TrackFilterDto {
  const TrackFilterDto_Dsd(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_Dsd);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TrackFilterDto.dsd()';
}


}




/// @nodoc


class TrackFilterDto_External extends TrackFilterDto {
  const TrackFilterDto_External(): super._();
  






@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_External);
}


@override
int get hashCode => runtimeType.hashCode;

@override
String toString() {
    return 'TrackFilterDto.external_()';
}


}




/// @nodoc


class TrackFilterDto_ByArtist extends TrackFilterDto {
  const TrackFilterDto_ByArtist({required this.artistId}): super._();
  

 final  PlatformInt64 artistId;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TrackFilterDto_ByArtistCopyWith<TrackFilterDto_ByArtist> get copyWith => _$TrackFilterDto_ByArtistCopyWithImpl<TrackFilterDto_ByArtist>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_ByArtist&&(identical(other.artistId, artistId) || other.artistId == artistId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,artistId);
}

@override
String toString() {
    return 'TrackFilterDto.byArtist(artistId: $artistId)';
}


}

/// @nodoc
abstract mixin class $TrackFilterDto_ByArtistCopyWith<$Res> implements $TrackFilterDtoCopyWith<$Res> {
  factory $TrackFilterDto_ByArtistCopyWith(TrackFilterDto_ByArtist value, $Res Function(TrackFilterDto_ByArtist) _then) = _$TrackFilterDto_ByArtistCopyWithImpl;
@useResult
$Res call({
 PlatformInt64 artistId
});




}
/// @nodoc
class _$TrackFilterDto_ByArtistCopyWithImpl<$Res>
    implements $TrackFilterDto_ByArtistCopyWith<$Res> {
  _$TrackFilterDto_ByArtistCopyWithImpl(this._self, this._then);

  final TrackFilterDto_ByArtist _self;
  final $Res Function(TrackFilterDto_ByArtist) _then;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? artistId = null,}) {
  return _then(TrackFilterDto_ByArtist(
artistId: null == artistId ? _self.artistId : artistId // ignore: cast_nullable_to_non_nullable
as PlatformInt64,
  ));
}


}

/// @nodoc


class TrackFilterDto_ByAlbum extends TrackFilterDto {
  const TrackFilterDto_ByAlbum({required this.albumName}): super._();
  

 final  String albumName;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TrackFilterDto_ByAlbumCopyWith<TrackFilterDto_ByAlbum> get copyWith => _$TrackFilterDto_ByAlbumCopyWithImpl<TrackFilterDto_ByAlbum>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_ByAlbum&&(identical(other.albumName, albumName) || other.albumName == albumName));
}


@override
int get hashCode {
    return Object.hash(runtimeType,albumName);
}

@override
String toString() {
    return 'TrackFilterDto.byAlbum(albumName: $albumName)';
}


}

/// @nodoc
abstract mixin class $TrackFilterDto_ByAlbumCopyWith<$Res> implements $TrackFilterDtoCopyWith<$Res> {
  factory $TrackFilterDto_ByAlbumCopyWith(TrackFilterDto_ByAlbum value, $Res Function(TrackFilterDto_ByAlbum) _then) = _$TrackFilterDto_ByAlbumCopyWithImpl;
@useResult
$Res call({
 String albumName
});




}
/// @nodoc
class _$TrackFilterDto_ByAlbumCopyWithImpl<$Res>
    implements $TrackFilterDto_ByAlbumCopyWith<$Res> {
  _$TrackFilterDto_ByAlbumCopyWithImpl(this._self, this._then);

  final TrackFilterDto_ByAlbum _self;
  final $Res Function(TrackFilterDto_ByAlbum) _then;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? albumName = null,}) {
  return _then(TrackFilterDto_ByAlbum(
albumName: null == albumName ? _self.albumName : albumName // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TrackFilterDto_ByAlbumArtist extends TrackFilterDto {
  const TrackFilterDto_ByAlbumArtist({required this.albumArtist}): super._();
  

 final  String albumArtist;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TrackFilterDto_ByAlbumArtistCopyWith<TrackFilterDto_ByAlbumArtist> get copyWith => _$TrackFilterDto_ByAlbumArtistCopyWithImpl<TrackFilterDto_ByAlbumArtist>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_ByAlbumArtist&&(identical(other.albumArtist, albumArtist) || other.albumArtist == albumArtist));
}


@override
int get hashCode {
    return Object.hash(runtimeType,albumArtist);
}

@override
String toString() {
    return 'TrackFilterDto.byAlbumArtist(albumArtist: $albumArtist)';
}


}

/// @nodoc
abstract mixin class $TrackFilterDto_ByAlbumArtistCopyWith<$Res> implements $TrackFilterDtoCopyWith<$Res> {
  factory $TrackFilterDto_ByAlbumArtistCopyWith(TrackFilterDto_ByAlbumArtist value, $Res Function(TrackFilterDto_ByAlbumArtist) _then) = _$TrackFilterDto_ByAlbumArtistCopyWithImpl;
@useResult
$Res call({
 String albumArtist
});




}
/// @nodoc
class _$TrackFilterDto_ByAlbumArtistCopyWithImpl<$Res>
    implements $TrackFilterDto_ByAlbumArtistCopyWith<$Res> {
  _$TrackFilterDto_ByAlbumArtistCopyWithImpl(this._self, this._then);

  final TrackFilterDto_ByAlbumArtist _self;
  final $Res Function(TrackFilterDto_ByAlbumArtist) _then;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? albumArtist = null,}) {
  return _then(TrackFilterDto_ByAlbumArtist(
albumArtist: null == albumArtist ? _self.albumArtist : albumArtist // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TrackFilterDto_ByGenre extends TrackFilterDto {
  const TrackFilterDto_ByGenre({required this.genre}): super._();
  

 final  String genre;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TrackFilterDto_ByGenreCopyWith<TrackFilterDto_ByGenre> get copyWith => _$TrackFilterDto_ByGenreCopyWithImpl<TrackFilterDto_ByGenre>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_ByGenre&&(identical(other.genre, genre) || other.genre == genre));
}


@override
int get hashCode {
    return Object.hash(runtimeType,genre);
}

@override
String toString() {
    return 'TrackFilterDto.byGenre(genre: $genre)';
}


}

/// @nodoc
abstract mixin class $TrackFilterDto_ByGenreCopyWith<$Res> implements $TrackFilterDtoCopyWith<$Res> {
  factory $TrackFilterDto_ByGenreCopyWith(TrackFilterDto_ByGenre value, $Res Function(TrackFilterDto_ByGenre) _then) = _$TrackFilterDto_ByGenreCopyWithImpl;
@useResult
$Res call({
 String genre
});




}
/// @nodoc
class _$TrackFilterDto_ByGenreCopyWithImpl<$Res>
    implements $TrackFilterDto_ByGenreCopyWith<$Res> {
  _$TrackFilterDto_ByGenreCopyWithImpl(this._self, this._then);

  final TrackFilterDto_ByGenre _self;
  final $Res Function(TrackFilterDto_ByGenre) _then;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? genre = null,}) {
  return _then(TrackFilterDto_ByGenre(
genre: null == genre ? _self.genre : genre // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

/// @nodoc


class TrackFilterDto_ByPlaylist extends TrackFilterDto {
  const TrackFilterDto_ByPlaylist({required this.playlistId}): super._();
  

 final  PlatformInt64 playlistId;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TrackFilterDto_ByPlaylistCopyWith<TrackFilterDto_ByPlaylist> get copyWith => _$TrackFilterDto_ByPlaylistCopyWithImpl<TrackFilterDto_ByPlaylist>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_ByPlaylist&&(identical(other.playlistId, playlistId) || other.playlistId == playlistId));
}


@override
int get hashCode {
    return Object.hash(runtimeType,playlistId);
}

@override
String toString() {
    return 'TrackFilterDto.byPlaylist(playlistId: $playlistId)';
}


}

/// @nodoc
abstract mixin class $TrackFilterDto_ByPlaylistCopyWith<$Res> implements $TrackFilterDtoCopyWith<$Res> {
  factory $TrackFilterDto_ByPlaylistCopyWith(TrackFilterDto_ByPlaylist value, $Res Function(TrackFilterDto_ByPlaylist) _then) = _$TrackFilterDto_ByPlaylistCopyWithImpl;
@useResult
$Res call({
 PlatformInt64 playlistId
});




}
/// @nodoc
class _$TrackFilterDto_ByPlaylistCopyWithImpl<$Res>
    implements $TrackFilterDto_ByPlaylistCopyWith<$Res> {
  _$TrackFilterDto_ByPlaylistCopyWithImpl(this._self, this._then);

  final TrackFilterDto_ByPlaylist _self;
  final $Res Function(TrackFilterDto_ByPlaylist) _then;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? playlistId = null,}) {
  return _then(TrackFilterDto_ByPlaylist(
playlistId: null == playlistId ? _self.playlistId : playlistId // ignore: cast_nullable_to_non_nullable
as PlatformInt64,
  ));
}


}

/// @nodoc


class TrackFilterDto_ByFolder extends TrackFilterDto {
  const TrackFilterDto_ByFolder({required this.dirPath}): super._();
  

 final  String dirPath;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@JsonKey(includeFromJson: false, includeToJson: false)
@pragma('vm:prefer-inline')
$TrackFilterDto_ByFolderCopyWith<TrackFilterDto_ByFolder> get copyWith => _$TrackFilterDto_ByFolderCopyWithImpl<TrackFilterDto_ByFolder>(this, _$identity);



@override
bool operator ==(Object other) {
    return identical(this, other) || (other.runtimeType == runtimeType&&other is TrackFilterDto_ByFolder&&(identical(other.dirPath, dirPath) || other.dirPath == dirPath));
}


@override
int get hashCode {
    return Object.hash(runtimeType,dirPath);
}

@override
String toString() {
    return 'TrackFilterDto.byFolder(dirPath: $dirPath)';
}


}

/// @nodoc
abstract mixin class $TrackFilterDto_ByFolderCopyWith<$Res> implements $TrackFilterDtoCopyWith<$Res> {
  factory $TrackFilterDto_ByFolderCopyWith(TrackFilterDto_ByFolder value, $Res Function(TrackFilterDto_ByFolder) _then) = _$TrackFilterDto_ByFolderCopyWithImpl;
@useResult
$Res call({
 String dirPath
});




}
/// @nodoc
class _$TrackFilterDto_ByFolderCopyWithImpl<$Res>
    implements $TrackFilterDto_ByFolderCopyWith<$Res> {
  _$TrackFilterDto_ByFolderCopyWithImpl(this._self, this._then);

  final TrackFilterDto_ByFolder _self;
  final $Res Function(TrackFilterDto_ByFolder) _then;

/// Create a copy of TrackFilterDto
/// with the given fields replaced by the non-null parameter values.
@pragma('vm:prefer-inline') $Res call({Object? dirPath = null,}) {
  return _then(TrackFilterDto_ByFolder(
dirPath: null == dirPath ? _self.dirPath : dirPath // ignore: cast_nullable_to_non_nullable
as String,
  ));
}


}

// dart format on
