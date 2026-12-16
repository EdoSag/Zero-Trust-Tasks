import 'package:zero_trust_tasks/models/recurrence_rule.dart';
import 'package:zero_trust_tasks/task_priority.dart';
import 'package:zt_quick_add/zt_quick_add.dart' as shared;

/// What a line like "call mum tomorrow 6pm !high #family" means.
class QuickAdd {
  const QuickAdd({
    required this.title,
    this.due,
    this.hasTime = false,
    this.hasDate = false,
    this.repeatStartsToday = false,
    this.reminderAt,
    this.recurrence,
    this.priority,
    this.tags = const [],
    this.minutes,
  });

  /// The text with every recognised date, time, repeat, priority and tag
  /// taken out.
  final String title;

  /// Due date; at midnight when [hasTime] is false.
  final DateTime? due;
  final bool hasTime;

  /// Whether the text named a day ("tomorrow", "12/5"), and not only a
  /// time or "in 2 hours".
  final bool hasDate;

  /// Whether the day comes from a repeat that falls on today ("every
  /// thursday", typed on a Thursday). Such a task starts today, or a week
  /// on when its time today has passed, so the day depends on the time.
  final bool repeatStartsToday;

  /// When to remind, where that is not the due time itself ("remind me an
  /// hour before", read by ZT Assist).
  final DateTime? reminderAt;
  final RecurrenceRule? recurrence;
  final TaskPriority? priority;
  final List<String> tags;

  /// How long the task takes ("2h", "45 min", "שעה וחצי"), for ZT
  /// Calendar's Planner.
  final int? minutes;

  bool get isEmpty => title.isEmpty;
}

/// Reads dates and times out of a typed task, in English and Hebrew, with
/// the suite's shared reader (zt_quick_add, the one ZT Calendar uses too).
/// Everything happens on the device; nothing is sent anywhere.
///
/// Understood: days ("today", "tomorrow", "fri", "next monday", "12/5",
/// "may 12", מחר, יום שני), times ("6pm", "18:00", "at 6", "tonight",
/// "in 20 minutes", בבוקר), repeats ("every day", "every 2 weeks", "every
/// thursday", כל יום), priority ("!high", "!urgent"), tags ("#home") and
/// how long it takes ("2h", "45 min", "1-2pm", שעה וחצי). Places are not
/// read: "at Cafe Noir" stays in the title.
///
/// Numeric dates are read day first (12/5 is 12 May) unless that can't be
/// a date.
class QuickAddParser {
  const QuickAddParser._();

  static QuickAdd parse(String input, {DateTime? now}) {
    final read = shared.parseQuickAdd(
      input,
      now: now ?? DateTime.now(),
      readPlace: false,
    );
    final rule = read.rule;
    return QuickAdd(
      title: read.title,
      due: read.due,
      hasTime: read.hasTime,
      hasDate: read.hasDate,
      repeatStartsToday: read.repeatStartsToday,
      recurrence: rule == null
          ? null
          : RecurrenceRule(
              // The same four names in both.
              frequency: RecurrenceFrequency.values.byName(rule.frequency.name),
              interval: rule.interval,
              weekdays: rule.byDay.isEmpty
                  ? null
                  : [for (final d in rule.byDay) d.weekday],
            ),
      priority: read.priority == null
          ? null
          : TaskPriority.values.byName(read.priority!.name),
      tags: read.tags,
      minutes: read.minutes,
    );
  }
}
