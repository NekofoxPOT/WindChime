// Android WebView <-> HarmonyOS window.ark compatibility bridge
(function () {
    if (window.ark && window.ark.__androidBridged) return;

    const root = window.top || window;
    root.__arkCallbacks = root.__arkCallbacks || {};
    root.__arkCbSeq = root.__arkCbSeq || 0;

    if (!root.__arkResolve) {
        root.__arkResolve = function (id, result) {
            const cb = root.__arkCallbacks[id];
            if (cb) {
                delete root.__arkCallbacks[id];
                cb.resolve(result);
            }
        };
    }

    function native() {
        return window._arkNative || (root && root._arkNative);
    }

    function parseJson(str, fallback) {
        try {
            return str ? JSON.parse(str) : fallback;
        } catch (e) {
            return fallback;
        }
    }

    function asyncCall(methodName, arg) {
        return new Promise(function (resolve) {
            const id = ++root.__arkCbSeq;
            root.__arkCallbacks[id] = { resolve: resolve };
            const n = native();
            if (n && typeof n[methodName] === 'function') {
                if (arguments.length >= 2) {
                    n[methodName](id, arg == null ? '' : String(arg));
                } else {
                    n[methodName](id);
                }
            } else {
                delete root.__arkCallbacks[id];
                resolve(null);
            }
        });
    }

    window.ark = {
        __androidBridged: true,

        // ---- 基础功能类 ----
        ready: function () { native().ready(); },
        vib: function () { native().vib(); },
        set_vol: function (level) { native().setVol(Number(level)); },
        save_data: function (data, name) { native().saveData(JSON.stringify(data || []), String(name || '')); },
        load_data: function (name) { return parseJson(native().loadData(String(name || '')), []); },
        back_desktop: function () { native().backDesktop(); },

        // ---- 播控功能类 ----
        set_play_list: function (play_list, index) {
            native().setPlayList(JSON.stringify(play_list || []), Number(index) || 0);
            return Promise.resolve();
        },
        switch_song: function (index) {
            native().switchSong(Number(index) || 0);
            return Promise.resolve();
        },
        playing: function () { native().playing(); },
        pause: function () { native().pause(); },
        previous: function () { native().previous(); },
        next: function () { native().next(); },
        seek: function (time) { native().seek(Math.round(Number(time) || 0)); },
        set_play_mode: function (mode) { native().setPlayMode(Number(mode) || 0); },
        toggle_like: function () { native().toggleLike(); },
        switch_songs: function (a, b) { native().switchSongs(Number(a), Number(b)); },
        delete_song: function (idx) { native().deleteSong(Number(idx)); },

        // ---- 状态获取类 ----
        get_playing_meta: function () { return asyncCall('getPlayingMetaAsync'); },
        get_playing_time: function () { return Number(native().getPlayingTime()) || 0; },
        get_playing_play_list: function () { return parseJson(native().getPlayingPlayList(), []); },
        get_playing_index: function () { return Number(native().getPlayingIndex()) || 0; },
        get_playing_status: function () { return String(native().getPlayingStatus() || 'pause'); },
        get_like: function () { return Boolean(native().getLike()); },
        get_play_mode: function () { return Number(native().getPlayMode()) || 0; },

        // ---- 媒体管理类 ----
        get_meta: function (path) { return asyncCall('getMetaAsync', path); },
        get_image: function (path) { return asyncCall('getImageAsync', path); },
        get_all_songs: function () { return parseJson(native().getAllSongs(), []); },
        get_external_songs: function () { return parseJson(native().getExternalSongs(), []); },
        get_like_songs: function () { return parseJson(native().getLikeSongs(), []); },
        get_hr_songs: function () { return parseJson(native().getHrSongs(), []); },
        get_dsd_songs: function () { return parseJson(native().getDsdSongs(), []); },
        get_dir_songs: function (path) { return parseJson(native().getDirSongs(path ? String(path) : ''), [[], [], []]); },
        get_play_list_songs: function (name) { return parseJson(native().getPlayListSongs(name ? String(name) : ''), []); },
        get_artist_songs: function (name) { return parseJson(native().getArtistSongs(name ? String(name) : ''), []); },
        get_album_songs: function (name) { return parseJson(native().getAlbumSongs(name ? String(name) : ''), []); },
        get_album_artist_songs: function (name) { return parseJson(native().getAlbumArtistSongs(name ? String(name) : ''), []); },
        get_genre_songs: function (name) { return parseJson(native().getGenreSongs(name ? String(name) : ''), []); },

        // ---- 设置类 ----
        open_setting: function () { native().openSetting(); },
        add_external_songs: function () { native().addExternalSongs(); },
        del_external_songs: function (list) { native().delExternalSongs(JSON.stringify(list || [])); },
        scan_data: function (fast) {
            native().scanData(fast === undefined ? true : Boolean(fast));
            return Promise.resolve();
        },
        set_timing: function (time) { native().setTiming(Math.round(Number(time) || 0)); },
        set_timed_mode: function (status) { native().setTimedMode(Boolean(status)); },
        get_timing: function () { return Number(native().getTiming()) || 0; },
        get_timed_mode: function () { return Boolean(native().getTimedMode()); },

        // ---- 工具类 ----
        get_pixel_light: function (path) { return asyncCall('getPixelLightAsync', path); },
        get_pixel_color: function (path) { return asyncCall('getPixelColorAsync', path); },
        get_pixel_dominant: function (path) { return asyncCall('getPixelDominantAsync', path); },
        set_window_color: function (value) { native().setWindowColor(String(value || '')); }
    };
})();
