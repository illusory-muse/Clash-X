import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../utils/format.dart';
import 'profile_library.dart';

class ProfileEditSession {
  ProfileEditSession.edit(this.profile, String? draft)
    : original = profile.rawYaml,
      initialText = draft ?? profile.rawYaml;

  ProfileEditSession.preview(this.profile, this.initialText) : original = null;

  final Profile profile;
  String get id => profile.id;
  String? original;
  final String initialText;
  late String text = initialText;
  bool saving = false;
  bool get readOnly => original == null;
  bool get modified => !readOnly && text != original;
  bool get canSave => !readOnly && !saving && text.trim().isNotEmpty;

  void textChanged(String value) => text = value;
}

/// One draft shared by the mobile editor, desktop overlay and Web dialog.
/// A modified draft stays open until the user saves or explicitly discards it.
class ProfileEditor {
  ProfileEditor({
    required ProfileLibrary library,
    required this.onChanged,
    required this.onToast,
  }) : _library = library;

  final ProfileLibrary _library;
  final VoidCallback onChanged;
  final ValueChanged<String> onToast;
  ProfileEditSession? _session;

  ProfileEditSession? get session => _session;
  bool get modified => _session?.modified ?? false;
  bool get protected => modified || _session?.saving == true;
  Profile? get profile {
    final current = _session;
    return current == null
        ? null
        : _library.find(current.id) ?? current.profile;
  }

  bool open(ProfileEditSession next) {
    if (protected) {
      onToast('编辑器有未保存的修改，请先保存或返回');
      return false;
    }
    _session = next;
    return true;
  }

  void close({required bool discard}) {
    if (_session?.saving == true || (modified && !discard)) return;
    reset();
    onChanged();
  }

  // The owner also clears a discarded Web workspace on sign-out.
  void reset() => _session = null;

  Future<void> save(ProfileEditSession draft) async {
    if (!identical(_session, draft) || !draft.canSave) return;
    final submitted = draft.text;
    draft.saving = true;
    onChanged();
    try {
      await _library.save(
        profileId: draft.id,
        // An explicit YAML write reapplies the active Web profile. Keep
        // the conflict check without reloading when nothing changed.
        rawYaml: submitted == draft.original ? null : submitted,
        expectedRawYaml: draft.original,
      );
      draft.original = submitted;
      if (identical(_session, draft) && draft.text == submitted) reset();
    } catch (error) {
      if (identical(_session, draft)) onToast(errorText(error));
    } finally {
      draft.saving = false;
      onChanged();
    }
  }
}
