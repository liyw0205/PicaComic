class TranslationError implements Exception {
  const TranslationError(this.message);
  final String message;
  @override
  String toString() => message;
}
