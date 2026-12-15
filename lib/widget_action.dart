import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import 'app_strings.dart';
import 'sequence_runner.dart';
import 'data_sources_controller.dart';
import 'locale_controller.dart';
import 'media_session.dart';
import 'widget_element.dart';
import 'widget_input_store.dart';

class WidgetActionResult {
  const WidgetActionResult({required this.success, this.detail});

  final bool success;

  /// The HTTP status on success, or an error message on failure - shown to
  /// the user as the only confirmation a fire-and-forget request gets.
  final String? detail;
}

/// What an action element actually resolves to right now: the exact address
/// and body a tap would send. Computed the same way for a real send and for
/// the editor's live preview, so what the preview shows is never a guess.
class ResolvedAction {
  const ResolvedAction({required this.url, this.body, this.error});

  final String url;
  final String? body;

  /// Set only when [ActionValueMode.toggle] couldn't read a usable
  /// "true"/"false" to flip - [url]/[body] are meaningless in that case.
  final String? error;
}

/// The literal token a toggle action's URL/body puts wherever the computed
/// opposite value belongs - kept out of the normal `{{...}}` placeholder
/// syntax's own resolution (see below) since it isn't a data source lookup.
/// Public so the editor's "insert" button can use the exact same string.
const String toggleValueToken = '{{!wert}}';

/// The same token in English. Both are always filled in, whatever the app is
/// set to - only the one the editor inserts follows the language, so an
/// action built on a German app keeps working on an English one.
const String toggleValueTokenEn = '{{!value}}';

/// The spelling the editor offers for [language].
String toggleTokenFor(AppLanguage language) =>
    language == AppLanguage.en ? toggleValueTokenEn : toggleValueToken;

/// Resolves an action element's address and body without sending anything -
/// shared by [runWidgetAction] and the editor's live preview, so the
/// preview can never show something different from what a tap would
/// actually do.
ResolvedAction resolveAction(WidgetElement element) {
  final sources = DataSourcesController.instance;

  String? toggled;
  if (element.actionValueMode == ActionValueMode.toggle) {
    final current = sources
        .resolve(element.actionToggleSource)
        .trim()
        .toLowerCase();
    if (current == 'true') {
      toggled = 'false';
    } else if (current == 'false') {
      toggled = 'true';
    } else {
      return ResolvedAction(
        url: '',
        error: AppStrings(LocaleController.instance.value).errorValueNotReadable,
      );
    }
  }

  // {{!wert}} is filled in first and literally, before the general
  // {{...}} resolution below - otherwise that pass would see an unknown
  // placeholder ("!wert" isn't a data source) and blank it out to "-"
  // before the real value ever gets a chance to land there.
  String fillToggle(String text) => toggled == null
      ? text
      : text
            .replaceAll(toggleValueToken, toggled)
            .replaceAll(toggleValueTokenEn, toggled);

  return ResolvedAction(
    url: sources.resolve(fillToggle(element.actionUrl)).trim(),
    body: element.actionBody.isEmpty
        ? null
        : sources.resolve(fillToggle(element.actionBody)),
  );
}

/// Fires an action element's HTTP call. Unlike a data source's fetch, plain
/// `http://` is allowed here (not just `https://`) - almost every local
/// smart home device (Shelly, Tasmota, a local Home Assistant) has no
/// certificate at all, so requiring https would make this useless for
/// exactly the thing it's for.
Future<WidgetActionResult> runWidgetAction(WidgetElement element) async {
  // Before resolveAction: neither a search nor a media button has an
  // address of its own to resolve, and their toggle fields are meaningless.
  if (element.actionKind == WidgetActionKind.search) {
    return _runSearchAction(element);
  }
  if (element.actionKind == WidgetActionKind.media) {
    return _runMediaAction(element);
  }
  if (element.actionKind == WidgetActionKind.sequence) {
    // Started rather than finished: its steps run natively, and each one
    // that fails says so itself.
    final run = await SequenceRunner.instance.startById(
      element.actionSequenceId,
    );
    return WidgetActionResult(
      success: run != null && run.ok != false,
      detail: run == null
          ? AppStrings(LocaleController.instance.value).sequenceMissing
          : null,
    );
  }

  final resolved = resolveAction(element);
  if (resolved.error != null) {
    return WidgetActionResult(success: false, detail: resolved.error);
  }

  if (element.actionKind == WidgetActionKind.open) {
    return openExternalUrl(resolved.url);
  }

  final uri = Uri.tryParse(resolved.url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return WidgetActionResult(
      success: false,
      detail: AppStrings(LocaleController.instance.value).errorInvalidAddress,
    );
  }

  try {
    final http.Response response;
    switch (element.actionMethod) {
      case ActionMethod.post:
        response = await http
            .post(uri, headers: element.actionHeaders, body: resolved.body)
            .timeout(const Duration(seconds: 10));
      case ActionMethod.put:
        response = await http
            .put(uri, headers: element.actionHeaders, body: resolved.body)
            .timeout(const Duration(seconds: 10));
      case ActionMethod.get:
        response = await http
            .get(uri, headers: element.actionHeaders)
            .timeout(const Duration(seconds: 10));
    }
    final ok = response.statusCode >= 200 && response.statusCode < 300;
    // A card showing this device's status (e.g. an icon reading
    // `{{schalter.on}}`) would otherwise keep showing whatever was fetched
    // before the tap, until that source's own refresh interval - up to 30
    // minutes by default - happens to run out on its own.
    if (ok) await _refreshSourcesAt(uri, DataSourcesController.instance);
    return WidgetActionResult(
      success: ok,
      detail: ok ? null : 'HTTP ${response.statusCode}',
    );
  } catch (e) {
    return WidgetActionResult(success: false, detail: e.toString());
  }
}

/// Refreshes every data source that reads from the same host the action just
/// changed something on - the only way to guess which ones are affected
/// without the device telling us, but a good one: a source and an action
/// aimed at the same host are almost always the same device.
Future<void> _refreshSourcesAt(Uri actionUri, DataSourcesController sources) {
  final matches = [
    for (final source in sources.value)
      if (_originOf(source.url) == actionUri.origin) source,
  ];
  return Future.wait([for (final source in matches) sources.refresh(source)]);
}

/// Uri.origin throws (rather than returning null) on anything without an
/// http(s) scheme, which a hand-typed data source URL could always be.
String? _originOf(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  return uri.origin;
}

/// Searches for whatever is typed in the field the button watches. The two
/// things that can be wrong with it are worth telling apart: a button set up
/// without a field or an engine is broken, while an empty field just means
/// there is nothing to search for yet.
Future<WidgetActionResult> _runSearchAction(WidgetElement element) {
  final s = AppStrings(LocaleController.instance.value);
  final template = element.webSearchUrl.trim();
  final query = WidgetInputStore.instance.textOf(element.inputName);

  if (template.isEmpty || query == null) {
    return Future.value(
      WidgetActionResult(success: false, detail: s.searchButtonNotSetUp),
    );
  }
  if (query.trim().isEmpty) {
    return Future.value(
      WidgetActionResult(success: false, detail: s.searchButtonEmptyField),
    );
  }
  return openExternalUrl(
    template.replaceAll(
      webSearchQueryToken,
      Uri.encodeQueryComponent(query.trim()),
    ),
  );
}

/// Sends one of Android's own media transport commands. The only way this
/// can fail is the permission being off - there's no address to get wrong,
/// and a command sent with nothing playing is simply a no-op on the Android
/// side, same as pressing skip on an empty lock screen.
Future<WidgetActionResult> _runMediaAction(WidgetElement element) async {
  final s = AppStrings(LocaleController.instance.value);
  if (!await MediaSession.hasPermission()) {
    return WidgetActionResult(success: false, detail: s.actionMediaNoPermission);
  }
  switch (element.actionMediaCommand) {
    case WidgetMediaCommand.previous:
      await MediaSession.previous();
    case WidgetMediaCommand.playPause:
      await MediaSession.playPause();
    case WidgetMediaCommand.next:
      await MediaSession.next();
  }
  // Lets a title or play/pause status next to the button catch up without
  // waiting for the panel's own refresh tick.
  await DataSourcesController.instance.refreshMedia();
  return const WidgetActionResult(success: true);
}

/// Hands the address to the phone and lets it decide who opens it - the
/// browser for https, the dialer for tel:, the map app for geo:. Any scheme
/// is allowed on purpose: which ones a phone actually answers is the
/// phone's business, and refusing the unfamiliar ones here would only rule
/// out the interesting half.
///
/// Note that a scheme the manifest's `<queries>` block doesn't cover comes
/// back as "nothing can open this" even when something can - https and http
/// are listed there, the rest may need adding.
Future<WidgetActionResult> openExternalUrl(String url) async {
  final s = AppStrings(LocaleController.instance.value);
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (trimmed.isEmpty || uri == null || !uri.hasScheme) {
    return WidgetActionResult(success: false, detail: s.errorInvalidAddress);
  }
  try {
    final opened = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
    return opened
        ? WidgetActionResult(success: true, detail: trimmed)
        : WidgetActionResult(success: false, detail: s.actionOpenNoApp);
  } catch (error) {
    return WidgetActionResult(success: false, detail: '$error');
  }
}
