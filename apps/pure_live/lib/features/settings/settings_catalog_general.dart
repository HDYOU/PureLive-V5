part of 'settings_catalog.dart';

void _addGeneralNetworkAndData(_Catalog c) {
  c
    // ---- D6: General (Basic) ----
    ..section = SettingsSection.general
    ..subpage = null
    ..tier = SettingsTier.basic
    ..group = 'settings_group_display'
    ..add(
      'refresh_rate',
      'refresh_rate_mode',
      (context, entry) => RefreshRateTile(entry: entry),
      settings: [Settings.refreshRateMode],
      keywords: ['Hz', '高刷', 'refresh rate', '刷新率', '显示器'],
      when: _refreshRate,
      searchIcon: AppIcons.settingsRefreshRate,
    )
    ..tier = SettingsTier.advanced
    ..add(
      'match_video_frame_rate',
      'match_video_frame_rate',
      (context, entry) => ValueListenableBuilder(
        valueListenable: DisplayMode.info,
        builder: (context, info, _) => switch (info?.supportedRefreshRates) {
          [final only] => SettingsSwitchRow(
            key: entry.rowKey,
            title: entry.titleText,
            subtitle: entry.descriptionText,
            icon: AppIcons.matchFrameRate,
            value: false,
            enabled: false,
            disabledReason: i18n('match_video_frame_rate_single', args: {'rate': '${only.round()}'}),
            onChanged: null,
          ),
          _ => SettingToggleTile(entry: entry, setting: Settings.matchVideoFrameRate, icon: AppIcons.matchFrameRate),
        },
      ),
      desc: 'match_video_frame_rate_desc',
      settings: [Settings.matchVideoFrameRate],
      keywords: ['Hz', '帧率', 'frame rate'],
      when: _android,
      searchIcon: AppIcons.matchFrameRate,
    )
    ..tier = SettingsTier.basic
    ..group = 'settings_group_launch'
    ..add(
      'startup',
      'startup',
      (context, entry) => StartupTile(entry: entry),
      desc: 'settings_startup_desc',
      settings: [Settings.enableStartUp],
      keywords: ['开机', 'startup'],
      when: _desktopShell,
      searchIcon: AppIcons.settingsStartup,
    )
    ..toggle(
      'remember_window_geometry',
      'remember_window_geometry',
      Settings.rememberWindowGeometry,
      AppIcons.restoreDefault,
      desc: 'remember_window_geometry_desc',
      when: _desktopShell,
      keywords: ['窗口', '位置', '记住', 'window'],
    )
    ..toggle(
      'splash',
      'splash_animation',
      Settings.showSplashPage,
      AppIcons.settingsSplash,
      desc: 'splash_animation_subtitle',
      keywords: ['启动', 'Logo', 'splash', '动画'],
    )
    ..add(
      'close_window',
      'settings_close_window',
      (context, entry) => CloseWindowTile(entry: entry),
      desc: 'settings_close_window_desc',
      settings: [Settings.dontAskExit, Settings.exitChoose],
      keywords: ['托盘', '关闭', 'close', '退出', '不再询问'],
      when: _desktopShell,
      searchIcon: AppIcons.settingsCloseWindow,
    )
    ..toggle(
      'menu_bar_icon',
      'settings_menu_bar_icon',
      Settings.showMenuBarIcon,
      AppIcons.settingsMenuBarIcon,
      desc: 'settings_menu_bar_icon_desc',
      keywords: ['菜单栏', '托盘', 'menu bar'],
      when: _mac,
    )
    ..toggle(
      'new_window',
      'open_new_window',
      Settings.enableNewWindowPlay,
      AppIcons.newPlayerWindow,
      desc: 'settings_new_window_desc',
      keywords: ['窗口', 'window'],
      when: _desktopShell,
    )
    // ---- Unified Sleep / Auto-Exit Timer (ST-107 + ST-196) ----
    ..group = 'settings_group_exit_timer'
    ..add(
      'auto_exit',
      'enable_countdown_close',
      (context, entry) => AutoExitTile(entry: entry),
      desc: 'enable_countdown_close_subtitle',
      settings: [Settings.enableAutoShutDownTime],
      keywords: ['定时', '关闭', '退出', '睡眠', 'timer', 'sleep'],
      searchIcon: AppIcons.settingsExitTimer,
    )
    ..add(
      'auto_exit_minutes',
      'countdown_duration',
      (context, entry) => AutoExitMinutesTile(entry: entry),
      settings: [Settings.autoShutDownTime],
      keywords: ['定时', '关闭', '时长', 'timer'],
      searchIcon: AppIcons.settingsExitMinutes,
    )
    ..add(
      'asmr_sleep',
      'asmr_sleep_mode',
      (context, entry) => GatedToggleTile(
        entry: entry,
        setting: Settings.enableAsmrSleepMode,
        icon: AppIcons.settingsAutoSleep,
        failedKey: 'asmr_sleep_mode_apply_failed',
      ),
      desc: 'asmr_sleep_mode_desc',
      settings: [Settings.enableAsmrSleepMode],
      keywords: ['睡眠', '定时', 'sleep', '助眠', 'ASMR'],
      when: _android,
      searchIcon: AppIcons.settingsAutoSleep,
    )
    ..number(
      'asmr_minutes',
      'asmr_sleep_timer',
      Settings.asmrSleepMinutes,
      AppIcons.settingsSleepMinutes,
      presets: const [15, 30, 45, 60, 90, 120, 240, 480, 720, 1440],
      label: formatDuration,
      unit: 'minute',
      desc: 'asmr_sleep_timer_desc',
      hint: 'settings_asmr_timer_hint',
      inputLabel: 'custom_sleep_minutes',
      rangeText: 'custom_sleep_minutes_range',
      requires: () => [needsOn(Settings.enableAsmrSleepMode, 'asmr_sleep_mode')],
      keywords: ['睡眠', '定时', 'sleep', '助眠', 'ASMR'],
      when: _android,
    )
    ..group = 'settings_group_share'
    ..toggle(
      'clipboard_rooms',
      'settings_clipboard_rooms',
      Settings.detectClipboardRooms,
      AppIcons.settingsClipboardRooms,
      desc: 'settings_clipboard_rooms_desc',
      keywords: ['剪贴板', '口令', '分享', 'clipboard', 'share'],
    )
    // ---- D6: General (Advanced) ----
    ..tier = SettingsTier.advanced
    ..group = 'settings_group_launch'
    ..add(
      'window_size',
      'window_size',
      (context, entry) => WindowSizeTile(entry: entry),
      settings: [Settings.windowWidth, Settings.windowHeight, Settings.rememberWindowGeometry],
      keywords: ['窗口', '尺寸', 'window'],
      when: _desktopShell,
      searchIcon: AppIcons.settingsWindowSize,
    )
    ..group = 'settings_diagnostics_title'
    ..link(
      'local_watch_journal',
      'watch_journal_title',
      AppIcons.watchHistory,
      page: (_) => const WatchJournalPage(),
      desc: 'watch_journal_enable_hint',
      settings: [Settings.watchJournalEnabled, Settings.watchJournalStarts, Settings.watchJournalStops],
      keywords: ['本地', '观看', '时间', '统计', 'watch', 'journal'],
    )
    ..link(
      'diagnostics_entry',
      'settings_diagnostics_title',
      AppIcons.settingsConfigPreview,
      subpage: SettingsSubpage.diagnostics,
      desc: 'settings_diagnostics_desc',
      keywords: ['诊断', '日志', '配置', 'JSON', 'log', 'config', 'diagnostics'],
    )
    // ---- D6: Advanced Diagnostics subpage (Logs + ConfigPreview, ST-206) ----
    ..tier = SettingsTier.basic
    ..subpage = SettingsSubpage.diagnostics
    ..group = 'settings_diagnostics_title'
    ..link(
      'diagnostics_logs',
      'log_manage',
      AppIcons.settingsLog,
      route: RoutePath.kLogs,
      desc: 'settings_log_desc',
      keywords: ['日志', '导出', 'log', 'debug', '诊断'],
    )
    ..link(
      'diagnostics_config_preview',
      'settings_config_preview',
      AppIcons.settingsConfigPreview,
      page: (_) => const ConfigPreviewPage(),
      desc: 'settings_config_preview_local_desc',
      keywords: ['配置', 'JSON', '预览', 'config', 'preview', '诊断'],
    )
    ..subpage = null
    // ---- D6: Network Proxy & Subscription Routing (Basic, ST-198..ST-199) ----
    ..section = SettingsSection.network
    ..tier = SettingsTier.basic
    ..group = 'app_proxy_group_title'
    ..add(
      'app_proxy',
      'enable_app_proxy',
      (context, entry) => ProxyEditorTile(entry: entry, proxy: ProxySettings.app),
      desc: 'enable_app_proxy_desc',
      settings: [Settings.enableAppProxy, Settings.appProxyHost, Settings.appProxyPort],
      keywords: ['代理', '测试', 'proxy', 'HTTP'],
      searchIcon: AppIcons.settingsAppProxy,
    )
    ..group = 'player_proxy_group_title'
    ..add(
      'player_proxy',
      'enable_player_proxy',
      (context, entry) => ProxyEditorTile(entry: entry, proxy: ProxySettings.player),
      desc: 'enable_player_proxy_desc',
      settings: [Settings.enableProxy, Settings.proxyHost, Settings.proxyPort],
      keywords: ['代理', '播放器代理', '测试', 'proxy', 'HTTP'],
      searchIcon: AppIcons.settingsStreamProxy,
    )
    ..group = 'proxy_subscriptions_group_title'
    ..link(
      'proxy_subscriptions',
      'proxy_subscriptions_title',
      AppIcons.settingsAppProxy,
      route: RoutePath.kProxySubscriptions,
      desc: 'proxy_subscriptions_desc',
      keywords: ['订阅', '节点', 'v2ray', 'clash', 'sing-box', 'vpn', '自动选优', 'proxy', 'subscription'],
    )
    // ---- Group 4 Entry 11: Storage & Cache (Basic / Advanced) ----
    // Image CDN proxy (00-mini-image-proxy): rewrite image hosts to a
    // reachable CDN per platform; off by default.
    ..group = 'image_proxy_group_title'
    ..add(
      'image_proxy',
      'image_proxy_title',
      (context, entry) => ImageProxyTile(entry: entry),
      desc: 'image_proxy_desc',
      settings: [Settings.enableImageProxy, Settings.imageProxySites, Settings.imageProxyGlobal],
      keywords: ['图片', '代理', 'CDN', 'image'],
    )
    ..add(
      'image_proxy_sites',
      'image_proxy_sites_title',
      (context, entry) => ImageProxySitesTile(entry: entry),
      desc: 'image_proxy_sites_desc',
      settings: [Settings.imageProxySites, Settings.imageProxyGlobal],
      keywords: ['图片', '代理', 'CDN', 'image', '站点'],
    )
    // API forward proxy (00-mini-image-proxy): send API requests through a
    // forwarder; off by default.
    ..group = 'api_proxy_group_title'
    ..add(
      'api_proxy_sites',
      'api_proxy_sites_title',
      (context, entry) => ApiProxySitesTile(entry: entry),
      desc: 'api_proxy_sites_desc',
      settings: [Settings.apiProxySites],
      keywords: ['API', '代理', '接口'],
    )
    ..add(
      'api_proxy_mode',
      'api_proxy_mode_title',
      (context, entry) => ApiProxyModeTile(entry: entry),
      desc: 'api_proxy_mode_desc',
      settings: [Settings.apiProxyMode, Settings.apiCfProxyHost],
      keywords: ['API', '代理', '模式'],
    )
    ..add(
      'api_proxy_host',
      'api_proxy_host_title',
      (context, entry) => ApiProxyHostTile(entry: entry),
      desc: 'api_proxy_host_desc',
      settings: [Settings.apiProxyHost, Settings.apiProxyPort],
      keywords: ['API', '代理', '地址'],
    )
    ..add(
      'api_cf_proxy_host',
      'api_cf_proxy_host_title',
      (context, entry) => ApiCfProxyHostTile(entry: entry),
      desc: 'api_cf_proxy_host_desc',
      settings: [Settings.apiCfProxyHost],
      keywords: ['API', '代理', 'cloudflare'],
    )
    // Danmaku socket proxy (00-mini-image-proxy): forward the danmaku
    // socket through a proxy; off by default.
    ..group = 'socket_proxy_group_title'
    ..add(
      'socket_proxy_sites',
      'socket_proxy_sites_title',
      (context, entry) => SocketProxySitesTile(entry: entry),
      desc: 'socket_proxy_sites_desc',
      settings: [Settings.socketProxySites],
      keywords: ['弹幕', '代理', 'socket'],
    )
    ..add(
      'socket_cf_proxy_host',
      'socket_cf_proxy_host_title',
      (context, entry) => SocketCfProxyHostTile(entry: entry),
      desc: 'socket_cf_proxy_host_desc',
      settings: [Settings.socketCfProxyHost, Settings.socketCfProxyPort],
      keywords: ['弹幕', '代理', 'cloudflare'],
    )
    // The custom receiver page also participates in the settings search.
    ..section = SettingsSection.playbackRemote
    ..group = '_remote_control'
    ..link(
      'playback_remote',
      'remote_control_title',
      AppIcons.deviceSync,
      route: RoutePath.kPlaybackRemote,
      desc: 'remote_control_settings_desc',
      keywords: ['遥控', '互联', '配对', 'remote', 'LAN', 'pair'],
    )
    // ---- cache and data (U.6e e2–e7) ----
>>>>>>> 4e56c319 (feat(settings): 图片/API/Socket 代理设置界面 + 设置监听(参考 01-image-proxy))
    ..section = SettingsSection.cache
    ..tier = SettingsTier.basic
    ..group = 'settings_group_cache'
    ..add(
      'cache_size',
      'current_cache_size',
      (context, entry) => CacheSizeTile(entry: entry),
      desc: 'settings_cache_size_desc',
      keywords: ['缓存', '大小', 'cache'],
      searchIcon: AppIcons.settingsCacheSize,
    )
    ..add(
      'refresh_covers_now',
      'refresh_thumbnails',
      (context, entry) => RefreshCoversTile(entry: entry),
      desc: 'refresh_thumbnails_desc',
      keywords: ['封面', '缩略图', 'cover', 'thumbnail'],
      searchIcon: AppIcons.settingsRefreshCovers,
    )
    ..add(
      'clear_cache',
      'clear_local_cache',
      (context, entry) => ClearCacheTile(entry: entry),
      desc: 'clear_local_cache_desc',
      keywords: ['缓存', 'cache', '清理', '清除'],
      searchIcon: AppIcons.settingsClearCache,
    )
    ..number(
      'history_limit',
      'history_limit',
      Settings.historyLimit,
      AppIcons.settingsHistoryLimit,
      presets: const [0, 20, 50, 100, 200, 500],
      label: (value) => value == 0 ? i18n('settings_no_limit') : '$value',
      desc: 'settings_history_limit_desc',
      keywords: ['历史', '上限', 'history'],
    )
    ..tier = SettingsTier.advanced
    ..group = 'settings_group_download'
    ..add(
      'download_directory',
      'download_directory',
      (context, entry) => DownloadDirectoryTile(entry: entry),
      settings: [Settings.downloadDirectoryPath],
      keywords: ['下载', '更新', 'download', '目录'],
      searchIcon: AppIcons.settingsDownloadFolder,
    )
    ..add(
      'download_reset',
      'settings_download_reset',
      (context, entry) => DownloadResetTile(entry: entry),
      settings: [Settings.downloadDirectoryPath],
      keywords: ['下载', 'download', '默认'],
      searchIcon: AppIcons.settingsDownloadReset,
    );
}
