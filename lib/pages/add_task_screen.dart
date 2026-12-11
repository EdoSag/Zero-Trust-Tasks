import 'package:zero_trust_tasks/globals/providers.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:zero_trust_tasks/components/linked_items_section.dart';
import 'package:zero_trust_tasks/task_priority.dart';
import 'package:zero_trust_tasks/models/sub_task.dart';
import 'package:zero_trust_tasks/components/task_list_dialogs.dart';
import 'package:zero_trust_tasks/models/task.dart';
import 'package:zero_trust_tasks/models/task_list.dart';
import 'package:zero_trust_tasks/models/task_plan.dart';
import 'package:zero_trust_tasks/components/planner_fields.dart';
import 'package:zero_trust_tasks/models/task_template.dart';
import 'package:zero_trust_tasks/task_priority_extension.dart';
import 'package:zero_trust_tasks/core/services/notification_service.dart';
import 'package:zero_trust_tasks/models/recurrence_rule.dart';
import 'package:zero_trust_tasks/pages/templates_page.dart';
import 'package:zero_trust_tasks/l10n/l10n.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:zero_trust_tasks/places/task_place_reminders.dart';
import 'package:zt_places/zt_places.dart';

class AddTaskScreen extends StatefulWidget {
  const AddTaskScreen({
    super.key,
    this.taskToEdit,
    this.template,
    this.initialListId,
    this.initialStarred = false,
    this.draft,
  });

  /// A task that isn't saved yet (from quick add): fills the form, and
  /// saving creates it.
  final Task? draft;

  final Task? taskToEdit;

  /// The list a new task goes into (null: the default list).
  final String? initialListId;

  /// Whether a new task starts starred (adding from the Starred view).
  final bool initialStarred;

  /// When provided (and [taskToEdit] is null), pre-fills all form fields from
  /// this template blueprint (item 32).
  final TaskTemplate? template;

  @override
  State<AddTaskScreen> createState() {
    return _AddTaskScreenState();
  }
}

class _AddTaskScreenState extends State<AddTaskScreen> {
  final _formKey = GlobalKey<FormState>();

  final _titleController = TextEditingController();

  final _descriptionController = TextEditingController();

  final _categoryController = TextEditingController();

  TextEditingController? _categoryAutocompleteController;

  TaskPriority _selectedPriority = TaskPriority.medium;

  DateTime? _startDate;

  DateTime? _dueDate;

  TimeOfDay? _dueTime;

  DateTime? _reminderAt;

  /// Location reminder (T11), kept in the vault apart from the task.
  ZtPlace? _place;
  ZtPlaceTrigger _placeTrigger = ZtPlaceTrigger.arrive;
  bool _placeChanged = false;
  bool _saveToPlaces = false;

  List<String> _tags = [];

  final _notesController = TextEditingController();

  final _tagInputController = TextEditingController();

  final _linkUrlController = TextEditingController();

  List<String> _links = [];
  List<String> _noteIds = [];
  List<String> _contactIds = [];

  RecurrenceFrequency? _recurrenceFrequency;
  int _recurrenceInterval = 1;
  List<int> _recurrenceWeekdays = [];
  DateTime? _recurrenceEndDate;

  List<SubTask> _subTasks = [];

  String? _listId;
  bool _starred = false;

  /// ZT Calendar's Planner fields as the task will store them (see
  /// [TaskPlan]).
  Map<String, Object?> _plan = {};

  /// Auto-schedule was switched by hand: a change of list leaves it alone.
  bool _planAutoTouched = false;

  final Map<String, TextEditingController> _subTaskControllers = {};

  @override
  void initState() {
    super.initState();
    final source = widget.taskToEdit ?? widget.draft;
    _listId = source?.listId ?? widget.initialListId;
    final editing = widget.taskToEdit;
    if (editing != null) {
      final existing = ProviderScope.containerOf(context, listen: false)
          .read(placeRemindersProvider)
          .forTask(editing.id);
      _place = existing?.place;
      _placeTrigger = existing?.trigger ?? ZtPlaceTrigger.arrive;
    }
    _starred = source?.starred ?? widget.initialStarred;
    _plan = {...?source?.planFields};
    if (widget.taskToEdit == null) _applyListPlan();
    if (source != null) {
      final task = source;
      _titleController.text = task.title;
      _descriptionController.text = task.description ?? '';
      _categoryController.text = task.category ?? '';
      _selectedPriority = task.priority;
      _startDate = task.startDate;
      _dueDate = task.dueDate;
      // A day-only due date (midnight, as imports and shared tasks keep it)
      // shows no time; saving keeps the same moment either way.
      final due = task.dueDate;
      if (due != null && (due.hour != 0 || due.minute != 0)) {
        _dueTime = TimeOfDay.fromDateTime(due);
      }
      _reminderAt = task.reminderAt;
      _tags = List.of(task.tags);
      _notesController.text = task.notes ?? '';
      _links = List.of(task.links);
      _noteIds = List.of(task.noteIds);
      _contactIds = List.of(task.contactIds);
      if (task.recurrence != null) {
        _recurrenceFrequency = task.recurrence!.frequency;
        _recurrenceInterval = task.recurrence!.interval;
        _recurrenceWeekdays = List.of(task.recurrence!.weekdays ?? []);
        _recurrenceEndDate = task.recurrence!.endDate;
      }
      _subTasks = List.of(task.subTasks);
    } else if (widget.template != null) {
      final t = widget.template!;
      _titleController.text = t.title;
      _descriptionController.text = t.description ?? '';
      _categoryController.text = t.category ?? '';
      _selectedPriority = t.priority;
      _tags = List.of(t.tags);
      _notesController.text = t.notes ?? '';
      _links = List.of(t.links);
      if (t.recurrence != null) {
        _recurrenceFrequency = t.recurrence!.frequency;
        _recurrenceInterval = t.recurrence!.interval;
        _recurrenceWeekdays = List.of(t.recurrence!.weekdays ?? []);
        _recurrenceEndDate = t.recurrence!.endDate;
      }
      _subTasks = List.generate(t.subTaskTitles.length, (i) {
        return SubTask(
          id: '${DateTime.now().millisecondsSinceEpoch + i}',
          title: t.subTaskTitles[i],
        );
      });
    }
    for (final subTask in _subTasks) {
      _subTaskControllers[subTask.id] = TextEditingController(
        text: subTask.title,
      );
    }
  }

  /// A new task in a list that plans its new tasks starts with
  /// Auto-schedule on (unless it was set already, or by hand).
  void _applyListPlan() {
    if (_planAutoTouched || widget.draft?.planAuto != null) return;
    final list = context.taskLists.byId(_listId);
    if (list.autoPlan) {
      _plan[TaskPlan.autoKey] = true;
    } else {
      _plan.remove(TaskPlan.autoKey);
    }
  }

  /// [task] with the Planner's fields as the editor has them.
  Task _withPlan(Task task) => task.withPlan({for (final k in TaskPlan.keys) k: _plan[k]});

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _categoryController.dispose();
    _notesController.dispose();
    _tagInputController.dispose();
    _linkUrlController.dispose();
    for (final controller in _subTaskControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _saveTask() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }
    final recurrenceRule = _recurrenceFrequency == null
        ? null
        : RecurrenceRule(
            frequency: _recurrenceFrequency!,
            interval: _recurrenceInterval,
            weekdays: _recurrenceFrequency == RecurrenceFrequency.weekly &&
                    _recurrenceWeekdays.isNotEmpty
                ? List.of(_recurrenceWeekdays)
                : null,
            endDate: _recurrenceEndDate,
          );
    // Merge due time into due date if both are set.
    DateTime? effectiveDueDate = _dueDate;
    if (effectiveDueDate != null && _dueTime != null) {
      effectiveDueDate = DateTime(
        effectiveDueDate.year,
        effectiveDueDate.month,
        effectiveDueDate.day,
        _dueTime!.hour,
        _dueTime!.minute,
      );
    }
    final effectiveNotes =
        _notesController.text.trim().isEmpty ? null : _notesController.text.trim();
    final taskManager = context.taskManager;
    final finalSubTasks = _subTasks
        .map(
          (subTask) => subTask.copyWith(
            title: _subTaskControllers[subTask.id]?.text.trim() ??
                subTask.title,
          ),
        )
        .toList();
    if (widget.taskToEdit != null) {
      final updatedTask = widget.taskToEdit!.copyWith(
        title: _titleController.text.trim(),
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        category: _categoryController.text.trim().isEmpty
            ? null
            : _categoryController.text.trim(),
        priority: _selectedPriority,
        startDate: _startDate,
        clearStartDate: _startDate == null,
        dueDate: effectiveDueDate,
        clearDueDate: effectiveDueDate == null,
        reminderAt: _reminderAt,
        recurrence: recurrenceRule,
        clearRecurrence: recurrenceRule == null,
        tags: _tags,
        notes: effectiveNotes,
        clearNotes: effectiveNotes == null,
        links: _links,
        noteIds: _noteIds,
        contactIds: _contactIds,
        subTasks: finalSubTasks,
        starred: _starred,
        listId: _listId == TaskList.defaultId ? null : _listId,
        clearListId: _listId == null || _listId == TaskList.defaultId,
        // A task moved to another list goes to the bottom of its order.
        clearPosition: (widget.taskToEdit!.listId ?? TaskList.defaultId) != (_listId ?? TaskList.defaultId),
      );
      await taskManager.updateTask(_withPlan(updatedTask));
      await _savePlace(updatedTask.id);
    } else {
      final newTask = Task.create(
        title: _titleController.text.trim(),
        description: _descriptionController.text.trim().isEmpty
            ? null
            : _descriptionController.text.trim(),
        category: _categoryController.text.trim().isEmpty
            ? null
            : _categoryController.text.trim(),
        priority: _selectedPriority,
        startDate: _startDate,
        dueDate: effectiveDueDate,
        reminderAt: _reminderAt,
        recurrence: recurrenceRule,
        tags: _tags,
        notes: effectiveNotes,
        links: _links,
        noteIds: _noteIds,
        contactIds: _contactIds,
        subTasks: finalSubTasks,
        listId: _listId == TaskList.defaultId ? null : _listId,
        starred: _starred,
      );
      await taskManager.addTask(_withPlan(newTask));
      await _savePlace(newTask.id);
    }
    if (mounted) {
      // True tells whoever opened the editor that the task was saved.
      Navigator.pop(context, true);
    }
  }

  Future<void> _savePlace(String taskId) async {
    if (!_placeChanged) return;
    final places = ProviderScope.containerOf(context, listen: false).read(placeRemindersProvider.notifier);
    final place = _place;
    if (place == null) {
      await places.remove(taskId);
    } else {
      await places.set(taskId, place, _placeTrigger, saveToPlaces: _saveToPlaces);
    }
  }

  Future<void> _pickPlace() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final places = container.read(placeRemindersProvider.notifier);
    final choice = await ZtPlacePickerPage.show(
      context,
      reminders: container.read(ztPlaceRemindersProvider),
      savedPlaces: container.read(placeRemindersProvider).places,
      initialPlace: _place,
      initialTrigger: _placeTrigger,
      onRemovePlace: places.removePlace,
      newId: () => const Uuid().v4(),
    );
    if (choice == null || !mounted) return;
    setState(() {
      _place = choice.place;
      _placeTrigger = choice.trigger;
      _saveToPlaces = choice.saveToPlaces;
      _placeChanged = true;
    });
  }

  void _addSubTask() {
    setState(() {
      final subTask = SubTask(
        id: DateTime.now().millisecondsSinceEpoch.toString(),
        title: '',
      );
      _subTasks.add(subTask);
      _subTaskControllers[subTask.id] = TextEditingController();
    });
  }

  void _removeSubTask(String subTaskId) {
    setState(() {
      _subTasks.removeWhere((s) => s.id == subTaskId);
      _subTaskControllers.remove(subTaskId)?.dispose();
    });
  }

  void _toggleSubTaskComplete(String subTaskId, bool? value) {
    setState(() {
      final index = _subTasks.indexWhere((s) => s.id == subTaskId);
      if (index != -1) {
        _subTasks[index] = _subTasks[index].copyWith(
          isCompleted: value ?? false,
        );
      }
    });
  }

  void _reorderSubTasks(int oldIndex, int newIndex) {
    setState(() {
      // onReorderItem: newIndex already counts without the moved item.
      final subTask = _subTasks.removeAt(oldIndex);
      _subTasks.insert(newIndex, subTask);
    });
  }

  @override
  Widget build(BuildContext context) {
    final taskManager = context.taskManager;
    final categories = taskManager.getCategories().whereType<String>();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.taskToEdit != null ? context.l10n.editTask : context.l10n.newTask2),
        actions: [
          IconButton(
            icon: Icon(_starred ? Icons.star : Icons.star_border, color: _starred ? Colors.amber.shade700 : null),
            tooltip: _starred ? context.l10n.removeStar : context.l10n.star,
            onPressed: () => setState(() => _starred = !_starred),
          ),
          if (widget.taskToEdit == null && widget.template == null && widget.draft == null)
            IconButton(
              icon: const Icon(Icons.article_outlined),
              tooltip: context.l10n.useATemplate,
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const TemplatesPage()),
              ),
            ),
        ],
      ),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
          children: [
            TextFormField(
              controller: _titleController,
              decoration: InputDecoration(
                labelText: context.l10n.title,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.title),
              ),
              validator: (value) {
                if (value == null || value.trim().isEmpty) {
                  return context.l10n.titleIsRequired;
                }
                return null;
              },
            ),
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Builder(builder: (context) {
                final list = context.taskLists.byId(_listId);
                return ActionChip(
                  avatar: Icon(Icons.circle, size: 12, color: list.colorValue ?? Theme.of(context).colorScheme.primary),
                  label: Text(context.l10n.listIs(list.name)),
                  tooltip: context.l10n.chooseAList,
                  onPressed: () async {
                    final picked = await TaskListDialogs.pick(context, currentId: _listId, title: context.l10n.saveInList);
                    if (picked == null) return;
                    setState(() {
                      _listId = picked;
                      if (widget.taskToEdit == null) _applyListPlan();
                    });
                  },
                );
              }),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _descriptionController,
              decoration: InputDecoration(
                labelText: context.l10n.description,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.description),
              ),
              maxLines: 3,
            ),
            const SizedBox(height: 16),
            Autocomplete<String>(
              initialValue: TextEditingValue(text: _categoryController.text),
              optionsBuilder: (textEditingValue) {
                if (textEditingValue.text.isEmpty) {
                  return categories;
                }
                final query = textEditingValue.text.toLowerCase();
                return categories.where(
                  (category) => category.toLowerCase().contains(query),
                );
              },
              onSelected: (selection) {
                _categoryController.text = selection;
              },
              fieldViewBuilder:
                  (context, controller, focusNode, onFieldSubmitted) {
                if (_categoryAutocompleteController != controller) {
                  _categoryAutocompleteController = controller;
                  controller.text = _categoryController.text;
                  controller.addListener(() {
                    _categoryController.text = controller.text;
                  });
                }
                return TextFormField(
                  controller: controller,
                  focusNode: focusNode,
                  decoration: InputDecoration(
                    labelText: context.l10n.category,
                    border: OutlineInputBorder(),
                    prefixIcon: Icon(Icons.label),
                  ),
                );
              },
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<TaskPriority>(
              initialValue: _selectedPriority,
              decoration: InputDecoration(
                labelText: context.l10n.priority,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.flag),
              ),
              items: TaskPriority.values
                  .map(
                    (priority) => DropdownMenuItem(
                      value: priority,
                      child: Row(
                        children: [
                          Icon(
                            priority.icon,
                            size: 16,
                            color: priority.getColor(context),
                          ),
                          const SizedBox(width: 8),
                          Text(priority.displayName),
                        ],
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                if (value != null) {
                  setState(() {
                    _selectedPriority = value;
                  });
                }
              },
            ),
            const SizedBox(height: 16),
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: Text(
                _startDate == null
                    ? context.l10n.noStartDate
                    : context.l10n.startOn('${_startDate!.year}-${_startDate!.month.toString().padLeft(2, '0')}-${_startDate!.day.toString().padLeft(2, '0')}'),
              ),
              trailing: _startDate == null
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: context.l10n.clearStartDate,
                      onPressed: () => setState(() => _startDate = null),
                    ),
              onTap: () async {
                final date = await showDatePicker(
                  context: context,
                  initialDate: _startDate ?? DateTime.now(),
                  firstDate: DateTime(2000),
                  lastDate: DateTime.now().add(const Duration(days: 365)),
                );
                if (date != null) setState(() => _startDate = date);
              },
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              leading: const Icon(Icons.calendar_today),
              title: Text(
                _dueDate == null
                    ? context.l10n.noDueDate
                    : _dueTime == null
                        ? context.l10n.dueOn('${_dueDate!.year}-${_dueDate!.month.toString().padLeft(2, '0')}-${_dueDate!.day.toString().padLeft(2, '0')}')
                        : context.l10n.dueOn('${_dueDate!.year}-${_dueDate!.month.toString().padLeft(2, '0')}-${_dueDate!.day.toString().padLeft(2, '0')} ${_dueTime!.format(context)}'),
              ),
              trailing: _dueDate == null
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: context.l10n.clearDueDate,
                      onPressed: () => setState(() {
                        _dueDate = null;
                        _dueTime = null;
                      }),
                    ),
              onTap: () async {
                final ctx = context;
                final now = DateTime.now();
                final initial = _dueDate ?? now;
                final range = pickerRange(
                  initial,
                  first: now,
                  // Two years, as far ahead as a shared due day can be.
                  last: DateTime(now.year + 2, now.month, now.day),
                );
                final date = await showDatePicker(
                  context: ctx,
                  initialDate: initial,
                  firstDate: range.first,
                  lastDate: range.last,
                );
                if (date == null || !ctx.mounted) return;
                final time = await showTimePicker(
                  context: ctx,
                  initialTime: _dueTime ?? TimeOfDay.now(),
                );
                setState(() {
                  _dueDate = date;
                  _dueTime = time;
                });
              },
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              leading: const Icon(Icons.notifications_outlined),
              title: Text(
                _reminderAt == null
                    ? context.l10n.noReminder
                    : context.l10n.remindOn('${_reminderAt!.year}-${_reminderAt!.month.toString().padLeft(2, '0')}-${_reminderAt!.day.toString().padLeft(2, '0')} ${_reminderAt!.hour.toString().padLeft(2, '0')}:${_reminderAt!.minute.toString().padLeft(2, '0')}'),
              ),
              trailing: _reminderAt == null
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: context.l10n.clearReminder,
                      onPressed: () {
                        setState(() {
                          _reminderAt = null;
                        });
                      },
                    ),
              onTap: () async {
                final ctx = context;
                final initial = _reminderAt ?? DateTime.now();
                final range = pickerRange(
                  initial,
                  first: DateTime.now(),
                  last: DateTime.now().add(const Duration(days: 365)),
                );
                final date = await showDatePicker(
                  context: ctx,
                  initialDate: initial,
                  firstDate: range.first,
                  lastDate: range.last,
                );
                if (date == null || !ctx.mounted) return;
                final time = await showTimePicker(
                  context: ctx,
                  initialTime: _reminderAt != null
                      ? TimeOfDay.fromDateTime(_reminderAt!)
                      : TimeOfDay.now(),
                );
                if (time == null) return;
                final combined = DateTime(
                  date.year,
                  date.month,
                  date.day,
                  time.hour,
                  time.minute,
                );
                setState(() {
                  _reminderAt = combined;
                });
                await NotificationService.instance.requestPermissions();
              },
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            const SizedBox(height: 12),
            ListTile(
              key: const ValueKey('location-reminder'),
              leading: const Icon(Icons.place_outlined),
              title: Text(
                _place == null
                    ? context.l10n.noLocationReminder
                    : (_placeTrigger == ZtPlaceTrigger.arrive
                        ? context.l10n.remindArriveAt(_place!.name.isEmpty ? context.l10n.aPlace : _place!.name)
                        : context.l10n.remindLeave(_place!.name.isEmpty ? context.l10n.aPlace : _place!.name)),
              ),
              subtitle: _place == null ? null : Text(context.l10n.locationStaysOnPhone),
              trailing: _place == null
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      tooltip: context.l10n.clearLocationReminder,
                      onPressed: () => setState(() {
                        _place = null;
                        _placeChanged = true;
                      }),
                    ),
              onTap: _pickPlace,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            const SizedBox(height: 12),
            // The Planner doesn't plan shared lists yet.
            if (TaskList.spaceIdOf(_listId) == null) ...[
              PlannerFieldsSection(
                fields: _plan,
                onChanged: (next) => setState(() {
                  if (next[TaskPlan.autoKey] != _plan[TaskPlan.autoKey]) _planAutoTouched = true;
                  _plan = next;
                }),
              ),
              const SizedBox(height: 12),
            ],
            DropdownButtonFormField<RecurrenceFrequency?>(
              initialValue: _recurrenceFrequency,
              decoration: InputDecoration(
                labelText: context.l10n.repeat,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.repeat),
              ),
              items: [
                DropdownMenuItem(value: null, child: Text(context.l10n.noRepeat)),
                ...RecurrenceFrequency.values.map(
                  (f) => DropdownMenuItem(
                    value: f,
                    child: Text(f.displayName),
                  ),
                ),
              ],
              onChanged: (value) {
                setState(() {
                  _recurrenceFrequency = value;
                  if (value == null) {
                    _recurrenceWeekdays = [];
                    _recurrenceEndDate = null;
                    _recurrenceInterval = 1;
                  }
                  if (value != RecurrenceFrequency.weekly) {
                    _recurrenceWeekdays = [];
                  }
                });
              },
            ),
            if (_recurrenceFrequency != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Text(context.l10n.every),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 60,
                    child: TextFormField(
                      initialValue: _recurrenceInterval.toString(),
                      keyboardType: TextInputType.number,
                      textAlign: TextAlign.center,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) {
                        final n = int.tryParse(v);
                        if (n != null && n > 0) {
                          setState(() => _recurrenceInterval = n);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    _recurrenceFrequency == RecurrenceFrequency.daily
                        ? (_recurrenceInterval == 1 ? 'day' : 'days')
                        : _recurrenceFrequency == RecurrenceFrequency.weekly
                            ? (_recurrenceInterval == 1 ? 'week' : 'weeks')
                            : _recurrenceFrequency == RecurrenceFrequency.monthly
                                ? (_recurrenceInterval == 1 ? 'month' : 'months')
                                : (_recurrenceInterval == 1 ? 'year' : 'years'),
                  ),
                ],
              ),
              if (_recurrenceFrequency == RecurrenceFrequency.weekly) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final entry in const {
                      1: 'Mon',
                      2: 'Tue',
                      3: 'Wed',
                      4: 'Thu',
                      5: 'Fri',
                      6: 'Sat',
                      7: 'Sun',
                    }.entries)
                      FilterChip(
                        label: Text(DateFormat.E().format(DateTime(2024, 1, entry.key))), // 1 Jan 2024 was a Monday.
                        selected: _recurrenceWeekdays.contains(entry.key),
                        onSelected: (selected) {
                          setState(() {
                            if (selected) {
                              _recurrenceWeekdays.add(entry.key);
                            } else {
                              _recurrenceWeekdays.remove(entry.key);
                            }
                          });
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              ListTile(
                leading: const Icon(Icons.event_busy_outlined),
                title: Text(
                  _recurrenceEndDate == null
                      ? context.l10n.noEndDate
                      : context.l10n.endsOn('${_recurrenceEndDate!.year}-${_recurrenceEndDate!.month.toString().padLeft(2, '0')}-${_recurrenceEndDate!.day.toString().padLeft(2, '0')}'),
                ),
                trailing: _recurrenceEndDate == null
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        tooltip: context.l10n.clearEndDate,
                        onPressed: () =>
                            setState(() => _recurrenceEndDate = null),
                      ),
                onTap: () async {
                  final date = await showDatePicker(
                    context: context,
                    initialDate: _recurrenceEndDate ??
                        DateTime.now().add(const Duration(days: 30)),
                    firstDate: DateTime.now(),
                    lastDate: DateTime.now().add(const Duration(days: 3650)),
                  );
                  if (date != null) setState(() => _recurrenceEndDate = date);
                },
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(color: Theme.of(context).dividerColor),
                ),
              ),
            ],
            const SizedBox(height: 16),
            // Tags
            if (_tags.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: _tags
                      .map(
                        (tag) => Chip(
                          label: Text(tag),
                          onDeleted: () => setState(() => _tags.remove(tag)),
                        ),
                      )
                      .toList(),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _tagInputController,
                    decoration: InputDecoration(
                      labelText: context.l10n.addTag,
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.tag),
                      isDense: true,
                    ),
                    onFieldSubmitted: (value) {
                      final tag = value.trim();
                      if (tag.isNotEmpty && !_tags.contains(tag)) {
                        setState(() {
                          _tags.add(tag);
                          _tagInputController.clear();
                        });
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  icon: const Icon(Icons.add),
                  tooltip: context.l10n.addTag,
                  onPressed: () {
                    final tag = _tagInputController.text.trim();
                    if (tag.isNotEmpty && !_tags.contains(tag)) {
                      setState(() {
                        _tags.add(tag);
                        _tagInputController.clear();
                      });
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 16),
            // Notes
            TextFormField(
              controller: _notesController,
              decoration: InputDecoration(
                labelText: context.l10n.notes,
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.notes),
                alignLabelWithHint: true,
              ),
              maxLines: 4,
              minLines: 2,
            ),
            const SizedBox(height: 16),
            // Links
            if (_links.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Column(
                  children: _links
                      .map(
                        (link) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.link, size: 20),
                          title: Text(
                            link,
                            style: const TextStyle(
                              color: Colors.blue,
                              decoration: TextDecoration.underline,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            tooltip: context.l10n.removeLink,
                            onPressed: () => setState(() => _links.remove(link)),
                          ),
                          dense: true,
                        ),
                      )
                      .toList(),
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _linkUrlController,
                    decoration: InputDecoration(
                      labelText: context.l10n.addLinkUrl,
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.add_link),
                      isDense: true,
                    ),
                    keyboardType: TextInputType.url,
                    onFieldSubmitted: (value) {
                      final link = value.trim();
                      if (link.isNotEmpty && !_links.contains(link)) {
                        setState(() {
                          _links.add(link);
                          _linkUrlController.clear();
                        });
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            LinkedItemsSection(
              noteIds: _noteIds,
              contactIds: _contactIds,
              onChanged: (notes, contacts) => setState(() {
                _noteIds = notes;
                _contactIds = contacts;
              }),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  context.l10n.subTasks,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                TextButton.icon(
                  onPressed: _addSubTask,
                  icon: const Icon(Icons.add),
                  label: Text(context.l10n.add),
                ),
              ],
            ),
            if (_subTasks.isEmpty)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  context.l10n.noSubTasks,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.5),
                  ),
                  textAlign: TextAlign.center,
                ),
              )
            else
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: _subTasks.length,
                onReorderItem: _reorderSubTasks,
                itemBuilder: (context, index) {
                  final subTask = _subTasks[index];
                  return Card(
                    key: ValueKey(subTask.id),
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: Checkbox(
                        value: subTask.isCompleted,
                        onChanged: (value) =>
                            _toggleSubTaskComplete(subTask.id, value),
                      ),
                      title: TextFormField(
                        controller: _subTaskControllers[subTask.id],
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          hintText: context.l10n.subTaskTitle,
                        ),
                        style: TextStyle(
                          decoration: subTask.isCompleted
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.delete),
                            tooltip: context.l10n.deleteSubTask,
                            onPressed: () => _removeSubTask(subTask.id),
                          ),
                          ReorderableDragStartListener(
                            index: index,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4.0),
                              child: Icon(Icons.drag_handle),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: FilledButton.icon(
          onPressed: _saveTask,
          icon: const Icon(Icons.save),
          label: Text(widget.taskToEdit != null ? context.l10n.updateTask : context.l10n.saveTask),
        ),
      ),
    );
  }
}

/// [first] to [last], widened to take in [initial]: a date picker asserts
/// when the date it opens on is outside its range, which happens for a task
/// whose date is already past or was set further ahead (a share from ZT
/// Privacy can set a due day up to two years away).
@visibleForTesting
({DateTime first, DateTime last}) pickerRange(DateTime initial,
    {required DateTime first, required DateTime last}) {
  final day = DateTime(initial.year, initial.month, initial.day);
  return (
    first: day.isBefore(first) ? day : first,
    last: initial.isAfter(last) ? initial : last,
  );
}
