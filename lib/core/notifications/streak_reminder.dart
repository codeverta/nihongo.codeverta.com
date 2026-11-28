import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/notifications/push_notifications.dart';
import 'package:nihongo_master/core/storage/shared_preferences_provider.dart';
import 'package:nihongo_master/features/streak/data/streak_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

const _enabledKey = 'streak_reminder_enabled';
const _minutesKey = 'streak_reminder_minutes';
const _permissionAskedKey = 'streak_reminder_permission_asked';
const _defaultMinutes = 19 * 60;
const _notificationId = 7001;
const _channelId = 'streak_reminder';

/// The daily streak reminder: on by default at 19:00 (study timezone).
@immutable
class StreakReminderSettings {
  const StreakReminderSettings({
    this.enabled = true,
    this.minutes = _defaultMinutes,
  });

  final bool enabled;

  /// Minutes after midnight, for example 1140 for 19:00.
  final int minutes;

  TimeOfDay get time => TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);
}

class StreakReminderSettingsNotifier
    extends StateNotifier<StreakReminderSettings> {
  StreakReminderSettingsNotifier(this._prefs)
    : super(
        StreakReminderSettings(
          enabled: _prefs.getBool(_enabledKey) ?? true,
          minutes: _prefs.getInt(_minutesKey) ?? _defaultMinutes,
        ),
      );

  final SharedPreferences _prefs;

  Future<void> setEnabled({required bool enabled}) async {
    state = StreakReminderSettings(enabled: enabled, minutes: state.minutes);
    await _prefs.setBool(_enabledKey, enabled);
  }

  Future<void> setTime(TimeOfDay time) async {
    final minutes = time.hour * 60 + time.minute;
    state = StreakReminderSettings(enabled: state.enabled, minutes: minutes);
    await _prefs.setInt(_minutesKey, minutes);
  }
}

final streakReminderSettingsProvider =
    StateNotifierProvider<
      StreakReminderSettingsNotifier,
      StreakReminderSettings
    >(
      (ref) =>
          StreakReminderSettingsNotifier(ref.watch(sharedPreferencesProvider)),
    );

/// When the next reminder should fire, or null for none: only while there is
/// a streak to lose. Today at the chosen time when today is not studied yet
/// and that time is still ahead; tomorrow when today is already safe.
@visibleForTesting
DateTime? nextStreakReminder({
  required StreakSummary summary,
  required StreakReminderSettings settings,
  required DateTime now,
}) {
  if (!settings.enabled || summary.current < 1) return null;
  final today = DateTime(now.year, now.month, now.day);
  final at = today.add(Duration(minutes: settings.minutes));
  if (summary.studiedToday) {
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    return tomorrow.add(Duration(minutes: settings.minutes));
  }
  return now.isBefore(at) ? at : null;
}

/// Keeps one scheduled local notification in line with the streak. Called
/// whenever the streak is loaded; never throws.
class StreakReminderScheduler {
  StreakReminderScheduler(this._ref);

  final Ref _ref;
  final _plugin = FlutterLocalNotificationsPlugin();
  static bool _timezonesLoaded = false;

  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> sync(StreakSummary summary, {String languageCode = 'id'}) async {
    if (!supported) return;
    try {
      // Shares the plugin set-up (and its tap handling) with announcements.
      await _ref.read(pushNotificationsProvider.notifier).initialize();
      await _askPermissionOnce(summary);
      await _plugin.cancel(id: _notificationId);
      if (!_timezonesLoaded) {
        tz_data.initializeTimeZones();
        _timezonesLoaded = true;
      }
      tz.Location location;
      try {
        location = tz.getLocation(summary.timezone);
      } on Object {
        location = tz.getLocation('Asia/Jakarta');
      }
      final local = tz.TZDateTime.now(location);
      final next = nextStreakReminder(
        summary: summary,
        settings: _ref.read(streakReminderSettingsProvider),
        now: DateTime(
          local.year,
          local.month,
          local.day,
          local.hour,
          local.minute,
        ),
      );
      if (next == null) return;
      final strings = AppLocalizations(Locale(languageCode));
      final streak = summary.current;
      await _plugin.zonedSchedule(
        id: _notificationId,
        scheduledDate: tz.TZDateTime(
          location,
          next.year,
          next.month,
          next.day,
          next.hour,
          next.minute,
        ),
        title: strings
            .text('Streak {n} harimu hampir putus 🔥')
            .replaceAll('{n}', '$streak'),
        body: strings.text(
          'Selesaikan 1 kuis hari ini supaya streak-mu tetap menyala.',
        ),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            strings.text('Pengingat streak'),
            channelDescription: strings.text(
              'Pengingat harian saat streak-mu belum aman.',
            ),
            icon: 'ic_notification',
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: jsonEncode({'route': '/home'}),
      );
    } on Object catch (error) {
      debugPrint('Streak reminder not scheduled: $error');
    }
  }

  /// Android 13+ asks for notification permission once, when the user first
  /// has a streak to protect, never at app start.
  Future<void> _askPermissionOnce(StreakSummary summary) async {
    final prefs = _ref.read(sharedPreferencesProvider);
    if (summary.current < 1 || (prefs.getBool(_permissionAskedKey) ?? false)) {
      return;
    }
    if (!_ref.read(streakReminderSettingsProvider).enabled) return;
    await prefs.setBool(_permissionAskedKey, true);
    await _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.requestNotificationsPermission();
  }

  Future<void> cancel() async {
    if (!supported) return;
    try {
      await _plugin.cancel(id: _notificationId);
    } on Object {
      // Nothing scheduled, or the plugin is unavailable.
    }
  }
}

final streakReminderSchedulerProvider = Provider<StreakReminderScheduler>(
  StreakReminderScheduler.new,
);

/// Settings rows for the notification screen: on/off and the time.
class StreakReminderSettingsTile extends ConsumerWidget {
  const StreakReminderSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(streakReminderSettingsProvider);
    final notifier = ref.read(streakReminderSettingsProvider.notifier);
    Future<void> resync() async {
      final summary = await ref.read(streakProvider.future);
      final scheduler = ref.read(streakReminderSchedulerProvider);
      if (summary == null) {
        await scheduler.cancel();
      } else if (context.mounted) {
        await scheduler.sync(
          summary,
          languageCode: AppLocalizations.of(context).locale.languageCode,
        );
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile.adaptive(
          key: const Key('streak-reminder-switch'),
          contentPadding: EdgeInsets.zero,
          title: Text('Pengingat streak'.localized(context)),
          subtitle: Text(
            'Hanya dikirim jika streak-mu belum aman hari itu.'.localized(
              context,
            ),
          ),
          value: settings.enabled,
          onChanged: (enabled) async {
            await notifier.setEnabled(enabled: enabled);
            await resync();
          },
        ),
        ListTile(
          key: const Key('streak-reminder-time'),
          contentPadding: EdgeInsets.zero,
          enabled: settings.enabled,
          leading: const Icon(Icons.alarm_rounded),
          title: Text('Jam pengingat'.localized(context)),
          trailing: Text(settings.time.format(context)),
          onTap: () async {
            final picked = await showTimePicker(
              context: context,
              initialTime: settings.time,
            );
            if (picked == null) return;
            await notifier.setTime(picked);
            await resync();
          },
        ),
      ],
    );
  }
}
