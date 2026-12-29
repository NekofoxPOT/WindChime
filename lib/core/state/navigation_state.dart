import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/dto.dart';

/// Four horizontal screens (Page 1 Player is the default landing page, doc/03 §1.1).
abstract final class ShellPageIndex {
  static const int queue = 0;
  static const int player = 1;
  static const int library = 2;
  static const int settings = 3;
}

/// Floating Taskbar 3-state machine (doc/03 §1.2).
enum TaskbarMode {
  /// Page 1 Player: 50px single-row navigation bar.
  single,

  /// Page 0 Queue / Page 2 Library / Page 3.0 Settings root: 105px (50 Mini + 5 gap + 50 Nav).
  doubleLayer,

  /// Settings UI Appearance / Blur Slider / Modals: slid off-screen with 50ms delayed lens.
  hidden,
}

/// Page 3 Settings sub-page stack.
enum SettingsSubPage {
  root,
  uiAppearance,
  themePicker,
  themeColor,
  blurSlider,
  audioDiagnostics,
  language,
  folderManager,
  softwareSettings,
  about,
}

/// Top-most temporary modal overlay tracked by the 12-state Back Gesture Stack (doc/03 §5).
enum ActiveModalKind {
  none,
  sleepTimer,
  audioPipeline,
  colorPicker,
  trackDetail,
  createPlaylist,
  playlistDetail,
  confirmDialog,
  avatarCrop,
  libraryMenu,
  tabEditor,
  onboarding,
}

/// Drill-down level inside Page 2 Library (artist/album/genre/playlist/folder stack).
@immutable
class LibraryDrillDown {
  const LibraryDrillDown({
    required this.tab,
    required this.title,
    this.groupId,
    this.folderStack = const [],
  });

  final LibraryTabId tab;
  final String title;
  final String? groupId;
  final List<String> folderStack;
}

/// Confirm dialog payload displayed in Liquid Glass confirm modal.
@immutable
class ConfirmDialogPayload {
  const ConfirmDialogPayload({
    required this.title,
    required this.message,
    required this.confirmLabel,
    this.isDestructive = false,
    this.showCancel = true,
    this.imageAsset,
    required this.onConfirm,
  });

  final String title;
  final String message;
  final String confirmLabel;
  final bool isDestructive;
  final bool showCancel;
  final String? imageAsset;
  final VoidCallback onConfirm;
}

/// Unified shell navigation state driving the 4-screen `PageView`, 3-state Taskbar,
/// and 12-state Back Gesture consumption stack (doc/03 §5).
@immutable
class ShellNavigationState {
  const ShellNavigationState({
    this.activePage = ShellPageIndex.player,
    this.activeLibraryTab = LibraryTabId.all,
    this.librarySearchOpen = false,
    this.librarySearchQuery = '',
    this.libraryDrillDown,
    this.settingsSubPage = SettingsSubPage.root,
    this.blurSliderParent = SettingsSubPage.uiAppearance,
    this.activeModal = ActiveModalKind.none,
    this.renderedModal = ActiveModalKind.none,
    this.volumeCapsuleExpanded = false,
    this.playerLyricsVisible = false,
    this.playerLyricsDirection = 1,
    this.fullscreenScrubActive = false,
    this.detailTrackId,
    this.selectedPlaylist,
    this.playlistRenaming = false,
    this.playlistExportPicking = false,
    this.playlistDeletingConfirm = false,
    this.confirmDialog,
    this.avatarCropSource,
    this.modalOriginRect,
    this.aboutEasterEggTriggered = false,
    this.queueScrollRequestSeq = 0,
  });

  final int activePage;
  final LibraryTabId activeLibraryTab;
  final bool librarySearchOpen;
  final String librarySearchQuery;
  final LibraryDrillDown? libraryDrillDown;
  final SettingsSubPage settingsSubPage;
  final SettingsSubPage blurSliderParent;
  final ActiveModalKind activeModal;

  /// Stays equal to the currently rendered modal across both entry and reverse-morph
  /// exit animations so source widgets (Sleep Timer button / Progress Bar) stay hidden
  /// until the morph lands seamlessly back in place.
  final ActiveModalKind renderedModal;
  final bool volumeCapsuleExpanded;
  final bool playerLyricsVisible;
  final int playerLyricsDirection;
  final bool fullscreenScrubActive;
  final int? detailTrackId;
  final PlaylistSummaryDto? selectedPlaylist;
  final bool playlistRenaming;
  final bool playlistExportPicking;
  final bool playlistDeletingConfirm;
  final ConfirmDialogPayload? confirmDialog;
  final AvatarSourceImage? avatarCropSource;
  final Rect? modalOriginRect;
  final bool aboutEasterEggTriggered;
  final int queueScrollRequestSeq;

  /// Computes exact Taskbar visual mode from current page, sub-page, and modals (doc/03 §1.2).
  TaskbarMode get taskbarMode {
    if (fullscreenScrubActive) return TaskbarMode.doubleLayer;
    if (activeModal == ActiveModalKind.sleepTimer ||
        activeModal == ActiveModalKind.audioPipeline ||
        activeModal == ActiveModalKind.colorPicker ||
        activeModal == ActiveModalKind.confirmDialog ||
        activeModal == ActiveModalKind.avatarCrop ||
        activeModal == ActiveModalKind.onboarding) {
      return TaskbarMode.hidden;
    }
    if (activePage == ShellPageIndex.settings &&
        settingsSubPage != SettingsSubPage.root) {
      return TaskbarMode.hidden;
    }
    if (activePage == ShellPageIndex.player) {
      return TaskbarMode.single;
    }
    return TaskbarMode.doubleLayer;
  }

  /// True when pressing Android Back can be consumed inside the app without backgrounding.
  bool get canConsumeBack {
    return fullscreenScrubActive ||
        activeModal != ActiveModalKind.none ||
        volumeCapsuleExpanded ||
        (activePage == ShellPageIndex.player && playerLyricsVisible) ||
        (activePage == ShellPageIndex.settings &&
            settingsSubPage != SettingsSubPage.root) ||
        (activePage == ShellPageIndex.library &&
            (librarySearchOpen || libraryDrillDown != null)) ||
        activePage != ShellPageIndex.player;
  }

  ShellNavigationState copyWith({
    int? activePage,
    LibraryTabId? activeLibraryTab,
    bool? librarySearchOpen,
    String? librarySearchQuery,
    LibraryDrillDown? libraryDrillDown,
    bool clearLibraryDrillDown = false,
    SettingsSubPage? settingsSubPage,
    SettingsSubPage? blurSliderParent,
    ActiveModalKind? activeModal,
    ActiveModalKind? renderedModal,
    bool? volumeCapsuleExpanded,
    bool? playerLyricsVisible,
    int? playerLyricsDirection,
    bool? fullscreenScrubActive,
    int? detailTrackId,
    bool clearDetailTrackId = false,
    PlaylistSummaryDto? selectedPlaylist,
    bool clearSelectedPlaylist = false,
    bool? playlistRenaming,
    bool? playlistExportPicking,
    bool? playlistDeletingConfirm,
    ConfirmDialogPayload? confirmDialog,
    bool clearConfirmDialog = false,
    AvatarSourceImage? avatarCropSource,
    bool clearAvatarCropSource = false,
    Rect? modalOriginRect,
    bool clearModalOriginRect = false,
    bool? aboutEasterEggTriggered,
    int? queueScrollRequestSeq,
  }) {
    return ShellNavigationState(
      activePage: activePage ?? this.activePage,
      activeLibraryTab: activeLibraryTab ?? this.activeLibraryTab,
      librarySearchOpen: librarySearchOpen ?? this.librarySearchOpen,
      librarySearchQuery: librarySearchQuery ?? this.librarySearchQuery,
      libraryDrillDown: clearLibraryDrillDown
          ? null
          : (libraryDrillDown ?? this.libraryDrillDown),
      settingsSubPage: settingsSubPage ?? this.settingsSubPage,
      blurSliderParent: blurSliderParent ?? this.blurSliderParent,
      activeModal: activeModal ?? this.activeModal,
      renderedModal: renderedModal ?? this.renderedModal,
      volumeCapsuleExpanded:
          volumeCapsuleExpanded ?? this.volumeCapsuleExpanded,
      playerLyricsVisible: playerLyricsVisible ?? this.playerLyricsVisible,
      playerLyricsDirection:
          playerLyricsDirection ?? this.playerLyricsDirection,
      fullscreenScrubActive:
          fullscreenScrubActive ?? this.fullscreenScrubActive,
      detailTrackId: clearDetailTrackId
          ? null
          : (detailTrackId ?? this.detailTrackId),
      selectedPlaylist: clearSelectedPlaylist
          ? null
          : (selectedPlaylist ?? this.selectedPlaylist),
      playlistRenaming: clearSelectedPlaylist
          ? false
          : (playlistRenaming ?? this.playlistRenaming),
      playlistExportPicking: clearSelectedPlaylist
          ? false
          : (playlistExportPicking ?? this.playlistExportPicking),
      playlistDeletingConfirm: clearSelectedPlaylist
          ? false
          : (playlistDeletingConfirm ?? this.playlistDeletingConfirm),
      confirmDialog: clearConfirmDialog
          ? null
          : (confirmDialog ?? this.confirmDialog),
      avatarCropSource: clearAvatarCropSource
          ? null
          : (avatarCropSource ?? this.avatarCropSource),
      modalOriginRect: clearModalOriginRect
          ? null
          : (modalOriginRect ?? this.modalOriginRect),
      aboutEasterEggTriggered:
          aboutEasterEggTriggered ?? this.aboutEasterEggTriggered,
      queueScrollRequestSeq:
          queueScrollRequestSeq ?? this.queueScrollRequestSeq,
    );
  }
}

class ShellNavigationNotifier extends Notifier<ShellNavigationState> {
  bool _userPickedLibraryTab = false;

  @override
  ShellNavigationState build() {
    _userPickedLibraryTab = false;
    return const ShellNavigationState();
  }

  void setPage(int pageIndex) {
    final clamped = pageIndex.clamp(0, 3);
    final leavingSettings =
        state.activePage == ShellPageIndex.settings &&
        clamped != ShellPageIndex.settings;
    state = state.copyWith(
      activePage: clamped,
      volumeCapsuleExpanded: false,
      activeModal: ActiveModalKind.none,
      librarySearchOpen:
          clamped == ShellPageIndex.library ? state.librarySearchOpen : false,
      librarySearchQuery:
          clamped == ShellPageIndex.library ? state.librarySearchQuery : '',
      clearSelectedPlaylist: true,
      clearConfirmDialog: true,
      clearAvatarCropSource: true,
      clearModalOriginRect: true,
      // Reset About kaomoji easter egg once user leaves Settings (doc/01 §3.2)
      aboutEasterEggTriggered: leavingSettings
          ? false
          : state.aboutEasterEggTriggered,
    );
  }

  /// Jumps from Player title/artist capsule straight to Page 0 Queue centered on active song.
  void jumpToQueueCentered() {
    state = state.copyWith(
      activePage: ShellPageIndex.queue,
      volumeCapsuleExpanded: false,
      queueScrollRequestSeq: state.queueScrollRequestSeq + 1,
    );
  }

  void selectLibraryTab(LibraryTabId tab) {
    _userPickedLibraryTab = true;
    state = state.copyWith(
      activeLibraryTab: tab,
      librarySearchOpen: false,
      librarySearchQuery: '',
      clearLibraryDrillDown: true,
      activeModal: ActiveModalKind.none,
      clearSelectedPlaylist: true,
    );
  }

  /// Applies the user's persisted first visible tab on startup (before manual selection)
  /// so customized Library tab ordering (e.g. Playlists first) takes effect immediately.
  void syncDefaultLibraryTab(LibraryTabId tab) {
    if (_userPickedLibraryTab) return;
    if (state.activeLibraryTab == tab && state.libraryDrillDown == null) return;
    state = state.copyWith(
      activeLibraryTab: tab,
      clearLibraryDrillDown: true,
    );
  }

  void setLibrarySearchOpen(bool open) {
    state = state.copyWith(
      librarySearchOpen: open,
      librarySearchQuery: open ? state.librarySearchQuery : '',
    );
  }

  void setLibrarySearchQuery(String query) {
    state = state.copyWith(librarySearchQuery: query);
  }

  void pushLibraryGroup(LibraryTabId tab, String groupId, String title) {
    state = state.copyWith(
      libraryDrillDown: LibraryDrillDown(
        tab: tab,
        title: title,
        groupId: groupId,
      ),
    );
  }

  void pushFolderPath(String path, String displayName) {
    final existing = state.libraryDrillDown?.folderStack ?? const <String>[];
    final nextStack = [...existing, path];
    state = state.copyWith(
      libraryDrillDown: LibraryDrillDown(
        tab: LibraryTabId.folders,
        title: displayName,
        folderStack: List<String>.unmodifiable(nextStack),
      ),
    );
  }

  void jumpFolderBreadcrumb(int index) {
    if (index < 0) {
      state = state.copyWith(clearLibraryDrillDown: true);
      return;
    }
    final stack = state.libraryDrillDown?.folderStack ?? const <String>[];
    if (index >= stack.length) return;
    final trimmed = stack.sublist(0, index + 1);
    final leaf = trimmed.last.split(RegExp(r'[/\\]')).where((s) => s.isNotEmpty).lastOrNull ?? trimmed.last;
    state = state.copyWith(
      libraryDrillDown: LibraryDrillDown(
        tab: LibraryTabId.folders,
        title: leaf,
        folderStack: List<String>.unmodifiable(trimmed),
      ),
    );
  }

  void openSettingsSubPage(SettingsSubPage sub) {
    final leavingAboutToRoot =
        state.settingsSubPage == SettingsSubPage.about &&
        sub == SettingsSubPage.root;
    final nextBlurParent = sub == SettingsSubPage.blurSlider
        ? (state.settingsSubPage == SettingsSubPage.themeColor
              ? SettingsSubPage.themeColor
              : SettingsSubPage.uiAppearance)
        : state.blurSliderParent;
    state = state.copyWith(
      settingsSubPage: sub,
      blurSliderParent: nextBlurParent,
      // Reveal the cat-fox easter egg ONLY when returning from About back to Settings root,
      // never mid-tap while the root menu is still sliding off-screen!
      aboutEasterEggTriggered: leavingAboutToRoot
          ? true
          : state.aboutEasterEggTriggered,
    );
  }

  void setVolumeExpanded(bool expanded) {
    state = state.copyWith(volumeCapsuleExpanded: expanded);
  }

  /// Toggles Page 1 Cover <-> Lyrics stage with directional cascade (`+1` from right / `-1` from left).
  void setPlayerLyricsVisible(bool visible, {int direction = 1}) {
    final normalizedDir = direction < 0 ? -1 : 1;
    if (state.playerLyricsVisible == visible &&
        state.playerLyricsDirection == normalizedDir) {
      return;
    }
    state = state.copyWith(
      playerLyricsVisible: visible,
      playerLyricsDirection: normalizedDir,
      volumeCapsuleExpanded: false,
    );
  }

  void setFullscreenScrubActive(bool active) {
    state = state.copyWith(fullscreenScrubActive: active);
  }

  void openModal(ActiveModalKind modal, {Rect? originRect}) {
    state = state.copyWith(
      activeModal: modal,
      renderedModal: modal,
      volumeCapsuleExpanded: false,
      modalOriginRect: originRect,
      clearModalOriginRect: originRect == null,
    );
  }

  void setRenderedModal(ActiveModalKind modal) {
    if (state.renderedModal == modal) return;
    state = state.copyWith(renderedModal: modal);
  }

  void openTrackDetail(int trackId) {
    state = state.copyWith(
      activeModal: ActiveModalKind.trackDetail,
      detailTrackId: trackId,
    );
  }

  void openCreatePlaylistModal() {
    state = state.copyWith(
      activeModal: ActiveModalKind.createPlaylist,
      clearSelectedPlaylist: true,
    );
  }

  void openPlaylistDetailModal(PlaylistSummaryDto playlist) {
    state = state.copyWith(
      activeModal: ActiveModalKind.playlistDetail,
      selectedPlaylist: playlist,
      playlistRenaming: false,
      playlistExportPicking: false,
      playlistDeletingConfirm: false,
    );
  }

  void setPlaylistRenaming(bool renaming) {
    if (state.activeModal != ActiveModalKind.playlistDetail) return;
    state = state.copyWith(
      playlistRenaming: renaming,
      playlistExportPicking: false,
      playlistDeletingConfirm: false,
    );
  }

  void setPlaylistExportPicking(bool picking) {
    if (state.activeModal != ActiveModalKind.playlistDetail) return;
    state = state.copyWith(
      playlistExportPicking: picking,
      playlistRenaming: false,
      playlistDeletingConfirm: false,
    );
  }

  void setPlaylistDeletingConfirm(bool confirming) {
    if (state.activeModal != ActiveModalKind.playlistDetail) return;
    state = state.copyWith(
      playlistDeletingConfirm: confirming,
      playlistRenaming: false,
      playlistExportPicking: false,
    );
  }

  void openConfirmDialog(ConfirmDialogPayload payload) {
    state = state.copyWith(
      activeModal: ActiveModalKind.confirmDialog,
      confirmDialog: payload,
    );
  }

  void openAvatarCrop(AvatarSourceImage source) {
    state = state.copyWith(
      activeModal: ActiveModalKind.avatarCrop,
      avatarCropSource: source,
    );
  }

  void closeModal() {
    state = state.copyWith(
      activeModal: ActiveModalKind.none,
      clearDetailTrackId: true,
      clearSelectedPlaylist: true,
      clearConfirmDialog: true,
      clearAvatarCropSource: true,
      clearModalOriginRect: true,
    );
  }

  /// Resets shell navigation cleanly back to fresh-install defaults (Page 1 Player).
  void resetToInitial() {
    _userPickedLibraryTab = false;
    state = const ShellNavigationState();
  }

  /// Resets transient navigation state and lands on the target theme's canonical home page.
  void landOnThemeHome(int homePageIndex) {
    final clamped = homePageIndex.clamp(0, 3);
    state = state.copyWith(
      activePage: clamped,
      settingsSubPage: SettingsSubPage.root,
      activeModal: ActiveModalKind.none,
      volumeCapsuleExpanded: false,
      playerLyricsVisible: false,
      librarySearchOpen: false,
      librarySearchQuery: '',
      clearLibraryDrillDown: true,
      clearSelectedPlaylist: true,
      clearConfirmDialog: true,
      clearAvatarCropSource: true,
      clearModalOriginRect: true,
    );
  }

  /// 12-State Hierarchical Back Gesture Consumer (doc/03 §5 & AGENTS.md Red Line #6).
  ///
  /// Returns `true` if Back was consumed internally; returns `false` ONLY at Page 1 root
  /// so the host moves WindChime to background without killing playback.
  bool consumeBack({bool consumeLyricsOnBack = true}) {
    // States 1–6: Top-most temporary overlays & expanded transient controls
    if (state.fullscreenScrubActive) {
      state = state.copyWith(fullscreenScrubActive: false);
      return true;
    }
    if (state.activeModal == ActiveModalKind.tabEditor) {
      // Exact original flow: Back from List Options returns cleanly to the small 4-dot menu!
      state = state.copyWith(activeModal: ActiveModalKind.libraryMenu);
      return true;
    }
    if (state.activeModal == ActiveModalKind.playlistDetail &&
        (state.playlistRenaming ||
            state.playlistExportPicking ||
            state.playlistDeletingConfirm)) {
      // Back from Rename / Export / Inline Delete returns one level up to Playlist Detail actions!
      state = state.copyWith(
        playlistRenaming: false,
        playlistExportPicking: false,
        playlistDeletingConfirm: false,
      );
      return true;
    }
    if (state.activeModal == ActiveModalKind.confirmDialog ||
        state.activeModal == ActiveModalKind.avatarCrop ||
        state.activeModal == ActiveModalKind.colorPicker ||
        state.activeModal == ActiveModalKind.sleepTimer ||
        state.activeModal == ActiveModalKind.audioPipeline ||
        state.activeModal == ActiveModalKind.trackDetail ||
        state.activeModal == ActiveModalKind.createPlaylist ||
        state.activeModal == ActiveModalKind.playlistDetail ||
        state.activeModal == ActiveModalKind.libraryMenu ||
        state.activeModal == ActiveModalKind.onboarding) {
      closeModal();
      return true;
    }
    if (state.volumeCapsuleExpanded) {
      state = state.copyWith(volumeCapsuleExpanded: false);
      return true;
    }
    if (consumeLyricsOnBack &&
        state.activePage == ShellPageIndex.player &&
        state.playerLyricsVisible) {
      state = state.copyWith(
        playerLyricsVisible: false,
        playerLyricsDirection: -1,
      );
      return true;
    }

    // States 7–8: Page 3 Settings sub-page stack
    // (`blurSlider` -> `blurSliderParent`, `themeColor` -> `uiAppearance`, others -> `root`)
    if (state.activePage == ShellPageIndex.settings &&
        state.settingsSubPage != SettingsSubPage.root) {
      final leavingAbout = state.settingsSubPage == SettingsSubPage.about;
      final parent = switch (state.settingsSubPage) {
        SettingsSubPage.blurSlider => state.blurSliderParent,
        SettingsSubPage.themePicker => SettingsSubPage.uiAppearance,
        SettingsSubPage.themeColor => SettingsSubPage.uiAppearance,
        _ => SettingsSubPage.root,
      };
      state = state.copyWith(
        settingsSubPage: parent,
        aboutEasterEggTriggered: leavingAbout
            ? true
            : state.aboutEasterEggTriggered,
      );
      return true;
    }

    // States 9–10: Page 2 Library search & drill-down / folder stack
    if (state.activePage == ShellPageIndex.library) {
      if (state.librarySearchOpen) {
        setLibrarySearchOpen(false);
        return true;
      }
      final drill = state.libraryDrillDown;
      if (drill != null) {
        if (drill.tab == LibraryTabId.folders && drill.folderStack.length > 1) {
          jumpFolderBreadcrumb(drill.folderStack.length - 2);
        } else {
          state = state.copyWith(clearLibraryDrillDown: true);
        }
        return true;
      }
    }

    // State 11: Non-Player root pages (Queue / Library / Settings root) glide back to Page 1 Player
    if (state.activePage != ShellPageIndex.player) {
      setPage(ShellPageIndex.player);
      return true;
    }

    // State 12: Page 1 Player root — let caller move task to background (never kill playback!)
    return false;
  }
}

final shellNavigationProvider =
    NotifierProvider<ShellNavigationNotifier, ShellNavigationState>(
      ShellNavigationNotifier.new,
    );
