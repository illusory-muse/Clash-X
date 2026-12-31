import 'package:flutter/foundation.dart';

import '../../models/models.dart';
import '../../utils/format.dart';
import 'profile_library.dart';

class ProfileEditSession {
  ProfileEditSession.edit(Profile profile)
    : _profile = profile,
      readOnly = false,
      initialText = profile.rawYaml;

  ProfileEditSession.preview(this._profile, this.initialText) : readOnly = true;

  Profile _profile;
  final bool readOnly;
  String get id => _profile.id;
  final String initialText;
  late String text = initialText;
  bool saving = false;
  bool get modified => !readOnly && text != _profile.rawYaml;
  bool get canSave => !readOnly && !saving && text.trim().isNotEmpty;

  void textChanged(String value) => text = value;
}

/// One draft shared by the mobile editor, desktop overlay and Web dialog.
/// A modified draft stays open until the user saves or explicitly discards it.
class ProfileEditor {
  ProfileEditor({
    required ProfileLibrary library,
    required bool Function() canUpdateSubscription,
    required this.onChanged,
    required this.onToast,
    this.onSubscriptionUpdated,
  }) : _library = library,
       _canUpdateSubscription = canUpdateSubscription;

  final ProfileLibrary _library;
  final bool Function() _canUpdateSubscription;
  final VoidCallback onChanged;
  final ValueChanged<String> onToast;

  /// Saving an unmodified subscription draft re-downloads it; the owner
  /// uses this to force-refresh the config's providers afterwards.
  final ValueChanged<Profile>? onSubscriptionUpdated;
  ProfileEditSession? _session;

  ProfileEditSession? get session => _session;
  bool get modified => _session?.modified ?? false;
  bool get protected => modified || _session?.saving == true;
  Profile? get profile {
    final current = _session;
    return current == null
        ? null
        : _library.find(current.id) ?? current._profile;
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
    final source = draft._profile;
    final modified = draft.modified;
    draft.saving = true;
    onChanged();
    try {
      if (source.isSubscription && !modified) {
        if (!_canUpdateSubscription()) {
          throw CoreException('正在切换配置，请稍后再更新');
        }
        await _library.saveSubscription(source);
        final current = _library.find(source.id);
        if (current != null &&
            (current.updatedAt != source.updatedAt ||
                current.rawYaml != source.rawYaml)) {
          onSubscriptionUpdated?.call(current);
        }
      } else {
        await _library.save(
          profileId: draft.id,
          rawYaml: modified ? submitted : null,
          expectedRawYaml: source.rawYaml,
        );
      }
      if (!identical(_session, draft)) return;
      if (draft.text == submitted) {
        reset();
      } else {
        // A late input event can keep this editor open after the commit.
        draft._profile = _library.find(draft.id) ?? source;
      }
    } catch (error) {
      if (identical(_session, draft)) onToast(errorText(error));
    } finally {
      draft.saving = false;
      onChanged();
    }
  }
}
