import 'package:flutter/cupertino.dart';

@immutable
import 'package:pica_comic/network/source_error_message.dart';

class Res<T> {
  /// error info
  final String? errorMessage;

  /// Original classified failure when [errorMessage] came from an exception.
  /// UI layers use [failurePresentation] to show actionable messages without
  /// replacing the raw text needed by retry/session protocols.
  final Object? errorCause;

  String get errorMessageWithoutNull => errorMessage ?? "Unknown Error";

  SourceFailurePresentation? get failurePresentation => error == null
      ? null
      : describeSourceFailure(errorCause, detail: errorMessage);

  /// data
  final T? _data;

  /// is there an error
  bool get error => errorMessage != null;

  /// whether succeed
  bool get success => !error;

  /// data
  ///
  /// must be called when no error happened
  T get data => _data ?? (throw Exception(errorMessage));

  /// get data, or null if there is an error
  T? get dataOrNull => _data;

  final dynamic subData;

  @override
  String toString() => _data.toString();

  Res.fromErrorRes(Res another, {this.subData})
      : _data = null,
        errorMessage = another.errorMessageWithoutNull,
        errorCause = another.errorCause;

  /// network result
  const Res(this._data, {this.errorMessage, this.subData, this.errorCause});

  const Res.error(String err, {this.errorCause})
      : _data = null,
        subData = null,
        errorMessage = err;
}
