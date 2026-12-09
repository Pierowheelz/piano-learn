import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../exercises/exercise_progress.dart';
import '../exercises/exercises.dart';
import '../exercises/keys.dart';
import '../exercises/sight_reading.dart';
import '../library/song_query.dart' show masteredAccuracy;
import 'connection_panel.dart';
import 'free_play_page.dart';
import 'play_page.dart';

const _sectionPref = 'practice.section';
const _keyPref = 'practice.key';
const _kindPref = 'practice.kind'; // + .scales / .warmups
const _handsPref = 'practice.hands';
const _octavesPref = 'practice.octaves';
const _minorFormPref = 'practice.minorForm';
const _levelPref = 'practice.level';

/// Below this width the sidebar turns into a row of chips (as in the library).
const _sidebarBreakpoint = 840.0;

enum _Section {
  scales('Scales & arpeggios', Icons.stairs_outlined, ExerciseGroup.scales),
  warmups('Warm-ups', Icons.local_fire_department_outlined, ExerciseGroup.warmups),
  sight('Sight reading', Icons.auto_stories_outlined, null);

  const _Section(this.label, this.icon, this.group);
  final String label;
  final IconData icon;
  final ExerciseGroup? group; // null: sight reading
}

/// Scales, warm-ups and generated sight-reading pieces: choose one and start.
class PracticePage extends StatefulWidget {
  const PracticePage({super.key, required this.services});
  final AppServices services;

  @override
  State<PracticePage> createState() => _PracticePageState();
}

class _PracticePageState extends State<PracticePage> {
  late _Section _section;
  late MusicKey _key;
  late final Map<ExerciseGroup, ExerciseKind> _kinds;
  late HandChoice _hands;
  late int _octaves;
  late MinorForm _minorForm;
  late int _level;

  AppServices get services => widget.services;
  ExerciseProgress get progress => services.exercises;

  @override
  void initState() {
    super.initState();
    final prefs = services.prefs;
    _section = _Section.values.asNameMap()[prefs.getString(_sectionPref)] ?? _Section.scales;
    _key = MusicKey.byId(prefs.getString(_keyPref) ?? '') ?? MusicKey.major.first;
    _kinds = {
      for (final g in ExerciseGroup.values)
        g: ExerciseKind.values.where((k) => k.group == g && k.name == prefs.getString('$_kindPref.${g.name}')).firstOrNull ??
            ExerciseKind.values.firstWhere((k) => k.group == g),
    };
    _hands = HandChoice.values.asNameMap()[prefs.getString(_handsPref)] ?? HandChoice.both;
    _octaves = prefs.getInt(_octavesPref) == 2 ? 2 : 1;
    _minorForm = MinorForm.values.asNameMap()[prefs.getString(_minorFormPref)] ?? MinorForm.harmonic;
    _level = (prefs.getInt(_levelPref) ?? 1).clamp(1, SightReadingLevel.all.length);
  }

  void _setSection(_Section s) {
    setState(() => _section = s);
    services.prefs.setString(_sectionPref, s.name);
  }

  void _setKey(MusicKey k) {
    setState(() => _key = k);
    services.prefs.setString(_keyPref, k.id);
  }

  void _setKind(ExerciseKind k) {
    setState(() => _kinds[k.group] = k);
    services.prefs.setString('$_kindPref.${k.group.name}', k.name);
  }

  void _setHands(HandChoice h) {
    setState(() => _hands = h);
    services.prefs.setString(_handsPref, h.name);
  }

  void _setOctaves(int o) {
    setState(() => _octaves = o);
    services.prefs.setInt(_octavesPref, o);
  }

  void _setMinorForm(MinorForm f) {
    setState(() => _minorForm = f);
    services.prefs.setString(_minorFormPref, f.name);
  }

  void _setLevel(int l) {
    setState(() => _level = l);
    services.prefs.setInt(_levelPref, l);
  }

  ExerciseSpec _specFor(ExerciseKind kind) =>
      ExerciseSpec(kind: kind, key: _key, hands: _hands, octaves: _octaves, minorForm: _minorForm);

  /// The exercise the current choices describe (scales and warm-ups only).
  ExerciseSpec get _spec => _specFor(_kinds[_section.group]!);

  String _sightId(int level) => SightReadingSpec.idFor(_key, level);

  void _play(PlaySource source) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => PlayPage(services: services, source: source)));

  void _start() => _play(_section == _Section.sight
      ? PlaySource.sightReading(services, SightReadingSpec.random(_key, _level))
      : PlaySource.exercise(services, _spec));

  /// Opens something played before, and makes it the current choice.
  void _openRecent(_Recent r) {
    final spec = r.spec;
    if (spec != null) {
      _setSection(spec.kind.group == ExerciseGroup.scales ? _Section.scales : _Section.warmups);
      _setKind(spec.kind);
      _setKey(spec.key);
      if (spec.kind.hands) _setHands(spec.hands);
      if (spec.kind.octaves) _setOctaves(spec.octaves);
      if (spec.kind.minorForm && spec.key.minor) _setMinorForm(spec.minorForm);
      _play(PlaySource.exercise(services, spec));
    } else {
      _setSection(_Section.sight);
      _setKey(r.key);
      _setLevel(r.level);
      _play(PlaySource.sightReading(services, SightReadingSpec.random(r.key, r.level)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Practice'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.piano),
            label: const Text('Free play'),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => FreePlayPage(services: services))),
          ),
          ThemeToggle(services),
          ConnectionChip(midi: services.midi),
          const SizedBox(width: 16),
        ],
      ),
      endDrawer: ConnectionPanel(midi: services.midi),
      body: ListenableBuilder(
        listenable: progress,
        builder: (context, _) {
          final recent = [for (final (id, record) in progress.recent) ?_Recent.parse(id, record)].take(8).toList();
          return LayoutBuilder(builder: (context, constraints) {
            if (constraints.maxWidth < _sidebarBreakpoint) return _main(recent, narrow: true);
            return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(
                width: 248,
                child: _Sidebar(section: _section, onSection: _setSection, recent: recent, onRecent: _openRecent),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: _main(recent, narrow: false)),
            ]);
          });
        },
      ),
    );
  }

  Widget _main(List<_Recent> recent, {required bool narrow}) {
    final sight = _section == _Section.sight;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (narrow)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: SizedBox(
            height: 40,
            // Let a mouse drag the row too (narrow desktop windows).
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(dragDevices: PointerDeviceKind.values.toSet()),
              child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 24), children: [
                for (final s in _Section.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      avatar: Icon(s.icon, size: 18),
                      label: Text(s.label),
                      showCheckmark: false,
                      selected: s == _section,
                      onSelected: (_) => _setSection(s),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      Expanded(
        child: ListView(
          // Keyed so each section keeps its own scroll position.
          key: PageStorageKey(_section),
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          children: [
            if (sight) ..._levelChoices() else ..._kindChoices(),
            const _Heading('Key'),
            _KeyPicker(value: _key, onChanged: _setKey),
            if (!sight) ..._options(),
            if (narrow && recent.isNotEmpty) ...[
              const _Heading('Recent'),
              for (final r in recent.take(5)) _RecentTile(recent: r, onTap: () => _openRecent(r)),
            ],
          ],
        ),
      ),
      _startBar(),
    ]);
  }

  List<Widget> _kindChoices() => [
        const _Heading('Exercise'),
        _OptionGrid(minWidth: 210, children: [
          for (final k in ExerciseKind.values.where((k) => k.group == _section.group))
            _ChoiceCard(
              title: k.label,
              description: k.description,
              best: progress[_specFor(k).id]?.best,
              selected: k == _kinds[k.group],
              onTap: () => _setKind(k),
            ),
        ]),
      ];

  List<Widget> _levelChoices() => [
        const _Heading('Level'),
        _OptionGrid(minWidth: 280, children: [
          for (final l in SightReadingLevel.all)
            _ChoiceCard(
              number: l.level,
              title: l.label,
              description: l.description,
              best: progress[_sightId(l.level)]?.best,
              selected: l.level == _level,
              onTap: () => _setLevel(l.level),
            ),
        ]),
      ];

  /// The choices the selected kind of exercise supports.
  List<Widget> _options() {
    final kind = _kinds[_section.group]!;
    Widget segmented<T>(String label, List<T> values, String Function(T) labelOf, T value, ValueChanged<T> onChanged) =>
        Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          _Heading(label),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: SegmentedButton<T>(
              showSelectedIcon: false,
              segments: [for (final v in values) ButtonSegment(value: v, label: Text(labelOf(v)))],
              selected: {value},
              onSelectionChanged: (v) => onChanged(v.first),
            ),
          ),
        ]);
    return [
      Wrap(spacing: 32, children: [
        if (kind.hands) segmented('Hands', HandChoice.values, (h) => h.label, _hands, _setHands),
        if (kind.octaves) segmented('Range', const [1, 2], (o) => o == 1 ? '1 octave' : '2 octaves', _octaves, _setOctaves),
        if (kind.minorForm && _key.minor)
          segmented('Minor form', MinorForm.values, (f) => f.label, _minorForm, _setMinorForm),
      ]),
    ];
  }

  /// What is about to be played, its best score, and the Start button.
  Widget _startBar() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sight = _section == _Section.sight;
    final (title, subtitle, id) = sight
        ? (
            'Sight reading in ${_key.name}',
            'Level $_level · ${SightReadingLevel.all[_level - 1].label} · a new piece every time',
            _sightId(_level),
          )
        : (_spec.title, _spec.subtitle, _spec.id);
    final best = progress[id]?.best;
    return Material(
      color: scheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: theme.textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                Text(subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ]),
            ),
            if (best != null) ...[
              const SizedBox(width: 12),
              Column(mainAxisSize: MainAxisSize.min, children: [
                Text('Best', style: theme.textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant)),
                _Best(best, style: theme.textTheme.titleMedium),
              ]),
            ],
            const SizedBox(width: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size(120, 48)),
              icon: Icon(sight ? Icons.casino_outlined : Icons.play_arrow),
              label: const Text('Start'),
              onPressed: _start,
            ),
          ]),
        ),
      ),
    );
  }
}

/// Something played before, rebuilt from its progress id.
class _Recent {
  _Recent.exercise(ExerciseSpec this.spec, this.record)
      : key = spec.key,
        level = 0,
        title = spec.title,
        subtitle = spec.subtitle;

  _Recent.sight(this.key, this.level, this.record)
      : spec = null,
        title = 'Sight reading in ${key.name}',
        subtitle = 'Level $level · ${SightReadingLevel.all[level - 1].label}';

  final ExerciseSpec? spec; // null: sight reading at [key] and [level]
  final MusicKey key;
  final int level;
  final String title, subtitle;
  final ExerciseRecord record;

  /// Rebuilds an [ExerciseSpec.id] or a [SightReadingSpec.id]; null if it's neither.
  static _Recent? parse(String id, ExerciseRecord record) {
    if (SightReadingSpec.parseId(id) case (final key, final level)) return _Recent.sight(key, level, record);
    final spec = ExerciseSpec.tryParse(id);
    return spec == null ? null : _Recent.exercise(spec, record);
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.section, required this.onSection, required this.recent, required this.onRecent});
  final _Section section;
  final ValueChanged<_Section> onSection;
  final List<_Recent> recent;
  final ValueChanged<_Recent> onRecent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(text, style: theme.textTheme.labelMedium?.copyWith(color: muted)),
        );
    return ListView(padding: const EdgeInsets.only(bottom: 24), children: [
      header('Practice'),
      for (final s in _Section.values)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ListTile(
            dense: true,
            shape: const StadiumBorder(),
            selected: s == section,
            selectedTileColor: theme.colorScheme.secondaryContainer,
            selectedColor: theme.colorScheme.onSecondaryContainer,
            leading: Icon(s.icon, size: 20),
            title: Text(s.label, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => onSection(s),
          ),
        ),
      header('Recent'),
      if (recent.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
          child: Text('What you play shows up here, ready to start again.',
              style: theme.textTheme.bodySmall?.copyWith(color: muted)),
        ),
      for (final r in recent)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _RecentTile(recent: r, onTap: () => onRecent(r), dense: true),
        ),
    ]);
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({required this.recent, required this.onTap, this.dense = false});
  final _Recent recent;
  final VoidCallback onTap;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final best = recent.record.best;
    return ListTile(
      dense: dense,
      contentPadding: dense ? null : EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
      leading: dense ? null : const Icon(Icons.history),
      title: Text(recent.title, maxLines: dense ? 2 : 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(recent.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: best == null ? null : _Best(best),
      onTap: onTap,
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(text, style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
    );
  }
}

/// A best score as a percentage, green once mastered.
class _Best extends StatelessWidget {
  const _Best(this.best, {this.style});
  final double best;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Best score',
      child: Text(
        '${(best * 100).round()}%',
        style: (style ?? Theme.of(context).textTheme.labelLarge)
            ?.copyWith(fontWeight: FontWeight.bold, color: best >= masteredAccuracy ? Colors.green : null),
      ),
    );
  }
}

/// Lays cards out in equal columns, as many as fit at [minWidth] each.
class _OptionGrid extends StatelessWidget {
  const _OptionGrid({required this.minWidth, required this.children});
  final double minWidth;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final columns = (constraints.maxWidth / minWidth).floor().clamp(1, children.length);
      return Column(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < children.length; i += columns)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 8),
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (var j = i; j < i + columns; j++) ...[
                  if (j > i) const SizedBox(width: 8),
                  Expanded(child: j < children.length ? children[j] : const SizedBox()),
                ],
              ]),
            ),
          ),
      ]);
    });
  }
}

/// A selectable card: a kind of exercise or a sight-reading level.
class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    required this.title,
    required this.description,
    required this.selected,
    required this.onTap,
    this.number,
    this.best,
  });

  final String title, description;
  final bool selected;
  final VoidCallback onTap;
  final int? number;
  final double? best;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final ink = selected ? scheme.onSecondaryContainer : scheme.onSurface;
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? scheme.secondaryContainer : Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2 : 1),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (number != null) ...[
                CircleAvatar(
                  radius: 16,
                  backgroundColor: selected ? scheme.primary : scheme.surfaceContainerHighest,
                  foregroundColor: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
                  child: Text('$number', style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: ink))),
                    if (best != null) _Best(best!),
                  ]),
                  const SizedBox(height: 2),
                  Text(description,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: selected ? ink : scheme.onSurfaceVariant)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Major / minor, then the twelve keys of that mode round the circle of fifths.
class _KeyPicker extends StatelessWidget {
  const _KeyPicker({required this.value, required this.onChanged});
  final MusicKey value;
  final ValueChanged<MusicKey> onChanged;

  /// Switching mode keeps the tonic where it can (C major to C minor),
  /// otherwise the key signature.
  void _setMinor(bool minor) {
    if (minor == value.minor) return;
    final from = value.minor ? MusicKey.minorKeys : MusicKey.major;
    final to = minor ? MusicKey.minorKeys : MusicKey.major;
    onChanged(to.where((k) => k.tonicName == value.tonicName).firstOrNull ?? to[from.indexOf(value)]);
  }

  static String _signature(MusicKey k) =>
      k.fifths == 0 ? 'no ♯ or ♭' : '${k.fifths.abs()} ${k.fifths > 0 ? '♯' : '♭'}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final keys = value.minor ? MusicKey.minorKeys : MusicKey.major;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('Major')),
          ButtonSegment(value: true, label: Text('Minor')),
        ],
        selected: {value.minor},
        onSelectionChanged: (v) => _setMinor(v.first),
      ),
      const SizedBox(height: 12),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: LayoutBuilder(builder: (context, constraints) {
          final columns = constraints.maxWidth >= 440 ? 6 : constraints.maxWidth >= 300 ? 4 : 3;
          return GridView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.zero,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisExtent: 60,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            children: [
              for (final k in keys)
                Semantics(
                  selected: k == value,
                  button: true,
                  label: k.name,
                  child: Material(
                    color: k == value ? scheme.secondaryContainer : Colors.transparent,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                          color: k == value ? scheme.primary : scheme.outlineVariant, width: k == value ? 2 : 1),
                    ),
                    child: InkWell(
                      onTap: () => onChanged(k),
                      child: Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(k.tonicName,
                                style: theme.textTheme.titleMedium
                                    ?.copyWith(color: k == value ? scheme.onSecondaryContainer : scheme.onSurface)),
                            Text(_signature(k),
                                style: theme.textTheme.labelSmall?.copyWith(
                                    color: k == value ? scheme.onSecondaryContainer : scheme.onSurfaceVariant)),
                          ]),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        }),
      ),
    ]);
  }
}
