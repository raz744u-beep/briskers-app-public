import 'package:flutter/material.dart';

import '../../core/briskers_colors.dart';
import '../../core/module_modal_theme.dart';
import '../../services/website_request_save.dart';

Future<bool> confirmWebsiteRequestCustomer(
  BuildContext context,
  WebsiteRequestSave request, {
  required String action,
  required Future<void> Function(
    String customerId,
    String name,
    String? vehicleId,
    String vehicle,
  )
  write,
}) async {
  final matches = await request.matches();
  if (!context.mounted) return false;
  final fields = <String, TextEditingController>{
    'Name': TextEditingController(text: request.request.name),
    'Phone': TextEditingController(text: request.request.phone),
    'Email': TextEditingController(text: request.request.email),
    'Year': TextEditingController(text: request.request.vehicleYear),
    'Make': TextEditingController(text: request.request.vehicleMake),
    'Model': TextEditingController(text: request.request.vehicleModel),
  };
  String? selected = matches.length == 1
      ? matches.single['id'] as String
      : null;
  String? error;
  var saving = false;
  final accent = request.request.isEstimate
      ? BriskersColors.estimates
      : BriskersColors.appointments;
  final theme = moduleModalTheme(Theme.of(context), accent);
  final route = DialogRoute<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Theme(
      data: theme,
      child: StatefulBuilder(
        builder: (context, update) {
          return PopScope(
            canPop: !saving,
            child: AlertDialog(
              clipBehavior: Clip.antiAlias,
              titlePadding: EdgeInsets.zero,
              title: Container(
                decoration: const BoxDecoration(
                  gradient: BriskersColors.blueHeader,
                ),
                padding: const EdgeInsets.all(20),
                child: Text(
                  matches.isEmpty
                      ? 'Review new customer and vehicle'
                      : 'Use saved customer',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (matches.isEmpty)
                      for (final field in fields.entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: TextField(
                            controller: field.value,
                            enabled: !saving,
                            decoration: InputDecoration(labelText: field.key),
                          ),
                        )
                    else
                      for (final customer in matches)
                        ListTile(
                          leading: Icon(
                            selected == customer['id']
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                          ),
                          title: Text(customer['display_name'] as String),
                          subtitle: Text(
                            [customer['phone'], customer['email']]
                                .whereType<String>()
                                .where((value) => value.isNotEmpty)
                                .join(' · '),
                          ),
                          onTap: saving
                              ? null
                              : () => update(
                                  () => selected = customer['id'] as String,
                                ),
                        ),
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: saving || (matches.isNotEmpty && selected == null)
                      ? null
                      : () async {
                          update(() {
                            saving = true;
                            error = null;
                          });
                          try {
                            await request.save(
                              selectedCustomer: selected,
                              name: fields['Name']!.text,
                              phone: fields['Phone']!.text,
                              email: fields['Email']!.text,
                              year: fields['Year']!.text,
                              make: fields['Make']!.text,
                              model: fields['Model']!.text,
                              write: write,
                            );
                            if (context.mounted) Navigator.pop(context, true);
                          } catch (failure) {
                            if (context.mounted) {
                              update(() {
                                saving = false;
                                error = failure.toString();
                              });
                            }
                          }
                        },
                  child: Text(action),
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
  final result = await Navigator.of(context, rootNavigator: true).push(route);
  route.completed.whenComplete(() {
    for (final controller in fields.values) {
      controller.dispose();
    }
  });
  return result ?? false;
}
