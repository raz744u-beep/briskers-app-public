import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/briskers_colors.dart';
import '../../core/module_modal_theme.dart';
import '../../widgets/briskers_page_header.dart';

enum ShopNavigationSection {
  home('Home', Icons.home_outlined, BriskersColors.today),
  customers('Customers', Icons.people_outline, BriskersColors.customersPage),
  jobs('Jobs', Icons.build_outlined, BriskersColors.jobs),
  estimates('Estimates', Icons.description_outlined, BriskersColors.estimates),
  invoices('Invoices', Icons.receipt_long_outlined, BriskersColors.invoices),
  schedule('Schedule', Icons.calendar_month_outlined, BriskersColors.schedule),
  expenses(
    'Expenses',
    Icons.account_balance_wallet_outlined,
    BriskersColors.expenses,
  ),
  more('More', Icons.more_horiz, BriskersColors.more),
  tasks('Tasks', Icons.checklist, BriskersColors.jobs),
  payroll('Payroll', Icons.payments_outlined, BriskersColors.invoices),
  employees('Employees', Icons.badge_outlined, BriskersColors.customers),
  reports('Reports', Icons.analytics_outlined, BriskersColors.reports),
  settings('Settings', Icons.settings_outlined, BriskersColors.settings);

  const ShopNavigationSection(this.label, this.icon, this.color);

  final String label;
  final IconData icon;
  final Color color;
}

typedef ShopNavigationItem = ({ShopNavigationSection section, bool visible});

class ShopNavigationPreferences {
  const ShopNavigationPreferences(this.businessId);

  final String businessId;
  static final changes = ValueNotifier<String?>(null);

  static const palette = {
    'Blue': Color(0xFF18529A),
    'Indigo': BriskersColors.today,
    'Purple': BriskersColors.tabPurple,
    'Green': BriskersColors.tabGreen,
    'Teal': Color(0xFF00756A),
    'Burnt orange': BriskersColors.customersPage,
    'Burgundy': Color(0xFF922B50),
    'Slate': Color(0xFF48576A),
  };

  String _colorKey(ShopNavigationSection section) =>
      'briskers_dock_color_v1_${businessId}_${section.name}';

  Future<Map<ShopNavigationSection, Color>> loadColors() async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final section in ShopNavigationSection.values)
        if (palette[prefs.getString(_colorKey(section))] case final Color color)
          section: color,
    };
  }

  Future<void> saveColor(ShopNavigationSection section, String choice) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = palette.containsKey(choice)
        ? await prefs.setString(_colorKey(section), choice)
        : await prefs.remove(_colorKey(section));
    if (!saved) throw StateError('Could not save navigation color.');
    changes.value = null;
    changes.value = businessId;
  }

  String get _key => 'briskers_dock_order_v1_$businessId';

  static List<ShopNavigationItem> get defaults => [
    for (final section in ShopNavigationSection.values)
      (section: section, visible: true),
  ];

  Future<List<ShopNavigationItem>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getStringList(_key) ?? const [];
    final missing = {
      for (final section in ShopNavigationSection.values) section.name: section,
    };
    return [
      for (final value in stored)
        if (missing.remove(value.startsWith('-') ? value.substring(1) : value)
            case final ShopNavigationSection section)
          (
            section: section,
            visible:
                section == ShopNavigationSection.settings ||
                !value.startsWith('-'),
          ),
      for (final section in missing.values) (section: section, visible: true),
    ];
  }

  Future<void> save(List<ShopNavigationItem> items) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setStringList(_key, [
      for (final item in items)
        '${item.visible ? '' : '-'}${item.section.name}',
    ]);
    if (!saved) throw StateError('Could not save navigation preferences.');
    // Emit even if the same shop saved twice.
    changes.value = null;
    changes.value = businessId;
  }
}

class NavigationSettingsScreen extends StatefulWidget {
  const NavigationSettingsScreen({
    super.key,
    required this.businessId,
    this.sharedBottomNavigationBar,
  });

  final String businessId;
  final Widget? sharedBottomNavigationBar;

  @override
  State<NavigationSettingsScreen> createState() =>
      _NavigationSettingsScreenState();
}

class _NavigationSettingsScreenState extends State<NavigationSettingsScreen> {
  late final _preferences = ShopNavigationPreferences(widget.businessId);
  List<ShopNavigationItem>? _items;
  Map<ShopNavigationSection, Color> _colors = const {};
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await _preferences.load();
      final colors = await _preferences.loadColors();
      if (mounted) {
        setState(() {
          _items = items;
          _colors = colors;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Could not open saved navigation settings.');
      }
    }
  }

  Future<void> _save(List<ShopNavigationItem> next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _preferences.save(next);
      if (mounted) setState(() => _items = next);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save navigation settings.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickColor(ShopNavigationSection section) async {
    final selected = _colors[section];
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) => Theme(
        data: moduleModalTheme(
          Theme.of(dialogContext),
          selected ?? section.color,
        ),
        child: SimpleDialog(
          title: Text('${section.label} color'),
          children: [
            for (final option in {
              'Default': section.color,
              ...ShopNavigationPreferences.palette,
            }.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(dialogContext, option.key),
                child: Row(
                  children: [
                    Icon(Icons.circle, color: option.value, size: 22),
                    const SizedBox(width: 12),
                    Expanded(child: Text(option.key)),
                    if (option.key == 'Default'
                        ? selected == null
                        : selected == option.value)
                      const Icon(Icons.check, semanticLabel: 'Selected'),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted || _saving) return;
    setState(() => _saving = true);
    try {
      await _preferences.saveColor(section, choice);
      final colors = await _preferences.loadColors();
      if (mounted) setState(() => _colors = colors);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save navigation color.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Scaffold(
      bottomNavigationBar: widget.sharedBottomNavigationBar,
      appBar: AppBar(title: const BriskersPageTitle(title: 'Navigation')),
      body: items == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : TextButton(onPressed: _load, child: Text('$_error Retry')),
            )
          : ReorderableListView.builder(
              buildDefaultDragHandles: false,
              header: const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Tap a section to change its color. Drag to reorder.',
                ),
              ),
              itemCount: items.length,
              onReorderItem: (from, to) {
                final next = [...items];
                next.insert(to, next.removeAt(from));
                _save(next);
              },
              itemBuilder: (context, index) {
                final item = items[index];
                final section = item.section;
                return ListTile(
                  key: ValueKey(section),
                  leading: Icon(
                    section.icon,
                    color: _colors[section] ?? section.color,
                  ),
                  onTap: _saving ? null : () => _pickColor(section),
                  title: Text(section.label),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Change ${section.label} color',
                        onPressed: _saving ? null : () => _pickColor(section),
                        icon: Icon(
                          Icons.palette_outlined,
                          color: _colors[section] ?? section.color,
                        ),
                      ),
                      Switch(
                        value: item.visible,
                        onChanged:
                            _saving || section == ShopNavigationSection.settings
                            ? null
                            : (value) {
                                final next = [...items];
                                next[index] = (
                                  section: section,
                                  visible: value,
                                );
                                _save(next);
                              },
                      ),
                      ReorderableDragStartListener(
                        index: index,
                        enabled: !_saving,
                        child: const Padding(
                          padding: EdgeInsets.only(left: 12),
                          child: Icon(
                            Icons.drag_handle,
                            semanticLabel: 'Reorder section',
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
