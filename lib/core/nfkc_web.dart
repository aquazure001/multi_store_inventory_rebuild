import 'dart:js_interop';

extension type _JSText(JSString _) implements JSString {
  external JSString normalize(JSString form);
}

String nfkc(String value) => _JSText(value.toJS).normalize('NFKC'.toJS).toDart;
