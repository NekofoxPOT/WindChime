import 'package:windchime/src/rust/api/dto.dart';

/// WindChime (铃音) Cat-Fox Humanities Copywriting Dictionary (doc/01 §3.2).
///
/// All 13 classic kaomoji expressions + iconic 4-line ASCII cat preserved verbatim.
abstract final class WindChimeCopy {
  static const String appNameCn = '铃音';
  static const String appNameEn = 'WindChime';
  static const String appDisplayTitle = '铃音';
  static const String appVersion = 'Version 0.8.2';
  static const String qqGroupNumber = '1080024537';
  static const String githubRepoUrl = 'https://github.com/NekofoxPOT/WindChime';
  static const String snackBowlImageAsset = 'assets/images/save.jpg';

  // 13 classic cat-fox copy lines (doc/01 §3.2)
  static const String toastLikeAdded = '(*´∀`)~♥';
  static const String toastWrapToStart = '回到开头啦！_(:3 ⌒ﾞ)_';
  static const String toastWrapToEnd = '重新回到末尾啦！(ゝ∀･)';
  static const String toastListFinished = '最后一首播放完了哦！ξ( ✿＞◡❛)';
  static const String toastTrackFailed = '歌曲加载失败了 (੭ ᐕ)੭？ 3s后切换下一首.';
  static const String toastFileNotFoundSkipping =
      '找不到歌曲文件了 (੭ ᐕ)੭？ 3s后切换下一首.';
  static const String toastFileNotFoundRetrying =
      '找不到歌曲文件了 (੭ ᐕ)੭？ 3s后重试.';
  static const String toastFileNotFoundStopped =
      '找不到歌曲文件了 (੭ ᐕ)੭？ 已暂停播放.';
  static const String toastTrackFailedRetrying =
      '歌曲加载失败了 (੭ ᐕ)੭？ 3s后重试.';
  static const String toastTrackFailedStopped =
      '歌曲加载失败了 (੭ ᐕ)੭？ 已暂停播放.';
  static const String toastCircuitBreaker = '怎么失败这么多次 ΩДΩ 罢工了！';
  static const String toastSleepPaused = '计时器暂停了音乐 ╮(′～‵〞)╭';
  static const String toastSleepStopAfterCurrent = '这首播完就休息啦 ╮(′～‵〞)╭';
  static const String toastDsdLoading = '这首歌需要加载一下，请耐心等待^v^.';
  static const String toastScanDone = '扫描完成！';
  static const String toastDstUnsupported = '暂不支持压缩格式 DST，已自动跳过 (੭ ᐕ)੭';

  static const String menuAboutEasterEgg = 'ヽ(=^･ω･^=)丿';
  static const String menuCommunity = '加入唠嗑组织';
  static const String pageAboutSlogan = '一个播放器，没什么好说的。';
  static const String pageMorePlaceholder = '还没想好设置什么';

  /// Signature 4-line ASCII cat for About & Easter Egg screen (exact `setting_about.ets`
  /// alignment rendered in default proportional sans font).
  static const String asciiCat =
      '╱|、\n'
      '(˚ˎ 。7\n'
      '  |、˜〵\n'
      '  じしˍ,)ノ';

  /// Maps structured Rust [ToastCodeDto] into WindChime cat-fox copy.
  static String messageForToast(ToastEvent event) {
    final detail = event.detail?.trim();
    if (event.code == ToastCodeDto.trackLoadFailedSkipping) {
      return switch (detail) {
        'file_not_found_skip' => toastFileNotFoundSkipping,
        'file_not_found_retry' => toastFileNotFoundRetrying,
        'file_not_found_stop' => toastFileNotFoundStopped,
        'load_failed_retry' => toastTrackFailedRetrying,
        'load_failed_stop' => toastTrackFailedStopped,
        _ => toastTrackFailed,
      };
    }
    final base = switch (event.code) {
      ToastCodeDto.circuitBreakerTripped => toastCircuitBreaker,
      ToastCodeDto.trackLoadFailedSkipping => toastTrackFailed,
      ToastCodeDto.wrappedToStart => toastWrapToStart,
      ToastCodeDto.wrappedToEnd => toastWrapToEnd,
      ToastCodeDto.listPlaybackFinished => toastListFinished,
      ToastCodeDto.sleepTimerPaused => toastSleepPaused,
      ToastCodeDto.sleepTimerStopAfterCurrent => toastSleepStopAfterCurrent,
      ToastCodeDto.unsupportedFormatDst => toastDstUnsupported,
      ToastCodeDto.scanCompleted => toastScanDone,
    };
    if (detail != null &&
        detail.isNotEmpty &&
        event.code == ToastCodeDto.scanCompleted) {
      return '$base $detail';
    }
    return base;
  }
}
